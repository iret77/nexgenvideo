import CoreFoundation
import Foundation
import NexGenEngine
import UniformTypeIdentifiers

struct AgentDialogDraft: Codable, Equatable {
    var toggles: [String: Bool] = [:]
    var direction = ""
    var customValues: [String: String] = [:]
    var fileURLs: [URL] = []
}

/// The user's structured answer to a presented dialog.
struct AgentDialogResult: Sendable, Equatable {
    var selectedLabels: [String: [String]]
    var toggles: [String: Bool]
    /// The dialog's single free-text field (`AgentDialog.textField`), when it declares one.
    var direction: String
    /// Per-section "Other…" free text, for choice sections that set `allowsCustom` — keyed by section id.
    var customValues: [String: String] = [:]
    /// Files the user dropped or picked in a `fileIntake` dialog. The host imports each as a media
    /// asset and hands the agent an @mention — the user never types, and no path travels as prose.
    var fileURLs: [URL] = []
    /// Exact option identities selected by the card, independent of their display labels.
    var selectedOptionIDs: [String: Set<String>] = [:]
    /// Host-resolved filenames for selected media options, keyed by section then option id.
    var selectedMediaFilenames: [String: [String: String]] = [:]

    func labels(_ sectionId: String) -> [String] { selectedLabels[sectionId] ?? [] }
    var allLabels: [String] { selectedLabels.values.flatMap { $0 } }
    /// A section's picked labels plus its "Other…" text (if any), for message composition.
    func values(_ sectionId: String) -> [String] {
        var out = labels(sectionId)
        if let custom = customValues[sectionId]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            out.append(custom)
        }
        return out
    }
}

/// User-operated controls rendered separately from typed prose.
struct AgentChoiceRecord: Codable, Equatable, Sendable {
    struct Selection: Codable, Equatable, Sendable {
        let label: String
        let values: [String]
        var questionKey: String? = nil
        var subject: String? = nil
        var userText: String? = nil
    }

    let selections: [Selection]
    let attachmentNames: [String]
    let confirmed: Bool
    var dialogTitle: String? = nil
    var phase: String? = nil
    var scope: String? = nil
    var generatedImageDecision: GeneratedImageDecision? = nil
    /// Set by controls whose answer belongs to no question; older records have none.
    var decisionContextVersion: Int? = nil

    /// False for a record of a build that kept neither the question nor its card.
    var recordsItsQuestion: Bool {
        decisionContextVersion != nil || dialogTitle != nil || selections.contains { $0.questionKey != nil || $0.subject != nil }
    }

    /// What the user reads about this record in the chat and as a chat title.
    var summary: String {
        var parts = selections.map { "\($0.visibleLabel): \($0.shownValues.joined(separator: ", "))" }
        if !attachmentNames.isEmpty {
            parts.append("Attached: " + DecisionText.files(attachmentNames))
        }
        if parts.isEmpty, confirmed { return "Confirmed" }
        return parts.joined(separator: " · ")
    }
}

struct AgentWorkflowRecord: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Equatable, Sendable {
        case attached
        case provided
        case skipped
        case completed
        case failed
        case needsAction
    }

    let title: String
    let symbol: String
    let phase: String?
    let detail: String?
    let attachmentNames: [String]
    let outcome: Outcome
    var decisionContextVersion: Int? = nil

    init(
        title: String,
        symbol: String,
        phase: String? = nil,
        detail: String?,
        attachmentNames: [String],
        outcome: Outcome,
        decisionContextVersion: Int? = nil
    ) {
        self.decisionContextVersion = decisionContextVersion
        self.title = title
        self.symbol = symbol
        self.phase = phase
        self.detail = detail
        self.attachmentNames = attachmentNames
        self.outcome = outcome
    }
}

struct AgentHostStateRecord: Codable, Equatable, Sendable {
    enum State: String, Codable, Equatable, Sendable {
        case draft
        case writeBlocked
        case writeRejected
        case writeOutcomeUnavailable
        case persisted
        case persistedPhaseRecordFailed
        case checked
        case approved
        case approvalFailed
        case declined
        case rewound
    }

    enum Action: String, Codable, Equatable, Sendable {
        case none
        case agentCorrection
        case reviewChangedSource
        case reviewForApproval
        case reopenProject
        case retryAfterHostRecovery
    }

    enum ByteComparison: String, Codable, Equatable, Sendable {
        case created
        case unchanged
        case changed
        case unavailable
    }

    let id: UUID
    let toolUseID: String?
    let state: State
    let phase: String
    let toolName: String
    let action: Action
    let artifactPath: String?
    let byteComparison: ByteComparison?
    let previousSHA256: String?
    let currentSHA256: String?
    let resetPhases: [String]?
    let note: String?

    init(
        id: UUID = UUID(),
        toolUseID: String? = nil,
        state: State,
        phase: String,
        toolName: String,
        action: Action,
        artifactPath: String?,
        byteComparison: ByteComparison?,
        previousSHA256: String?,
        currentSHA256: String?,
        resetPhases: [String]? = nil,
        note: String? = nil
    ) {
        self.id = id
        self.toolUseID = toolUseID
        self.state = state
        self.phase = phase
        self.toolName = toolName
        self.action = action
        self.artifactPath = artifactPath
        self.byteComparison = byteComparison
        self.previousSHA256 = previousSHA256
        self.currentSHA256 = currentSHA256
        self.resetPhases = resetPhases
        self.note = note
    }

