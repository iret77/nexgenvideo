import Foundation
import Testing
import NexGenEngine
@testable import NexGenVideo

@Suite("Production V2 identity intake")
struct ProductionV2IdentityIntakeTests {
    @Test("production V2 counts only identities confirmed in the intake")
    func productionV2IdentityRequiresConfirmation() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ngv-identity-intake-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = root.appendingPathComponent("import/locations/stage/Stage.png")
        try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: image)
        let locations = HardStep(id: "brief.locations", phase: "brief", kind: .location, accept: [], multiple: false,
            required: false, repeatable: true, title: "Prepared locations", intro: nil, prompt: nil, namePrompt: nil,
            addAnotherLabel: nil, itemTitle: nil, skipLabel: nil, doneLabel: nil, addFileLabel: nil,
            symbol: "tray", confirmLabel: "Continue", textField: nil)
        let v2 = HostWorkflowKey.musicvideoV2Contract
        #expect(IntakePlanner.next([locations], dataRoot: root, ledger: IntakeLedger()) == nil)
        #expect(IntakePlanner.next([locations], dataRoot: root, ledger: IntakeLedger(), workflowID: v2) == locations)
        #expect(IntakePlanner.fingerprint(locations, dataRoot: root, workflowID: v2) == 0)
        try ConfirmedIdentityAssetStoreV1.recordIntake(role: .location, identityName: "Stage", identitySlug: "stage",
            paths: ["import/locations/stage/Stage.png"], dataRoot: root)
        #expect(IntakePlanner.next([locations], dataRoot: root, ledger: IntakeLedger(), workflowID: v2) == nil)
        #expect(IntakePlanner.fingerprint(locations, dataRoot: root, workflowID: v2) == 1)
    }
}
