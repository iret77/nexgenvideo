import AppKit
import NexGenEngine

@MainActor
enum ProductionAssemblyDriftAcceptance {
    static func run(context: ProductionPlanningAcceptanceFixture.Context, driver: ProductionVisualSourcesDriver) async throws {
        let editor = context.editor, window = driver.window, root = context.dataRoot
        let original = editor.timeline
        let gates = try await Task.detached { try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile)) }.value
        guard let clip = original.tracks.flatMap(\.clips).first(where: { $0.mediaType == .video }), clip.opacity == 1 else {
            throw failed("The assembled production cut has no unchanged video clip for the native drift edit.")
        }
        // Each workspace keeps its own selection, so the clip is chosen on the Postproduction timeline it is edited in.
        try await GenericNLEAcceptance.workspace(.postproduction, editor: editor, window: window, driver: driver)
        try await GenericNLEAcceptance.settledTimeline(in: window, driver: driver)
        try await GenericNLEAcceptance.pointerOnClip(clip, editor: editor, window: window, driver: driver)
        try await driver.wait("production clip inspected") { editor.selectedClipIds == [clip.id] && editor.inspectedObject == .clip(clip.id) }
        try await driver.fill("inspector.value.Opacity", value: "50", in: window, requireFocusExit: true)
        try await driver.wait("actual production cut edited") {
            editor.timeline.tracks.flatMap(\.clips).first(where: { $0.id == clip.id })?.opacity == 0.5
        }
        let changed = editor.timeline
        try await GenericNLEAcceptance.workspace(.production, editor: editor, window: window, driver: driver)
        try await ProductionV2PlanningAcceptance.selectPhase("render", context: context, driver: driver)
        try await driver.wait("production cut reports drift", seconds: 30) { driver.text("production.assembly.state", in: window) == "drifted" }
        try await driver.reveal("production.assembly.keep", in: window)
        try driver.visible(["production.assembly.keep", "production.assembly.rebuild"], in: window)
        try driver.capture("assembly-drift", target: window)
        try await driver.click("production.assembly.keep", in: window)
        try await driver.wait("Keep opens the actual edited cut") { editor.workspaceFocus == .edit }
        let keepPreserved = editor.timeline == changed
        let gatesAfterKeep = try await Task.detached(operation: { try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile)) }).value
        guard keepPreserved, gatesAfterKeep == gates else {
            throw failed("Keeping the current cut changed its edits or phase approvals.")
        }
        try await GenericNLEAcceptance.workspace(.production, editor: editor, window: window, driver: driver)
        try await ProductionV2PlanningAcceptance.selectPhase("render", context: context, driver: driver)
        try await driver.wait("kept cut still needs explicit rebuild", seconds: 30) { driver.text("production.assembly.state", in: window) == "drifted" }
        try await driver.click("production.assembly.rebuild", in: window)
        let canceled = try await confirmation(driver: driver)
        try driver.capture("assembly-rebuild-confirmation", target: canceled)
        try await SettingsOwnerAcceptance.dialog(cancelTitle, driver: driver)
        try await driver.wait("native rebuild canceled") { window.isKeyWindow && !canceled.isVisible }
        let cancelPreserved = editor.timeline == changed
        guard cancelPreserved else { throw failed("Canceling the rebuild replaced the edited cut.") }
        try await driver.click("production.assembly.rebuild", in: window)
        _ = try await confirmation(driver: driver)
        try await SettingsOwnerAcceptance.dialog(rebuildTitle, driver: driver)
        try await driver.wait("explicit native rebuild finished", seconds: 90) {
            window.isKeyWindow && driver.text("production.assembly.state", in: window) == "assembled"
        }
        let proof = try await Task.detached {
            try PlanningWriterIO.read(ProductionPlanAssemblyProofV1.self, at: ProductionPlanAssemblyProofV1.relativePath, dataRoot: root)
        }.value
        let placementIDs = Set(proof.placements.map(\.clipID))
        let restoredClips = editor.timeline.tracks.flatMap(\.clips).filter { placementIDs.contains($0.id) }
        let rebuildRestored = editor.timeline != changed && placementIDs.count == proof.placements.count
            && restoredClips.count == placementIDs.count && restoredClips.allSatisfy({ $0.opacity == 1 })
        let gatesAfterRebuild = try await Task.detached(operation: { try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile)) }).value
        guard rebuildRestored, gatesAfterRebuild == gates else {
            throw failed("The rebuilt cut retained the changed production opacity or changed approvals.")
        }
        try driver.capture("assembly-rebuilt", target: window)
        try driver.record("native assembly drift keep cancel rebuild", fields: ["editedClipID": clip.id,
            "editedOpacity": changed.tracks.flatMap(\.clips).first(where: { $0.id == clip.id })?.opacity as Any? ?? NSNull(),
            "keepPreservedTimeline": keepPreserved, "cancelPreservedTimeline": cancelPreserved,
            "rebuildRestoredPlan": rebuildRestored, "gatesSHA256": FileDigest.sha256(of: gates),
            "gatesSHA256AfterRebuild": FileDigest.sha256(of: gatesAfterRebuild),
            "gatesUnchanged": gatesAfterKeep == gates && gatesAfterRebuild == gates, "rebuiltClipIDs": proof.placements.map(\.clipID)])
    }

    static let rebuildTitle = "Rebuild production cut", cancelTitle = "Cancel"

    // SwiftUI presents the confirmation as an AppKit alert, so its buttons carry no acceptance probes.
    private static func confirmation(driver: ProductionVisualSourcesDriver) async throws -> NSWindow {
        var target: NSWindow?
        try await driver.wait("actual rebuild confirmation") {
            target = NSApp.windows.first { window in
                window.isVisible && window.isKeyWindow && window !== driver.window
                    && [rebuildTitle, cancelTitle].allSatisfy { title in
                        window.contentView.map { buttons($0) }?.contains { $0.title == title && $0.isEnabled } == true
                    }
            }
            return target != nil
        }
        guard let target else { throw failed("The actual rebuild confirmation disappeared.") }
        return target
    }

    private static func buttons(_ view: NSView) -> [NSButton] {
        [view as? NSButton].compactMap { $0 } + view.subviews.flatMap(buttons)
    }

    private static func failed(_ message: String) -> GateBlocked { GateBlocked("Native assembly drift: " + message) }
}
