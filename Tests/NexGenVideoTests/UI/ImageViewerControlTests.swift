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

        let window = NSWindow(contentRect: NSRect(origin: .zero, size: AppTheme.Window.projectMin),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let buttons = Self.accessibleButtons(in: host)
        for control in [ImageViewerControl.previous, .next, .fit, .actualSize] {
            let button = try #require(buttons.first { $0.accessibilityLabel() == control.title }, "\(control): \(buttons.map { $0.accessibilityLabel() })")
            #expect(button.accessibilityHelp() == control.title, "\(control)")
        }
        #expect(buttons.contains { ($0.accessibilityLabel() ?? $0.accessibilityTitle()) == "Back to Media" },
                "\(buttons.map { $0.accessibilityLabel() })")
    }

    @Test("each glyph button renders a visible symbol of its own")
    func controlsRenderTheirSymbols() throws {
        var renderings: [[UInt8]] = []
        for control in ImageViewerControl.allCases {
            let image = try #require(ImageRenderer(content: ImageViewerButton(control: control) {}).cgImage, "\(control)")
            let pixels = Self.rgba(image)
            #expect(stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] > 0 }, "\(control) renders no ink")
            renderings.append(pixels)
        }
        #expect(Set(renderings).count == ImageViewerControl.allCases.count)
    }

    private static func rgba(_ image: CGImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        data.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return data
    }

    private static func accessibleButtons(in root: NSView) -> [any NSAccessibilityProtocol] {
        var pending: [any NSAccessibilityProtocol] = [root], visited = Set<ObjectIdentifier>(), buttons: [any NSAccessibilityProtocol] = []
        while visited.count < 4096, let element = pending.popLast() {
            guard visited.insert(ObjectIdentifier(element)).inserted else { continue }
            if element.accessibilityRole() == .button { buttons.append(element) }
            pending += (element.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
        }
        return buttons
    }
}
