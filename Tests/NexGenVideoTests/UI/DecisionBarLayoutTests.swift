import AppKit
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Decision bar layout", .serialized)
@MainActor
struct DecisionBarLayoutTests {
    private let narrow = AppTheme.Window.projectMin.width - AppTheme.Layout.workflowSidebarDefault
        - AppTheme.Layout.productionInspectorDefault
    private let wide = AppTheme.Window.projectMin.width

    @Test func theActionsSitBesideTheQuestionWhenTheyFitAndBelowItOtherwise() throws {
        let side = try measure(width: wide, scale: AppTheme.Typography.standardScale)
        #expect(side.content.maxY > side.action.minY && side.action.maxY > side.content.minY,
                "wide: \(side.content) vs \(side.action)")
        for scale in [AppTheme.Typography.standardScale, AppTheme.Typography.largestScale] {
            let stacked = try measure(width: narrow, scale: scale)
            #expect(stacked.action.minY >= stacked.content.maxY - 0.5 || stacked.action.maxY <= stacked.content.minY + 0.5,
                    "scale=\(scale): \(stacked.content) vs \(stacked.action)")
            #expect(stacked.height > side.height)
        }
    }

    @Test func thePrimaryActionStaysOnTheTrailingEdgeAndInsideTheBar() throws {
        for (width, scale) in [(wide, AppTheme.Typography.standardScale), (narrow, AppTheme.Typography.standardScale),
                               (narrow, AppTheme.Typography.largestScale)] {
            let bar = try measure(width: width, scale: scale)
            #expect(abs(bar.action.maxX - bar.width) < 0.5, "width=\(width), scale=\(scale): \(bar.action)")
            #expect(bar.content.minX >= -0.5 && bar.content.maxX <= bar.width + 0.5, "width=\(width), scale=\(scale)")
        }
    }

    private struct Geometry {
        let width: CGFloat
        let height: CGFloat
        let content: CGRect
        let action: CGRect
    }

    private func measure(width: CGFloat, scale: Double) throws -> Geometry {
        let bar = DecisionBar(systemImage: "person.crop.circle.badge.checkmark", tint: AppTheme.Status.warningColor,
                              title: "Approve Production Design?") {
            Text(PhaseDockReadiness.readyMessage)
                .fixedSize(horizontal: false, vertical: true)
                .background { PipelineAcceptanceProbe(id: "test.decision.line") }
        } details: {
            DecisionInfoButton {}
        } secondary: {
            Button("Not yet") {}
        } primary: {
            Button("Approve") {}.background { PipelineAcceptanceProbe(id: "test.decision.primary") }
        }
        let host = NSHostingView(rootView: bar
            .environment(\.interfaceScale, scale)
            .environment(\.pipelineAcceptanceProbes, true)
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true))
        host.setFrameSize(.init(width: width, height: AppTheme.Window.projectMin.height))
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        host.setFrameSize(size)
        host.layoutSubtreeIfNeeded()
        let line = try #require(find("test.decision.line", in: host))
        let primary = try #require(find("test.decision.primary", in: host))
        return Geometry(width: size.width, height: size.height, content: line.convert(line.bounds, to: host),
                        action: primary.convert(primary.bounds, to: host))
    }

    private func find(_ name: String, in view: NSView) -> NSView? {
        if view.identifier?.rawValue == name { return view }
        return view.subviews.lazy.compactMap { find(name, in: $0) }.first
    }
}
