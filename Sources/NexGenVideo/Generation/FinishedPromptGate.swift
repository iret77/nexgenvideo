import Foundation
import NexGenEngine

/// The one place an agent's finished image or video prompt is judged before it can cost anything.
///
/// The rules live in `PromptLinter` (wording, language) and `StillPromptLintV1` (the eight still checks).
/// This decides only what a finding means for the request: a certain one in the agent's own words is refused,
/// everything else is handed to the agent as an open reading task.
enum FinishedPromptGate {
    enum Source: Equatable {
        /// The agent wrote the prompt. `text` is its own part; nil when it wrote all of it.
        case agent(text: String?)
        /// The host compiled the prompt from texts of an approved phase.
        case plan(step: String)
    }

    struct PlanningText {
        let label: String
        let text: String?
    }

    struct Refusal: Equatable {
        let code: String
        let passage: String
        /// The two things a model can understand, for the question to the user. Empty when nothing is ambiguous.
        let readings: [String]
        let fix: String

        var line: String {
            let meanings = readings.isEmpty ? ""
                : " It can mean: " + readings.enumerated().map { "(\($0.offset + 1)) \($0.element)" }.joined(separator: " ")
            return "\(code) in “\(passage)”.\(meanings) \(fix)"
        }
    }

    struct Review: Equatable {
        var refusals: [Refusal] = []
        /// Checks no machine can decide. They are open, never passed.
        var readingTasks: [String] = []

        var ambiguity: Refusal? { refusals.first { !$0.readings.isEmpty } }
        var summary: String { refusals.map(\.line).joined(separator: "\n") }
    }

