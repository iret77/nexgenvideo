import AppKit
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("AI activity cards in the inspector column", .serialized)
@MainActor
struct AgentActivityColumnTests {
    private let scales = [AppTheme.Typography.standardScale, AppTheme.Typography.largestScale]
    /// Card content widths: inspector minimum (240) and default (300), and the 480 pt flyout.
    private let columns = [AppTheme.Layout.productionInspectorMin, AppTheme.Layout.productionInspectorDefault,
                           AppTheme.Layout.activityFlyoutWidth]

    private static func contentWidth(column: CGFloat) -> CGFloat {
        column - 2 * AppTheme.ActivityPanel.cardInset - 2 * AppTheme.ActivityPanel.cardPadding
    }

    @Test("rows stack label above value where the value column would get narrower than its minimum")
    func stackingFollowsTheValueColumn() {
        let minimum = Self.contentWidth(column: AppTheme.Layout.productionInspectorMin)
        let standard = Self.contentWidth(column: AppTheme.Layout.productionInspectorDefault)
        let flyout = Self.contentWidth(column: AppTheme.Layout.activityFlyoutWidth)
        #expect(AgentResultFactRow.stacks(width: minimum, scale: AppTheme.Typography.standardScale))
        #expect(!AgentResultFactRow.stacks(width: standard, scale: AppTheme.Typography.standardScale))
        #expect(AgentResultFactRow.stacks(width: standard, scale: AppTheme.Typography.largestScale))
        #expect(!AgentResultFactRow.stacks(width: flyout, scale: AppTheme.Typography.largestScale))
    }

    @Test("a value without spaces keeps one line; a phrase wraps between words")
    func oneLineValues() {
        #expect(AgentResultFactRow.keepsValueOnOneLine("claude-mouse.mp3"))
        #expect(!AgentResultFactRow.keepsValueOnOneLine("Beginn 110,96 s"))
        #expect(!AgentResultFactRow.keepsValueOnOneLine("G# major"))
    }

    @Test("fact rows with and without a state glyph stay apart, inside their frames and unbroken inside words")
    func factRowsReadCleanly() throws {
        let summary = try #require(AgentResultSummary.parse(inputJSON: AgentActivityColumnAcceptance.summaryJSON))
        #expect(summary.facts.contains { $0.state.glyph == nil })
        #expect(summary.facts.contains { $0.state.glyph != nil })
        for scale in scales {
            for column in columns {
                let width = Self.contentWidth(column: column)
                let stacked = AgentResultFactRow.stacks(width: width, scale: scale)
                let host = NSHostingView(rootView: VStack(alignment: .leading, spacing: AppTheme.Spacing.mdLg) {
                    ForEach(Array(summary.facts.enumerated()), id: \.offset) { index, fact in
                        AgentResultFactRow(fact: fact, stacked: stacked, probe: "agent.result.fact.\(index)")
                    }
                }
                .frame(width: width)
                .reviewAcceptanceProbe("agent.card.result")
                .environment(\.interfaceScale, scale)
                .environment(\.pipelineAcceptanceProbes, true)
                .fixedSize(horizontal: false, vertical: true))
                host.setFrameSize(.init(width: width, height: AppTheme.Window.projectMin.height))
                host.layoutSubtreeIfNeeded()
                host.setFrameSize(host.fittingSize)
                host.layoutSubtreeIfNeeded()
                #expect(AgentActivityColumnAcceptance.factRows(in: host) == summary.facts.count, "scale=\(scale) column=\(column)")
                let problems = AgentActivityColumnAcceptance.defects(in: host, scale: scale)
                #expect(problems.isEmpty, "scale=\(scale) column=\(column): \(problems)")
            }
        }
    }
}
