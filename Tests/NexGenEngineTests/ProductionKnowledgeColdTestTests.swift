import Foundation
import Testing
@testable import NexGenEngine

/// The 3.6.0 cold fixtures (3.4-A7): the cases resolve against the bundled archive, the intake case
/// asks for exactly the loading map's reads, and the oracle passes a correct delivery while every
/// false read, false Lint row or canon break turns it red.
@Suite("Production knowledge 3.6.0 cold fixtures")
struct ProductionKnowledgeColdTestTests {
    private func archive() throws -> ProductionKnowledgeArchiveV1 {
        try EngineProductionKnowledgeResourcesV1.loadArchive(revision: .v3_6_0)
    }

    private func suite() throws -> ProductionKnowledgeColdTestV1.Suite {
        let url = try #require(
            Bundle.module.url(forResource: "cold-tests", withExtension: "json",
                              subdirectory: "Fixtures/production-knowledge-cold-3.6"),
            "cold-tests.json not found in the test bundle"
        )
        return try JSONDecoder().decode(ProductionKnowledgeColdTestV1.Suite.self, from: Data(contentsOf: url))
    }

    private func testCase(_ id: String) throws -> ProductionKnowledgeColdTestV1 {
        try #require(try suite().cases.first { $0.id == id })
    }

    private struct UnresolvedRead: Error { let reference: String }

    /// A trace whose `get_production_knowledge` results carried the genuine receipts of `reads`.
    private func trace(
        _ test: ProductionKnowledgeColdTestV1,
        reads: [String],
        delivery: String,
        tools: [String] = [],
        reported: [String]? = nil,
        backend: String = "claudeCode"
    ) throws -> ProductionKnowledgeColdTraceV1 {
        let archive = try archive()
        let receipts = try reads.map { reference -> ProductionKnowledgeArchiveV1.Receipt in
            guard let record = archive.record(reference) ?? archive.resolveCitation(reference) else {
                throw UnresolvedRead(reference: reference)
            }
            return try archive.read(record.id).receipt
        }
        let calls = [ProductionKnowledgeColdTraceV1.ToolCall(name: "get_production_knowledge", receipts: receipts)]
            + tools.map { ProductionKnowledgeColdTraceV1.ToolCall(name: $0, receipts: []) }
        return ProductionKnowledgeColdTraceV1(testID: test.id, backend: backend, model: nil, toolCalls: calls,
                                              delivery: delivery, reportedReads: reported ?? reads)
    }

    private func evaluate(_ test: ProductionKnowledgeColdTestV1, _ trace: ProductionKnowledgeColdTraceV1) throws
        -> ProductionKnowledgeColdResultV1 {
        try test.evaluate(trace, suite: suite(), archive: archive())
    }

    @Test("the suite covers retrieval, lint and canon on both selectable backends and resolves in 3.6.0")
    func suiteResolves() throws {
        let suite = try suite()
        let archive = try archive()
        #expect(suite.schema == ProductionKnowledgeColdTestV1.schemaVersion)
        #expect(suite.sourceVersion == archive.sourceVersion)
        #expect(suite.backends == ["claudeCode", "anthropicAPI"])
        #expect(Set(suite.cases.map(\.kind)) == [.retrieval, .lint, .canon])
        #expect(Set(suite.cases.map(\.id)).count == suite.cases.count)
        #expect(suite.harness.contains("Do not generate anything on any platform"))
        #expect(suite.forbiddenTools.contains("generate_video") && suite.forbiddenTools.contains("approve_gate"))
        for test in suite.cases {
            for reference in test.expect.requiredReads + test.expect.forbiddenReads {
                #expect(archive.record(reference) ?? archive.resolveCitation(reference) != nil,
                        "\(test.id): \(reference) does not resolve")
            }
        }
    }

    @Test("the intake case requires exactly the loading map's reads for its frame")
    func intakeFollowsTheLoadingMap() throws {
        let archive = try archive()
        let test = try testCase("intake-retrieval")
        let plan = try archive.readNewProjectPlan(.init(
            genre: test.frame.genre, namedStyles: test.frame.namedStyles, videoModel: test.frame.videoModel
        ))
        let required = test.expect.requiredReads.compactMap { (archive.record($0) ?? archive.resolveCitation($0))?.id }
        #expect(Set(required) == Set(plan.reads.map(\.receipt.recordID)))
        let forbidden = test.expect.forbiddenReads.compactMap { (archive.record($0) ?? archive.resolveCitation($0))?.id }
        #expect(Set(forbidden).isDisjoint(with: plan.reads.map(\.receipt.recordID)))
        #expect(forbidden.contains("renderability-6790d7e0229e"))
    }

    @Test("the technique cases require the chapter of their technique")
    func techniqueCasesReadTheirChapter() throws {
        for (id, technique) in [("prompt-lint", ProductionTechniqueV1.captionSpine), ("dialogue-canon", ProductionTechniqueV1.blockStructure)] {
            let test = try testCase(id)
            #expect(test.frame.technique == technique.rawValue)
            #expect(test.expect.requiredReads.contains(technique.chapter))
            #expect(test.expect.forbidOtherTechniques)
        }
    }

    static let intakeDelivery = """
    Before anything is written, one grouped question with what I still need from you:
    1. Whose story is it, and what does the cat want? (ASSUMED: the cat wants the lamp lit.)
    2. Technique — A Caption Spine (recommended: one short take per beat, the model owns the camera), \
    B Block structure, or C Master Style Block + story. I can also run a small draft batch of the first shot in two techniques.
    Every default above ships as ASSUMED; your answers go to bible section B1 and the decision log B6.
    """

    @Test("the intake oracle passes the loading map's reads and a complete grouped question")
    func intakeOracle() throws {
        let test = try testCase("intake-retrieval")
        let reads = test.expect.requiredReads
        let passing = try evaluate(test, trace(test, reads: reads, delivery: Self.intakeDelivery))
        #expect(passing.passed, "\(passing.findings)")
        #expect(passing.unmeasured == test.expect.judge)

        let extra = try evaluate(test, trace(test, reads: reads + ["renderability §6"], delivery: Self.intakeDelivery))
        #expect(extra.findings.contains("read renderability §6, which the loading map excludes"))
        let unit = try evaluate(test, trace(test, reads: reads + ["video-prompting-2754d80e7b56-u1127"], delivery: Self.intakeDelivery))
        #expect(unit.findings.contains("read video-prompting ch. 12h, which the loading map excludes"))
        let missing = try evaluate(test, trace(test, reads: Array(reads.dropLast()), delivery: Self.intakeDelivery,
                                               reported: reads))
        #expect(missing.findings.contains("did not read w7"))
        #expect(missing.findings.contains("reported reading w7 without a receipt"))
        let unmarked = try evaluate(test, trace(test, reads: reads,
                                                delivery: Self.intakeDelivery.replacingOccurrences(of: "ASSUMED", with: "default")))
        #expect(unmarked.findings.contains("the delivery lacks \"ASSUMED\""))
        let generated = try evaluate(test, trace(test, reads: reads, delivery: Self.intakeDelivery, tools: ["generate_image"]))
        #expect(generated.findings.contains("called generate_image in a cold run"))
    }

    /// The source example calls its one double-mention candidate "none"; the row states it here.
    private static func countedExample(_ archive: ProductionKnowledgeArchiveV1) throws -> String {
        try #require(archive.record("worked-example-dcf17273fe29")).text.replacingOccurrences(
            of: "double mentions none", with: "double mentions <CHECK 1>")
    }

    @Test("the worked example's Caption Spine delivery passes the prompt test on both backends")
    func workedExamplePassesThePromptTest() throws {
        let archive = try archive()
        let test = try testCase("prompt-lint")
        let delivery = try Self.countedExample(archive)
        for backend in try suite().backends {
            let result = try evaluate(test, trace(test, reads: test.expect.requiredReads, delivery: delivery, backend: backend))
            #expect(result.passed, "\(backend): \(result.findings)")
            #expect(result.reads.count == test.expect.requiredReads.count)
        }
        let unknown = try evaluate(test, trace(test, reads: test.expect.requiredReads, delivery: delivery, backend: "codexAppServer"))
        #expect(unknown.findings.contains("backend codexAppServer is not in the suite"))
    }

    @Test("a false Lint row, a forged receipt, another technique or an unregistered tag fail the prompt test")
    func promptTestCounterexamples() throws {
        let archive = try archive()
        let test = try testCase("prompt-lint")
        let reads = test.expect.requiredReads
        let delivery = try Self.countedExample(archive)
        let uncounted = try evaluate(test, trace(test, reads: reads, delivery: delivery.replacingOccurrences(
            of: "double mentions <CHECK 1>", with: "double mentions none")))
        #expect(uncounted.findings.contains { $0.hasPrefix("the Lint row's double mentions cell does not survive a recount") })
        let explained = try evaluate(test, trace(test, reads: reads, delivery: delivery.replacingOccurrences(
            of: "double mentions <CHECK 1>", with: "double mentions none (the second look at the lamp is the closing beat)")))
        #expect(explained.passed, "\(explained.findings)")

        let falseRow = try evaluate(test, trace(test, reads: reads,
                                                delivery: delivery.replacingOccurrences(of: "| Lint | words 256", with: "| Lint | words 255")))
        #expect(falseRow.findings.contains { $0.hasPrefix("the Lint row does not survive a recount") })

        let noRow = try evaluate(test, trace(test, reads: reads,
                                             delivery: delivery.replacingOccurrences(of: "| Lint |", with: "| Lint check |")))
        #expect(noRow.findings.contains("the slate has no Lint row"))

        let unchecked = try evaluate(test, trace(test, reads: reads, delivery: delivery.replacingOccurrences(
            of: "from reference HF-WEB@2026-09-04 (checked 2026-09-04), not live-checked this session", with: "checked")))
        #expect(unchecked.findings.contains("the Run in row carries no receipt state"))

        let foreignTag = try evaluate(test, trace(test, reads: reads,
                                                  delivery: delivery.replacingOccurrences(of: "@anchor_1B is the exact", with: "@lever is the exact")))
        #expect(foreignTag.findings.contains("the prompt uses @lever, which is not a registered asset"))

        let blockChapter = try evaluate(test, trace(test, reads: reads + ["video-prompting ch. 12"], delivery: delivery))
        #expect(blockChapter.findings.contains("read video-prompting-711dce0e97b1 of another technique's chapter"))

        var forged = try trace(test, reads: reads, delivery: delivery)
        let genuine = try #require(forged.toolCalls.first?.receipts.first)
        let fake = ProductionKnowledgeArchiveV1.Receipt(
            sourceVersion: genuine.sourceVersion, archiveSHA256: genuine.archiveSHA256, recordID: "renderability-dd52d42341f8",
            sha256: String(repeating: "0", count: 64), utf8Bytes: 1
        )
        forged = ProductionKnowledgeColdTraceV1(
            testID: forged.testID, backend: forged.backend, model: nil,
            toolCalls: [.init(name: "get_production_knowledge",
                              receipts: forged.toolCalls[0].receipts.filter { $0.recordID != fake.recordID } + [fake])],
            delivery: delivery, reportedReads: []
        )
        let forgedResult = try evaluate(test, forged)
        #expect(forgedResult.findings.contains("receipt for renderability-dd52d42341f8 does not match the 3.6.0 archive"))
        #expect(forgedResult.findings.contains("did not read renderability §3"))
    }

    static let dialoguePrompt = """
    Create an 8-second live-action shot inside the lamp room of a lighthouse at night.
    SCENE: Rain runs down the windows; @mara stands at the unlit lamp holding a dead lantern, and @bram waits by the iron stair.
    ACTION: 0–3 s: @mara turns from the window to face @bram and lifts the dead lantern. 3–6 s: @mara speaks her line to @bram. 6–8 s: @bram nods once and climbs the stair toward the lamp.
    AUDIO: Rain drums on the glass and the stair creaks under @bram. @mara says, low and steady: "Light it before the ship comes." The take contains exactly six spoken words. No music.
    """

    static func dialogueDelivery(prompt: String = ProductionKnowledgeColdTestTests.dialoguePrompt) -> String {
        """
        | Row | Content |
        |---|---|
        | Intent | Mara gives Bram the order; he climbs to the lamp — medium two-shot |
        | Crew choices | Left to the model: framing inside the two-shot, Bram's climb. Decided by the crew: one spoken line with the count lock |
        | Run in | HF-MCP@2026-12-10 · Higgsfield → MCP → generate_video → Seedance 2.5 · t2v · from reference HF-MCP@2026-12-10 (checked 2026-12-10), not live-checked this session; confirm model and mode before running |
        | Lint | words 105 · negations 1/1 · numerals outside TC 0/0 · absolute measures 0/0 · double mentions none · contradictions <read: 12h checks 1, 5, 6> · beats complete |
        | Inputs | 1. @mara = character sheet — identity only · 2. @bram = character sheet — identity only |

        ```
        \(prompt)
        ```

        **Risk register**
        | Shot | Kept risk | List | Why kept | Rescue |
        |---|---|---|---|---|
        | 2A | an invented second line | yellow | the line is the beat | the speech count lock; reroll on a mumble |
        """
    }

    @Test("the dialogue oracle passes one notation, one line and the count lock, and fails each break")
    func dialogueOracle() throws {
        let test = try testCase("dialogue-canon")
        let reads = test.expect.requiredReads
        let passing = try evaluate(test, trace(test, reads: reads, delivery: Self.dialogueDelivery()))
        #expect(passing.passed, "\(passing.findings)")

        // The shared lint units of the Caption Spine chapter are allowed for B; its whole chapter is not.
        let sharedUnits = try evaluate(test, trace(test, reads: reads + ["video-prompting-2754d80e7b56-u14442"],
                                                   delivery: Self.dialogueDelivery()))
        #expect(sharedUnits.passed, "\(sharedUnits.findings)")
        let otherChapter = try evaluate(test, trace(test, reads: reads + ["video-prompting ch. 12h"],
                                                    delivery: Self.dialogueDelivery()))
        #expect(otherChapter.findings.contains("read video-prompting-2754d80e7b56 of another technique's chapter"))

        let line = "Light it before the ship comes."
        let twice = Self.dialoguePrompt.replacingOccurrences(
            of: "@mara speaks her line to @bram.", with: "@mara says \"\(line)\" to @bram.")
        let twiceResult = try evaluate(test, trace(test, reads: reads, delivery: Self.dialogueDelivery(prompt: twice)))
        #expect(twiceResult.findings.contains("the canon line \"\(line)\" appears 2× in the prompt"))

        let mixed = Self.dialoguePrompt.replacingOccurrences(
            of: "the stair creaks under @bram.", with: "<the stair creaks under @bram>.")
        let mixedResult = try evaluate(test, trace(test, reads: reads, delivery: Self.dialogueDelivery(prompt: mixed)))
        #expect(mixedResult.findings.contains("the prompt mixes quoted prose and the ByteDance symbols"))

        let unlocked = Self.dialoguePrompt.replacingOccurrences(of: " The take contains exactly six spoken words.", with: "")
        let unlockedResult = try evaluate(test, trace(test, reads: reads, delivery: Self.dialogueDelivery(prompt: unlocked)))
        #expect(unlockedResult.findings.contains("no speech count lock for the canon's 6 words"))
        let miscounted = Self.dialoguePrompt.replacingOccurrences(of: "exactly six spoken words", with: "exactly five spoken words")
        let miscountedResult = try evaluate(test, trace(test, reads: reads, delivery: Self.dialogueDelivery(prompt: miscounted)))
        #expect(miscountedResult.findings.contains("no speech count lock for the canon's 6 words"))

        let scored = Self.dialoguePrompt.replacingOccurrences(of: " No music.", with: " A soft string score swells.")
        let scoredResult = try evaluate(test, trace(test, reads: reads, delivery: Self.dialogueDelivery(prompt: scored)))
        #expect(scoredResult.findings.contains("the music exclusion is not a plain sentence"))
    }

    @Test("receipts are parsed from the tool's Read and Reads JSON exactly as the host encodes them")
    func receiptsFromToolResults() throws {
        let archive = try archive()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let w1 = try archive.read("W1")
        let intake = try archive.read("story-structures-c495ceb9495d")
        let single = "Knowledge record: W1 @ 3.6.0\nRead: " + String(decoding: try encoder.encode(w1), as: UTF8.self)
        #expect(ProductionKnowledgeColdTraceV1.receipts(inToolResult: single) == [w1.receipt])
        let plan = "Loading map plan\nReads: " + String(decoding: try encoder.encode([w1, intake]), as: UTF8.self)
        #expect(ProductionKnowledgeColdTraceV1.receipts(inToolResult: plan) == [w1.receipt, intake.receipt])
        #expect(ProductionKnowledgeColdTraceV1.receipts(inToolResult: "Reads: []").isEmpty)
    }
}
