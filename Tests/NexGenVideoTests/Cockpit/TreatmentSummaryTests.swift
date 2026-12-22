import AppKit
import Foundation
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Treatment summary", .serialized)
@MainActor
struct TreatmentSummaryTests {
    private let body = """
    # Noon

    **Look:** Sun-bleached noon (ASSUMED), warm dust.

    ## Intro (0:00–0:12)

    Noon on an empty main street (proposal, not canon). The tower creaks.

    ## Chorus (0:12–0:30)

    - The band plays on top of the water tower.

    ## Chorus (0:30–0:44)

    > Sunset on the tower; the town lights come on.
    """
    private let sections: [AnalysisSurfaceData.Section] = [
        .init(index: 0, start: 0, end: 12, label: "Intro", source: nil),
        .init(index: 1, start: 12, end: 30, label: "Chorus", source: nil),
        .init(index: 2, start: 30, end: 44, label: "Chorus", source: nil),
        .init(index: 3, start: 44, end: 50, label: "Outro", source: nil)]
    private let openPoint = "Choose the ending"

    private func treatment() throws -> TreatmentData {
        let object: [String: Any] = [
            "meta": ["version": 2, "summary_oneline": "Mara rides back in (ASSUMED) on the noon coach."],
            "body_markdown": body,
            "review": ["findings": [["id": "decision-ending", "text": openPoint + "\nDuel; Song", "passages": []]],
                       "sections": []]]
        return try JSONDecoder().decode(TreatmentData.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func materials() throws -> TreatmentMaterials {
        let object: [String: Any] = ["duration_s": 50, "sections": sections.map {
            ["index": $0.index, "start": $0.start, "end": $0.end, "label": $0.label ?? ""] as [String: Any]
        }]
        var value = TreatmentMaterials()
        value.analysis = try JSONDecoder().decode(AnalysisSurfaceData.self, from: JSONSerialization.data(withJSONObject: object))
        return value
    }

    @Test func eachSongSectionGetsOneBeatLineFromItsOwnPassage() throws {
        let summary = TreatmentSummary.make(treatment: try treatment(), sections: sections, designNotes: "Dust. Wide lenses.")
        #expect(summary.rows.map(\.section.index) == [0, 1, 2, 3])
        #expect(summary.rows.map(\.beat) == ["Noon on an empty main street.", "The band plays on top of the water tower.",
                                             "Sunset on the tower; the town lights come on.", nil])
        #expect(summary.premise == "Mara rides back in on the noon coach.")
        #expect(summary.look == "Sun-bleached noon, warm dust.")
        let noLook = try JSONDecoder().decode(TreatmentData.self, from: JSONSerialization.data(withJSONObject: [
            "meta": ["version": 1], "body_markdown": "## Chorus\n\nOne line."] as [String: Any]))
        let fallback = TreatmentSummary.make(treatment: noLook, sections: sections, designNotes: "Dust. Wide lenses.")
        #expect(fallback.look == "Dust.")
        #expect(fallback.rows.allSatisfy { $0.beat == nil }, "An untimed heading must not name one of two equal sections")
    }

    @Test func internalMarkersNeverReachDisplayedText() {
        #expect(TreatmentDisplayText.clean("Mara (ASSUMED) waits (proposal, not canon).") == "Mara waits.")
        #expect(TreatmentDisplayText.clean("(ASSUMED) Mara waits.\n[TBD] The sheriff") == "Mara waits.\nThe sheriff")
        #expect(TreatmentDisplayText.clean("Verse (0:12–0:44) in the USA (Texas).") == "Verse (0:12–0:44) in the USA (Texas).")
    }

    @Test func theDocumentShowsSectionRowsAndKeepsProseCollapsedWithoutOpenPoints() throws {
        let data = try treatment()
        let collapsed = probes(TreatmentSummaryView(data: data, materials: try materials(), cast: [],
                                                    expandedVersion: .constant(nil)))
        #expect(collapsed["treatment.section.0"] == "Noon on an empty main street.")
        #expect(collapsed["treatment.section.2"] == "Sunset on the tower; the town lights come on.")
        #expect(collapsed["treatment.section.3"] == "")
        #expect(collapsed["treatment.premise"] == "Mara rides back in on the noon coach.")
        #expect(collapsed["treatment.full"] == "collapsed")
        #expect(!collapsed.keys.contains { $0.hasPrefix("treatment.document.block.") })
        #expect(collapsed["treatment.open-points"] == nil)
        #expect(!collapsed.values.contains { $0.contains(openPoint) })

        let expanded = probes(TreatmentSummaryView(data: data, materials: try materials(), cast: [],
                                                   expandedVersion: .constant(data.version)))
        #expect(expanded["treatment.full"] == "expanded")
        let blocks = expanded.filter { $0.key.hasPrefix("treatment.document.block.") }.map(\.value)
        #expect(blocks.contains("Noon on an empty main street. The tower creaks."))
        #expect(!blocks.isEmpty && !blocks.contains { $0.contains("ASSUMED") || $0.contains("not canon") })
        #expect(!expanded.values.contains { $0.contains(openPoint) })
        #expect(expanded["treatment.open-points"] == nil)
    }

    private func probes(_ view: some View, width: CGFloat = 900) -> [String: String] {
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
