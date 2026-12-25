import AppKit
import NexGenEngine
import SwiftUI
import Testing
@testable import NexGenVideo

/// The Production dock shows an open question at once, while the workflow's phases still load behind it.
@Suite("Decision dock identity", .serialized)
@MainActor
struct DecisionDockIdentityTests {
    private static let missing = "agent.dialog.missing"
    private static let loaded = "pipeline.overview.dock.status"

    @Test func theOpenQuestionStaysTheSameCardWhenThePhasesFinishLoading() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("decision-dock-\(UUID().uuidString)", isDirectory: true)
        let harness = ToolHarness()
        defer {
            harness.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: directory)
        }
        _ = try harness.openProject(dataRoot: try ProjectScaffold.initProject(
            home: directory.appendingPathComponent("proj", isDirectory: true), name: "demo", mode: .beat))
        try harness.editor.agentService.presentDialog(AgentDialog(id: "dock-question", title: "Create a second variant?", symbol: "photo",
            intro: nil, costHint: nil, confirmLabel: "Continue", textField: nil, sections: [
                AgentDialog.Section(id: "variant", label: "Create a second variant?",
                    kind: .choices(options: [.init(id: "yes", label: "Yes"), .init(id: "no", label: "No")], multiSelect: false), required: true)
            ]))

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: PipelinePanelView(presentation: .dock)
            .environment(harness.editor).environment(\.pipelineAcceptanceProbes, true)
            .frame(maxHeight: .infinity, alignment: .top))
        window.contentView = host
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()

        // The question is on screen before the first load can finish: this test holds the main actor until here.
        let before = try #require(AgentActivityColumnAcceptance.shown(in: host, id: Self.missing).first)
        try #require(AgentActivityColumnAcceptance.shown(in: host, id: Self.loaded).isEmpty)
        let frame = before.convert(before.bounds, to: host)

        for _ in 0..<500 where AgentActivityColumnAcceptance.shown(in: host, id: Self.loaded).isEmpty {
            try await Task.sleep(for: .milliseconds(10))
            host.layoutSubtreeIfNeeded()
        }
        try #require(!AgentActivityColumnAcceptance.shown(in: host, id: Self.loaded).isEmpty, "The phases never loaded.")
        let after = try #require(AgentActivityColumnAcceptance.shown(in: host, id: Self.missing).first)
        #expect(after === before, "The card was rebuilt when the phases finished loading.")
        #expect(after.convert(after.bounds, to: host) == frame, "The card moved when the phases finished loading.")
    }
}
