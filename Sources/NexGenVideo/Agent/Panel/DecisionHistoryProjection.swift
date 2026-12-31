import Foundation
import NexGenEngine

/// Every text except the user's own words is worded by `DecisionText`, so the views show the answers as they are.
struct DecisionHistoryProjection {
    struct Answer: Identifiable {
        let id: String
        let phase: String?
        let label: String
        /// Empty when the answer is only the user's own words.
        var values: [String]
        var userText: String?
        let scope: String?
        var reason: String? = nil
        /// The reason as recorded, for the tooltip; `reason` is worded for the row.
        var recordedReason: String? = nil
        /// Recorded by a build that kept neither the phase nor the question.
        var isEarlier = false
        var history: [String] = []
        var userNotes: [String] = []
        var materials: [AgentWorkflowRecord] = []
        var editsProjectModel = false

        /// Only the project's model has a control of its own; other answers change by asking again.
        var canEdit: Bool { editsProjectModel && scope != "oneOff" }

        var value: String { values.joined(separator: ", ") }
    }

    let answers: [Answer]

    init(messages: [AgentMessage], techniques: [ProductionTechniqueDecisionV1] = []) {
        var answers: [Answer] = []
        var seenStates: Set<UUID> = []
        func append(_ answer: Answer, replace: Bool) {
            if replace, let index = answers.firstIndex(where: { $0.id == answer.id }) {
                var replacement = answer
                replacement.history = answers[index].history + [answers[index].value]
                replacement.userText = answer.userText ?? answers[index].userText
                replacement.userNotes = answers[index].userNotes
                replacement.materials = answers[index].materials
                answers[index] = replacement
            } else { answers.append(answer) }
        }
        for message in messages {
            let presentation = message.userPresentation
            if let choice = presentation?.choiceRecord {
                let task = choice.selections.contains { $0.label == "Task" }
                let legacy = choice.phase == nil
                let materials = Self.materials(of: choice)
                if task {
                    let text = presentation?.typedText.flatMap { $0.isEmpty ? nil : $0 }
                    if text != nil || !materials.isEmpty {
                        let phase = choice.phase ?? choice.selections.first { $0.label == "Phase" }?.values.first
                        append(Answer(id: message.id.uuidString, phase: phase, label: String(localized: "Direction"),
                            values: [], userText: text, scope: nil, isEarlier: phase == nil && choice.decisionContextVersion == nil,
                            materials: materials), replace: false)
                    }
                } else if legacy {
                    let values = choice.selections.map { selection in
                        // Words the user wrote stand in the quote below, not in the row as well.
                        let written = selection.userText?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let chosen = zip(selection.values, selection.visibleValues)
                            .filter { $0.0.trimmingCharacters(in: .whitespacesAndNewlines) != written }.map(\.1)
                        return ([selection.visibleLabel] + (chosen.isEmpty ? [] : [chosen.joined(separator: ", ")])).joined(separator: ": ")
                    }
                    let words = Self.words(in: choice, typedText: presentation?.typedText)
                    let onlyConfirmed = values.isEmpty && words == nil && choice.confirmed
                    append(Answer(id: message.id.uuidString, phase: nil,
                        label: Self.title(choice), values: onlyConfirmed ? [String(localized: "Confirmed")] : values,
                        userText: words,
                        scope: nil, isEarlier: !choice.recordsItsQuestion,
                        materials: materials), replace: false)
                } else {
                    let earlierCount = answers.count
                    for (index, selection) in choice.selections.enumerated() {
                        if selection.questionKey == ProjectModelChoicePlan.scopeSection,
                           choice.scope != nil || selection.subject.flatMap(GenerationTask.init(rawValue:)) != nil { continue }
                        let oneOff = choice.scope == "oneOff"
                        if !oneOff, let question = Self.freeQuestion(selection, in: choice) {
                            let answer = Answer(id: question, phase: choice.phase, label: selection.visibleLabel, values: selection.visibleValues,
                                userText: selection.userText, scope: choice.scope)
                            if let position = answers.firstIndex(where: { $0.id == question }) {
                                var changed = answer
                                let earlier = answers[position]
                                changed.history = earlier.history
                                changed.materials = earlier.materials
                                if earlier.values != answer.values || earlier.userText != answer.userText {
                                    changed.history.append(Self.distinct([earlier.value, earlier.userText ?? ""]).joined(separator: " · "))
                                }
                                answers[position] = changed
                            } else { answers.append(answer) }
                            continue
                        }
                        let key = [choice.phase, selection.questionKey, selection.subject].compactMap { $0 }.joined(separator: "|")
                        if !oneOff, let text = selection.userText,
                           let position = answers.firstIndex(where: { $0.id == key }) {
                            let values = selection.visibleValues
                            if !values.isEmpty, values != answers[position].values {
                                answers[position].history.append(answers[position].value)
                                answers[position].values = values
                            }
                            answers[position].userNotes.append(text)
                            continue
                        }
                        let task = selection.subject.flatMap(GenerationTask.init(rawValue:))
                        let label = task.map { String(localized: "Model · \($0.sectionTitle)") } ?? selection.visibleLabel
                        append(Answer(id: oneOff || selection.questionKey == nil || selection.userText != nil ? message.id.uuidString + "-\(index)" : key,
                            phase: choice.phase, label: oneOff ? String(localized: "\(label) for this generation") : label,
                            values: selection.visibleValues,
                            userText: selection.userText, scope: choice.scope,
                            editsProjectModel: selection.userText == nil && task != nil),
                            replace: !oneOff && selection.userText == nil && selection.questionKey != nil)
                    }
                    if let text = presentation?.typedText, !text.isEmpty,
                       !choice.selections.contains(where: { $0.userText == text }) {
                        append(Answer(id: message.id.uuidString + "-direction", phase: choice.phase,
                            label: String(localized: "Direction"), values: [], userText: text, scope: nil), replace: false)
                    }
                    if choice.selections.isEmpty, choice.confirmed {
                        append(Answer(id: message.id.uuidString, phase: choice.phase,
                            label: Self.title(choice),
                            values: [String(localized: "Confirmed")], scope: choice.scope), replace: false)
                    }
                    if !materials.isEmpty, answers.count > earlierCount {
                        answers[answers.count - 1].materials += materials
                    } else if !materials.isEmpty {
                        append(Answer(id: message.id.uuidString + "-attachments", phase: choice.phase, label: Self.title(choice),
                            values: [], scope: nil, materials: materials), replace: false)
                    }
                }
            }
            if let material = presentation?.workflowRecord {
                let phase = material.decisionContextVersion == nil ? nil : material.phase
                let isEarlier = material.decisionContextVersion == nil
                let key = "materials|" + (phase ?? (isEarlier ? "legacy" : "session"))
                if let index = answers.firstIndex(where: { $0.id == key }) {
                    answers[index].materials.append(material)
                } else {
                    append(Answer(id: key, phase: phase, label: String(localized: "Materials"),
                        values: [], scope: nil, isEarlier: isEarlier, materials: [material]), replace: false)
                }
            }
            let states = message.hostStateRecords + [presentation?.hostStateRecord].compactMap { $0 }
            for state in states where [.approved, .declined, .rewound].contains(state.state) && seenStates.insert(state.id).inserted {
                let value: String = switch state.state {
                case .approved: String(localized: "Approved") + Self.versionSuffix(state.artifactPath)
                case .declined: state.resetPhases == nil ? (state.note.map { String(localized: "Changes requested: \($0)") } ?? String(localized: "Later")) : String(localized: "Kept approved")
                case .rewound: state.note.map { String(localized: "Reopened: \(DecisionText.visible($0))") } ?? String(localized: "Reopened")
                default: ""
                }
                append(Answer(id: state.id.uuidString, phase: state.phase, label: String(localized: "Decision"),
                    values: [value], scope: nil), replace: false)
            }
        }
        for decision in techniques {
            let label = decision.status == .assumed ? String(localized: "Automatic prompt choice") : String(localized: "Confirmed prompt choice")
            append(Answer(id: "technique-\(decision.sequence)", phase: decision.phase, label: label,
                          values: [decision.technique.title], scope: nil, reason: DecisionText.visible(decision.reason),
                          recordedReason: decision.reason), replace: false)
        }
        self.answers = answers
    }

