import AppKit
import Foundation
import NexGenEngine
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Production Design and Script summaries", .serialized)
@MainActor
struct DesignScriptSummaryTests {
    private let sections: [AnalysisSurfaceData.Section] = [
        .init(index: 0, start: 0, end: 14, label: "Intro", source: nil),
        .init(index: 1, start: 14, end: 42, label: "Verse 1", source: nil),
        .init(index: 2, start: 42, end: 64, label: "Chorus", source: nil),
        .init(index: 3, start: 64, end: 90, label: "Chorus", source: nil),
        .init(index: 4, start: 90, end: 100, label: "Outro", source: nil)]

    private func design() throws -> ProductionDesign {
        try ProductionDesign(project: "demo", generated: "2026-01-01T00:00:00Z", generator: "test",
            visualMedium: .animation2d,
            visualMediumNotes: "DIRECTOR: Sun-bleached flat colour (ASSUMED). Thick outlines.",
            colorScript: ["outro": "Night (ASSUMED) settles.", "chorus_2": "Dusk falls.", "intro": "Hard noon. Pale teal.",
                          "verse1": "Noon holds.", "Chorus 1": "Highest contrast.", "zz_unused": "Unmatched key."],
            notes: "DIRECTOR: Keep the horizon low.")
    }

    private func analysis() throws -> AnalysisSurfaceData {
        let object: [String: Any] = ["duration_s": 100, "sections": sections.map {
            ["index": $0.index, "start": $0.start, "end": $0.end, "label": $0.label ?? ""] as [String: Any]
        }]
        return try JSONDecoder().decode(AnalysisSurfaceData.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test func colorScriptRowsFollowTheSongNotTheKeys() throws {
        let summary = ProductionDesignSummary.make(design: try design(), sections: sections.reversed())
        #expect(summary.rows.map(\.section.index) == [0, 1, 2, 3, 4])
        #expect(summary.rows.map(\.line) == ["Hard noon.", "Noon holds.", "Highest contrast.", "Dusk falls.", "Night settles."])
        let order = ["Hard noon.", "Noon holds.", "Highest contrast.", "Dusk falls.", "Night settles.", "Unmatched key."]
            .map { summary.document.range(of: $0)?.lowerBound }
        #expect(order.allSatisfy { $0 != nil })
        #expect(order.compactMap { $0 } == order.compactMap { $0 }.sorted())
        #expect(summary.look == "Sun-bleached flat colour.")

        let shared = try ProductionDesign(project: "demo", generated: "2026-01-01T00:00:00Z", generator: "test",
            visualMedium: .animation2d, colorScript: ["CHORUS": "Warm.", "intro": "Cold."])
        #expect(ProductionDesignSummary.make(design: shared, sections: sections).rows.map(\.line)
            == ["Cold.", nil, "Warm.", "Warm.", nil])
    }

    @Test func internalLabelsAndMarkersNeverReachDisplayedText() throws {
        #expect(TreatmentDisplayText.withoutRoleLabels("DIRECTOR: Keep it low.\n- AGENT NOTE: Go wide.\n**DIRECTOR:** Warm.\nINTRO: Stays.")
            == "Keep it low.\n- Go wide.\nWarm.\nINTRO: Stays.")
        #expect(TreatmentDisplayText.withoutRoleLabels("Director: the band waits.") == "Director: the band waits.")
        #expect(TreatmentDisplayText.clean("AGENT: Opens the door.") == "AGENT: Opens the door.", "A character cue in a story text stays")
        let document = ProductionDesignSummary.make(design: try design(), sections: sections).document
        #expect(!document.contains("DIRECTOR") && !document.contains("ASSUMED"))
        #expect(document.contains("Keep the horizon low."))
    }

    @Test func theDesignKeepsItsFullTextsCollapsed() throws {
        let summary = ProductionDesignSummary.make(design: try design(), sections: sections)
        let view = { (expanded: Bool) in
            ProductionDesignSummaryView(summary: summary, analysis: try? self.analysis(), waveform: nil, images: [],
                                        expanded: .constant(expanded))
        }
        let collapsed = probes(view(false))
        #expect(collapsed["production-design.full"] == "collapsed")
        #expect(!collapsed.keys.contains { $0.hasPrefix("production-design.document.block.") })
        #expect(collapsed["production-design.look"] == "Sun-bleached flat colour.")
        #expect(collapsed["production-design.color.3"] == "Dusk falls.")
        #expect(collapsed["production-design.references.empty"] != nil)
        #expect(collapsed["production-design.spine"] != nil)

        let expanded = probes(view(true))
        let blocks = expanded.filter { $0.key.hasPrefix("production-design.document.block.") }.map(\.value)
        #expect(blocks.contains { $0.contains("Keep the horizon low.") })
        #expect(!blocks.isEmpty && !blocks.contains { $0.contains("DIRECTOR") || $0.contains("ASSUMED") })
    }

