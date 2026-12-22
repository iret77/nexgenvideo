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
        return ledger.answers
    }

    static func record(_ dialog: AgentDialog, result: AgentDialogResult, phase: String, dataRoot: URL) throws {
        var answers = try current(phase: phase, dataRoot: dataRoot)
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
            let question = normalized(section.label)
            answers.removeAll { $0.sectionID == section.id && normalized($0.question) == question }
            answers.append(Answer(sectionID: section.id, question: section.label, optionIDs: optionIDs(section),
                selectedOptionIDs: (result.selectedOptionIDs[section.id] ?? []).sorted(), answer: answer))
        }
        let ledger = PhaseDecisionLedger(schema: schemaVersion, phase: phase,
            phaseOpening: try opening(phase: phase, dataRoot: dataRoot), answers: answers)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(ledger).write(to: Self.url(dataRoot: dataRoot), options: .atomic)
    }

    /// The earlier answer to the same question with the same options, if the dialog repeats one.
    static func repeated(_ dialog: AgentDialog, in answers: [Answer]) -> Answer? {
        for section in dialog.sections {
            let ids = optionIDs(section), question = normalized(section.label)
            if let match = answers.first(where: { $0.sectionID == section.id && $0.optionIDs == ids && normalized($0.question) == question }) {
                return match
            }
        }
        return nil
    }

    private static func normalized(_ text: String) -> String {
        String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }).lowercased()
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