    func associated(with toolUseID: String?, retaining id: UUID? = nil) -> Self {
        Self(
            id: id ?? self.id,
            toolUseID: toolUseID ?? self.toolUseID,
            state: state,
            phase: phase,
            toolName: toolName,
            action: action,
            artifactPath: artifactPath,
            byteComparison: byteComparison,
            previousSHA256: previousSHA256,
            currentSHA256: currentSHA256,
            resetPhases: resetPhases,
            note: note
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, toolUseID, state, phase, toolName, action, artifactPath
        case byteComparison, previousSHA256, currentSHA256, resetPhases, note
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        toolUseID = try container.decodeIfPresent(String.self, forKey: .toolUseID)
        state = try container.decode(State.self, forKey: .state)
        phase = try container.decode(String.self, forKey: .phase)
        toolName = try container.decode(String.self, forKey: .toolName)
        action = try container.decode(Action.self, forKey: .action)
        artifactPath = try container.decodeIfPresent(String.self, forKey: .artifactPath)
        byteComparison = try container.decodeIfPresent(ByteComparison.self, forKey: .byteComparison)
        previousSHA256 = try container.decodeIfPresent(String.self, forKey: .previousSHA256)
        currentSHA256 = try container.decodeIfPresent(String.self, forKey: .currentSHA256)
        resetPhases = try container.decodeIfPresent([String].self, forKey: .resetPhases)
        note = try container.decodeIfPresent(String.self, forKey: .note)
    }
}

struct AgentUserPresentation: Codable, Equatable, Sendable {
    let choiceRecord: AgentChoiceRecord?
    let typedText: String?
    let notice: String?
    let workflowRecord: AgentWorkflowRecord?
    let hostStateRecord: AgentHostStateRecord?

    init(
        choiceRecord: AgentChoiceRecord?,
        typedText: String?,
        notice: String? = nil,
        workflowRecord: AgentWorkflowRecord? = nil,
        hostStateRecord: AgentHostStateRecord? = nil
    ) {
        self.choiceRecord = choiceRecord
        self.typedText = typedText
        self.notice = notice
        self.workflowRecord = workflowRecord
        self.hostStateRecord = hostStateRecord
    }
}

struct AgentControlTurn: Equatable, Sendable {
    let command: String
    let presentation: AgentUserPresentation

    init(
        command: String,
        selections: [AgentChoiceRecord.Selection] = [],
        typedText: String? = nil
    ) {
        self.command = command
        let record = selections.isEmpty ? nil : AgentChoiceRecord(
            selections: selections,
            attachmentNames: [],
            confirmed: false,
            decisionContextVersion: 1
        )
        self.presentation = AgentUserPresentation(
            choiceRecord: record,
            typedText: typedText?.isEmpty == false ? typedText : nil
        )
    }
}

struct AgentDialog: Identifiable, Equatable, Sendable, Codable {

    /// Routes every dialog through the single submission handler.
    enum Purpose: Equatable, Sendable, Codable {
        case chatClarification
        case generationIntent
        case workflowIntake
        case mediaOrganization
        case captionRevision
        case modelChoice
        case storyDecision
    }

    enum WorkflowDecision: String, Equatable, Hashable, Sendable, Codable {
        case analysisTempo = "analysis_tempo"
        case analysisTrackReplacement = "analysis_track_replacement"
        case treatmentPath = "treatment_path"
        case treatmentVariant = "treatment_variant"
        case storyboardMode = "storyboard_mode"
        case storyboardInput = "storyboard_input"
        case scenePlanWaiver = "scene_plan_waiver"
    }

    struct Choice: Identifiable, Equatable, Sendable, Codable {
        let id: String
        let label: String
        /// Compact transcript value without explanatory copy.
        let shortLabel: String
        /// SF Symbol name (Workstream B folds in here — every element carries a semantic icon).
        let symbol: String?
        /// Exact image asset displayed as this choice's selectable thumbnail.
        let mediaRef: String?
        /// When the choice IS a projected timeline range, its `TimelineRangeCandidate.id` — the card
        /// stays compact and the range is picked on the canvas instead (A3).
        let rangeRef: String?

        init(
            id: String,
            label: String,
            shortLabel: String? = nil,
            symbol: String? = nil,
            mediaRef: String? = nil,
            rangeRef: String? = nil
        ) {
            self.id = id
            self.label = label
            self.shortLabel = Self.compactLabel(shortLabel, fallback: label)
            self.symbol = symbol
            self.mediaRef = mediaRef
            self.rangeRef = rangeRef
        }

        private static func compactLabel(_ explicit: String?, fallback: String) -> String {
            let value = explicit?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let compact = value.isEmpty
                ? AgentDialog.compactTranscriptLabel(fallback)
                : value
            return AgentDialog.limitedChoiceDisplayLabel(compact)
        }
    }

    /// A candidate that projects onto the canonical timeline (A3): while the dialog is pending it is
    /// drawn as a labeled, clickable highlight; the click selects the matching choice.
    struct TimelineRangeCandidate: Identifiable, Equatable, Sendable, Codable {
        let id: String
        let label: String
        let startFrame: Int
        let endFrame: Int
    }

    /// Where a pending dialog's visual candidates live on the canonical surfaces (A3). Empty means a
    /// plain compact card with no projection.
    struct Projection: Equatable, Sendable, Codable {
        var timelineRanges: [TimelineRangeCandidate] = []
        /// A shot id to reveal in the Review gallery (cockpit) while the dialog is pending.
        var reviewShot: String?

        var isEmpty: Bool { timelineRanges.isEmpty && reviewShot == nil }
    }

    struct Section: Identifiable, Equatable, Sendable, Codable {
        enum Kind: Equatable, Sendable, Codable {
            case choices(options: [Choice], multiSelect: Bool)
            case toggle(defaultOn: Bool)
            case modelChoice(options: [Choice], rows: [ModelChoiceRow], shortlistIDs: [String])
            /// A typed answer. With proposals the user can ask for suggestions instead of writing one.
            case text(multiline: Bool, offersProposals: Bool)

