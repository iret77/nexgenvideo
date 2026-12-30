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

    private static func fact(_ label: String, _ value: String = "Measured",
                             _ state: AgentResultSummary.FactState = .ok) -> AgentResultSummary.Fact {
        .init(kind: .note, label: label, value: value, state: state, note: nil)
    }

    private func render(_ facts: [AgentResultSummary.Fact], width: CGFloat, scale: Double) -> NSView {
        let host = NSHostingView(rootView: AgentResultFactList(facts: facts, width: width, probePrefix: "agent.result.fact")
            .frame(width: width)
            .reviewAcceptanceProbe("agent.card.result")
            .environment(\.interfaceScale, scale)
            .environment(\.pipelineAcceptanceProbes, true)
            .fixedSize(horizontal: false, vertical: true))
        host.setFrameSize(.init(width: width, height: AppTheme.Window.projectMin.height))
        host.layoutSubtreeIfNeeded()
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func frames(_ part: String, count: Int, in host: NSView) -> [NSRect] {
        (0..<count).flatMap { AgentActivityColumnAcceptance.shown(in: host, id: "agent.result.fact.\($0).\(part)") }
            .map { $0.convert($0.bounds, to: host) }
    }

    @Test("rows stack label above value where the whole label leaves too little room for the value")
    func stackingFollowsTheLongestLabel() {
        let standard = Self.contentWidth(column: AppTheme.Layout.productionInspectorDefault)
        let flyout = Self.contentWidth(column: AppTheme.Layout.activityFlyoutWidth)
        let short = [Self.fact("Tempo"), Self.fact("Key")]
        let long = short + [Self.fact("Where the second chorus begins")]
        let scale = AppTheme.Typography.standardScale
        #expect(!AgentResultFactColumns(facts: short, scale: scale).stacks(width: standard))
        #expect(AgentResultFactColumns(facts: long, scale: scale).stacks(width: standard))
        #expect(!AgentResultFactColumns(facts: long, scale: scale).stacks(width: flyout))
        #expect(AgentResultFactColumns(facts: long, scale: AppTheme.Typography.largestScale).stacks(width: standard))
    }

    @Test("labels stay on one line in one column, glyphs share a leading column and hairlines separate the rows")
    func rowsShareTheirColumns() throws {
        let facts = [Self.fact("Downbeat grid"), Self.fact("Perceived tempo", "112 BPM", .attention),
                     Self.fact("Music analyzer", "Not available", .info), Self.fact("Story open items", "2", .missing),
                     Self.fact("Key", "G major")]
        let width = Self.contentWidth(column: AppTheme.Layout.activityFlyoutWidth)
        for scale in scales {
            let host = render(facts, width: width, scale: scale)
            let labels = frames("label", count: facts.count, in: host)
            let values = frames("value", count: facts.count, in: host)
            let glyphs = frames("state", count: facts.count, in: host)
            #expect(labels.count == facts.count && values.count == facts.count && glyphs.count == facts.count)
            let line = try #require(labels.last).height
            #expect(labels.allSatisfy { abs($0.height - line) < 1 }, "scale=\(scale): \(labels)")
            for column in [labels, values, glyphs] {
                let first = try #require(column.first).minX
                #expect(column.allSatisfy { abs($0.minX - first) < 1 }, "scale=\(scale): \(column)")
            }
            let glyph = try #require(glyphs.first), label = try #require(labels.first), value = try #require(values.first)
            #expect(glyph.maxX <= label.minX, "scale=\(scale)")
            // The value column starts one gap after the longest label: not at the far edge, never on top of it.
            let labelEnd = try #require(labels.map(\.maxX).max())
            #expect(value.minX - labelEnd >= AppTheme.Spacing.smMd - 1, "scale=\(scale)")
            #expect(value.minX - labelEnd < 2 * AppTheme.Spacing.smMd, "scale=\(scale)")
            for (label, value) in zip(labels, values) {
                #expect(abs(value.minY - label.minY) < label.height / 2, "scale=\(scale): \(label) \(value)")
            }
            #expect(frames("separator", count: facts.count, in: host).count == facts.count - 1)
        }
    }

    @Test("a card without any state reserves no glyph column")
    func statelessCardsHaveNoGlyphColumn() {
        let facts = [Self.fact("Tempo", "112 BPM", .info), Self.fact("Key", "G major", .info)]
        let host = render(facts, width: Self.contentWidth(column: AppTheme.Layout.activityFlyoutWidth), scale: 1)
        #expect(frames("label", count: facts.count, in: host).count == facts.count)
        #expect(frames("state", count: facts.count, in: host).isEmpty)
    }

    @Test("tab labels share one baseline whatever the height of their symbols")
    func tabLabelsShareABaseline() throws {
        for scale in scales {
            for width in columns {
                let host = NSHostingView(rootView: AgentActivityTabBar(selection: .activity) { _ in }
                    .frame(width: width)
                    .environment(\.interfaceScale, scale)
                    .environment(\.pipelineAcceptanceProbes, true)
                    .fixedSize(horizontal: false, vertical: true))
                host.setFrameSize(.init(width: width, height: AppTheme.Window.projectMin.height))
                host.layoutSubtreeIfNeeded()
                let labels = AgentActivityTab.allCases.flatMap {
                    AgentActivityColumnAcceptance.shown(in: host, id: "\($0.probe).label")
                }.map { $0.convert($0.bounds, to: host) }
                #expect(labels.count == AgentActivityTab.allCases.count)
                let first = try #require(labels.first)
                #expect(labels.allSatisfy { abs($0.maxY - first.maxY) < 0.5 }, "scale=\(scale) width=\(width): \(labels)")
            }
        }
    }

    @Test("a value without spaces keeps one line; a phrase wraps between words")
    func oneLineValues() {
        #expect(AgentResultFactRow.keepsValueOnOneLine("claude-mouse.mp3"))
        #expect(AgentResultFactRow.keepsValueOnOneLine("My Summer Song final master.mp3"))
        #expect(!AgentResultFactRow.keepsValueOnOneLine("Sung over the chorus: lead.wav and choir.wav"))
        #expect(!AgentResultFactRow.keepsValueOnOneLine("Beginn 110,96 s"))
        #expect(!AgentResultFactRow.keepsValueOnOneLine("G# major"))
    }

    @Test("the tooltip carries the reason as recorded")
    func tooltipKeepsTheRecordedReason() {
        let fact = AgentResultSummary.Fact(kind: .note, label: "Prompt choice", value: "Block structure", state: .info, note: "Keeps hero look")
        #expect(AgentResultFactRow.help(fact, recordedNote: "Keeps hero_look") == "Prompt choice · Block structure · Keeps hero_look")
        #expect(AgentResultFactRow.help(fact, recordedNote: nil) == "Prompt choice · Block structure · Keeps hero look")
    }

    @Test("fact rows with and without a state glyph stay apart, inside their frames and unbroken inside words")
    func factRowsReadCleanly() throws {
        let summary = try #require(AgentResultSummary.parse(inputJSON: AgentActivityColumnAcceptance.summaryJSON))
        #expect(summary.facts.contains { $0.state.glyph == nil })
        #expect(summary.facts.contains { $0.state.glyph != nil })
        for scale in scales {
            for column in columns {
                let width = Self.contentWidth(column: column)
                let host = render(summary.facts, width: width, scale: scale)
                #expect(AgentActivityColumnAcceptance.factRows(in: host) == summary.facts.count, "scale=\(scale) column=\(column)")
                let problems = AgentActivityColumnAcceptance.defects(in: host, scale: scale)
                #expect(problems.isEmpty, "scale=\(scale) column=\(column): \(problems)")
            }
        }
    }
}