    /// Every card has its own ID, so a question the AI asks again is recognized by its card title, control and wording.
    private static func freeQuestion(_ selection: AgentChoiceRecord.Selection, in choice: AgentChoiceRecord) -> String? {
        guard let control = selection.questionKey, selection.subject?.hasPrefix("dialog:") == true else { return nil }
        let wording = [choice.dialogTitle ?? "", selection.label].map(PhaseDecisionLedger.identity)
        return ([choice.phase ?? "", control] + wording).joined(separator: "|")
    }

    /// The user's own words in a record without a phase, one line per answer; nil without any. The turn's typed text is dropped
    /// when it only repeats an answer, but the same words given to two questions stay twice.
    private static func words(in choice: AgentChoiceRecord, typedText: String?) -> String? {
        func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var words = choice.selections.compactMap(\.userText).map(trimmed).filter { !$0.isEmpty }
        let answered = choice.selections.flatMap(\.values).map(trimmed) + words
        if let typedText, !trimmed(typedText).isEmpty, !answered.contains(trimmed(typedText)) { words.insert(typedText, at: 0) }
        return words.isEmpty ? nil : words.joined(separator: "\n")
    }

    private static func distinct(_ texts: [String]) -> [String] {
        var seen: Set<String> = []
        return texts.filter { !$0.isEmpty && seen.insert($0.trimmingCharacters(in: .whitespacesAndNewlines)).inserted }
    }

    private static func materials(of choice: AgentChoiceRecord) -> [AgentWorkflowRecord] {
        guard !choice.attachmentNames.isEmpty else { return [] }
        return [.init(title: choice.dialogTitle ?? String(localized: "Attachments"), symbol: "paperclip", detail: nil,
            attachmentNames: choice.attachmentNames, outcome: .attached)]
    }

    private static func title(_ choice: AgentChoiceRecord) -> String {
        choice.dialogTitle.map(DecisionText.visible) ?? String(localized: "Answer")
    }

    /// "Lyrics · Attached · 2 files"
    static func line(_ material: AgentWorkflowRecord) -> String {
        [material.detail ?? DecisionText.visible(material.title), material.outcome.label,
         material.attachmentNames.isEmpty ? "" : DecisionText.files(material.attachmentNames)]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func versionSuffix(_ path: String?) -> String {
        guard let path, let match = path.range(of: #"(?:^|/)v[0-9]+(?:\.|/)"#, options: .regularExpression) else { return "" }
        let token = path[match].trimmingCharacters(in: CharacterSet(charactersIn: "/."))
        return " " + token
    }
}
