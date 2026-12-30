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
        var history: [String] = []
        var userNotes: [String] = []
        var materials: [AgentWorkflowRecord] = []
        var canEdit = false
        var editsProjectModel = false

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
                answers[index] = replacement
            } else { answers.append(answer) }
        }
        for message in messages {
            let presentation = message.userPresentation
            if let choice = presentation?.choiceRecord {
                let task = choice.selections.contains { $0.label == "Task" }
                let legacy = choice.phase == nil
                if task {
                    if let text = presentation?.typedText, !text.isEmpty {
                        let phase = choice.phase ?? choice.selections.first { $0.label == "Phase" }?.values.first
                        append(Answer(id: message.id.uuidString, phase: phase, label: String(localized: "Direction"),
                            values: [], userText: text, scope: nil), replace: false)
                    }
                } else if legacy {
                    let values = choice.selections.map { selection in
                        ([selection.visibleLabel] + (selection.values.isEmpty ? [] : [selection.visibleValues.joined(separator: ", ")]))
                            .joined(separator: ": ")
                    }
                    append(Answer(id: message.id.uuidString, phase: nil,
                        label: Self.title(choice), values: values,
                        userText: Self.distinct([presentation?.typedText].compactMap { $0 } + choice.selections.compactMap(\.userText))
                            .joined(separator: "\n"),
                        scope: nil,
                        materials: choice.attachmentNames.isEmpty ? [] : [.init(title: String(localized: "Attachments"),
                            symbol: "paperclip", detail: nil, attachmentNames: choice.attachmentNames, outcome: .attached)]), replace: false)
                } else {
                    for (index, selection) in choice.selections.enumerated() {
                        if selection.questionKey == ProjectModelChoicePlan.scopeSection,
                           choice.scope != nil || selection.subject.flatMap(GenerationTask.init(rawValue:)) != nil { continue }
                        let oneOff = choice.scope == "oneOff"
                        if !oneOff, let question = Self.freeQuestion(selection, in: choice) {
                            let answer = Answer(id: question, phase: choice.phase, label: selection.visibleLabel, values: selection.visibleValues,
                                userText: selection.userText, scope: choice.scope, canEdit: selection.userText == nil)
                            if let position = answers.firstIndex(where: { $0.id == question }) {
                                var changed = answer
                                let earlier = answers[position]
                                changed.history = earlier.history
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
                            answers[position].userNotes.append(text)
                            continue
                        }
                        let task = selection.subject.flatMap(GenerationTask.init(rawValue:))
                        let label = task.map { String(localized: "Model · \($0.sectionTitle)") } ?? selection.visibleLabel
                        append(Answer(id: oneOff || selection.questionKey == nil || selection.userText != nil ? message.id.uuidString + "-\(index)" : key,
                            phase: choice.phase, label: oneOff ? String(localized: "\(label) for this generation") : label,
                            values: selection.visibleValues,
                            userText: selection.userText, scope: choice.scope,
                            canEdit: !oneOff && selection.userText == nil && selection.questionKey != nil,
                            editsProjectModel: selection.subject.flatMap(GenerationTask.init(rawValue:)) != nil),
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
                }
            }
            if let material = presentation?.workflowRecord {
                let phase = material.decisionContextVersion == nil ? nil : material.phase
                let key = "materials|" + (phase ?? "legacy")
                if let index = answers.firstIndex(where: { $0.id == key }) {
                    answers[index].materials.append(material)
                } else {
                    append(Answer(id: key, phase: phase, label: String(localized: "Materials"),
                        values: [], scope: nil, materials: [material]), replace: false)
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
                          values: [decision.technique.title], scope: nil, reason: DecisionText.visible(decision.reason)), replace: false)
        }
        self.answers = answers
    }

    /// Every card has its own ID, so a question the AI asks again is recognized by its card title, control and wording.
    private static func freeQuestion(_ selection: AgentChoiceRecord.Selection, in choice: AgentChoiceRecord) -> String? {
        guard let control = selection.questionKey, selection.subject?.hasPrefix("dialog:") == true else { return nil }
        let wording = [choice.dialogTitle ?? "", selection.label].map { GenerationBatchFacts.words($0).joined(separator: " ") }
        return ([choice.phase ?? "", control] + wording).joined(separator: "|")
    }

    private static func distinct(_ texts: [String]) -> [String] {
        var seen: Set<String> = []
        return texts.filter { !$0.isEmpty && seen.insert($0.trimmingCharacters(in: .whitespacesAndNewlines)).inserted }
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
