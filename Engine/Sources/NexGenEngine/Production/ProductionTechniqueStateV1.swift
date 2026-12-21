import Foundation

/// A video prompting technique of the ai-film-production menu (SKILL rule 4). The menu has no default.
public enum ProductionTechniqueV1: String, Codable, Sendable, CaseIterable {
    case captionSpine = "A"
    case blockStructure = "B"
    case masterStyleBlock = "C"

    public var title: String {
        switch self {
        case .captionSpine: return "Caption Spine"
        case .blockStructure: return "Block structure"
        case .masterStyleBlock: return "Master Style Block + story"
        }
    }

    /// The one chapter a prompt in this technique is written from; a session never opens a second one.
    public var chapter: String {
        switch self {
        case .captionSpine: return "video-prompting ch. 12h"
        case .blockStructure: return "video-prompting ch. 12"
        case .masterStyleBlock: return "style-control §6c"
        }
    }
}

public enum ProductionTechniqueStatusV1: String, Codable, Sendable {
    /// In use on the recommendation while the director has not confirmed it.
    case assumed = "ASSUMED"
    /// Chosen or confirmed by the director.
    case confirmed
}

/// One entry of the technique's approval lineage.
public struct ProductionTechniqueDecisionV1: Codable, Sendable, Equatable {
    /// A legacy menu answer or the director's own words requesting a change.
    public struct Answer: Codable, Sendable, Equatable {
        public let sectionID: String
        public let question: String
        public let optionIDs: [String]
        public let selectedOptionIDs: [String]
        public let answer: String

        public init(sectionID: String, question: String, optionIDs: [String], selectedOptionIDs: [String], answer: String) {
            self.sectionID = sectionID
            self.question = question
            self.optionIDs = optionIDs
            self.selectedOptionIDs = selectedOptionIDs
            self.answer = answer
        }
    }

    public let sequence: Int
    public let technique: ProductionTechniqueV1
    public let status: ProductionTechniqueStatusV1
    /// The technique the menu line recommended.
    public let recommended: ProductionTechniqueV1
    /// The recommendation's one-sentence reason, or the reason for a change.
    public let reason: String
    public let phase: String
    public let answer: Answer?
    public let recordedAt: String
    /// True when this entry replaced the technique, so prompts compiled before it are stale.
    public let changesTechnique: Bool
}

/// The project's prompting technique (bible B1), changed only by a recorded decision.
public struct ProductionTechniqueStateV1: Codable, Sendable, Equatable {
    public static let schemaVersion = "production-technique/v1"
    public static let filename = "production-technique.json"

    public let schema: String
    public let knowledgeRevision: ProductionKnowledgeRevisionV1
    public let sourceCommit: String
    /// Oldest first; the last entry is in force.
    public let decisions: [ProductionTechniqueDecisionV1]

    public var current: ProductionTechniqueDecisionV1? { decisions.last }

    /// Identifies what the compiler writes in. A confirmation of the same technique keeps it unchanged.
    public var compilerFingerprint: String? {
        current.map {
            FileDigest.sha256(of: Data("\(Self.schemaVersion)|\(knowledgeRevision.rawValue)|\($0.technique.rawValue)".utf8))
        }
    }

    /// Whether projects on this revision decide a technique from the menu.
    public static func offersMenu(_ revision: ProductionKnowledgeRevisionV1) -> Bool {
        revision != .v3_1_1
    }

    func validate(pinned: ProductionKnowledgeRevisionV1) throws {
        func require(_ condition: Bool, _ reason: String) throws {
            guard condition else {
                throw ProductionKnowledgeErrorV1.invalidValue(path: Self.filename, reason: reason)
            }
        }
        try require(schema == Self.schemaVersion, "unsupported schema")
        try require(Self.offersMenu(knowledgeRevision) && sourceCommit == knowledgeRevision.sourceCommit,
                    "the technique does not belong to bundled knowledge with a technique menu")
        try require(knowledgeRevision == pinned,
                    "recorded for knowledge \(knowledgeRevision.rawValue), but the project is pinned to \(pinned.rawValue)")
        try require(!decisions.isEmpty, "no decision recorded")
        let menu = ProductionTechniqueV1.allCases.map(\.rawValue)
        var directions: Set<UUID> = []
        for (index, decision) in decisions.enumerated() {
            try require(decision.sequence == index + 1, "the decision lineage is not contiguous")
            try require(!decision.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            && !decision.phase.isEmpty && !decision.recordedAt.isEmpty,
                        "decision \(decision.sequence) lacks its reason, phase or time")
            if let answer = decision.answer {
                if answer.sectionID.hasPrefix("direction:") {
                    let messageID = String(answer.sectionID.dropFirst("direction:".count))
                    guard let id = UUID(uuidString: messageID), directions.insert(id).inserted else {
                        throw ProductionKnowledgeErrorV1.invalidValue(path: Self.filename, reason: "invalid or repeated director instruction")
                    }
                    try require(index > 0 && decision.status == .confirmed && decision.recommended == decision.technique
                                    && answer.optionIDs.isEmpty && answer.selectedOptionIDs.isEmpty
                                    && !answer.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                "decision \(decision.sequence) lacks a new director instruction")
                } else {
                    try require(answer.optionIDs.sorted() == menu
                                    && answer.selectedOptionIDs == [decision.technique.rawValue],
                                "decision \(decision.sequence) does not trace to a menu answer")
                }
            } else {
                try require(index == 0 && decision.status == .assumed && decision.technique == decision.recommended,
                            "only the initial recommendation may be recorded without a director answer")
            }
            guard index > 0 else {
                try require(!decision.changesTechnique, "the first decision cannot change a technique")
                continue
            }
            let previous = decisions[index - 1]
            if decision.technique != previous.technique {
                try require(decision.changesTechnique && decision.status == .confirmed,
                            "a technique change must be the director's recorded decision")
            } else {
                try require(!decision.changesTechnique && previous.status == .assumed && decision.status == .confirmed,
                            "decision \(decision.sequence) repeats the technique in force")
            }
        }
    }
}

