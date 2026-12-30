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

    private func treatment() throws -> TreatmentData {
        let object: [String: Any] = [
            "meta": ["version": 2, "summary_oneline": "Mara rides back in (ASSUMED) on the noon coach."],
            "body_markdown": body,
            "review": ["sections": [], "sceneLines": []]]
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

    @Test func aTreatmentWithoutTimedHeadingsTakesItsLinesFromTheStoryScenes() throws {
        func rows(_ lines: [(String, String)], body: String = "A town waits.") throws -> [String?] {
            let object: [String: Any] = ["meta": ["version": 1], "body_markdown": body,
                "review": ["sections": [], "sceneLines": lines.map { ["sceneID": $0.0, "text": $0.1] }]]
            let data = try JSONDecoder().decode(TreatmentData.self, from: JSONSerialization.data(withJSONObject: object))
            return TreatmentSummary.make(treatment: data, sections: sections, designNotes: nil).rows.map(\.beat)
        }
        #expect(try rows([("intro", "Dust blows."), ("chorus_2", "The band returns."), ("saloon", "A card game.")])
            == ["Dust blows.", nil, "The band returns.", nil])
        #expect(try rows([("chorus", "The band plays.")]) == [nil, nil, nil, nil], "One scene for two choruses names neither")
        #expect(try rows([("intro", "Dust blows.")], body: "## Intro (0:00–0:12)\n\nNoon.") == ["Noon.", nil, nil, nil],
                "The Treatment's own passage wins")
        #expect(try rows([("intro", "Dust blows.")], body: "## Intro (0:00–0:12)\n\n### Setting\n\nNoon.") == ["Dust blows.", nil, nil, nil],
                "A section without a line of its own takes the scene's")
    }

    @Test func aHeadingMatchesTheMeasurementItRoundsTo() throws {
        let measured: [AnalysisSurfaceData.Section] = [.init(index: 0, start: 0, end: 12.5, label: "Intro", source: nil),
                                                       .init(index: 1, start: 12.5, end: 30, label: "Chorus", source: nil)]
        func beat(_ range: String) throws -> String? {
            let data = try JSONDecoder().decode(TreatmentData.self, from: JSONSerialization.data(withJSONObject: [
                "meta": ["version": 1], "body_markdown": "## Chorus (\(range))\n\nThe band plays."] as [String: Any]))
            return TreatmentSummary.make(treatment: data, sections: measured, designNotes: nil).rows[1].beat
        }
        #expect(try beat("0:13–0:30") == "The band plays.")
        #expect(try beat("0:12–0:30") == nil)
        #expect(try beat("999999999999999999:00") == nil)
    }

    @Test func theSummaryShowsOneSentenceOfPremiseAndLook() throws {
        func summary(_ body: String, premise: String = "Mara rides in. She stays.", notes: String? = nil) throws -> TreatmentSummary {
            let object: [String: Any] = ["meta": ["version": 1, "summary_oneline": premise], "body_markdown": body]
            return TreatmentSummary.make(treatment: try JSONDecoder().decode(TreatmentData.self, from: JSONSerialization.data(withJSONObject: object)),
                                         sections: [], designNotes: notes)
        }
        let labelled = try summary("**Look (ASSUMED):** Bleached noon. Wide lenses.")
        #expect(labelled.look == "Bleached noon.")
        #expect(labelled.premise == "Mara rides in.")
        #expect(try summary("A town waits.", notes: "(ASSUMED) DIRECTOR: Dust everywhere. Wide lenses.").look == "Dust everywhere.")
        #expect(try summary("A town waits.", notes: "DIRECTOR (ASSUMED): Dust everywhere.").look == "Dust everywhere.")
    }

    @Test func internalMarkersNeverReachDisplayedText() {
        #expect(TreatmentDisplayText.clean("Mara (ASSUMED) waits (proposal, not canon).") == "Mara waits.")
        #expect(TreatmentDisplayText.clean("(ASSUMED) Mara waits.\n[TBD] The sheriff") == "Mara waits.\nThe sheriff")
        #expect(TreatmentDisplayText.clean("Verse (0:12–0:44) in the USA (Texas).") == "Verse (0:12–0:44) in the USA (Texas).")
    }

    @Test func theDocumentShowsSectionRowsAndKeepsProseCollapsed() throws {
        let data = try treatment()
        let collapsed = probes(TreatmentSummaryView(data: data, materials: try materials(), cast: [],
                                                    expandedVersion: .constant(nil)))
        #expect(collapsed["treatment.section.0"] == "Noon on an empty main street.")
        #expect(collapsed["treatment.section.2"] == "Sunset on the tower; the town lights come on.")
        #expect(collapsed["treatment.section.3"] == "")
        #expect(collapsed["treatment.premise"] == "Mara rides back in on the noon coach.")
        #expect(collapsed["treatment.full"] == "collapsed")
        #expect(!collapsed.keys.contains { $0.hasPrefix("treatment.document.block.") })

        let expanded = probes(TreatmentSummaryView(data: data, materials: try materials(), cast: [],
                                                   expandedVersion: .constant(data.version)))
        #expect(expanded["treatment.full"] == "expanded")
        let blocks = expanded.filter { $0.key.hasPrefix("treatment.document.block.") }.map(\.value)
        #expect(blocks.contains("Noon on an empty main street. The tower creaks."))
        #expect(!blocks.isEmpty && !blocks.contains { $0.contains("ASSUMED") || $0.contains("not canon") })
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
