import Foundation
import NexGenEngine

/// The user's answers to agent dialogs in the open production phase. A resumed or reseeded agent
/// may have lost them from its context; the host keeps them so an answered choice is not asked again.
struct PhaseDecisionLedger: Codable, Equatable, Sendable {
    struct Answer: Codable, Equatable, Sendable {
        let sectionID: String
        let question: String
        let optionIDs: [String]
        let selectedOptionIDs: [String]
        let answer: String
    }

    static let filename = "phase-decisions.json"
    static let schemaVersion = "phase-decisions/v1"
    /// The free text of a card with its own text field.
    private static let directionSectionID = "direction_text"

    let schema: String
    let phase: String
    /// The phase gate's rewind marker when these answers were given; a later rewind reopens the phase fresh.
    let phaseOpening: String?
    let answers: [Answer]

    static func url(dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent(filename)
    }

    /// Answers that belong to the phase as it is open now.
    static func current(phase: String, dataRoot: URL) throws -> [Answer] {
        let file = Self.url(dataRoot: dataRoot)
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let ledger = try JSONDecoder().decode(PhaseDecisionLedger.self, from: Data(contentsOf: file))
        guard ledger.schema == schemaVersion, ledger.phase == phase,
              ledger.phaseOpening == (try opening(phase: phase, dataRoot: dataRoot)) else { return [] }
        return try ledger.answers.filter { try !namesOtherTreatmentPath($0) && !contradictsWaivers($0, dataRoot: dataRoot) }
    }

    /// The waiver log decides which scenes go without a plan. The two files are written one after the other, so an answer that
    /// says something else was left behind by an interruption and is not what the director last decided.
    private static func contradictsWaivers(_ answer: Answer, dataRoot: URL) throws -> Bool {
        guard answer.sectionID == PipelineScenePlanWaiver.sectionID else { return false }
        let offered = Set(answer.optionIDs).subtracting([PipelineScenePlanWaiver.keepOptionID])
        return try SceneContinuityPlanStoreV1.waivedSceneIDs(dataRoot: dataRoot).intersection(offered)
            != offered.intersection(answer.selectedOptionIDs)
    }

    /// Older cards let the agent word the paths, so "user_supplied" could carry the label of the AI path.
    private static func namesOtherTreatmentPath(_ answer: Answer) -> Bool {
        answer.sectionID == AgentDialog.WorkflowDecision.treatmentPath.rawValue
            && answer.selectedOptionIDs == ["user_supplied"]
            && answer.answer != AgentDialog.treatmentPathLabels["user_supplied"]
    }

    /// What the user already answered in the open phase, for an agent whose context no longer holds it.
    static func prompt(phase: String, dataRoot: URL) throws -> String? {
        let answers = try current(phase: phase, dataRoot: dataRoot)
        guard !answers.isEmpty else { return nil }
        return "The user already answered these questions in this phase. Follow the answers and do not ask them again:\n"
            + answers.map { "- \($0.question) = \($0.answer)" }.joined(separator: "\n")
    }

    static func record(_ dialog: AgentDialog, result: AgentDialogResult, phase: String, dataRoot: URL) throws {
        var answers = try current(phase: phase, dataRoot: dataRoot)
        var given: [Answer] = []
        for section in dialog.sections {
            let answer: String
            switch section.kind {
            case .choices, .modelChoice, .text:
                answer = result.values(section.id).joined(separator: ", ")
            case .toggle:
                guard let value = result.toggles[section.id] else { continue }
                answer = value ? "on" : "off"
            }
            guard !answer.isEmpty else { continue }
            let question = normalized(section.label), options = optionIDs(section)
            // A workflow decision is one question however it is worded; any other is one question under every section ID.
            answers.removeAll {
                ($0.sectionID == section.id && (dialog.workflowDecision != nil || normalized($0.question) == question))
                    || asksTheSame($0, question: section.label, optionIDs: options)
            }
            given.append(Answer(sectionID: section.id, question: section.label, optionIDs: options,
                selectedOptionIDs: selectedOptionIDs(section, result: result), answer: answer))
        }
        let direction = result.direction.trimmingCharacters(in: .whitespacesAndNewlines)
        if dialog.textField != nil, !direction.isEmpty {
            answers.removeAll { $0.sectionID == directionSectionID && normalized($0.question) == normalized(dialog.title) }
            given.append(Answer(sectionID: directionSectionID, question: dialog.title, optionIDs: [], selectedOptionIDs: [],
                answer: direction))
        }
        try save(answers + given, phase: phase, dataRoot: dataRoot)
    }

