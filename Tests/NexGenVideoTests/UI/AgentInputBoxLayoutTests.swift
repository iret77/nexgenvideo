import AppKit
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Chat input tools in a narrow chat", .serialized)
@MainActor
struct AgentInputBoxLayoutTests {
    @Test func runTaskKeepsItsLabelBesideALongModelName() throws {
        let scale = AppTheme.Typography.largestScale
        let width = AppTheme.Layout.agentPanelMin - 2 * AppTheme.Spacing.mdLg
        let editor = EditorViewModel()
        editor.agentService.pendingFunction = .init(title: "Plan the film", systemImage: "film", prompt: "Plan the film.")
        let box = AgentInputBox(draft: .constant(""), mentions: .constant([]), composerHeight: .constant(92),
            initiallyFocused: false, isSending: false, canSend: true, onSend: {}, onCancel: {}, onFocusChange: { _ in }) {
            AgentModelMenu(title: "Example Model 4.8 Extended", isEnabled: true, help: "Agent model") {
                Button("Example Model 4.8 Extended") {}
            }
        }
        let host = NSHostingView(rootView: box
            .environment(editor)
            .environment(\.interfaceScale, scale)
            .environment(\.pipelineAcceptanceProbes, true)
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true))
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let run = try #require(find("agent.task.run", in: host))
        let whole = NSHostingView(rootView: Button("Run Task") {}
            .buttonStyle(.capsule(.prominent, size: .regular))
            .environment(\.interfaceScale, scale)).fittingSize
        #expect(run.bounds.width >= whole.width - AppTheme.BorderWidth.thin, "\(run.bounds.width) of \(whole.width)")
        #expect(host.bounds.insetBy(dx: -AppTheme.BorderWidth.thin, dy: -AppTheme.BorderWidth.thin)
            .contains(run.convert(run.bounds, to: host)))
    }

    private func find(_ name: String, in view: NSView) -> NSView? {
        if view.identifier?.rawValue == name { return view }
        return view.subviews.lazy.compactMap { find(name, in: $0) }.first
    }
}
