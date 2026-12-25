import Foundation
import NexGenEngine

/// The one place an agent's finished image or video prompt is judged before it can cost anything.
///
/// The rules live in `PromptLinter` (wording, language) and `StillPromptLintV1` (the eight still checks of
/// knowledge 3.6.0). This decides only what a finding means for the request: refused, or handed to the
/// agent as an open reading task.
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

        /// The same finding for the user, without rule names or instructions to the agent.
        var userLine: String {
            readings.count == 2
                ? String(localized: "“\(passage)” can be read in two ways: \(readings[0]) \(readings[1])")
                : String(localized: "This part cannot be sent as it is: “\(passage)”")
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
        return .agent(text: recipe.map {
            [$0.intent, $0.setting, $0.lighting, $0.style].filter { !$0.isEmpty }.joined(separator: "\n")
        })
    }

    static func review(_ prompt: String, modality: PromptComposer.Modality, modelID: String, source: Source,
                       revision: ProductionKnowledgeRevisionV1) -> Review {
        guard modality.usesVisualStyle, !prompt.isEmpty else { return Review() }
        let isStill = modality == .image
        let checks = isStill ? PromptLinter.WordingCheck.allCases : PromptLinter.WordingCheck.always
        let own: String?
        switch source {
        case .agent(let text): own = text ?? prompt
        case .plan: own = nil
        }
        let ownChecks = Set((own.map { PromptLinter.lintWording($0, checks: checks) } ?? []).map(\.check))

        var review = Review()
        for finding in PromptLinter.lintWording(prompt, checks: checks) {
            let isOwn = ownChecks.contains(finding.check)
            let result = refusal(finding, origin: isOwn ? nil : source)
            // "painted from behind" never reaches a model, whoever wrote it.
            if isOwn || finding.check == .paintedView {
                review.refusals.append(result)
            } else {
                review.readingTasks.append(result.line)
            }
        }
        if isStill, revision.appliesEconomyDoctrine {
            addStillChecks(prompt, own: own, modelID: modelID, to: &review)
        }
        return review
    }

    /// Refuses the prompt with a message for the agent; reading tasks do not refuse.
    static func require(_ prompt: String, modality: PromptComposer.Modality, modelID: String, source: Source, home: URL?) throws {
        let review = Self.review(prompt, modality: modality, modelID: modelID, source: source,
                            revision: try GenerationPackageV1.knowledgeRevision(home: home))
        guard review.refusals.isEmpty else {
            throw GenerationRequestError.gate("The prompt was not sent and nothing was spent.\n" + review.summary)
        }
    }

    /// A request approved in a stored batch: same rules, with a message the user reads.
    static func requireStored(_ package: GenerationPackageV1, home: URL) throws {
        let payload = package.payload
        let modality: PromptComposer.Modality
        switch payload.modality {
        case "image" where payload.operation != "upscale": modality = .image
        case "video" where payload.operation != "upscale": modality = .video
        default: return
        }
        let source = Self.source(binding: payload.binding, modality: modality,
                            isStoryboardSketch: payload.generationInput.storyboardCompileReceipt != nil, recipe: payload.recipe)
        let review = Self.review(payload.prompt, modality: modality, modelID: payload.target.modelId, source: source,
                            revision: try GenerationPackageV1.knowledgeRevision(home: home))
        guard let refusal = review.ambiguity ?? review.refusals.first else { return }
        throw GenerationRequestError.gate(String(localized: "Its prompt needs a rewrite first.") + " " + refusal.userLine)
    }

    /// Texts an agent writes into the plan that the host later compiles into prompts.
    static func requirePlanningText(_ fields: [PlanningText]) throws {
        let problems = fields.flatMap { field in
            PromptLinter.lintWording(field.text ?? "", checks: PromptLinter.WordingCheck.always)
                .map { "\(field.label): \(refusal($0, origin: nil).line)" }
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
        case .paintedView:
            readings = [String(localized: "The camera sees the subject \(finding.subject)."),
                        String(localized: "A picture shows the subject \(finding.subject).")]
            fix = "Write the view as camera and orientation (“seen from behind, the camera behind the fox, its face not visible”) "
                + "and the style in its own sentence; for a picture in the scene write what it shows."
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
            fix = "Write it in English. Text shown or spoken in another language goes in quotation marks."
        }
        switch origin {
        case .plan(let step): fix = "The words come from the approved \(step). Change them there, then compile again."
        case .agent: fix = "The words come from the project's saved direction (Bible, look or a locked decision). Ask the user to change them there."
        case nil: break
        }
        return Refusal(code: finding.check.rawValue, passage: finding.passage, readings: readings, fix: fix)
    }

    private static func addStillChecks(_ prompt: String, own: String?, modelID: String, to review: inout Review) {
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
                review.readingTasks.append(([name] + result.findings).joined(separator: " | "))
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
