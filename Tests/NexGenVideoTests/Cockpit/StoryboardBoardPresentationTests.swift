import Foundation
import NexGenEngine
import struct NexGenEngine.Section
import SwiftUI
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Storyboard Board: song sections, sketch tiles and calm placeholders")
struct StoryboardBoardPresentationTests {
    private static let header = PlanningArtifactHeaderV1(projectID: "demo", revision: 1, origin: .agentProposal, inputs: [])
    private static let framing = StoryboardTimingV1.FramingIntent(scale: "wide", composition: "centered", cameraView: "eye level")

    private static let asset = StoryboardTimingV1.SketchAsset(
        image: .init(id: "image", role: "core.storyboard-sketch", path: "storyboard/sketches/a.png", sha256: String(repeating: "a", count: 64)),
        proof: .init(id: "proof", role: "core.storyboard-sketch-proof", path: "storyboard/sketches/a.json", sha256: String(repeating: "b", count: 64)))

    private static let timing = StoryboardTimingV1(header: header, timebase: .init(ticksPerSecond: 24, fpsNumerator: 24), mode: .generic,
        rangeDurationTicks: 30 * 24, shots: [
            .init(id: "shot-a", primaryStepID: "step-a", startTicks: 0, durationTicks: 10 * 24, framing: framing, moments: [
                .init(id: "moment-1", offsetTicks: 0, intent: "Mara steps off the coach", asset: asset),
                .init(id: "moment-2", offsetTicks: 2 * 24 + 12, intent: "Tumbleweed past the saloon"),
            ]),
            .init(id: "shot-b", primaryStepID: "step-b", startTicks: 10 * 24, durationTicks: 10 * 24, framing: framing, moments: [
                .init(id: "moment-3", offsetTicks: 0,
                      intent: "Singer on the water tower\nThe town lights come on behind her while the band keeps playing."),
            ]),
            .init(id: "shot-c", primaryStepID: "step-c", startTicks: 20 * 24, durationTicks: 10 * 24, framing: framing, moments: []),
        ])

    private static let steps = ["a", "b", "c"].map {
        StoryboardV2.StoryStep(id: "step-" + $0, sceneID: "scene", eventIDs: ["event-" + $0], function: .story, action: "Action " + $0)
    }

    private static let song = StoryboardBoardSong(duration: 30, sections: [
        .init(index: 0, start: 0, end: 8, label: "Verse", source: nil),
        .init(index: 1, start: 8, end: 18, label: "Chorus", source: nil),
        .init(index: 2, start: 18, end: 30, label: "Bridge", source: nil),
    ], waveform: nil)

    private func tiles(problems: [String: String] = [:], images: Set<String> = ["moment-1"]) -> [StoryboardBoardTile] {
        StoryboardBoardPresentation.tiles(timing: Self.timing, steps: Self.steps, problems: problems, images: images)
    }

    @Test func aTileShowsOnlyItsOneLineTitleAndShotLine() throws {
        let all = tiles()
        #expect(all.map(\.id) == ["moment-1", "moment-2", "moment-3", "shot.shot-c"])
        let tower = try #require(all.first { $0.momentID == "moment-3" })
        #expect(tower.lines == ["Singer on the water tower", "Shot 2 · 0:10"])
        let tumbleweed = try #require(all.first { $0.momentID == "moment-2" })
        #expect(tumbleweed.meta == "Shot 1 · " + PackSurfaceFormat.position(2.5))
        for tile in all {
            #expect(tile.lines.count == 2)
            #expect(!tile.lines.contains { $0.contains(where: \.isNewline) })
            #expect(!tile.lines.contains { $0.contains("Verse") || $0.contains("0:08") || $0.contains("step-") || $0.contains("moment-") })
        }
    }