/// Reads and records the project's prompting technique next to its knowledge pin.
public enum ProductionTechniqueStoreV1 {
    public static func url(dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent(ProductionTechniqueStateV1.filename, isDirectory: false)
    }

    /// Whether the project decides a technique: false for an unpinned (3.1.1) project.
    public static func offersMenu(dataRoot: URL) throws -> Bool {
        ProductionTechniqueStateV1.offersMenu(try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot))
    }

    /// The recorded state, or nil when no technique has been decided.
    public static func load(dataRoot: URL) throws -> ProductionTechniqueStateV1? {
        let url = url(dataRoot: dataRoot)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let state: ProductionTechniqueStateV1
        do {
            state = try JSONDecoder().decode(ProductionTechniqueStateV1.self, from: Data(contentsOf: url))
        } catch {
            throw ProductionKnowledgeErrorV1.invalidValue(
                path: ProductionTechniqueStateV1.filename,
                reason: "unreadable or unknown technique record; a newer NexGenVideo may have written it"
            )
        }
        try state.validate(pinned: ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot))
        return state
    }

    /// The technique prompts are written in, or nil for a legacy project or one that has not decided yet.
    public static func technique(dataRoot: URL) throws -> ProductionTechniqueV1? {
        try load(dataRoot: dataRoot)?.current?.technique
    }

    /// Nil for a revision without the menu; a project with the menu must have recorded a technique.
    public static func requireForCompile(dataRoot: URL) throws -> ProductionTechniqueV1? {
        guard try offersMenu(dataRoot: dataRoot) else { return nil }
        guard let technique = try technique(dataRoot: dataRoot) else {
            throw GateBlocked(
                "Read the approved Brief and Production Design and call record_prompt_technique with the pinned recommendation and its reason before compiling. Never ask the user to select a technique."
            )
        }
        return technique
    }

    /// The compiler-input fingerprint of the technique, or nil when none is recorded.
    public static func compilerFingerprint(dataRoot: URL) throws -> String? {
        try load(dataRoot: dataRoot)?.compilerFingerprint
    }

    /// A repeat records nothing; only the director's confirmed answer may change the technique.
    @discardableResult
    public static func record(
        technique: ProductionTechniqueV1,
        status: ProductionTechniqueStatusV1,
        recommended: ProductionTechniqueV1,
        reason: String,
        phase: String,
        answer: ProductionTechniqueDecisionV1.Answer? = nil,
        dataRoot: URL,
        now: Date = Date()
    ) throws -> ProductionTechniqueDecisionV1 {
        let revision = try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot)
        guard ProductionTechniqueStateV1.offersMenu(revision) else {
            throw GateBlocked(
                "This project runs on production knowledge \(revision.rawValue), whose prompt shape is fixed. It has no prompting technique to decide."
            )
        }
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty else {
            throw GateBlocked("Give the one-sentence reason for the recommended prompting technique.")
        }
        let existing = try load(dataRoot: dataRoot)
        let previous = existing?.current
        var changes = false
        if let previous {
            if previous.technique == technique {
                if previous.status == status { return previous }
                guard previous.status == .assumed, status == .confirmed else {
                    throw GateBlocked(
                        "Technique \(technique.rawValue) is already confirmed by the director. It changes only through a new decision."
                    )
                }
            } else {
                guard status == .confirmed else {
                    throw GateBlocked(
                        "Technique \(previous.technique.rawValue) is in force. Changing it needs the director's decision, not an assumption."
                    )
                }
                changes = true
            }
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let decision = ProductionTechniqueDecisionV1(
            sequence: (existing?.decisions.count ?? 0) + 1,
            technique: technique,
            status: status,
            recommended: recommended,
            reason: reason,
            phase: phase,
            answer: answer,
            recordedAt: formatter.string(from: now),
            changesTechnique: changes
        )
        let state = ProductionTechniqueStateV1(
            schema: ProductionTechniqueStateV1.schemaVersion,
            knowledgeRevision: revision,
            sourceCommit: revision.sourceCommit,
            decisions: (existing?.decisions ?? []) + [decision]
        )
        try state.validate(pinned: revision)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(state)
        data.append(0x0A)
        try data.write(to: url(dataRoot: dataRoot), options: [.atomic])
        return decision
    }
}