            var options: [Choice]? {
                switch self {
                case .choices(let options, _), .modelChoice(let options, _, _): options
                case .text(_, true): [AgentDialog.proposalChoice]
                case .toggle, .text(_, false): nil
                }
            }
        }
        let id: String
        let label: String
        /// Compact transcript key, e.g. "Shots" for "How shots are sourced".
        let shortLabel: String
        let kind: Kind
        /// For a choices section: also render a system "Other…" free-text so the user isn't boxed into
        /// the preset options. The typed value comes back in `AgentDialogResult.customValues[id]`.
        let allowsCustom: Bool
        /// The card cannot be confirmed before this question has an answer.
        let required: Bool

        init(
            id: String,
            label: String,
            shortLabel: String? = nil,
            kind: Kind,
            allowsCustom: Bool = false,
            required: Bool = false
        ) {
            self.id = id
            self.label = label
            let value = shortLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.shortLabel = value.isEmpty ? AgentDialog.compactTranscriptLabel(label) : value
            self.kind = kind
            self.allowsCustom = allowsCustom
            self.required = required
        }

        private enum CodingKeys: String, CodingKey {
            case id, label, shortLabel, kind, allowsCustom, required
        }

        // `required` was added later; a decision saved before it must still reopen.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            label = try container.decode(String.self, forKey: .label)
            shortLabel = try container.decode(String.self, forKey: .shortLabel)
            kind = try container.decode(Kind.self, forKey: .kind)
            allowsCustom = try container.decode(Bool.self, forKey: .allowsCustom)
            required = try container.decodeIfPresent(Bool.self, forKey: .required) ?? false
        }

        func isAnswered(selections: [String: Set<String>], customValues: [String: String]) -> Bool {
            if case .toggle = kind { return true }
            return selections[id]?.isEmpty == false
                || customValues[id]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }

        func transcriptValue(for selectedLabel: String) -> String {
            if let options = kind.options,
               let choice = options.first(where: { $0.label == selectedLabel }) {
                return choice.shortLabel
            }
            return AgentDialog.compactTranscriptLabel(selectedLabel)
        }
    }

    /// The free-text field of host-owned cards. Agent questions use a labelled `text` section instead.
    struct DialogTextField: Equatable, Sendable, Codable {
        let placeholder: String
        let multiline: Bool
    }

    /// File intake shown as a drop zone and native picker.
    struct FileIntake: Equatable, Sendable, Codable {
        /// Accepted tokens — a kind ("audio", "video"/"movie", "image", "text") or a bare extension
        /// ("mp3", "txt"). Empty ⇒ any file.
        let accept: [String]
        /// Short line shown in the empty drop well.
        let prompt: String?
        let allowsMultiple: Bool
        /// Where the chosen file goes. Default (nil) ⇒ the media library, referenced back as an
        /// @mention (the song path). `"lyrics"`/`"script"` ⇒ host writes a text sidecar. `"character"`/
        /// `"location"` ⇒ host copies the images into `import/<characters|locations>/<slug>/` (the bible
        /// anchor convention), using `namePrompt`'s value as the identity name.
        let attachAs: String?
        /// When set, the well also shows a required identity-name field (e.g. "Character name"). Used by
        /// the `character`/`location` intakes so the host can name the destination folder. The name
        /// arrives in `AgentDialogResult.direction`.
        let namePrompt: String?
        /// Whether the workflow step itself may be completed without content.
        let required: Bool
        /// Finishes an optional intake without submitting the current draft.
        let completionLabel: String?
        /// Pack-owned label for adding another file to the same item.
        let addFileLabel: String?

        init(
            accept: [String],
            prompt: String?,
            allowsMultiple: Bool,
            attachAs: String?,
            namePrompt: String?,
            required: Bool,
            completionLabel: String? = nil,
            addFileLabel: String? = nil
        ) {
            self.accept = accept
            self.prompt = prompt
            self.allowsMultiple = allowsMultiple
            self.attachAs = attachAs
            self.namePrompt = namePrompt
            self.required = required
            self.completionLabel = completionLabel
            self.addFileLabel = addFileLabel
        }
    }

    let id: String
    let title: String
    /// SF Symbol shown next to the title.
    let symbol: String
    let intro: String?
    /// e.g. "≈ €0.80 for 2 clips" — surfaced before money is spent.
    let costHint: String?
    let confirmLabel: String
    /// The dialog's single free-text field, when it declares one. Explicit, not always-on.
    let textField: DialogTextField?
    let sections: [Section]
    /// When set, the card shows a drop zone + native file picker.
    let fileIntake: FileIntake?
    /// Visual candidates projected onto the canvas (timeline ranges / Review shot) instead of the card.
    let projection: Projection
    /// What submitting does — defaults to chat clarification (the agent's `show_dialog` path).
    let purpose: Purpose
    /// Bounded reason for an agent-authored decision while a locked workflow phase is active.
    let workflowDecision: WorkflowDecision?
    let mediaOrganization: MediaOrganizationPlan?
    let captionRevision: CaptionRevisionPlan?
    let modelChoice: ProjectModelChoicePlan?
    let storyDecision: StoryDecisionPlan?
    var generatedImageQuestion: GeneratedImageQuestion? = nil
    let imageBatchID: String?