    @Test func anUnmadeSketchIsACalmPlaceholderAndOnlyAFailureIsRed() throws {
        let all = tiles(problems: ["moment-3": "The sketch no longer matches its framing."])
        let unmade = try #require(all.first { $0.momentID == "moment-2" })
        let emptyShot = try #require(all.first { $0.momentID == nil })
        let failed = try #require(all.first { $0.momentID == "moment-3" })
        #expect(unmade.sketch == .notMade && emptyShot.sketch == .notMade)
        #expect(all.first { $0.momentID == "moment-1" }?.sketch == .image)
        #expect(StoryboardBoardPresentation.symbol(.notMade) == "photo")
        for warning in [AppTheme.Status.warningColor, AppTheme.Status.errorColor] {
            #expect(StoryboardBoardPresentation.color(.notMade) != warning)
        }
        #expect(failed.sketch == .unavailable)
        #expect(StoryboardBoardPresentation.color(.unavailable) == AppTheme.Status.errorColor)
        #expect(tiles(images: []).first { $0.momentID == "moment-1" }?.sketch == .unavailable)
    }

    @Test func theInspectorNamesAnUnmadeSketchNeutrallyAndAFailureInRed() throws {
        let shot = Self.timing.shots[0]
        let moment = try #require(shot.moments.last)
        for due in [true, false] {
            for followsInStoryboard in [true, false] {
                let selection = StoryboardPlanningSelection(home: URL(fileURLWithPath: "/tmp/demo.ngv"), fingerprint: "f", shot: shot,
                    number: 1, steps: [], timebase: Self.timing.timebase, sketchesDue: due, momentID: moment.id,
                    sketchFollowsInStoryboard: followsInStoryboard)
                let status = try #require(StoryboardSketchStatus.resolve(moment, in: selection))
                #expect(!status.isProblem)
                #expect(status.color != AppTheme.Status.warningColor && status.color != AppTheme.Status.errorColor)
                #expect(status.symbol == "photo")
            }
        }
        let failing = StoryboardPlanningSelection(home: URL(fileURLWithPath: "/tmp/demo.ngv"), fingerprint: "f", shot: shot,
            number: 1, steps: [], timebase: Self.timing.timebase, sketchProblems: [moment.id: "Rejected sketch."], momentID: moment.id)
        let problem = try #require(StoryboardSketchStatus.resolve(moment, in: failing))
        #expect(problem.isProblem && problem.color == AppTheme.Status.errorColor && problem.text == "Rejected sketch.")
    }

    @Test func momentsGroupUnderTheSongSectionTheyFallIn() {
        let groups = StoryboardBoardPresentation.groups(timing: Self.timing, steps: Self.steps, problems: [:], song: Self.song, images: [])
        #expect(groups.map { $0.section?.index } == [0, 1, 2])
        #expect(groups.map { $0.tiles.map(\.id) } == [["moment-1", "moment-2"], ["moment-3"], ["shot.shot-c"]])
        let unsectioned = StoryboardBoardPresentation.groups(timing: Self.timing, steps: Self.steps, problems: [:],
            song: .init(duration: 30, sections: [], waveform: nil), images: [])
        #expect(unsectioned.count == 1 && unsectioned[0].section == nil && unsectioned[0].tiles.count == 4)
    }

    @Test func selectingABandSelectsItsSectionAndItsBoardGroup() {
        let chorus = StoryboardBoardPresentation.selectBand(at: 12, song: Self.song, current: nil)
        #expect(chorus == 1)
        #expect(StoryboardBoardPresentation.selectBand(at: 25, song: Self.song, current: chorus) == 2)
        #expect(StoryboardBoardPresentation.selectBand(at: 12, song: Self.song, current: chorus) == nil)
        let groups = StoryboardBoardPresentation.groups(timing: Self.timing, steps: Self.steps, problems: [:], song: Self.song, images: [])
        let target = StoryboardBoardGroup.id(Self.song.sections.first { $0.index == chorus })
        #expect(groups.first { $0.id == target }?.tiles.map(\.id) == ["moment-3"])
    }