    /// Drops answers whose subject changed, so the question counts as open again.
    static func forget(sectionIDs: Set<String>, phase: String, dataRoot: URL) throws {
        let answers = try current(phase: phase, dataRoot: dataRoot)
        let kept = answers.filter { !sectionIDs.contains($0.sectionID) }
        guard kept.count != answers.count else { return }
        try save(kept, phase: phase, dataRoot: dataRoot)
    }

    private static func save(_ answers: [Answer], phase: String, dataRoot: URL) throws {
        let ledger = PhaseDecisionLedger(schema: schemaVersion, phase: phase,
            phaseOpening: try opening(phase: phase, dataRoot: dataRoot), answers: answers)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(ledger).write(to: Self.url(dataRoot: dataRoot), options: .atomic)
    }

    /// The earlier answer to the same question, if the dialog repeats one under any section ID.
    static func repeated(_ dialog: AgentDialog, in answers: [Answer]) -> Answer? {
        var questions = dialog.sections.map { (text: $0.label, optionIDs: optionIDs($0)) }
        // Without sections the title is the question of the card's own text field.
        if dialog.sections.isEmpty, dialog.textField != nil { questions.append((text: dialog.title, optionIDs: [])) }
        for question in questions {
            if let match = answers.first(where: {
                // Asking for suggestions leaves the question open for the options that follow.
                let awaitsOptions = $0.selectedOptionIDs == [AgentDialog.proposalChoice.id] && $0.optionIDs != question.optionIDs
                return !awaitsOptions && asksTheSame($0, question: question.text, optionIDs: question.optionIDs)
            }) { return match }
        }
        return nil
    }

    /// The same wording with the same options, or with an open text answer on either side. Other options make it another question.
    private static func asksTheSame(_ answer: Answer, question: String, optionIDs: [String]) -> Bool {
        let wording = normalized(question)
        guard !wording.isEmpty, normalized(answer.question) == wording else { return false }
        return answer.optionIDs == optionIDs || isOpenText(answer.optionIDs) || isOpenText(optionIDs)
    }

    private static func isOpenText(_ optionIDs: [String]) -> Bool {
        optionIDs.isEmpty || optionIDs == [AgentDialog.proposalChoice.id]
    }

    /// A card that reports only labels still keeps the exact options they stand for.
    private static func selectedOptionIDs(_ section: AgentDialog.Section, result: AgentDialogResult) -> [String] {
        if let ids = result.selectedOptionIDs[section.id], !ids.isEmpty { return ids.sorted() }
        let labels = Set(result.labels(section.id))
        return (section.kind.options ?? []).filter { labels.contains($0.label) }.map(\.id).sorted()
    }

    private static func normalized(_ text: String) -> String { identity(text) }

    /// What makes two wordings the same question: letters and digits, plus whatever stands between two digits, because
    /// "1.5 s" and "15 s" ask about different things.
    static func identity(_ text: String) -> String {
        var result = String.UnicodeScalarView(), gap = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            guard CharacterSet.alphanumerics.contains(scalar) else { gap.append(scalar); continue }
            if !gap.isEmpty, let last = result.last, CharacterSet.decimalDigits.contains(last), CharacterSet.decimalDigits.contains(scalar) {
                let mark = String(gap).trimmingCharacters(in: .whitespacesAndNewlines)
                let written = mark.isEmpty ? " " : mark == "," ? "." : mark == "\u{2013}" ? "-" : mark
                result.append(contentsOf: written.unicodeScalars)
            }
            gap = String.UnicodeScalarView()
            result.append(scalar)
        }
        return String(result).lowercased()
    }

    private static func optionIDs(_ section: AgentDialog.Section) -> [String] {
        if let options = section.kind.options { return options.map(\.id).sorted() }
        return []
    }

    private static func opening(phase: String, dataRoot: URL) throws -> String? {
        let notes = try YAMLArtifactStore(dataRoot: dataRoot).load(Gates.self, at: PipelineLayout.gatesFile).get(phase).notes
        return notes?.hasPrefix("rewound @") == true ? notes : nil
    }
}
