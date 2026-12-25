import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Frame candidates: shot numbers and the visible decision")
struct ProductionFrameCandidatePresentationTests {
    private typealias Candidates = PipelineProductionFrameCandidates
    private static let hash = String(repeating: "a", count: 64)

    private static func reference(_ id: String) -> CanonicalArtifactReferenceV1 {
        .init(id: id, role: "fixture", path: "media/\(id)", sha256: hash)
    }

    private static func shot(_ id: String, imported: Bool, lastFrame: Bool = false) -> ExecutionShotV1 {
        .init(id: id, sourceMode: imported ? .imported : .generated, sourceAssetID: imported ? "source" : nil,
              startState: .init(summary: "Start"), endState: .init(summary: "End"), primaryAction: "Action",
              camera: .init(movementID: "core.static"), renderability: .green,
              generationRequirement: imported ? nil : GenerationRequirementV1(modalityID: "video", modeIDs: ["image-to-video"],
                  visibleEntityCount: 0, requiresFirstFrame: true, requiresLastFrame: lastFrame))
    }

    @Test func shotsWithoutAFrameKeepTheirPlaceInTheNumbering() {
        let shots = [Self.shot("intro", imported: true), Self.shot("walk", imported: false, lastFrame: true),
                     Self.shot("cutaway", imported: true), Self.shot("door", imported: false)]
        let projection = ProductionPlanProjectionV1(header: .init(projectID: "fixture", revision: 1, origin: .userRevision, inputs: []),
            timebase: .init(ticksPerSecond: 24, fpsNumerator: 24), mode: .generic,
            executionPlan: .init(id: "fixture", projectID: "fixture", creativeContext: Self.reference("context"), shots: shots), timings: [],
            sourceBindings: [Self.reference("source")], draftReference: Self.reference("draft"), storyboardReference: Self.reference("board"))
        let boundaries = Candidates.boundaries(of: projection)
        #expect(boundaries == [.init(shotNumber: 2, shotID: "walk", role: "start"), .init(shotNumber: 2, shotID: "walk", role: "end"),
                               .init(shotNumber: 4, shotID: "door", role: "start")])
        #expect(boundaries.last?.title(candidate: 3) == "Shot 4 · start · Candidate 3")
    }

    @Test func redoAndRemixShowNumbersAndKeepIdentifiersInTheRequest() throws {
        let requests: [(Candidates.IterationKind, [Int])] = [(.redo, [2]), (.remix, [3, 1])]
        for (kind, numbers) in requests {
            let turn = Candidates.controlTurn(kind: kind, shotNumber: 4, shotID: "door-internal", role: "start", candidateNumbers: numbers,
                iteration: .init(id: Self.hash, role: "host.frame-iteration", path: "frames/iterations/\(Self.hash).v1.json", sha256: Self.hash),
                note: "Warmer light")
            #expect(turn.command.contains("door-internal") && turn.command.contains(Self.hash))
            let record = try #require(turn.presentation.choiceRecord)
            #expect(record.selections.map(\.label) == ["Action", "Shot", "Frame role", "Candidates"])
            #expect(record.selections[1].values == ["4"])
            #expect(record.selections[3].values == numbers.sorted().map(String.init))
            #expect(turn.presentation.typedText == "Warmer light")
            let shown = record.selections.flatMap(\.values).joined(separator: " ")
            #expect(!shown.contains("door-internal") && !shown.contains(Self.hash))
        }
    }
}
