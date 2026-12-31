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
        #expect(summary.rows.map(\.line) == ["Hard noon. Pale teal.", "Noon holds.", "Highest contrast.", "Dusk falls.", "Night settles."])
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

    @Test func aColorEntryShowsWhole() throws {
        let entry = "Late afternoon.\nAmber walls, teal shadows, one red door."
        let design = try ProductionDesign(project: "demo", generated: "2026-01-01T00:00:00Z", generator: "test",
            visualMedium: .animation2d, colorScript: ["verse 1": entry])
        #expect(ProductionDesignSummary.make(design: design, sections: sections).rows[1].line
            == "Late afternoon. Amber walls, teal shadows, one red door.")
    }

    @Test func aSceneLineIsItsFunctionAndItsRangeFallsBackToTheHeader() {
        let inline = ScriptV1.Scene(id: "a", title: "Arrival",
            adaptation: "Intro, 0:00–0:14. Empty main street, noon. Function: The town waits for the band. Pace: Slow. "
                + "Constant light: Hard noon. Change: Dust rises. Simpler fallback: One static wide.",
            events: [.init(id: "e", action: "The street lies empty.", treatmentBeatIDs: [])])
        #expect(ScriptSceneSpan.line(for: inline) == "The town waits for the band.")
        #expect(ScriptSceneSpan.headerLabel(inline.adaptation) == "Intro · 0:00–0:14")
        #expect(ScriptSceneSpan.span(for: inline, excerpts: ["Mara walks in."], treatmentBody: treatment, sections: sections)
            == "Verse 1 · 0:14–0:42", "Resolved beats win over the header")
        #expect(ScriptSceneSpan.span(for: inline, excerpts: ["Not in the treatment."], treatmentBody: treatment, sections: sections)
            == "Intro · 0:00–0:14")
        #expect(ScriptSceneSpan.span(for: inline, excerpts: [], treatmentBody: nil, sections: nil) == "Intro · 0:00–0:14")
        let tricky = ScriptV1.Scene(id: "d", title: "Return",
            adaptation: "Outro, 1:30–1:40. Porch, night. Function: Dr. Vega shows Mara’s choice: she stays. Pace: Slow.",
            events: [])
        #expect(ScriptSceneSpan.line(for: tricky) == "Dr. Vega shows Mara’s choice: she stays.")
        func line(_ function: String) -> String? {
            ScriptSceneSpan.line(for: .init(id: "e", title: "E", adaptation: "Bridge, 1:04–1:30. Function: " + function
                + " Pace: Slow. Constant light: Dusk.", events: []))
        }
        #expect(line("Show constant motion.") == "Show constant motion.")
        #expect(line("Reveal the change: Mara stays.") == "Reveal the change: Mara stays.")
        let lines = ScriptV1.Scene(id: "b", title: "Turn",
            adaptation: "Chorus, 0:42–1:04.\nRooftop, dusk.\nFunction: Mara chooses the band over the coach\nPace: Fast.",
            events: [])
        #expect(ScriptSceneSpan.line(for: lines) == "Mara chooses the band over the coach")
        #expect(ScriptSceneSpan.headerLabel(lines.adaptation) == "Chorus · 0:42–1:04")
        let plain = ScriptV1.Scene(id: "c", title: "Rest", adaptation: "A pale surface, then stillness.",
            events: [.init(id: "e", action: "**The circle** stops.", treatmentBeatIDs: [])])
        #expect(ScriptSceneSpan.line(for: plain) == "The circle stops.")
        #expect(ScriptSceneSpan.headerLabel(plain.adaptation) == nil)
    }

    @Test func anAdaptationSplitsIntoSettingFunctionAndLabelledParts() {
        let inline = ScriptAdaptation.parse("Intro, 0:00–0:14. Empty main street, noon. Function: The town waits (ASSUMED). "
            + "Pace: Slow, then a held beat. Constant light: Hard noon. Change: Dust rises. Simpler fallback: One static wide.")
        #expect(inline.setting == "Empty main street, noon.")
        #expect(inline.function == "The town waits.")
        #expect(inline.parts == [.init(label: "Pace", value: "Slow, then a held beat."), .init(label: "Constant light", value: "Hard noon."),
                                 .init(label: "Change", value: "Dust rises."), .init(label: "Simpler fallback", value: "One static wide.")])
        #expect(inline.remainder == nil)
        let lines = ScriptAdaptation.parse("Chorus, 0:42–1:04.\nRooftop, dusk. The band is already playing.\n"
            + "Function: Mara chooses the band\nShe drops the ticket.\nPace: Fast.")
        #expect(lines.setting == "Rooftop, dusk.")
        #expect(lines.function == "Mara chooses the band")
        #expect(lines.parts == [.init(label: "Pace", value: "Fast.")])
        #expect(lines.remainder == "The band is already playing.\n\nShe drops the ticket.")
        let plain = ScriptAdaptation.parse("A pale surface, then stillness.")
        #expect(plain.setting == nil && plain.function == nil && plain.parts.isEmpty)
        #expect(plain.remainder == "A pale surface, then stillness.")
    }

    @Test func aHeaderBlockShowsOnlyMeasuredSectionsTheSceneMapsTo() throws {
        func scene(_ adaptation: String) -> ScriptV1.Scene { .init(id: "s", title: "S", adaptation: adaptation, events: []) }
        #expect(ScriptSceneSpan.sections(for: scene("Intro, 0:00–0:14. Street, noon."), excerpts: [], treatmentBody: nil,
                                         sections: sections).map(\.index) == [0])
        #expect(ScriptSceneSpan.sections(for: scene("Intro, 0:00–0:20. Street, noon."), excerpts: [], treatmentBody: nil,
                                         sections: sections).isEmpty, "A header that does not match the measurement gets no swatch")
        #expect(ScriptSceneSpan.sections(for: scene("Intro, 0:00–0:14."), excerpts: [], treatmentBody: nil, sections: nil).isEmpty)
        #expect(ScriptSceneSpan.sections(for: scene("No header."), excerpts: ["The street is empty.", "Mara walks in."],
                                         treatmentBody: treatment, sections: sections).map(\.index) == [0, 1])
        let blocks = ArtifactDocumentBlock.parse(treatment)
        #expect(MarkdownDocumentView.headingSections(blocks: blocks, sections: sections).mapValues(\.index) == [1: 0, 3: 1, 9: 4])
        #expect(ScriptSceneSpan.sections(for: scene("No header."), excerpts: ["The lights go out.", "The street is empty."],
                                         treatmentBody: treatment, sections: sections).map(\.index) == [0, 4],
                "Sections between two resolved beats are not covered")
        #expect(MarkdownDocumentView.title(heading: "Intro (0:00–0:32): Arrival", timed: true) == "Arrival")
        #expect(MarkdownDocumentView.title(heading: "Red circle (0:00–0:06)", timed: true) == "Red circle")
        #expect(MarkdownDocumentView.title(heading: "Intro (0:00–0:32): Arrival", timed: false) == "Intro (0:00–0:32): Arrival")
        let twins = try ProductionDesign(project: "demo", generated: "2026-01-01T00:00:00Z", generator: "test",
            visualMedium: .animation2d, colorScript: ["Chorus 2": "Dusk.", "chorus_2": "Night."])
        #expect(ProductionDesignSummary.make(design: twins, sections: sections).colorSections["Chorus 2"] == nil,
                "Two entries with one label get no swatch")
        let colors = ProductionDesignSummary.make(design: try design(), sections: sections).colorSections.mapValues(\.index)
        #expect(colors["Intro"] == 0 && colors["Chorus 2"] == 3 && colors["Zz unused"] == nil)
    }

    @Test func internalLabelsAndMarkersNeverReachDisplayedText() throws {
        #expect(TreatmentDisplayText.withoutRoleLabels("DIRECTOR: Keep it low.\n- AGENT NOTE: Go wide.\n**DIRECTOR:** Warm.\nINTRO: Stays.")
            == "Keep it low.\n- Go wide.\nWarm.\nINTRO: Stays.")
        #expect(TreatmentDisplayText.withoutRoleLabels("Director: the band waits.") == "Director: the band waits.")
        #expect(TreatmentDisplayText.inline("**1. April** 1984 (ASSUMED)\nat noon") == "1. April 1984 at noon")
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
        #expect(expanded["production-design.document.lead"] == "Sun-bleached flat colour.")
        #expect(!blocks.contains { $0.contains("Sun-bleached") }, "The document repeats its lead")
    }

    @Test func aColorKeyNamesASectionOnlyWhenItIsUnambiguous() {
        let verse: [AnalysisSurfaceData.Section] = [.init(index: 0, start: 0, end: 10, label: "Verse 1", source: nil)]
        #expect(ProductionDesignSummary.colorScriptKeys(["verse_1"], sections: verse) == [0: "verse_1"])
        #expect(ProductionDesignSummary.colorScriptKeys(["verse_1", "Verse 1"], sections: verse) == [0: "Verse 1"])
        #expect(ProductionDesignSummary.colorScriptKeys(["verse_1", "verse-1"], sections: verse).isEmpty)
        let spelled = verse + [.init(index: 1, start: 10, end: 20, label: "Verse-1", source: nil)]
        #expect(ProductionDesignSummary.colorScriptKeys(["verse_1"], sections: spelled).isEmpty)
        let numbered: [AnalysisSurfaceData.Section] = [.init(index: 0, start: 0, end: 10, label: "Verse", source: nil),
            .init(index: 1, start: 10, end: 20, label: "Verse", source: nil), .init(index: 2, start: 20, end: 30, label: "Verse 1", source: nil)]
        #expect(ProductionDesignSummary.colorScriptKeys(["Verse 1", "Verse 2"], sections: numbered) == [1: "Verse 2", 2: "Verse 1"])
    }

    @Test func aColorEntryOfSeveralLinesKeepsItsStructureInTheDocument() throws {
        func summary(_ entry: String, notes: String? = nil) throws -> ProductionDesignSummary {
            ProductionDesignSummary.make(design: try ProductionDesign(project: "demo", generated: "2026-01-01T00:00:00Z", generator: "test",
                visualMedium: .animation2d, visualMediumNotes: "Flat colour. Thick outlines.",
                colorScript: ["verse 1": entry, "outro": "Night."], notes: notes), sections: sections)
        }
        let lines = try summary("- Amber walls\n- Teal shadows")
        #expect(lines.document.contains("### Verse 1\n\n- Amber walls\n- Teal shadows"))
        #expect(lines.colorBlock == nil)
        let facts = try summary("Amber walls.", notes: "### Color script\n\n**Red:** One door.")
        let block = try #require(facts.colorBlock)
        #expect(ArtifactDocumentBlock.parse(facts.document)[block].kind
            == .facts([.init(label: "Verse 1", value: "Amber walls."), .init(label: "Outro", value: "Night.")]))
    }

    @Test func aSentenceEndsAfterItsClosingQuoteAndNotAfterAnOrdinal() {
        #expect(TreatmentDisplayText.sentence("“Stop!” he shouts. Then silence.") == "“Stop!” he shouts.")
        #expect(TreatmentDisplayText.sentence("He says “Stop.” The band halts.") == "He says “Stop.”")
        #expect(TreatmentDisplayText.sentence("1. April 1984 begins. Later it rains.") == "1. April 1984 begins.")
        #expect(TreatmentDisplayText.inline("*Amber* glow, 2 * 3 * 4") == "Amber glow, 2 * 3 * 4")
        #expect(TreatmentDisplayText.inline("1. April 1984") == "1. April 1984")
    }

    @Test func aSceneCoversEverySectionItsPassageRunsThrough() {
        let excerpt = "The street is empty.\n\n## Verse 1 (0:14–0:42)\n\nMara walks in."
        #expect(ScriptSceneSpan.label(excerpts: [excerpt], treatmentBody: treatment, sections: sections) == "Intro – Verse 1 · 0:00–0:42")
        let measured: [AnalysisSurfaceData.Section] = [.init(index: 0, start: 0, end: 14.5, label: "Intro", source: nil)]
        func matched(_ header: String) -> [Int] {
            ScriptSceneSpan.sections(for: .init(id: "s", title: "S", adaptation: header, events: []), excerpts: [], treatmentBody: nil,
                                     sections: measured).map(\.index)
        }
        #expect(matched("Intro, 0:00–0:15. Street.") == [0])
        #expect(matched("Intro, 0:00–0:14. Street.").isEmpty)
        #expect(matched("Intro, 0:00–999999999999999999:00. Street.").isEmpty)
    }

    @Test func aBoldFactInTheFunctionBecomesItsOwnPart() {
        let parsed = ScriptAdaptation.parse("Function: The band waits. **Mood:** Calm. Pace: Slow.")
        #expect(parsed.function == "The band waits.")
        #expect(parsed.parts == [.init(label: "Mood", value: "Calm."), .init(label: "Pace", value: "Slow.")])
    }

    @Test func anActionReportsWhatItsRowShows() {
        #expect(ScriptSceneBody.shownText(.init(id: "e", action: "**The circle** (ASSUMED) stops.", dialogue: "Wait.", treatmentBeatIDs: []))
            == "**The circle** stops.\nWait.")
    }

    @Test func aLongSummaryStaysOneLine() {
        func height(_ summary: String) -> CGFloat {
            let script = ScriptV1(header: PlanningArtifactHeaderV1(projectID: "demo", revision: 1, origin: .agentProposal, inputs: []),
                summary: summary, scenes: [])
            let host = NSHostingView(rootView: ScriptSummaryView(review: .init(script: script, treatmentExcerpts: [:], sourceExcerpts: [:]),
                    editable: false, editingGuidance: "", expandedScenes: .constant([]), fullScriptExpanded: .constant(false)) { _ in }
                .frame(width: 420).fixedSize(horizontal: false, vertical: true))
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }
        let short = height("A town waits.")
        #expect(short > 0)
        #expect(abs(height("A town waits " + String(repeating: "for the band and the coach ", count: 12) + "at noon.") - short) < 0.5)
    }

    @Test func theFullDesignUsesTheWidthBelowBothColumns() async throws {
        let summary = ProductionDesignSummary.make(design: try design(), sections: sections), song = try analysis()
        func frames(expanded: Bool, width: CGFloat) async throws -> [String: (text: String, frame: CGRect)] {
            let host = NSHostingView(rootView: ProductionDesignSummaryView(summary: summary, analysis: song, waveform: nil, images: [],
                    expanded: .constant(expanded))
                .environment(\.pipelineAcceptanceProbes, true)
                .frame(width: width).fixedSize(horizontal: false, vertical: true)
                .frame(maxHeight: .infinity, alignment: .top))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 2400), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            window.orderFront(nil)
            // The column choice follows a measured width, one update after the first layout.
            for _ in 0..<20 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            var result: [String: (text: String, frame: CGRect)] = [:]
            var pending: [NSView] = [host]
            while let view = pending.popLast() {
                if let probe = view as? AppRelaunchClickProbeView, let id = probe.identifier?.rawValue {
                    result[id] = (probe.acceptanceText ?? "", probe.convert(probe.bounds, to: host))
                }
                pending += view.subviews
            }
            return result
        }
        _ = NSApplication.shared
        let wide = try await frames(expanded: true, width: 1100), closed = try await frames(expanded: false, width: 1100)
        let spine = try #require(wide["production-design.spine"]).frame, toggle = try #require(wide["production-design.full"]).frame
        let references = try #require(wide["production-design.references.empty"]).frame
        let blocks = wide.filter { $0.key.hasPrefix("production-design.document.block.") }.map(\.value)
        let colors = try #require(blocks.first { $0.text.contains("Hard noon.") }).frame
        let notes = try #require(blocks.first { $0.text.contains("Keep the horizon low.") }).frame
        #expect(references.minX > spine.maxX, "Song and references stay side by side")
        #expect(toggle.minY >= spine.maxY && toggle.minY >= references.maxY)
        #expect(abs(toggle.minX - spine.minX) < 1)
        #expect(colors.maxX > references.minX, "The color script ends at \(colors.maxX)")
        #expect(notes.width <= AppTheme.ComponentSize.treatmentReadingMaxWidth + 0.5)
        #expect(closed["production-design.full"]?.frame.minY == toggle.minY, "Opening moved the content above")
        let narrow = try await frames(expanded: true, width: 480)
        let below = try #require(narrow["production-design.references.empty"]).frame, above = try #require(narrow["production-design.spine"]).frame
        #expect(below.minY >= above.maxY)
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

    ## Outro (1:30–1:40)

    The lights go out.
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
                .init(id: "blue", title: "Blue square", adaptation: "Bridge, 1:04–1:30. Rooftop, dusk. Function: The square holds still.",
                      events: [.init(id: "event-blue", action: "The square holds.", treatmentBeatIDs: ["beat-blue"])]),
            ])
        var review = ProductionPlanningPresentation.ScriptReview(script: script,
            treatmentExcerpts: ["event-red": ["The street is empty."], "event-red-2": ["Mara walks in."],
                                "event-blue": ["The town sleeps."]],
            sourceExcerpts: [:], analysis: try analysis())
        for scene in script.scenes {
            let excerpts = scene.events.flatMap { review.treatmentExcerpts[$0.id] ?? [] }
            review.sceneSpans[scene.id] = ScriptSceneSpan.span(for: scene, excerpts: excerpts, treatmentBody: treatment, sections: sections)
            review.sceneSections[scene.id] = ScriptSceneSpan.sections(for: scene, excerpts: excerpts, treatmentBody: treatment,
                                                                     sections: sections)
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
        #expect(collapsed["script.scene.span.blue"] == "Bridge · 1:04–1:30")
        #expect(collapsed["script.scene.line.red"] == "The circle crosses.")
        #expect(collapsed["script.scene.edit.red"] != nil)
        #expect(!collapsed.keys.contains { $0.hasPrefix("script.event.") || $0.hasPrefix("script.document.") })

        let onlyRed = probes(view(["red"], false))
        #expect(onlyRed["script.event.event-red"] == "The circle crosses.")
        #expect(onlyRed["script.event.event-blue"] == nil && onlyRed["script.full"] == "collapsed")
        let expanded = probes(view(["red", "blue"], true))
        #expect(expanded["script.event.event-red"] == "The circle crosses.")
        #expect(expanded["script.event.event-blue"] == "The square holds.")
        #expect(expanded["script.scene.notes.red"] == "A single movement across a pale surface. Then rest.")
        #expect(expanded["script.scene.setting.blue"] == "Rooftop, dusk.")
        #expect(expanded["script.scene.function.blue"] == "The square holds still.")
        #expect(expanded["script.document.range.blue"] == "Bridge · 1:04–1:30", "An unmeasured header range shows as text")
        #expect(expanded["script.document.lead"] == "Two compositions of light.")
        #expect(expanded["script.document.opening"] == "The second one holds still.")
        #expect(expanded["script.document.scene.red"] == "Red circle")
        #expect(expanded["script.document.event.event-red-2"] == "The circle stops.")
    }

    @Test func aTimedHeadingKeepsItsTimeProbeOnTheShownRange() {
        let report = TreatmentReviewData(sections: [.init(blockID: 1, label: "0:00–0:14 · Intro")])
        let measured = probes(MarkdownDocumentView(text: treatment, report: report, sections: sections, probePrefix: "doc"))
        #expect(measured["doc.time.1"] == "0:00.00 – 0:14.00", "The probe reports the rendered measured range")
        #expect(measured["doc.block.1"] == "## Intro (0:00–0:14)")
        #expect(measured["doc.time.3"] == nil)
        let unmeasured = probes(MarkdownDocumentView(text: treatment, report: report, probePrefix: "doc"))
        #expect(unmeasured["doc.time.1"] == "0:00–0:14 · Intro", "Without the analysis the report range still shows")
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