    init(id: String, title: String, symbol: String, intro: String?, costHint: String?,
         confirmLabel: String, textField: DialogTextField?, sections: [Section],
         fileIntake: FileIntake? = nil,
         projection: Projection = Projection(), purpose: Purpose = .chatClarification,
         workflowDecision: WorkflowDecision? = nil, mediaOrganization: MediaOrganizationPlan? = nil,
         captionRevision: CaptionRevisionPlan? = nil, modelChoice: ProjectModelChoicePlan? = nil,
         storyDecision: StoryDecisionPlan? = nil, imageBatchID: String? = nil) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.intro = intro
        self.costHint = costHint
        self.confirmLabel = confirmLabel
        self.textField = textField
        self.sections = sections
        self.fileIntake = fileIntake
        self.projection = projection
        self.purpose = purpose
        self.workflowDecision = workflowDecision
        self.mediaOrganization = mediaOrganization
        self.captionRevision = captionRevision
        self.modelChoice = modelChoice
        self.storyDecision = storyDecision
        self.imageBatchID = imageBatchID
    }

    func hasSameControls(as other: AgentDialog) -> Bool {
        var candidate = AgentDialog(id: other.id, title: title, symbol: symbol, intro: intro,
            costHint: costHint, confirmLabel: confirmLabel, textField: textField,
            sections: sections, fileIntake: fileIntake, projection: projection,
            purpose: purpose, workflowDecision: workflowDecision, mediaOrganization: mediaOrganization, captionRevision: captionRevision,
            modelChoice: modelChoice, storyDecision: storyDecision, imageBatchID: imageBatchID)
        candidate.generatedImageQuestion = generatedImageQuestion
        return candidate == other
    }

    /// Derives a compact label when the dialog omits `shortLabel`.
    static func compactTranscriptLabel(_ label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let separators = [" — ", " – ", "\n"]
        let head = separators.compactMap { trimmed.range(of: $0)?.lowerBound }
            .min()
            .map { String(trimmed[..<$0]) } ?? trimmed
        let words = head.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.first?.lowercased() == "how",
           let auxiliary = words.indices.dropFirst().first(where: {
               ["is", "are", "was", "were", "will", "should", "can"].contains(words[$0].lowercased())
           }), auxiliary > 1 {
            let subject = words[1..<auxiliary].joined(separator: " ")
            return subject.prefix(1).uppercased() + String(subject.dropFirst())
        }
        return head.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func limitedChoiceDisplayLabel(_ label: String) -> String {
        let normalized = label.split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard normalized.count > maxChoiceDisplayLength else { return normalized }
        return String(normalized.prefix(maxChoiceDisplayLength - 1)) + "…"
    }

    /// Compact names of the required questions that still have no answer, in card order.
    func missingAnswers(selections: [String: Set<String>], customValues: [String: String]) -> [String] {
        sections.filter { $0.required && !$0.isAnswered(selections: selections, customValues: customValues) }
            .map(\.shortLabel)
    }

    /// Whether the card asks for a written answer in any shape.
    var requestsText: Bool {
        textField != nil || sections.contains {
            if case .text = $0.kind { return true }
            return false
        }
    }

    func permitsSubmission(
        hasFiles: Bool,
        direction: String,
        isSubmitting: Bool,
        selections: [String: Set<String>] = [:],
        customValues: [String: String] = [:]
    ) -> Bool {
        guard !isSubmitting,
              missingAnswers(selections: selections, customValues: customValues).isEmpty else { return false }
        guard let intake = fileIntake else { return true }
        let hasText = !direction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if intake.namePrompt != nil {
            return hasFiles && !AgentService.identitySlug(direction).isEmpty
        }
        if intake.completionLabel != nil {
            return textField != nil ? (hasFiles || hasText) : hasFiles
        }
        if !intake.required { return true }
        if textField != nil { return hasFiles || hasText }
        return hasFiles
    }

    func permitsCompletion(
        hasFiles: Bool,
        direction: String,
        isSubmitting: Bool
    ) -> Bool {
        guard !isSubmitting,
              let intake = fileIntake,
              !intake.required,
              intake.completionLabel != nil else { return false }
        return !hasFiles && direction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func hasRepeatableIntakeDraft(hasFiles: Bool, direction: String) -> Bool {
        guard purpose == .workflowIntake,
              fileIntake?.namePrompt != nil,
              fileIntake?.completionLabel != nil else { return false }
        return hasFiles || !direction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Parse the `show_dialog` tool args. Throws with actionable messages so the agent can repair.
    static func parse(_ args: [String: Any]) throws -> AgentDialog {
        guard args["textField"] == nil, args["textPlaceholder"] == nil else {
            throw ToolError("show_dialog: a written answer is its own question. Add one section of type 'text' per question with the question as its label; a placeholder never carries a question.")
        }
        try validateFields(args, field: "dialog", strings: ["title", "symbol", "intro", "costHint", "confirmLabel", "workflowDecision", "imageBatchID"],
            containers: ["sections", "fileIntake", "projection"])
        for field in ["fileIntake", "projection"] {
            if let value = args[field], !(value is [String: Any]) {
                throw ToolError("show_dialog: '\(field)' must be an object.")
            }
        }
        if let value = args["workflowDecision"] as? String, WorkflowDecision(rawValue: value) == nil {
            throw ToolError("show_dialog: unknown workflowDecision '\(value)'. Use a declared decision.")
        }
        guard let title = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            throw ToolError("show_dialog: 'title' is required.")
        }
        let rawSections = try objectArray(args["sections"], field: "sections")
        guard !rawSections.contains(where: { ["production_technique", "technique_test"].contains($0["id"] as? String ?? "") }) else {
            throw ToolError("Prompting technique is internal. Do not present a menu or ask for confirmation.")
        }
        // GUARDRAIL: a dialog stays a focused decision, not a wall of controls. Overloaded dialogs must
        // be split into sub-steps by the agent — the schema won't render more than this.
        guard rawSections.count <= Self.maxSections else {
            throw ToolError("show_dialog: at most \(Self.maxSections) sections — split a bigger decision into separate, focused dialogs.")
        }
        var sections: [Section] = []
        for (index, raw) in rawSections.enumerated() {
            try validateFields(raw, field: "sections[\(index)]", strings: ["id", "label", "shortLabel", "type"],
                booleans: ["required", "defaultOn", "multiSelect", "allowsCustom", "multiline", "offersProposals"], containers: ["options"])
            let id = (raw["id"] as? String) ?? "section\(index)"
            guard let label = raw["label"] as? String,
                  !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !sections.contains(where: { $0.id == id }) else {
                throw ToolError("show_dialog: every section needs a unique nonempty ID and its question as a nonempty label.")
            }
            let shortLabel = raw["shortLabel"] as? String
            let required = (raw["required"] as? Bool) ?? true
            let type = (raw["type"] as? String) ?? "choices"
            guard type == "text" || (raw["multiline"] == nil && raw["offersProposals"] == nil) else {
                throw ToolError("show_dialog: 'multiline' and 'offersProposals' belong to a 'text' section.")
            }
            switch type {
            case "text":
                guard raw["options"] == nil, raw["multiSelect"] == nil, raw["allowsCustom"] == nil, raw["defaultOn"] == nil else {
                    throw ToolError("show_dialog: text section '\(id)' takes no options. Use a 'choices' section when the answers can be listed.")
                }
                sections.append(Section(id: id, label: label, shortLabel: shortLabel,
                    kind: .text(multiline: (raw["multiline"] as? Bool) ?? false,
                                offersProposals: (raw["offersProposals"] as? Bool) ?? false),
                    required: required))
            case "toggle":
                sections.append(Section(id: id, label: label, shortLabel: shortLabel,
                                        kind: .toggle(defaultOn: (raw["defaultOn"] as? Bool) ?? false)))
            case "choices":
                // A question left open by omission gets its own answer; a phase-owned decision declares what it offers.
                let allowsCustom = (raw["allowsCustom"] as? Bool) ?? (args["workflowDecision"] == nil)
                let listed: [Choice] = try objectArray(raw["options"], field: "sections[\(index)].options").enumerated().map { i, opt in
                    try validateFields(opt, field: "option[\(i)]", strings: ["id", "label", "shortLabel", "symbol", "mediaRef", "rangeRef"])
                    let optionID = (opt["id"] as? String) ?? "option\(i)"
                    guard let optLabel = opt["label"] as? String,
                          !optLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          !optionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw ToolError("show_dialog: every option needs a nonempty label and ID.")
                    }
                    return Choice(id: optionID, label: optLabel, shortLabel: opt["shortLabel"] as? String,
                        symbol: opt["symbol"] as? String, mediaRef: opt["mediaRef"] as? String,
                        rangeRef: opt["rangeRef"] as? String)
                }
                // The host adds its own "Other…" field; a listed "Other" option would show it twice.
                let options = allowsCustom ? listed.filter { !Self.isOtherOption($0) } : listed
                guard !options.contains(where: {
                    $0.label.localizedCaseInsensitiveContains("Caption Spine") || $0.label.localizedCaseInsensitiveContains("Master Style Block")
                }) else {
                    throw ToolError("Prompting technique is internal. Record the recommendation without a dialog.")
                }
                guard Set(options.map(\.id)).count == options.count else {
                    throw ToolError("show_dialog: option IDs must be unique within a section.")
                }
                // GUARDRAIL: enough to be a choice, few enough to scan.
                guard options.count >= 2, options.count <= Self.maxOptionsPerSection else {
                    throw ToolError("show_dialog: choices section '\(id)' needs 2…\(Self.maxOptionsPerSection) options. A listed 'Other' does not count where the host adds its own 'Other…' field.")
                }
                let mediaRefs = options.compactMap(\.mediaRef)
                if !mediaRefs.isEmpty {
                    guard mediaRefs.count == options.count else {
                        throw ToolError("show_dialog: image choices in section '\(id)' must give every option a mediaRef.")
                    }
                    guard Set(mediaRefs).count == mediaRefs.count else {
                        throw ToolError("show_dialog: image choices in section '\(id)' must reference distinct media assets.")
                    }
                    guard options.allSatisfy({ $0.rangeRef == nil }) else {
                        throw ToolError("show_dialog: choices in section '\(id)' cannot combine mediaRef with rangeRef.")
                    }
                }
                sections.append(Section(id: id, label: label, shortLabel: shortLabel,
                                        kind: .choices(options: options,
                                                       multiSelect: (raw["multiSelect"] as? Bool) ?? false),
                                        allowsCustom: allowsCustom,
                                        required: required))
            case let other:
                throw ToolError("show_dialog: unknown section type '\(other)' (use 'choices', 'text' or 'toggle').")
            }
        }
        let fileIntake = try parseFileIntake(args["fileIntake"] as? [String: Any])
        let imageBatchID = (args["imageBatchID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let imageBatchID {
            guard !imageBatchID.isEmpty, sections.isEmpty, fileIntake == nil,
                  args["workflowDecision"] == nil, args["projection"] == nil else {
                throw ToolError("show_dialog: an imageBatchID supplies its own host-owned image review; do not combine it with sections, fileIntake, workflowDecision or projection.")
            }
        }
        guard imageBatchID != nil || !sections.isEmpty || fileIntake != nil else {
            throw ToolError("show_dialog: give it structure — an imageBatchID, at least one section, or a fileIntake; use a 'text' section for a focused written answer.")
        }
        let projection = try parseProjection(args["projection"] as? [String: Any])
        let rangeIDs = Set(projection.timelineRanges.map(\.id))
        for section in sections {
            if case .choices(let options, _) = section.kind {
                guard options.allSatisfy({ $0.rangeRef.map(rangeIDs.contains) ?? true }) else {
                    throw ToolError("show_dialog: rangeRef must name a declared timeline range.")
                }
            }
        }
        let workflowDecision = (args["workflowDecision"] as? String)
            .flatMap(WorkflowDecision.init(rawValue:))
        let display = canonicalWorkflowDisplay(
            title: title,
            sections: sections,
            confirmLabel: (args["confirmLabel"] as? String) ?? "Continue",
            workflowDecision: workflowDecision
        )
        let dialog = AgentDialog(
            id: UUID().uuidString,
            title: display.title,
            symbol: (args["symbol"] as? String) ?? "slider.horizontal.3",
            intro: workflowDecision == .treatmentPath ? nil : args["intro"] as? String,
            costHint: args["costHint"] as? String,
            confirmLabel: display.confirmLabel,
            textField: nil,
            sections: display.sections,
            fileIntake: fileIntake,
            projection: projection,
            workflowDecision: workflowDecision,
            imageBatchID: imageBatchID
        )
        let rawOptions: [[String: Any]] = rawSections.flatMap { ($0["options"] as? [[String: Any]]) ?? [] }
        try AgentDialogWording.validate(dialog, shortLabels: (rawSections + rawOptions).compactMap { $0["shortLabel"] as? String })
        return dialog
    }

    /// The host words both Treatment paths, so a label can never name the other path.
    static var treatmentPathLabels: [String: String] {
        [
            "agent_proposal": String(
                localized: "treatment.path.agent_proposal",
                defaultValue: "Develop variants for me",
                comment: "Choice asking the AI to write treatment variants"
            ),
            "user_supplied": String(
                localized: "treatment.path.user_supplied",
                defaultValue: "Write my own",
                comment: "Choice indicating the user brings their own treatment"
            ),
        ]
    }

    /// The same card with the host's current wording, also for one saved before the host worded it.
    var withHostWording: AgentDialog {
        let display = Self.canonicalWorkflowDisplay(title: title, sections: sections, confirmLabel: confirmLabel, workflowDecision: workflowDecision)
        guard display.title != title || display.sections != sections || display.confirmLabel != confirmLabel else { return self }
        return replacing(title: display.title, intro: workflowDecision == .treatmentPath ? nil : intro,
            confirmLabel: display.confirmLabel, sections: display.sections)
    }

    func replacingSections(_ sections: [Section]) -> AgentDialog {
        replacing(title: title, intro: intro, confirmLabel: confirmLabel, sections: sections)
    }

    private func replacing(title: String, intro: String?, confirmLabel: String, sections: [Section]) -> AgentDialog {
        var dialog = AgentDialog(id: id, title: title, symbol: symbol, intro: intro,
            costHint: costHint, confirmLabel: confirmLabel, textField: textField, sections: sections,
            fileIntake: fileIntake, projection: projection, purpose: purpose, workflowDecision: workflowDecision,
            mediaOrganization: mediaOrganization, captionRevision: captionRevision, modelChoice: modelChoice,
            storyDecision: storyDecision, imageBatchID: imageBatchID)
        dialog.generatedImageQuestion = generatedImageQuestion
        return dialog
    }

    private static func canonicalWorkflowDisplay(
        title: String,
        sections: [Section],
        confirmLabel: String,
        workflowDecision: WorkflowDecision?
    ) -> (title: String, sections: [Section], confirmLabel: String) {
        let canonicalTitle: String, canonicalQuestion: String, canonicalLabels: [String: String]
        switch workflowDecision {
        case .treatmentPath:
            canonicalTitle = String(
                localized: "treatment.path.title",
                defaultValue: "Treatment setup",
                comment: "Title for choosing who writes the treatment"
            )
            canonicalQuestion = String(
                localized: "treatment.path.question",
                defaultValue: "Who writes the treatment?",
                comment: "Question for choosing who writes the treatment"
            )
            canonicalLabels = treatmentPathLabels
        case .storyboardMode:
            canonicalTitle = String(
                localized: "storyboard.mode.title",
                defaultValue: "Storyboard setup",
                comment: "Title for choosing who creates storyboard step sequences"
            )
            canonicalQuestion = String(
                localized: "storyboard.mode.question",
                defaultValue: "How should the step sequences be created?",
                comment: "Question for choosing who creates storyboard step sequences"
            )
            canonicalLabels = [
                "agent_created": String(
                    localized: "storyboard.mode.agent_created",
                    defaultValue: "Create sequences for me",
                    comment: "Choice asking NexGenVideo to create storyboard step sequences"
                ),
                "user_supplied": String(
                    localized: "storyboard.mode.user_supplied",
                    defaultValue: "I'll provide sequences",
                    comment: "Choice indicating the user will provide storyboard step sequences"
                ),
            ]
        case .treatmentVariant:
            // The free line beside the cards never asks for a story text.
            let question = String(
                localized: "treatment.variant.direction",
                defaultValue: "What should change in it?",
                comment: "Optional question for changes to the chosen story variant"
            )
            return (title, sections.map { section in
                guard section.id == TreatmentVariants.directionID, case .text = section.kind else { return section }
                return Section(id: section.id, label: question, kind: section.kind,
                    allowsCustom: section.allowsCustom, required: section.required)
            }, confirmLabel)
        case .scenePlanWaiver: return PipelineScenePlanWaiver.display(sections)
        default: return (title, sections, confirmLabel)
        }
        let canonicalSections = sections.map { section in
            guard section.id == workflowDecision?.rawValue,
                  case .choices(let options, let multiSelect) = section.kind else {
                return section
            }
            let canonicalOptions = options.map { option in
                guard let label = canonicalLabels[option.id] else { return option }
                return Choice(
                    id: option.id,
                    label: label,
                    shortLabel: label,
                    symbol: option.symbol,
                    mediaRef: option.mediaRef,
                    rangeRef: option.rangeRef
                )
            }
            return Section(
                id: section.id,
                label: canonicalQuestion,
                shortLabel: section.shortLabel,
                kind: .choices(options: canonicalOptions, multiSelect: multiSelect),
                allowsCustom: section.allowsCustom,
                required: section.required
            )
        }
        return (canonicalTitle, canonicalSections, confirmLabel)
    }

    /// GUARDRAILS for agent-generated dialogs — the vocabulary is fixed and bounded so a card can never
    /// render as an overloaded or malformed wall of controls (schema-enforced, not prompt discipline).
    static let maxSections = 3
    static let maxOptionsPerSection = 8
    static let maxChoiceDisplayLength = 48

    /// Reads the short label too: that is the one the card shows.
    static func isOtherOption(_ choice: Choice) -> Bool {
        [choice.label, choice.shortLabel].contains { text in
            let label = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".…:")))
            return label.compare(String(localized: "Other"), options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                || label.compare("Other", options: [.caseInsensitive]) == .orderedSame
        }
    }

    /// Whether a question is answered by choosing library images, which can go offline after the card was saved.
    var asksForImages: Bool {
        sections.contains { section in
            guard case .choices(let options, _) = section.kind else { return false }
            return !options.isEmpty && options.allSatisfy { $0.mediaRef != nil }
        }
    }

    /// The media IDs of every image this question offers as an answer.
    var imageChoices: [String] { sections.flatMap { $0.kind.options ?? [] }.compactMap(\.mediaRef) }

    var showsImages: Bool { generatedImageQuestion != nil || !imageChoices.isEmpty }

    /// The same card without its images and answers, for as long as the images cannot be shown.
    func withholdingImages(intro: String) -> AgentDialog {
        AgentDialog(id: id, title: title, symbol: symbol, intro: intro, costHint: nil,
            confirmLabel: String(localized: "Let AI Check"), textField: nil, sections: [])
    }

    /// What the agent learns when this question's images need a check before the user can see them.
    func lookHandover(_ request: String) -> String {
        if let batchID = generatedImageQuestion?.batchID ?? imageBatchID {
            return "The image question for batch \(batchID) is still open and nothing was decided: use none of its images as a reference and "
                + "regenerate none. \(request) Then present show_dialog with that imageBatchID."
        }
        let questions = sections.map { section in
            let options = (section.kind.options ?? []).map { $0.label + ($0.mediaRef.map { " (media \($0))" } ?? "") }
            return section.label + (options.isEmpty ? "" : " [" + options.joined(separator: "; ") + "]")
        }
        return "The question \u{201C}\(title)\u{201D} is still open and nothing was decided: do not answer it yourself. \(request) "
            + "Then ask it again with show_dialog: " + questions.joined(separator: " ")
    }

    /// What the agent learns when the user closes this card without an answer.
    var dismissalMessage: String {
        if let batchID = generatedImageQuestion?.batchID ?? imageBatchID {
            return "The user closed the image question without deciding. The images of batch \(batchID) still wait for that decision: none is kept or "
                + "rejected, so use none as a reference and regenerate none. Say in one sentence that the decision is open, and present show_dialog "
                + "with that imageBatchID again before any step that needs these images."
        }
        return switch purpose {
        case .mediaOrganization: "The user dismissed the media organization proposal. Do not propose it again unless the user asks."
        case .modelChoice:
            "The user dismissed the model choice. Use the model list_models returns first and do not propose a model again unless the user asks."
        case .captionRevision:
            "The user dismissed the caption revision proposal. This task is complete; do not change the timeline or propose again unless asked."
        case .storyDecision:
            "The user closed \u{201C}\(title)\u{201D} because the answer could not be saved. The question is still open and nothing was recorded: do not "
                + "answer it yourself and do not request the approval. The app asks again with the next write_shot_planning_draft."
        case .chatClarification, .workflowIntake, .generationIntent:
            "The user dismissed the \u{201C}\(title)\u{201D} dialog without answering. Ask in prose or move on."
        }
    }

    /// Whether typing an answer to this question and choosing one exclude each other.
    func typingExcludesChoosing(_ section: Section) -> Bool {
        switch section.kind {
        case .text(_, true), .choices(_, false): true
        default: purpose == .storyDecision
        }
    }

    /// The answers a submitted card sends: a typed answer replaces the chosen one where both exclude each other.
    func submittedSelections(_ selections: [String: Set<String>], customValues: [String: String]) -> [String: Set<String>] {
        var result = selections
        for section in sections where typingExcludesChoosing(section)
            && customValues[section.id]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false { result[section.id] = nil }
        return result
    }

    /// The host's own answer option on a text question whose section offers proposals.
    static let proposalChoice = Choice(id: "propose_options", label: String(localized: "Suggest options for me"))

    private static func parseFileIntake(_ raw: [String: Any]?) throws -> FileIntake? {
        guard let raw else { return nil }
        try validateFields(raw, field: "fileIntake", strings: ["prompt", "attachAs", "namePrompt"],
            booleans: ["multiple", "required"], containers: ["accept"])
        if let value = raw["accept"], !(value is [String]) {
            throw ToolError("show_dialog: fileIntake.accept must contain only strings.")
        }
        let accept = ((raw["accept"] as? [Any]) ?? [])
            .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let prompt = (raw["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachAs = ((raw["attachAs"] as? String)?.trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 }
        let namePrompt = (raw["namePrompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard attachAs == nil, namePrompt == nil else {
            throw ToolError("show_dialog: workflow file intake is host-owned; omit attachAs/namePrompt and wait for the pack's intake card.")
        }
        // Workflow optionality belongs only to the pack manifest.
        let defaultRequired = true
        return FileIntake(
            accept: accept,
            prompt: (prompt?.isEmpty == false) ? prompt : nil,
            allowsMultiple: (raw["multiple"] as? Bool) ?? false,
            attachAs: attachAs,
            namePrompt: (namePrompt?.isEmpty == false) ? namePrompt : nil,
            required: (raw["required"] as? Bool) ?? defaultRequired
        )
    }

    private static func parseProjection(_ raw: [String: Any]?) throws -> Projection {
        guard let raw else { return Projection() }
        try validateFields(raw, field: "projection", strings: ["reviewShot"], containers: ["timelineRanges"])
        var ranges: [TimelineRangeCandidate] = []
        for (i, r) in try objectArray(raw["timelineRanges"], field: "projection.timelineRanges").enumerated() {
            try validateFields(r, field: "timelineRanges[\(i)]", strings: ["id", "label"], containers: ["startFrame", "endFrame"])
            guard let start = intValue(r["startFrame"]), let end = intValue(r["endFrame"]) else {
                throw ToolError("show_dialog: projection.timelineRanges[\(i)] needs integer 'startFrame' and 'endFrame'.")
            }
            guard start >= 0, end > start else {
                throw ToolError("show_dialog: projection.timelineRanges[\(i)] needs endFrame > startFrame.")
            }
            let id = (r["id"] as? String) ?? "range\(i)"
            guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !ranges.contains(where: { $0.id == id }) else {
                throw ToolError("show_dialog: timeline range IDs must be nonempty and unique.")
            }
            ranges.append(TimelineRangeCandidate(
                id: id,
                label: (r["label"] as? String) ?? "Range \(i + 1)",
                startFrame: start,
                endFrame: end
            ))
        }
        let reviewShot = (raw["reviewShot"] as? String)?.trimmingCharacters(in: .whitespaces)
        return Projection(timelineRanges: ranges,
                          reviewShot: (reviewShot?.isEmpty == false) ? reviewShot : nil)
    }

    private static func intValue(_ any: Any?) -> Int? {
        guard let any else { return nil }
        return ToolIntegerArgument.exact(any, in: ToolIntegerArgument.frameBounds)
    }

    private static func objectArray(_ value: Any?, field: String) throws -> [[String: Any]] {
        guard let value else { return [] }
        guard let objects = value as? [[String: Any]] else {
            throw ToolError("show_dialog: '\(field)' must be an array of objects.")
        }
        return objects

    }

    private static func validateFields(_ object: [String: Any], field: String,
                                      strings: Set<String> = [], booleans: Set<String> = [],
                                      containers: Set<String> = []) throws {
        let allowed = strings.union(booleans).union(containers)
        guard Set(object.keys).isSubset(of: allowed) else {
            throw ToolError("show_dialog: unsupported field in '\(field)'. Use the declared dialog schema.")
        }
        for name in strings where object[name] != nil {
            guard object[name] is String else { throw ToolError("show_dialog: '\(field).\(name)' must be a string.") }
        }
        for name in booleans where object[name] != nil {
            guard let number = object[name] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                throw ToolError("show_dialog: '\(field).\(name)' must be a boolean.")
            }
        }
    }

}

extension AgentDialog.FileIntake {
    /// The UTTypes this intake accepts, for the native file panel. For "text" this adds the known
    /// document extensions (via `ClipType.documentExtensions`) so formats the system doesn't register
    /// as a shared UTType (.md/.markdown/.fountain) stay selectable, not just .txt.
    var allowedContentTypes: [UTType] {
        var types: [UTType] = []
        for token in accept {
            switch token.lowercased() {
            case "audio": types.append(.audio)
            case "video", "movie": types.append(.movie)
            case "image":
                types.append(
                    contentsOf: ProjectMediaExtensions.images.compactMap {
                        UTType(filenameExtension: $0)
                    }
                )
            case "text":
                // Plain text plus the known document extensions — NOT the broad `public.text` supertype,
                // which would also admit .json/.csv/.html. Stays in sync with ClipType.documentExtensions.
                types.append(.plainText)
                types.append(contentsOf: ClipType.documentExtensions.compactMap { UTType(filenameExtension: $0) })
            default:
                if let type = UTType(filenameExtension: token) { types.append(type) }
            }
        }
        return types
    }

    /// Whether a file at `url` is one this intake accepts — the ONE match used by the drop well, the
    /// native picker, and the in-card library picker. Kind tokens resolve through the app's own
    /// file-typing (`ClipType`) first, so a text format the system doesn't register as a UTType still
    /// counts; UTType conformance is the fallback for breadth and the no-restriction (empty) default.
    func accepts(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        for token in accept {
            switch token.lowercased() {
            case "audio": if ClipType(fileExtension: ext) == .audio { return true }
            case "video", "movie": if ClipType(fileExtension: ext) == .video { return true }
            case "image": if ClipType(fileExtension: ext) == .image { return true }
            case "text": if ClipType(fileExtension: ext) == .document { return true }
            default: if token.lowercased() == ext { return true }
            }
        }
        let allowed = allowedContentTypes
        guard !allowed.isEmpty else { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return allowed.contains { type.conforms(to: $0) }
    }
}
