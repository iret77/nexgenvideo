import Foundation
import Testing
@testable import NexGenEngine

@Suite("Production failure class declarations 3.6.0")
struct ProductionFailureClassDeclarationTests {
    @Test func generatedShotRisksBecomeCatalogIDsOn360() throws {
        let declared = try ProductionFailureClassCatalogV1.declaredRiskIDs(
            ["Subtle-Acting", " empty-vehicle-or-room ", "long_take"], shotID: "shot-1", revision: .v3_6_0)
        #expect(declared == ["subtle_acting", "empty_vehicle_or_room", "long_take"])
    }

    @Test func unknownOrRepeatedRisksBlockOn360() {
        #expect(throws: GateBlocked.self) {
            try ProductionFailureClassCatalogV1.declaredRiskIDs(["awkward pause"], shotID: "shot-1", revision: .v3_6_0)
        }
        #expect(throws: GateBlocked.self) {
            try ProductionFailureClassCatalogV1.declaredRiskIDs(["subtle_acting", "Subtle-Acting"], shotID: "shot-1",
                                                                revision: .v3_6_0)
        }
    }

    @Test func legacyProjectsKeepTheirDeclaredRiskStrings() throws {
        let declared = ["Subtle-Acting", "awkward pause", "subtle_acting"]
        #expect(try ProductionFailureClassCatalogV1.declaredRiskIDs(declared, shotID: "shot-1", revision: .v3_1_1) == declared)
    }

    @Test func aGeneratedShotsDeclarationFiresTheAuditWhateverItsSpelling() {
        let shared = shot(risks: ["Subtle-Acting"], beats: [.init(timeSeconds: 0, action: "Opens the door"),
                                                             .init(timeSeconds: 2, action: "Realises the room is empty")])
        #expect(ProductionRenderabilityAuditV1.findings(shot: shared, modelIdentity: nil).map(\.code)
            == ["SUBTLE_ACTING_SHARED_TAKE"])
        let empty = shot(risks: ["empty-vehicle-or-room"])
        #expect(ProductionRenderabilityAuditV1.findings(shot: empty, modelIdentity: nil).map(\.code) == ["EMPTY_SPACE_OCCUPANCY"])
    }

    private func shot(risks: [String], beats: [TimedActionBeatV1] = []) -> ExecutionShotV1 {
        ExecutionShotV1(id: "shot-1", sourceMode: .generated, startState: .init(summary: "Start"), endState: .init(summary: "End"),
                        primaryAction: "Act", camera: .init(movementID: "static"), timedActionBeats: beats,
                        renderability: .yellow, risks: risks, rescue: "Cut to the reaction.")
    }
}
