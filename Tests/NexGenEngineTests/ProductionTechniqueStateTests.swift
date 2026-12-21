import Foundation
import Testing
@testable import NexGenEngine

@Suite("Production technique state")
struct ProductionTechniqueStateTests {
    private func dataRoot(pinned revision: ProductionKnowledgeRevisionV1?) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if let revision { try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: url, revision: revision) }
        return url
    }

    private func answer(_ technique: ProductionTechniqueV1, options: [String] = ["B", "A", "C"]) -> ProductionTechniqueDecisionV1.Answer {
        .init(sectionID: "production_technique", question: "Which prompting technique?", optionIDs: options,
              selectedOptionIDs: [technique.rawValue], answer: technique.title)
    }

    @discardableResult
    private func record(
        _ technique: ProductionTechniqueV1,
        _ status: ProductionTechniqueStatusV1,
        phase: String = "brief",
        reason: String = "Several axes are steered at once.",
        at root: URL
    ) throws -> ProductionTechniqueDecisionV1 {
        try ProductionTechniqueStoreV1.record(technique: technique, status: status, recommended: .blockStructure,
            reason: reason, phase: phase, answer: answer(technique), dataRoot: root,
            now: Date(timeIntervalSince1970: 1_796_000_000))
    }

    @Test("an unpinned 3.1.1 project has no technique and cannot record one")
    func legacyProjectHasNoTechnique() throws {
        let root = try dataRoot(pinned: nil)
        #expect(try !ProductionTechniqueStoreV1.offersMenu(dataRoot: root))
        #expect(throws: GateBlocked.self) { try record(.blockStructure, .confirmed, at: root) }
        #expect(!FileManager.default.fileExists(atPath: ProductionTechniqueStoreV1.url(dataRoot: root).path))
        #expect(try ProductionTechniqueStoreV1.technique(dataRoot: root) == nil)
        #expect(try ProductionTechniqueStoreV1.requireForCompile(dataRoot: root) == nil)
        #expect(try ProductionTechniqueStoreV1.compilerFingerprint(dataRoot: root) == nil)
    }

    @Test("a 3.6.0 project compiles only after its technique is recorded, which survives a reload")
    func recordedTechniquePersists() throws {
        let root = try dataRoot(pinned: .v3_6_0)
        #expect(try ProductionTechniqueStoreV1.offersMenu(dataRoot: root))
        #expect(throws: GateBlocked.self) { try ProductionTechniqueStoreV1.requireForCompile(dataRoot: root) }

        try record(.blockStructure, .confirmed, at: root)

        let stored = try JSONSerialization.jsonObject(
            with: Data(contentsOf: ProductionTechniqueStoreV1.url(dataRoot: root))
        ) as? [String: Any]
        #expect(stored?["schema"] as? String == "production-technique/v1")
        #expect(stored?["knowledgeRevision"] as? String == "3.6.0")
        #expect(stored?["sourceCommit"] as? String == "46a02f2038df1944ff58ff435fb406010f76b3e8")
        let decisions = try #require(stored?["decisions"] as? [[String: Any]])
        #expect(decisions.count == 1)
        #expect(decisions[0]["technique"] as? String == "B")
        #expect(decisions[0]["status"] as? String == "confirmed")
        #expect(decisions[0]["phase"] as? String == "brief")
        #expect(decisions[0]["recordedAt"] as? String == "2026-11-30T00:53:20Z")

        let reloaded = try #require(try ProductionTechniqueStoreV1.load(dataRoot: root))
        #expect(reloaded.current?.technique == .blockStructure)
        #expect(reloaded.current?.answer?.selectedOptionIDs == ["B"])
        #expect(try ProductionTechniqueStoreV1.requireForCompile(dataRoot: root) == .blockStructure)
    }

    @Test("confirming an ASSUMED technique keeps compiled prompts; a change makes them stale")
    func changesInvalidateOnlyOnATechniqueChange() throws {
        let root = try dataRoot(pinned: .v3_6_0)
        try record(.captionSpine, .assumed, at: root)
        let assumed = try #require(try ProductionTechniqueStoreV1.compilerFingerprint(dataRoot: root))

        let repeated = try Data(contentsOf: ProductionTechniqueStoreV1.url(dataRoot: root))
        try record(.captionSpine, .assumed, phase: "treatment", at: root)
        #expect(try Data(contentsOf: ProductionTechniqueStoreV1.url(dataRoot: root)) == repeated)

        let confirmation = try record(.captionSpine, .confirmed, phase: "treatment", at: root)
        #expect(confirmation.sequence == 2)
        #expect(!confirmation.changesTechnique)
        #expect(try ProductionTechniqueStoreV1.compilerFingerprint(dataRoot: root) == assumed)

        #expect(throws: GateBlocked.self) { try record(.captionSpine, .assumed, at: root) }
        #expect(throws: GateBlocked.self) { try record(.masterStyleBlock, .assumed, at: root) }
        #expect(throws: GateBlocked.self) { try record(.masterStyleBlock, .confirmed, reason: "  ", at: root) }

        let change = try record(.masterStyleBlock, .confirmed, phase: "shotlist",
                                reason: "The look became a cel medium.", at: root)
        #expect(change.sequence == 3)
        #expect(change.changesTechnique)
        let changed = try #require(try ProductionTechniqueStoreV1.compilerFingerprint(dataRoot: root))
        #expect(changed != assumed)
        let lineage = try #require(try ProductionTechniqueStoreV1.load(dataRoot: root)).decisions
        #expect(lineage.map(\.technique) == [.captionSpine, .captionSpine, .masterStyleBlock])
        #expect(lineage.map(\.status) == [.assumed, .confirmed, .confirmed])
    }

    @Test("v1 decodes an absent answer only for the initial recommendation")
    func missingAnswer() throws {
        let root = try dataRoot(pinned: .v3_6_0)
        let url = ProductionTechniqueStoreV1.url(dataRoot: root)
        let json = """
        {"schema":"production-technique/v1","knowledgeRevision":"3.6.0",
         "sourceCommit":"46a02f2038df1944ff58ff435fb406010f76b3e8",
         "decisions":[{"sequence":1,"technique":"C","recommended":"C","status":"ASSUMED",
           "reason":"The painted surface needs consistent motion.","phase":"treatment",
           "recordedAt":"2026-11-30T00:53:20Z","changesTechnique":false}]}
        """
        try Data(json.utf8).write(to: url)
        let current = try #require(try ProductionTechniqueStoreV1.load(dataRoot: root)?.current)
        #expect(current.answer == nil && current.technique == .masterStyleBlock)
        for invalid in [json.replacingOccurrences(of: "ASSUMED", with: "confirmed"),
                        json.replacingOccurrences(of: #""recommended":"C""#, with: #""recommended":"B""#)] {
            try Data(invalid.utf8).write(to: url)
            #expect(throws: ProductionKnowledgeErrorV1.self) { try ProductionTechniqueStoreV1.load(dataRoot: root) }
        }
    }

    @Test("a technique cannot drift outside its recorded lineage or its knowledge pin")
    func driftIsRejected() throws {
        let root = try dataRoot(pinned: .v3_6_0)
        try record(.blockStructure, .confirmed, at: root)
        let url = ProductionTechniqueStoreV1.url(dataRoot: root)
        let original = try Data(contentsOf: url)
        func rewrite(_ edit: (inout [[String: Any]]) -> Void) throws {
            var state = try #require(try JSONSerialization.jsonObject(with: original) as? [String: Any])
            var decisions = try #require(state["decisions"] as? [[String: Any]])
            edit(&decisions)
            state["decisions"] = decisions
            try JSONSerialization.data(withJSONObject: state).write(to: url)
        }

        try rewrite { decisions in
            var silent = decisions[0]
            silent["sequence"] = 2
            silent["technique"] = "C"
            silent["answer"] = ["sectionID": "production_technique", "question": "Which prompting technique?",
                                "optionIDs": ["B", "A", "C"], "selectedOptionIDs": ["C"], "answer": "C"]
            decisions.append(silent)
        }
        #expect(throws: ProductionKnowledgeErrorV1.self) { try ProductionTechniqueStoreV1.load(dataRoot: root) }

        try rewrite { decisions in decisions[0]["sequence"] = 2 }
        #expect(throws: ProductionKnowledgeErrorV1.self) { try ProductionTechniqueStoreV1.load(dataRoot: root) }

        try original.write(to: url)
        #expect(try ProductionTechniqueStoreV1.technique(dataRoot: root) == .blockStructure)

        let legacy = try dataRoot(pinned: .v3_1_1)
        try original.write(to: ProductionTechniqueStoreV1.url(dataRoot: legacy))
        #expect(throws: ProductionKnowledgeErrorV1.self) { try ProductionTechniqueStoreV1.technique(dataRoot: legacy) }
    }
}