    static func source(binding: PromptBinding, modality: PromptComposer.Modality, isStoryboardSketch: Bool,
                       recipe: GenerationCompileRecipe?) -> Source {
        if isStoryboardSketch { return .plan(step: "Storyboard") }
        if binding.frameRole != nil { return .plan(step: "Shot List") }
        if modality == .video, binding.shotId != "none" { return .plan(step: "Shot Planning or Shot List") }
        guard let recipe else { return .agent(text: nil) }
        var texts = [recipe.intent, recipe.setting, recipe.lighting, recipe.style]
        texts += (recipe.steering ?? []).compactMap(\.camera)
        // Compared in the form the compiler gives it, so spacing never changes the verdict.
        return .agent(text: texts.map(PromptComposer.normalize).filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    /// `content` is what the plan says is on the object; the agent reads the prompt against it.
    static func review(_ prompt: String, modality: PromptComposer.Modality, modelID: String, source: Source, content: String? = nil) -> Review {
        // Marble is registered as an image model, but its prompt describes the geometry of a 3D world.
        guard modality.usesVisualStyle, !prompt.isEmpty, !MarbleModelRegistry.isMarbleModel(modelID) else { return Review() }
        let isStill = modality == .image
        let checks = isStill ? PromptLinter.WordingCheck.allCases : PromptLinter.WordingCheck.always
        let own: String?
        switch source {
        case .agent(let text): own = text ?? prompt
        case .plan: own = nil
        }
        let ownFindings = own.map { PromptLinter.lintWording($0, checks: checks) } ?? []

        var review = Review()
        for finding in PromptLinter.lintWording(prompt, checks: checks) {
            let ownFinding = ownFindings.first { $0.check == finding.check }
            let result = refusal(finding, origin: ownFinding == nil ? source : nil)
            // "Paint her from behind" never reaches a model, whoever wrote it.
            if finding.isCertain, ownFinding?.isCertain == true || finding.check == .paintedView {
                review.refusals.append(result)
            } else {
                review.readingTasks.append((finding.isCertain ? "" : "The words alone do not settle this, read it: ") + result.line)
            }
        }
        // A plan steers the camera and a still has none, so a movement of unclear origin matters in both.
        if isStill || own == nil {
            review.readingTasks += ProductionPromptPolicy.movementsToRead(in: prompt).map {
                "The words alone do not settle this, read it: “\($0)”. A person or an object must be moving here, not the camera. "
                    + "If the camera moves, change the text."
            }
        }
        if isStill { addStillChecks(prompt, own: own, modelID: modelID, content: content, to: &review) }
        return review
    }

    /// Refuses the prompt with a message for the agent; reading tasks do not refuse and are returned.
    @discardableResult
    static func require(_ prompt: String, modality: PromptComposer.Modality, modelID: String, source: Source) throws -> [String] {
        let review = Self.review(prompt, modality: modality, modelID: modelID, source: source)
        guard review.refusals.isEmpty else {
            throw GenerationRequestError.gate("The prompt was not sent and nothing was spent.\n" + review.summary)
        }
        return review.readingTasks
    }

    /// A prompt the user sends: only a painted view is refused, because it always spends money on the wrong picture.
    static func requireShownView(_ prompt: String, own: String, modality: PromptComposer.Modality, modelID: String) throws {
        guard modality.usesVisualStyle, !MarbleModelRegistry.isMarbleModel(modelID),
              var message = paintedViewMessage(prompt) else { return }
        if !PromptLinter.lintWording(own, checks: [.paintedView]).contains(where: \.isCertain) {
            message += " " + String(localized: "The words come from the project's Bible or look.")
        }
        throw GenerationRequestError.gate(message)
    }

    /// A text the user edits by hand that a prompt is later compiled from.
    static func requireShownView(edited text: String) throws {
        if let message = paintedViewMessage(text) { throw GateBlocked(message) }
    }

    private static func paintedViewMessage(_ text: String) -> String? {
        PromptLinter.lintWording(text, checks: [.paintedView]).first(where: \.isCertain).map {
            String(localized: "“\($0.passage)” makes the model paint a picture into the scene. Write “seen \($0.subject)” instead.")
        }
    }

    /// Texts an agent writes that later texts and prompts are written from: a painted view in one of them returns
    /// as a picture in the scene.
    static func requireShownViews(in value: Any, label: String) throws {
        try requirePlanningText(texts(in: value, label: label), checks: [.paintedView])
    }

    /// Spoken lines and the user's own words stay as they are; a prompt has its own check.
    private static let skippedKeys: Set<String> = ["dialogue", "sourceAnchors", "directorQuote", "finding", "prompt"]

    private static func texts(in value: Any, label: String) -> [PlanningText] {
        switch value {
        case let text as String: [PlanningText(label: label, text: text)]
        case let items as [Any]: items.enumerated().flatMap { texts(in: $0.element, label: "\(label) \($0.offset + 1)") }
        case let fields as [String: Any]:
            fields.filter { !skippedKeys.contains($0.key) }.sorted { $0.key < $1.key }
                .flatMap { texts(in: $0.value, label: "\(label), \($0.key)") }
        default: []
        }
    }

    /// Texts an agent writes into the plan that the host later compiles into prompts.
    static func requirePlanningText(_ fields: [PlanningText],
                                    checks: [PromptLinter.WordingCheck] = PromptLinter.WordingCheck.always) throws {
        let problems = fields.flatMap { field in
            PromptLinter.lintWording(field.text ?? "", checks: checks)
                .filter(\.isCertain).map { "\(field.label): \(refusal($0, origin: nil).line)" }
        }
        guard problems.isEmpty else {
            throw ToolError("Nothing was written. These texts reach an image or video model later; rewrite them now.\n"
                + problems.prefix(8).joined(separator: "\n"))
        }
    }

    // MARK: - Findings

    private static func refusal(_ finding: PromptLinter.WordingFinding, origin: Source?) -> Refusal {
        let readings: [String]
        var fix: String
        switch finding.check {
        case .paintedView where finding.subject.isEmpty:
            readings = [String(localized: "The camera sees it."),
                        String(localized: "Something painted, or someone painting, is visible in the scene.")]
            fix = "If nothing painted belongs in the scene, write what the camera sees: “Show …”. "
                + "If it does, say who paints, or where the picture is and what it shows."
        case .paintedView:
            readings = [String(localized: "The camera sees the subject \(finding.subject)."),
                        String(localized: "A picture shows the subject \(finding.subject).")]
            fix = "Write what the camera sees: “seen \(finding.subject)”, “shown \(finding.subject)” or “we see … \(finding.subject)”. "
                + "Never paint, draw, sketch, depict or render with a view. Put the style in its own sentence; "
                + "for a picture in the scene write what it shows."
        case .sharedView:
            readings = [String(localized: "The camera sees the figure \(finding.subject)."),
                        String(localized: "The camera sees the picture \(finding.subject).")]
            fix = "Say where the camera stands and which way the subject faces."
        case .pictureContent:
            readings = [String(localized: "The \(finding.subject) is blank."),
                        String(localized: "The \(finding.subject) shows a picture.")]
            fix = "Say in the same sentence what the \(finding.subject) shows, or that it is blank."
        case .language:
            readings = []
            fix = "Write it in English. Text shown or spoken in another language goes in quotation marks; names stay as they are."
        }
        switch origin {
        case .plan(let step): fix = "The words come from the approved \(step). Change them there, then compile again."
        case .agent: fix = "The words come from the project's saved direction (Bible, look or a locked decision). Ask the user to change them there."
        case nil: break
        }
        return Refusal(code: finding.check.rawValue, passage: finding.passage, readings: readings, fix: fix)
    }

    private static func addStillChecks(_ prompt: String, own: String?, modelID: String, content: String?, to review: inout Review) {
        let model = modelID.lowercased().replacingOccurrences(of: "_", with: "-")
        // Handbook 24b: the only documented word budget, and the only models measured with percent of frame.
        let budget = model.contains("gpt-image") ? 300 : nil
        let allowsPercent = ["gpt-image-2.5", "gpt-image-2-5", "gpt-image-2.6", "gpt-image-2-6"].contains { model.contains($0) }
        func lint(_ text: String) -> StillPromptLintV1.Report {
            StillPromptLintV1.lint(text, wordBudget: budget, allowsPercentOfFrame: allowsPercent)
        }
        let ownFailures = Set(own.map { lint($0).failedChecks.map(\.rawValue) } ?? [])
        let report = lint(prompt)
        for result in report.results {
            let name = title(result.check)
            switch result.status {
            case .pass: continue
            case .fail:
                let finding = result.findings.joined(separator: "; ")
                if ownFailures.contains(result.check.rawValue) {
                    review.refusals.append(Refusal(code: "STILL_PROMPT_CHECK_\(result.check.rawValue)", passage: finding, readings: [],
                        fix: report.requiresRewrite ? "Rewrite the prompt short from scratch." : "Replace the words instead of adding more."))
                } else {
                    review.readingTasks.append("\(name): \(finding)")
                }
            case .read:
                let planned = result.check == .oneStatementPerAxis ? content.map { "the plan says: " + $0 } : nil
                review.readingTasks.append(([name, planned].compactMap { $0 } + result.findings).joined(separator: " | "))
            }
        }
    }

    private static func title(_ check: StillPromptLintV1.Check) -> String {
        switch check {
        case .budget: "Length: keep it as short as the picture allows"
        case .oneStatementPerAxis: "One statement per property: nothing is described twice or in conflict"
        case .firstMention: "First sentence: it names what the image is about"
        case .quantifiers: "Counts: exact numbers"
        case .defaultState: "Default state: the normal state is named before its exceptions"
        case .avoidBudget: "Avoid list: short"
        case .referenceRoles: "References: one job each"
        case .measures: "Measures: relations to objects in the frame"
        }
    }
}