    @Test func aBandWithoutSketchesScrollsToTheNearestSectionThatHasThem() {
        func song(_ bounds: [(Double, Double)]) -> StoryboardBoardSong {
            .init(duration: 30, sections: bounds.enumerated().map { .init(index: $0.offset, start: $0.element.0, end: $0.element.1,
                label: nil, source: nil) }, waveform: nil)
        }
        func groups(_ song: StoryboardBoardSong) -> [StoryboardBoardGroup] {
            StoryboardBoardPresentation.groups(timing: Self.timing, steps: Self.steps, problems: [:], song: song, images: [])
        }
        let gap = song([(0, 8), (8, 9), (9, 18), (18, 30)])
        #expect(groups(gap).map { $0.section?.index } == [0, 2, 3])
        #expect(StoryboardBoardPresentation.scrollTarget(section: 1, song: gap, groups: groups(gap)) == groups(gap)[1].id)
        let tail = song([(0, 8), (8, 18), (18, 25), (25, 30)])
        #expect(StoryboardBoardPresentation.scrollTarget(section: 3, song: tail, groups: groups(tail)) == groups(tail)[2].id)
        #expect(StoryboardBoardPresentation.scrollTarget(section: 1, song: tail, groups: groups(tail)) == groups(tail)[1].id)
    }

    @Test func sectionBoundariesAndTheSongEndAreExact() {
        let song = StoryboardBoardSong(duration: 100, sections: [
            .init(index: 0, start: 0, end: 29, label: nil, source: nil), .init(index: 1, start: 29, end: 100, label: nil, source: nil),
        ], waveform: nil)
        #expect(StoryboardBoardPresentation.section(at: 29, song: song)?.index == 1)
        #expect(StoryboardBoardPresentation.section(at: 28.99, song: song)?.index == 0)
        #expect(StoryboardBoardPresentation.section(at: 100, song: song)?.index == 1)
        #expect(StoryboardBoardPresentation.section(at: 100.5, song: song) == nil)
        #expect(StoryboardBoardPresentation.section(at: -1, song: song) == nil)
    }

    @Test func ticksWithoutASongTimeShowNoTimeAndNoSection() {
        let track = CanonicalArtifactReferenceV1(id: "audio", role: "musicvideo.track", path: "audio/song.wav", sha256: String(repeating: "c", count: 64))
        let far = StoryboardTimingV1(header: Self.header, timebase: Self.timing.timebase, mode: .generic, rangeDurationTicks: Int64.max,
            audio: .init(source: track, offsetTicks: -100, durationTicks: 30 * 24), shots: [
                .init(id: "shot-far", primaryStepID: "step-a", startTicks: Int64.max - 10, durationTicks: 1, framing: Self.framing,
                      moments: [.init(id: "moment-far", offsetTicks: 0, intent: "Far away")]),
            ])
        let tiles = StoryboardBoardPresentation.tiles(timing: far, steps: Self.steps, problems: [:], images: [])
        #expect(tiles.map(\.meta) == ["Shot 1"])
        #expect(tiles.first?.seconds == nil)
        let groups = StoryboardBoardPresentation.groups(timing: far, steps: Self.steps, problems: [:], song: Self.song, images: [])
        #expect(groups.count == 1 && groups.first?.section == nil)
    }

    @Test func legacyCardsNoLongerRepeatTheSectionRangeOrStepID() throws {
        let step = try Step(id: "verse2.04", function: .story, subject: "Sheriff lowers his hat at the saloon door", camera: "static")
        let section = try Section(id: "verse2", label: "Verse 2", timeStart: 85.3, timeEnd: 111, steps: [step])
        let lines = StoryboardPresentation.cardLines(step)
        let range = StoryboardPresentation.sectionRange(section)
        #expect(lines.subject == step.subject)
        for line in [lines.subject, lines.purpose] {
            #expect(!line.contains(range) && !line.contains(step.id) && !line.contains("Section"))
        }
    }
}
