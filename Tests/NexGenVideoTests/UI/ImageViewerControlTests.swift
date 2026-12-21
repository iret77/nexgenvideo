import AppKit
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Image viewer controls", .serialized)
@MainActor
struct ImageViewerControlTests {
    @Test("every control has an existing symbol of its own and a spoken label")
    func controlsHaveSymbolsAndLabels() {
        let controls = ImageViewerControl.allCases
        for control in controls {
            #expect(NSImage(systemSymbolName: control.systemImage, accessibilityDescription: nil) != nil, "\(control)")
            #expect(!control.title.isEmpty)
        }
        #expect(Set(controls.map(\.systemImage)).count == controls.count)
        #expect(Set(controls.map(\.title)).count == controls.count)
    }

    @Test("Previous, Next, Fit and 100% are glyph buttons; Back keeps its visible label")
    func viewerToolbarUsesGlyphs() throws {
        let home = URL(fileURLWithPath: "/nonexistent/viewer")
        let images = ["one", "two"].map {
            ProductionImage(id: $0, home: home, root: home, path: "\($0).png", title: "Image \($0)", group: $0)
        }
        let editor = EditorViewModel(agentService: AgentService(refreshBackendStatusOnInit: false))
        let host = NSHostingView(rootView: ProductionImageViewer(presentation: .init(home: home, generation: nil, phase: nil,
                backLabel: "Media", images: images, selectedID: "one"), close: {})
            .environment(editor)
            .environment(\.pipelineAcceptanceProbes, true))
        host.setFrameSize(AppTheme.Window.projectMin)
        host.layoutSubtreeIfNeeded()
        for id in ["previous", "next", "fit", "actual"] {
            let button = try #require(AgentActivityColumnAcceptance.shown(in: host, id: "production.image.\(id)").first, "\(id)")
            #expect(abs(button.bounds.width - AppTheme.Control.iconTarget) < 0.5, "\(id): \(button.bounds)")
        }
        let back = try #require(AgentActivityColumnAcceptance.shown(in: host, id: "production.image.back").first)
        #expect(back.bounds.width > 2 * AppTheme.Control.iconTarget)
    }
}
