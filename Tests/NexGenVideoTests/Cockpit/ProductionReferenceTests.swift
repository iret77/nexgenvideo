import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Shot references: names, recorded choices and the confirmed count")
struct ProductionReferenceTests {
    private static let timebase = RationalTimebaseV1(ticksPerSecond: 24, fpsNumerator: 24)

    private static func asset(_ id: String, path: String, sha256: String = String(repeating: "a", count: 64),
                              modality: AssetPhysicalModalityV1 = .image, entity: String? = nil, view: String? = nil,
                              duration: Double? = nil) -> AssetGraphNodeV1 {
        .init(id: id, version: 1, path: path, sha256: sha256, modality: modality, entityID: entity, viewID: view, approval: .approved,
              provenance: .init(kindID: "core.planning-asset", recordedAt: "2026-12-25T00:00:00Z"), allowedUseIDs: [], durationSeconds: duration)
    }

    private static func obligation(_ id: String, kind: ShotPlanningDraftV1.Obligation.Kind = .look, subject: String = "Light",
                                   alternative: String? = nil) -> ShotPlanningDraftV1.Obligation {
        .init(id: id, kind: kind, subject: subject, requirement: "Requirement", required: alternative == nil, allowedSkipReason: alternative)
    }

    private static func reference(_ id: String) -> CanonicalArtifactReferenceV1 {
        .init(id: id, role: "fixture", path: id, sha256: String(repeating: "b", count: 64))
    }

    private static func resolution(_ shot: String, _ need: String, _ outcome: ShotPlanningPromotionV1.Resolution.Outcome) -> ShotPlanningPromotionV1.Resolution {
        .init(shotID: shot, obligationID: need, outcome: outcome, confirmationReceipt: reference("receipt"))
    }

    private static func draft(_ needs: [[ShotPlanningDraftV1.Obligation]]) -> ShotPlanningDraftV1 {
        .init(header: .init(projectID: "fixture", revision: 1, origin: .userRevision, inputs: []), storyboardRevision: 1,
              shots: needs.enumerated().map { index, obligations in
                  .init(shotID: "shot-\(index)", sourceMode: .generated,
                        camera: .init(framing: .init(scale: "wide", composition: "centered", cameraView: "front"), movement: .other), obligations: obligations)
              })
    }

    @Test func aCandidateIsNamedByItsViewThenItsRoleAndEqualNamesAreNumbered() {
        let names = ProductionReferenceNames(subjects: ["singer": "Mara", "dancer": "Ilka"], views: ["bible/side.png": "side"],
                                             files: ["design/stored.png": "Evening street.png"])
        let candidates = ProductionReferencePresentation.candidates([
            Self.asset("1", path: "bible/one.png", entity: "singer", view: "front"),
            Self.asset("2", path: "bible/side.png", entity: "singer"),
            Self.asset("3", path: "design/stored.png"),
            Self.asset("4", path: "bible/two.png", entity: "dancer", view: "front"),
            Self.asset("5", path: "bible/three.png", view: "left_wall"),
            Self.asset("6", path: "design/other.png"),
        ], kind: .look, names: names)
        #expect(candidates.map(\.name) == ["Front 1", "Side", "Look 1", "Front 2", "Left wall", "Look 2"])
        #expect(candidates.map(\.id) == ["1", "2", "3", "4", "5", "6"])
        // Help and VoiceOver tell the two fronts apart.
        #expect(candidates[0].details == ["Mara"])
        #expect(candidates[3].details == ["Ilka"])
        // The name a file arrived with is an addition, never the tile's name; a storage name appears nowhere.
        #expect(candidates[2].details == ["Evening street.png"])
        #expect(candidates[5].details.isEmpty)
    }

