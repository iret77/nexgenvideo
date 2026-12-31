import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("A continuation chain is checked from its first shot on")
struct PipelineContinuationChainTests {
    private struct Refused: Error, Equatable { let shotID: String }

    /// Checks shots the way the render records do: each check needs its predecessor's selected take.
    private final class Evidence: @unchecked Sendable {
        let chains: [ProductionPlanProjectionV1.ChainBinding]
        let root = URL(fileURLWithPath: "/chain-fixture", isDirectory: true)
        var refused: Set<String> = []
        var asksPerCheck = 1
        private(set) var checks: [String: Int] = [:]
        private(set) var deepest = 0
        private var depth = 0

        init(shots: Int) {
            chains = (1..<shots).map { .init(shotID: "shot-\($0)", kind: .frameContinuation, predecessorShotID: "shot-\($0 - 1)") }
        }

        func select(_ shotID: String) throws -> String {
            try PipelineContinuationChain.selected(shotID, dataRoot: root) { try check(shotID) }
        }

        func check(_ shotID: String) throws -> String {
            try PipelineContinuationChain.predecessorsFirst(of: shotID, chains: chains, dataRoot: root, select: select) {
                depth += 1
                defer { depth -= 1 }
                deepest = max(deepest, depth)
                checks[shotID, default: 0] += 1
                var history = ""
                for _ in 0..<asksPerCheck {
                    history = try chains.first { $0.shotID == shotID }.map { try select($0.predecessorShotID) } ?? ""
                }
                if refused.contains(shotID) { throw Refused(shotID: shotID) }
                return history + shotID + ";"
            }
        }
    }

    @Test func twelveContinuedShotsNeverNestTheirChecksAndAreCheckedOnce() throws {
        let evidence = Evidence(shots: 12)
        evidence.asksPerCheck = 2
        let history = try RoomyStackTests.onPoolSizedThread { try evidence.select("shot-11") }
        #expect(history == (0..<12).map { "shot-\($0);" }.joined())
        #expect(evidence.deepest == 1)
        #expect(evidence.checks == Dictionary(uniqueKeysWithValues: (0..<12).map { ("shot-\($0)", 1) }))
    }

    @Test func aRefusedPredecessorRefusesEveryLaterShotWithItsOwnReason() throws {
        let evidence = Evidence(shots: 12)
        evidence.refused = ["shot-0"]
        #expect(throws: Refused(shotID: "shot-0")) { try RoomyStackTests.onPoolSizedThread { try evidence.select("shot-11") } }
        #expect(evidence.deepest == 1)
    }

    @Test func everyCheckpointVerifiesTheChainAnew() throws {
        let evidence = Evidence(shots: 3)
        _ = try evidence.select("shot-2")
        evidence.refused = ["shot-1"]
        #expect(throws: Refused(shotID: "shot-1")) { try evidence.select("shot-2") }
        evidence.refused = []
        _ = try evidence.select("shot-2")
        #expect(evidence.checks["shot-0"] == 3)
    }

    @Test func oneCheckOfAllShotsVerifiesEachOnce() throws {
        let evidence = Evidence(shots: 12)
        try PipelineContinuationChain.sharing { for shot in 0..<12 { _ = try evidence.select("shot-\(shot)") } }
        #expect(evidence.checks.values.allSatisfy { $0 == 1 })
        #expect(evidence.deepest == 1)
    }
}
