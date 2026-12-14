import NexGenEngine
import Testing
@testable import NexGenVideo

struct FrameCandidatePathTests {
    @Test func preservesTheCanonicalPlannedShotInBothBoundaryPaths() throws {
        let uuid = "a22d1e90-225c-4c79-8560-5337c28045bf"
        let shot = "shot-" + uuid
        for role in ["start", "end"] {
            let index = try PipelineProductionFrameCandidates.indexPath(shotID: shot, role: role)
            let iteration = try PipelineProductionFrameCandidates.iterationPath(shotID: shot, role: role)
            #expect(index == "frames/candidates/\(shot)/\(role)/index.v1.json")
            #expect(iteration == "frames/iterations/\(shot)-\(role).current.v1.json")
        }
        for invalid in [uuid, "shot-" + uuid.uppercased(), "../" + shot, shot + "/end", "shot-"] {
            #expect(throws: GateBlocked.self) {
                try PipelineProductionFrameCandidates.indexPath(shotID: invalid, role: "start")
            }
        }
        #expect(throws: GateBlocked.self) {
            try PipelineProductionFrameCandidates.iterationPath(shotID: shot, role: "../end")
        }
    }
}