    private let treatment = """
    # Noon

    ## Intro (0:00–0:14)

    The street is empty.

    ## Verse 1 (0:14–0:42)

    Mara walks in.

    ### Detail

    She stops at the well.

    ## Ending

    The town sleeps.
    """

    @Test func aSceneRangeComesFromItsBeatsAndIsOmittedWhenUnresolvable() {
        func span(_ excerpts: [String]) -> String? {
            ScriptSceneSpan.label(excerpts: excerpts, treatmentBody: treatment, sections: sections)
        }
        #expect(span(["Mara walks in.", "The street is empty."]) == "Intro – Verse 1 · 0:00–0:42")
        #expect(span(["She stops at the well."]) == "Verse 1 · 0:14–0:42")
        #expect(span(["The town sleeps."]) == nil, "A heading of the same level must not inherit the previous section")
        #expect(span(["The street is empty.", "Not in the treatment."]) == nil)
        #expect(span([]) == nil)
    }

    @Test func theScriptKeepsActionsAndTheFullSummaryCollapsed() throws {
        let script = ScriptV1(header: PlanningArtifactHeaderV1(projectID: "demo", revision: 1, origin: .agentProposal, inputs: []),
            summary: "Two compositions of light (ASSUMED). The second one holds still.",
            scenes: [
                .init(id: "red", title: "Red circle", adaptation: "A single movement across a pale surface. Then rest.",
                      events: [.init(id: "event-red", action: "The circle crosses.", treatmentBeatIDs: ["beat-red"]),
                               .init(id: "event-red-2", action: "The circle stops.", treatmentBeatIDs: ["beat-red-2"])]),
                .init(id: "blue", title: "Blue square", adaptation: "A still composition.",
                      events: [.init(id: "event-blue", action: "The square holds.", treatmentBeatIDs: ["beat-blue"])]),
            ])
        var review = ProductionPlanningPresentation.ScriptReview(script: script,
            treatmentExcerpts: ["event-red": ["The street is empty."], "event-red-2": ["Mara walks in."],
                                "event-blue": ["The town sleeps."]],
            sourceExcerpts: [:], analysis: try analysis())
        for scene in script.scenes {
            review.sceneSpans[scene.id] = ScriptSceneSpan.label(
                excerpts: scene.events.flatMap { review.treatmentExcerpts[$0.id] ?? [] }, treatmentBody: treatment, sections: sections)
        }
        let view = { (scenes: Set<String>, full: Bool) in
            ScriptSummaryView(review: review, editable: true, editingGuidance: "", expandedScenes: .constant(scenes),
                              fullScriptExpanded: .constant(full)) { _ in }
        }
        let collapsed = probes(view([], false))
        #expect(collapsed["script.summary"] == "Two compositions of light.")
        #expect(collapsed["script.full"] == "collapsed")
        #expect(collapsed["script.scene.actions.red"] == "collapsed")
        #expect(collapsed["script.scene.span.red"] == "Intro – Verse 1 · 0:00–0:42")
        #expect(collapsed["script.scene.span.blue"] == nil)
        #expect(collapsed["script.scene.line.red"] == "A single movement across a pale surface.")
        #expect(collapsed["script.scene.edit.red"] != nil)
        #expect(!collapsed.keys.contains { $0.hasPrefix("script.event.") || $0.hasPrefix("script.document.") })

        let expanded = probes(view(["red"], true))
        #expect(expanded["script.event.event-red"] == "The circle crosses.")
        #expect(expanded["script.event.event-blue"] == nil)
        #expect(expanded["script.scene.adaptation.red.block.0"] == "A single movement across a pale surface. Then rest.")
        #expect(expanded["script.scene.adaptation.blue.block.0"] == nil)
        let summary = expanded.filter { $0.key.hasPrefix("script.document.block.") }.map(\.value)
        #expect(summary == ["Two compositions of light. The second one holds still."])
    }

    private func probes(_ view: some View, width: CGFloat = 1100) -> [String: String] {
        let host = NSHostingView(rootView: view
            .environment(\.pipelineAcceptanceProbes, true)
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true))
        host.setFrameSize(.init(width: width, height: AppTheme.Window.projectMin.height))
        host.layoutSubtreeIfNeeded()
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        var result: [String: String] = [:]
        var pending: [NSView] = [host]
        while let view = pending.popLast() {
            if let probe = view as? AppRelaunchClickProbeView, let id = probe.identifier?.rawValue {
                result[id] = probe.acceptanceText ?? ""
            }
            pending += view.subviews
        }
        return result
    }
}
