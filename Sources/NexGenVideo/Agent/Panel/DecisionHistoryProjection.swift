import Foundation
import NexGenEngine

struct DecisionHistoryProjection {
    struct Answer: Identifiable {
        let id: String
        let phase: String?
        let label: String
        var values: [String]
        var userText: String?
        /// The answer as recorded, before it is worded for the row; the tooltip keeps it.
        var recordedValues: [String]? = nil
        let scope: String?
        var reason: String? = nil
        var recordedDetail: String? = nil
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
                        selection.label + ": " + selection.values.map(Self.rowWords).joined(separator: ", ")
                    }
                    append(Answer(id: message.id.uuidString, phase: nil,
                        label: choice.dialogTitle ?? String(localized: "Answer"), values: values,
                        userText: Self.distinct([presentation?.typedText].compactMap { $0 } + choice.selections.compactMap(\.userText))
                            .joined(separator: "\n"),
                        recordedValues: choice.selections.map { $0.label + ": " + $0.values.joined(separator: ", ") }, scope: nil,
                        recordedDetail: choice.selections.map { $0.label + ": " + $0.values.joined(separator: ", ") }.joined(separator: "\n"),
                        materials: choice.attachmentNames.isEmpty ? [] : [.init(title: String(localized: "Attachments"),
                            symbol: "paperclip", detail: nil, attachmentNames: choice.attachmentNames, outcome: .attached)]), replace: false)
                } else {
                    for (index, selection) in choice.selections.enumerated() {
                        if selection.questionKey == ProjectModelChoicePlan.scopeSection,
                           choice.scope != nil || selection.subject.flatMap(GenerationTask.init(rawValue:)) != nil { continue }
                        let oneOff = choice.scope == "oneOff"
                        let key = [choice.phase, selection.questionKey, selection.subject].compactMap { $0 }.joined(separator: "|")
                        if !oneOff, let text = selection.userText,
                           let position = answers.firstIndex(where: { $0.id == key }) {
                            answers[position].userNotes.append(text)
                            continue
                        }
                        let task = selection.subject.flatMap(GenerationTask.init(rawValue:))
                        let label = task.map { String(localized: "Model · \($0.sectionTitle)") } ?? selection.label
                        append(Answer(id: oneOff || selection.questionKey == nil || selection.userText != nil ? message.id.uuidString + "-\(index)" : key,
                            phase: choice.phase, label: oneOff ? String(localized: "\(label) for this generation") : label,
                            values: selection.values.map(Self.rowWords),
                            userText: selection.userText, recordedValues: selection.values, scope: choice.scope,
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
                            label: choice.dialogTitle ?? String(localized: "Answer"),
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
                case .rewound: state.note.map { String(localized: "Reopened: \($0)") } ?? String(localized: "Reopened")
                default: ""
                }
                append(Answer(id: state.id.uuidString, phase: state.phase, label: String(localized: "Decision"),
                    values: [value], scope: nil), replace: false)
            }
        }
        for decision in techniques {
            let label = decision.status == .assumed ? String(localized: "Automatic prompt choice") : String(localized: "Confirmed prompt choice")
            append(Answer(id: "technique-\(decision.sequence)", phase: decision.phase, label: label,
                          values: [decision.technique.title], scope: nil, reason: decision.reason), replace: false)
        }
        self.answers = answers
    }

    private static func distinct(_ texts: [String]) -> [String] {
        var seen: Set<String> = []
        return texts.filter { !$0.isEmpty && seen.insert($0.trimmingCharacters(in: .whitespacesAndNewlines)).inserted }
    }

    static func rowWords(_ value: String) -> String {
        value.components(separatedBy: " · ").map { part in
            if part.range(of: #"\.(png|jpg|jpeg|webp|mp3|wav|mov|mp4|md|json|yaml)$"#, options: .regularExpression) != nil {
                return String(localized: "Attached material")
            }
            return words(part)
        }.joined(separator: " · ")
    }

    static func words(_ value: String) -> String {
        if !value.contains(" "), value.contains("/"),
           value.hasPrefix("/") || value.range(of: #"\.(md|json|yaml|png|jpg|jpeg|webp|mp3|wav|mov|mp4)$"#, options: .regularExpression) != nil {
            return URL(fileURLWithPath: value).deletingPathExtension().lastPathComponent
        }
        return value.replacingOccurrences(of: "_", with: " ")
    }

    static func versionSuffix(_ path: String?) -> String {
        guard let path, let match = path.range(of: #"(?:^|/)v[0-9]+(?:\.|/)"#, options: .regularExpression) else { return "" }
        let token = path[match].trimmingCharacters(in: CharacterSet(charactersIn: "/."))
        return " " + token
    }
}
