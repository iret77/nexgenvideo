import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Artifact documents")
struct ArtifactDocumentTests {
    @Test func headingsFactsListsQuotesAndFencesKeepTheirContent() {
        let source = "# Title\n\n**Look:** Bold light\n**Tone**: Calm\n\n## Scene\n\n- One\n- Two\n\n1. First\n2. Last\n\n> Quoted direction\n\n```text\n**Not:** metadata\n\n# Not a heading\n```"
        let blocks = ArtifactDocumentBlock.parse(source)
        #expect(blocks.map(\.source) == ["# Title", "**Look:** Bold light\n**Tone**: Calm", "## Scene",
            "- One\n- Two", "1. First\n2. Last", "> Quoted direction", "```text\n**Not:** metadata\n\n# Not a heading\n```"])
        #expect(blocks[1].kind == .facts([.init(label: "Look", value: "Bold light"), .init(label: "Tone", value: "Calm")]))
        #expect(blocks.last?.kind == .markdown)
        #expect(ArtifactDocumentBlock.passage("Quoted direction", in: blocks) == 5)
        #expect(ArtifactDocumentBlock.passage("Same", in: ArtifactDocumentBlock.parse("Same\n\nSame")) == nil)
    }

    @Test func timedChipsRequirePlanExcerptAndMatchingCanonicalSection() {
        let blocks = ArtifactDocumentBlock.parse("## Intro (0:00–0:32): Arrival\n\nThe cat arrives.\n\n## Verse (0:32–1:00)\n\nThe mouse leaves.")
        let beats = [TreatmentDocumentReader.Beat(id: "arrival", excerpt: "The cat arrives.")]
        let sections: [AnalysisSurfaceData.Section] = [
            .init(index: 0, start: 0, end: 32, label: "Intro", source: "fixture"),
            .init(index: 1, start: 32, end: 60, label: "Verse", source: "fixture")]
        let shown = TreatmentDocumentReader.timedSections(blocks: blocks, beats: beats, sections: sections)
        #expect(shown == [.init(blockID: 0, label: "0:00–0:32 · Intro")])
        #expect(TreatmentDocumentReader.timedSections(blocks: blocks, beats: [], sections: sections).isEmpty)
        #expect(TreatmentDocumentReader.timedSections(blocks: blocks, beats: beats, sections: []).isEmpty)
        let wrongTime: [AnalysisSurfaceData.Section] = [.init(index: 0, start: 0, end: 33, label: "Intro", source: "fixture")]
        #expect(TreatmentDocumentReader.timedSections(blocks: blocks, beats: beats, sections: wrongTime).isEmpty)
        let wrongName: [AnalysisSurfaceData.Section] = [.init(index: 0, start: 0, end: 32, label: "Chorus", source: "fixture")]
        #expect(TreatmentDocumentReader.timedSections(blocks: blocks, beats: beats, sections: wrongName).isEmpty)
        #expect(TreatmentDocumentReader.timedHeading("## Intro (0:90–1:32)") == nil)
    }

    @Test func legacyProseRemainsSeparateFromVersionBoundV1Report() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let body = "# Original\n\n## Arrival\n\nThe cat arrives.\n\n## Ending\n\nThe mouse leaves.\n\n## Coda (0:12–0:16)\n\nA bell rings."
        let treatment = Treatment(meta: try .init(project: "Document", version: 1, generated: "fixture",
            origin: .agentProposal, generator: "fixture", summaryOneline: "Arrival and ending."), bodyMarkdown: body)
        try TreatmentStore.save(treatment, to: root)
        var decoded = try JSONDecoder().decode(TreatmentData.self, from: NativeCockpitReader.treatmentJSON(dataRoot: root))
        #expect(decoded.bodyMarkdown == body)
        #expect(decoded.review == nil)
        let beat: [[String: Any]] = [["id": "arrival", "sceneID": "intro", "excerpt": "The cat arrives.", "elementIDs": [], "causalException": "Independent abstract image."],
            ["id": "ending", "sceneID": "outro", "excerpt": "The mouse leaves.", "elementIDs": [], "causalException": "Independent abstract image."]]
        let checks = StoryCausalityDraftV1.ReviewQuestion.allCases.map { question -> [String: String] in
            let concerns: [StoryCausalityDraftV1.ReviewQuestion: String] = [
                .coincidenceDirection: "Give the arrival a cause.", .endingTurn: "The ending needs a visible turn."]
            return ["question": question.rawValue, "verdict": concerns[question] == nil ? "satisfied" : "concern",
                    "explanation": concerns[question] ?? "Independent composition."]
        }
        let draft: [String: Any] = ["mode": "abstract", "applicationReason": "Independent compositions.", "beats": beat,
            "chronology": ["arrival", "ending"], "edges": [], "elements": [], "stateChanges": [], "unresolvedDecisions": [],
            "changeReview": ["reviewer": "Fixture", "upstreamCause": "The Brief chooses abstract images.",
                "downstreamConsequence": "No causal event is invented.", "affectedBeatIDs": ["arrival", "ending"], "checks": checks]]
        var plan: [String: Any] = ["schema": "story-causality/v1", "project": "Document", "treatmentVersion": 1,
            "treatmentSHA256": FileDigest.sha256(of: try Data(contentsOf: root.appendingPathComponent("treatment/v1.md"))),
            "briefSHA256": String(repeating: "a", count: 64), "draft": draft, "affectedBeatIDs": ["arrival", "ending"]]
        let path = root.appendingPathComponent(StoryCausalityStoreV1.versionPath(1))
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: plan).write(to: path)
        decoded = try JSONDecoder().decode(TreatmentData.self, from: NativeCockpitReader.treatmentJSON(dataRoot: root))
        #expect(decoded.bodyMarkdown == body)
        #expect(decoded.review?.findings.map(\.text) == ["Give the arrival a cause.", "The ending needs a visible turn."])
        #expect(decoded.review?.findings.first?.passages.map(\.title) == ["Arrival", "Ending"])
        #expect(decoded.review?.sections.isEmpty == true)
        plan["treatmentSHA256"] = String(repeating: "b", count: 64)
        try JSONSerialization.data(withJSONObject: plan).write(to: path)
        decoded = try JSONDecoder().decode(TreatmentData.self, from: NativeCockpitReader.treatmentJSON(dataRoot: root))
        #expect(decoded.bodyMarkdown == body)
        #expect(decoded.review == nil)
        #expect(decoded.reviewFailure != nil)
    }
}
