import AppKit
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Open decision card layout", .serialized)
@MainActor
struct AgentDecisionCardLayoutTests {
    @Test func anOpenedLongDetailLeavesGoToDecisionInsideThePanel() throws {
        let prompt = AgentDecisionPrompt(kind: .dialog, phase: nil, requestTitle: "How does the evening end?",
            requestDetail: String(repeating: "The courier walks home through the rain. ", count: 60))
        let size = NSSize(width: 300, height: 400)
        let panel = VStack(spacing: AppTheme.Spacing.none) {
            AgentDecisionCard(prompt: prompt, isLiveStatus: true, onGoToDecision: {}, expanded: true)
                .padding(AppTheme.ActivityPanel.cardInset)
            ScrollView { Text("Earlier results") }
        }
        let host = NSHostingView(rootView: panel
            .environment(\.pipelineAcceptanceProbes, true)
            .frame(width: size.width, height: size.height, alignment: .top))
        host.setFrameSize(size)
        host.layoutSubtreeIfNeeded()

        for id in ["agent.live.title", "agent.go-to-decision"] {
            let probe = try #require(find(id, in: host), "\(id) is missing.")
            let frame = probe.convert(probe.bounds, to: host)
            #expect(host.bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(id) at \(frame) leaves the panel.")
        }
    }

    private func find(_ name: String, in view: NSView) -> NSView? {
        if view.identifier?.rawValue == name { return view }
        return view.subviews.lazy.compactMap { find(name, in: $0) }.first
    }
}