    @Test func footageWithoutAViewIsNamedByItsRole() {
        let videos = [Self.asset("1", path: "storyboard/source-media/a/source.mov", modality: .video),
                      Self.asset("2", path: "storyboard/source-media/b/source.mov", modality: .video)]
        #expect(ProductionReferencePresentation.candidates(videos, kind: .sourceFootage, names: .init()).map(\.name)
            == ["Original footage 1", "Original footage 2"])
        #expect(ProductionReferencePresentation.candidates([videos[0]], kind: .sourceFootage, names: .init()).map(\.name) == ["Original footage"])
    }

    @Test func aCardNamesTheBibleEntityInsteadOfItsID() {
        let names = ProductionReferenceNames(subjects: ["main-office": "Office"])
        #expect(ProductionReferencePresentation.title(shot: 2, obligation: Self.obligation("a", subject: "main_office"), names: names) == "Shot 2 · Office")
        #expect(ProductionReferencePresentation.title(shot: 1, obligation: Self.obligation("a", subject: "Soft side light"), names: names) == "Shot 1 · Soft side light")
        // An ID the Bible does not name reads as words.
        #expect(names.subject("back_door") == "Back door")
        #expect(names.subject("old-harbour") == "Old harbour")
    }

    @Test func namesComeFromTheProjectAndNeverShowAStoredFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("references-\(UUID().uuidString)")
        let source = root.appendingPathComponent("storyboard/source-media/one")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"originalFilename":"Rehearsal.mov"}"#.utf8).write(to: source.appendingPathComponent("selection.v1.json"))
        let bible = try Bible(project: "fixture", generated: "2026-12-25", generator: "fixture", characters: [
            Character(id: "singer", name: "Mara", visualPrompt: "A singer", sheets: ["front": "bible/front.png"])])
        try YAMLArtifactStore(dataRoot: root).save(bible, to: PipelineLayout.bibleFile)
        let known = String(repeating: "c", count: 64), unknown = String(repeating: "d", count: 64)
        let assets = [Self.asset("1", path: "bible/front.png"), Self.asset("2", path: "refs/\(known).png", sha256: known),
                      Self.asset("3", path: "refs/\(unknown).png", sha256: unknown),
                      Self.asset("4", path: "storyboard/source-media/one/source.mov", modality: .video)]
        let library = [ProductionReferenceNames.LibraryItem(url: URL(fileURLWithPath: "/media/\(known).png"), name: "Harbour.png")]
        let names = try ProductionReferenceNames.read(assets, library: library, dataRoot: root)
        #expect(names.subject("singer") == "Mara")
        #expect(assets.map { names.title($0, kind: .look) } == ["Front", "Look", "Look", "Look"])
        #expect(assets.map { names.files[$0.path] } == [nil, "Harbour.png", nil, "Rehearsal.mov"])
    }

    @Test func anEntityStateIsNamedAfterItsEntity() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("states-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bible"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bible = try Bible(project: "fixture", generated: "2026-12-25", generator: "fixture", characters: [
            Character(id: "singer", name: "Mara", visualPrompt: "A singer", sheets: ["front": "bible/front.png"])])
        try YAMLArtifactStore(dataRoot: root).save(bible, to: PipelineLayout.bibleFile)
        try JSONArtifactStore(dataRoot: root).save(BibleEntityStatesV1(project: "fixture", revision: 1, states: [
            .init(stateID: "singer", entityID: "singer", description: "Dry coat", condition: "dry"),
            .init(stateID: "singer_wet", entityID: "singer", description: "Soaked coat", condition: "soaked")]), to: PipelineLayout.bibleEntityStatesFile)
        let names = try ProductionReferenceNames.bible(dataRoot: root)
        #expect(names.subject("singer") == "Mara")
        #expect(names.subject("singer_wet") == "Mara, soaked")
    }

    @Test func onlyADifferenceFromTheRecordedStateNeedsAConfirmation() {
        let range = SourceFootageRangeV1(source: Self.reference("clip"), timebase: Self.timebase, startTicks: 48, durationTicks: 120)
        let other = SourceFootageRangeV1(source: Self.reference("clip"), timebase: Self.timebase, startTicks: 49, durationTicks: 120)
        let footage = Self.obligation("footage", kind: .sourceFootage), look = Self.obligation("look", alternative: "Use the text")
        let resolutions = [Self.resolution("shot", "footage", .asset(assetID: "clip", evidence: Self.reference("clip"))),
                           Self.resolution("shot", "look", .skipped(reason: "Use the text"))]
        func recorded(_ need: ShotPlanningDraftV1.Obligation, shot: String = "shot") -> ProductionReferenceChoice {
            .recorded(resolutions, ranges: ["shot": range], shotID: shot, obligation: need)
        }
        #expect(recorded(footage) == .asset(id: "clip", range: range))
        #expect(recorded(footage) != .asset(id: "clip", range: other))
        #expect(recorded(footage) != .asset(id: "clip", range: nil))
        #expect(recorded(look) == .alternative(reason: "Use the text"))
        #expect(recorded(look, shot: "another") == .open)
        // An image never carries the shot's footage range.
        let image = [Self.resolution("shot", "look", .asset(assetID: "image", evidence: Self.reference("image")))]
        #expect(ProductionReferenceChoice.recorded(image, ranges: ["shot": range], shotID: "shot", obligation: look) == .asset(id: "image", range: nil))
    }

    @Test func theHeaderCountsConfirmedAlternativesToo() {
        let draft = Self.draft([[Self.obligation("look", alternative: "Text"), Self.obligation("place")], [Self.obligation("look")]])
        let resolutions = [Self.resolution("shot-0", "look", .skipped(reason: "Text")),
                           Self.resolution("shot-1", "look", .asset(assetID: "a", evidence: Self.reference("a"))),
                           // Belongs to no planned requirement.
                           Self.resolution("shot-1", "place", .asset(assetID: "a", evidence: Self.reference("a")))]
        #expect(ProductionReferencePresentation.confirmed(draft, resolutions: resolutions) == "2 of 3 confirmed")
        #expect(ProductionReferencePresentation.confirmed(Self.draft([[]]), resolutions: []) == nil)
        let many = Self.draft(Array(repeating: [Self.obligation("look")], count: 50))
        #expect(ProductionReferencePresentation.confirmed(many, resolutions: []) == "0 of 50 confirmed")
    }

    @Test func videoShowsAStillOfItsRangeAndGeometryNoPicture() {
        let root = URL(fileURLWithPath: "/fixture")
        let range = ProductionInputRange(timebase: Self.timebase, startTicks: 48, durationTicks: 120)
        let candidates = ProductionReferencePresentation.candidates([Self.asset("v", path: "clip.mov", modality: .video),
            Self.asset("g", path: "scene.glb", modality: .geometry), Self.asset("i", path: "still.png")], kind: .look, names: .init())
        #expect(candidates[0].picture(root: root, range: range) == .picture(.init(root: root, path: "clip.mov", sha256: candidates[0].asset.sha256, range: range)))
        #expect(candidates[1].picture(root: root, range: nil) == .missing)
        #expect(candidates[2].picture(root: root, range: range) == .picture(.init(root: root, path: "still.png", sha256: candidates[2].asset.sha256)))
    }

    /// One shot of three seconds.
    private static let timing = StoryboardTimingV1(header: .init(projectID: "fixture", revision: 1, origin: .userRevision, inputs: []),
        timebase: timebase, mode: .generic, rangeDurationTicks: 72, shots: [
            .init(id: "shot", primaryStepID: "step", startTicks: 0, durationTicks: 72,
                  framing: .init(scale: "wide", composition: "centered", cameraView: "front"), moments: [])])

    @Test func aNewlySelectedVideoStartsWithItsOwnRange() throws {
        let first = Self.asset("first", path: "first.mov", modality: .video, duration: 10)
        let second = Self.asset("second", path: "second.mov", modality: .video, duration: 8)
        let saved = SourceFootageRangeV1(source: .init(id: "first", role: "core.production-asset", path: first.path, sha256: first.sha256),
            timebase: Self.timebase, startTicks: 48, durationTicks: 72)
        func entry(_ asset: AssetGraphNodeV1, _ mode: SourceMode) -> ProductionReferenceFootage {
            .init(for: asset, recorded: saved, shotID: "shot", sourceMode: mode, timing: Self.timing)
        }
        #expect(entry(first, .imported) == .init(start: "2", end: "5"))
        // Another video never inherits the recorded range.
        #expect(entry(second, .imported) == .init(start: "0", end: "3"))
        #expect(entry(second, .aiEnhanced) == .init(start: "0", end: "8"))
        // What a tile plays right after its first selection is valid without any typing.
        let range = try entry(second, .imported).range(in: second, shotID: "shot", sourceMode: .imported, timing: Self.timing)
        #expect(range.source.path == "second.mov" && range.startTicks == 0 && range.durationTicks == 72)
        #expect(try entry(first, .imported).range(in: first, shotID: "shot", sourceMode: .imported, timing: Self.timing) == saved)
    }

    @Test func aRangeOutsideTheVideoOrOfAnotherLengthIsRefused() {
        let video = Self.asset("video", path: "clip.mov", modality: .video, duration: 10)
        func accepted(_ start: String, _ end: String, _ mode: SourceMode) -> Bool {
            (try? ProductionReferenceFootage(start: start, end: end).range(in: video, shotID: "shot", sourceMode: mode, timing: Self.timing)) != nil
        }
        #expect(accepted("7", "10", .imported))
        #expect(!accepted("8", "11", .imported))
        #expect(!accepted("2", "4", .imported))
        #expect(accepted("2", "4", .aiEnhanced))
        #expect(!accepted("4", "4", .aiEnhanced))
        #expect(!accepted("", "3", .imported))
    }
}
