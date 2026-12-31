import AppKit
import Foundation
import ImageIO
import NexGenEngine
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import NexGenVideo

@MainActor
@Suite("Shot List: pictures, order, song sections and one-line tiles", .serialized)
struct ProductionShotListTests {
    private static let timebase = RationalTimebaseV1(ticksPerSecond: 24, fpsNumerator: 24)
    private static let hash = String(repeating: "a", count: 64)

    private static func reference(_ id: String) -> CanonicalArtifactReferenceV1 {
        .init(id: id, role: "fixture", path: "media/\(id).mov", sha256: hash)
    }

    /// Shots of five seconds each; every third one is imported footage that starts two seconds into its source.
    private static func projection(_ count: Int) -> ProductionPlanProjectionV1 {
        let shots = (0..<count).map { index in
            ExecutionShotV1(id: "shot-\(index)", sourceMode: index % 3 == 2 ? .imported : .generated,
                sourceAssetID: index % 3 == 2 ? "source" : nil, startState: .init(summary: "Start"), endState: .init(summary: "End"),
                primaryAction: "Action", camera: .init(movementID: "core.static", framingID: "wide"), renderability: .green)
        }
        return ProductionPlanProjectionV1(header: .init(projectID: "fixture", revision: 1, origin: .userRevision, inputs: []),
            timebase: timebase, mode: .generic,
            executionPlan: .init(id: "fixture", projectID: "fixture", creativeContext: reference("context"), shots: shots),
            timings: (0..<count).map { .init(shotID: "shot-\($0)", startTicks: Int64($0 * 120), durationTicks: 120, sourceInTicks: $0 % 3 == 2 ? 48 : 0) },
            sourceBindings: [reference("source")], draftReference: reference("draft"), storyboardReference: reference("board"))
    }

    private static func board(_ count: Int) -> StoryboardTimingV1 {
        .init(header: .init(projectID: "fixture", revision: 1, origin: .userRevision, inputs: []), timebase: timebase, mode: .generic,
              rangeDurationTicks: Int64(count * 120), shots: [])
    }

    private static func tiles(_ count: Int, source: ExecutionSourceModeV1? = nil) -> [ProductionShotTile] {
        ProductionPlanPresentation.tiles(projection(count), board: board(count), problems: ["shot-1"], pictures: [:], source: source)
    }

    private static let song = StoryboardBoardSong(duration: 22, sections: [
        .init(index: 0, start: 0, end: 9, label: "Intro", source: nil),
        .init(index: 1, start: 9, end: 16, label: "Verse 1", source: nil),
    ], waveform: nil)

    @Test func aTileNamesTheShotItsStartAndItsLength() throws {
        let tile = try #require(Self.tiles(3).last)
        #expect(tile.title == "Shot 3")
        #expect(tile.time == "0:10 · 5 s")
        #expect(Self.tiles(3).map(\.hasProblem) == [false, true, false])
    }

    @Test func aFilterKeepsFilmOrderAndShotNumbers() {
        #expect(Self.tiles(50).map(\.number) == Array(1...50))
        let imported = Self.tiles(8, source: .imported)
        #expect(imported.map(\.title) == ["Shot 3", "Shot 6"])
        #expect(Self.tiles(2, source: .imported).isEmpty)
    }

    @Test func shotsAreGroupedByTheSectionTheyStartInWithoutChangingTheirOrder() {
        let tiles = Self.tiles(6)
        let groups = ProductionPlanPresentation.groups(tiles, song: Self.song)
        // Starts: 0, 5 | 10, 15 | 20 lies after the last section, 25 after the song.
        #expect(groups.map { $0.section?.label } == ["Intro", "Verse 1", nil])
        #expect(groups.map { $0.tiles.map(\.number) } == [[1, 2], [3, 4], [5, 6]])
        #expect(groups.flatMap(\.tiles) == tiles)
        #expect(ProductionPlanPresentation.groups(tiles, song: nil).map(\.tiles) == [tiles])
        #expect(ProductionPlanPresentation.groups([], song: Self.song).isEmpty)
    }

    @Test func theApprovedFrameWinsThenTheSketchThenTheFootage() {
        let root = URL(fileURLWithPath: "/fixture")
        let frame = ProductionPicture(root: root, path: "frame.png", sha256: "f"), sketch = ProductionPicture(root: root, path: "sketch.png", sha256: "s")
        let footage = ProductionPicture(root: root, path: "clip.mov", sha256: "v")
        typealias Picture = ProductionShotPicture
        #expect(Picture.resolve(frame: frame, sketch: sketch, sketchProblem: nil, footage: footage) == .frame(frame))
        #expect(Picture.resolve(frame: nil, sketch: sketch, sketchProblem: nil, footage: footage) == .sketch(sketch))
        #expect(Picture.resolve(frame: nil, sketch: nil, sketchProblem: nil, footage: footage) == .footage(footage))
        #expect(Picture.resolve(frame: nil, sketch: nil, sketchProblem: nil, footage: nil) == .missing)
        // A sketch that no longer matches is never shown, and the footage does not hide the problem.
        #expect(Picture.resolve(frame: nil, sketch: sketch, sketchProblem: "Changed", footage: footage) == .unavailable("Changed"))
        #expect(Picture.unavailable("Changed").content == .unavailable)
    }

    @Test func footageStartsWhereThePlanSelectedIt() throws {
        let projection = Self.projection(3)
        let range = try #require(ProductionPlanPresentation.footage(projection.shots[2], projection: projection, dataRoot: URL(fileURLWithPath: "/fixture"))?.range)
        #expect(range == .init(timebase: Self.timebase, startTicks: 48, durationTicks: 120))
        #expect(ProductionPlanPresentation.footageRange(projection.shots[0], projection: projection) == nil)
    }

    @Test func theInspectorNamesFootagePeopleAndProviderWithoutIDs() {
        #expect(ProductionPlanPresentation.footageName(Self.projection(3).shots[2], projection: Self.projection(3)) == "Original footage")
        #expect(ProductionPlanPresentation.footageName(Self.projection(3).shots[0], projection: Self.projection(3)) == nil)
        func shot(_ id: String, source: String) -> ExecutionShotV1 {
            .init(id: id, sourceMode: .imported, sourceAssetID: source, startState: .init(summary: "Start"), endState: .init(summary: "End"),
                  primaryAction: "Action", camera: .init(movementID: "core.static"),
                  blocking: [.init(entityID: "singer_1", relation: "left of the door", performance: "waits")], renderability: .green)
        }
        let shots = [shot("a", source: "one"), shot("b", source: "two"), shot("c", source: "one")]
        let plan = ProductionPlanProjectionV1(header: .init(projectID: "fixture", revision: 1, origin: .userRevision, inputs: []),
            timebase: Self.timebase, mode: .generic,
            executionPlan: .init(id: "fixture", projectID: "fixture", creativeContext: Self.reference("context"), shots: shots), timings: [],
            sourceBindings: [Self.reference("one"), Self.reference("two")], draftReference: Self.reference("draft"),
            storyboardReference: Self.reference("board"))
        #expect(shots.map { ProductionPlanPresentation.footageName($0, projection: plan) }
            == ["Original footage 1", "Original footage 2", "Original footage 1"])
        #expect(ProductionPlanPresentation.blocking(shots[0], names: .init(subjects: ["singer_1": "Mara"])) == "Mara: left of the door: waits")
        #expect(ProductionPlanPresentation.provider("fal") == "fal.ai")
        #expect(ProductionPlanPresentation.provider("internal-provider") == "Unknown")
    }

    @Test func theCameraReadsAsWords() {
        #expect(ProductionPlanPresentation.camera(.init(movementID: "dolly_in", movementDetail: "slow push in", framingID: "wide")) == "Wide, slow push in")
        #expect(ProductionPlanPresentation.camera(.init(movementID: "core.dolly_in", framingID: "close_up")) == "Close up, dolly in")
    }

    @Test func aRealPlanShowsEachShotsFirstSketch() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeImportedAssembly(presentation: .editorSession)
        defer { context.document.close() }
        let snapshot = try #require(try ProductionPlanPresentation.load(dataRoot: context.dataRoot))
        let pictures = ProductionPlanPresentation.pictures(snapshot, framesApproved: false, dataRoot: context.dataRoot)
        #expect(!snapshot.projection.shots.isEmpty)
        for shot in snapshot.projection.shots {
            let planned = try #require(snapshot.storyboard.timing.shots.first { $0.id == shot.id }?.moments.first?.asset?.image)
            guard case .sketch(let picture)? = pictures[shot.id] else { Issue.record("No sketch for \(shot.id)"); continue }
            #expect(picture.sha256 == planned.sha256)
            _ = try await ProductionPictureLoader.load(picture, maxPixels: ProductionPictureLoader.tilePixels)
        }
        // Shot Planning shows the same sketches before a Shot List exists.
        let planning = ProductionPlanPresentation.storyboardPictures(snapshot.storyboard, dataRoot: context.dataRoot)
        #expect(planning == pictures)
    }

    private static func choose(_ momentID: String, shotID: String, index: Int,
                               in context: ProductionPlanningAcceptanceFixture.Context) async throws -> StoryboardBundleSnapshot {
        let board = try PlanningWriterIO.storyboard(dataRoot: context.dataRoot, requireVisuals: false)
        let image = FileManager.default.temporaryDirectory.appendingPathComponent("Sketch-\(UUID().uuidString).png")
        try ProductionPlanningAcceptanceFixture.imageBytes(index: index).write(to: image)
        defer { try? FileManager.default.removeItem(at: image) }
        return try await PipelineStoryboardEditor.attachImage(from: image, shotID: shotID, momentID: momentID,
            expectedFingerprint: board.fingerprint, editor: context.editor)
    }

    @Test func aShotWithSeveralMomentsShowsTheSketchOfItsFirst() async throws {
        typealias Fixture = ProductionPlanningAcceptanceFixture
        let context = try await Fixture.makeScript(presentation: .editorSession)
        defer { context.document.close() }
        try await Fixture.approve("script", in: context)
        let shot = try #require(try await Fixture.writeStoryboard(in: context, momentsPerShot: 2).timing.shots.first)
        #expect(shot.moments.map(\.id) == ["moment-1", "moment-1-2"])
        _ = try await Self.choose("moment-1-2", shotID: shot.id, index: 1, in: context)
        let board = try await Self.choose("moment-1", shotID: shot.id, index: 0, in: context)
        let moments = try #require(board.timing.shots.first).moments
        let first = try #require(moments[0].asset?.image), second = try #require(moments[1].asset?.image)
        #expect(first.sha256 != second.sha256)
        guard case .sketch(let picture)? = ProductionPlanPresentation.storyboardPictures(board, dataRoot: context.dataRoot)[shot.id] else {
            Issue.record("No sketch"); return
        }
        #expect(picture.sha256 == first.sha256)
    }

    @Test func aLaterSketchReplacesTheStoryboardsOwnAndDamageMarksOnlyItsShot() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makePromotion(presentation: .editorSession)
        defer { context.document.close() }
        let root = context.dataRoot
        func pictures(_ snapshot: ProductionPlanPresentation.Snapshot) -> [String: ProductionShotPicture] {
            ProductionPlanPresentation.pictures(snapshot, framesApproved: false, dataRoot: root)
        }
        let planned = try #require(try ProductionPlanPresentation.load(dataRoot: root))
        #expect(!planned.needsRepair)
        let shots = planned.storyboard.timing.shots
        try #require(shots.count == 2)
        let own = try #require(shots[0].moments.first?.asset?.image)
        let assigned = try #require(try await Self.choose("moment-1", shotID: shots[0].id, index: 1, in: context)
            .timing.shots[0].moments.first?.asset?.image)
        #expect(assigned.sha256 != own.sha256)
        let current = try #require(try ProductionPlanPresentation.load(dataRoot: root))
        guard case .sketch(let later)? = pictures(current)[shots[0].id] else { Issue.record("No sketch"); return }
        #expect(later.sha256 == assigned.sha256)

        // The other shot's sketch proof changes on disk: the list stays, only that shot is marked, and strict reads still refuse the plan.
        let damaged = try #require(shots[1].moments.first?.asset?.proof)
        let original = try Data(contentsOf: root.appendingPathComponent(damaged.path))
        try Data("changed".utf8).write(to: root.appendingPathComponent(damaged.path))
        let marked = try #require(try ProductionPlanPresentation.load(dataRoot: root))
        #expect(marked.needsRepair)
        #expect(marked.inventory.shots.filter { !$0.problems.isEmpty }.map(\.shotID) == [shots[1].id])
        let shown = pictures(marked)
        #expect(shown[shots[0].id] == .sketch(later))
        #expect(shown[shots[1].id]?.content == .unavailable)
        #expect(throws: (any Error).self) { try PipelineProductionPlanReadStore.inventory(dataRoot: root) }
        try original.write(to: root.appendingPathComponent(damaged.path))

        // Saved inputs of one shot are its own problem, the Bible is everybody's.
        let inputs = root.appendingPathComponent(ShotPlanningPromotionV1.inputTemplatePath(shotID: shots[0].id,
            revision: planned.projection.header.revision))
        let template = try Data(contentsOf: inputs)
        try Data("{}".utf8).write(to: inputs)
        #expect(try ProductionPlanPresentation.load(dataRoot: root)?.inventory.shots.filter { !$0.problems.isEmpty }.map(\.shotID) == [shots[0].id])
        try template.write(to: inputs)
        try FileManager.default.removeItem(at: root.appendingPathComponent(PipelineLayout.bibleFile))
        #expect(throws: (any Error).self) { try ProductionPlanPresentation.load(dataRoot: root) }
    }

    @Test func aMissingPlannedAssetMarksItsShotsAndKeepsTheShotList() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makePromotion(withLookObligation: true, presentation: .editorSession)
        defer { context.document.close() }
        typealias Store = PipelineShotPlanningPromotionStore
        let root = context.dataRoot
        let planned = try #require(try ProductionPlanPresentation.load(dataRoot: root))
        let draft = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: root, storyboard: planned.storyboard)
        let whole = try Store.shownPromotion(projection: planned.projection, draft: draft, dataRoot: root)
        #expect(whole.staleShotIDs.isEmpty)
        let shotIDs = planned.projection.shots.map(\.id)
        let assetID = try #require(try Store.plannedDemands(for: shotIDs[0], promotion: whole.promotion, dataRoot: root).demands.first).assetID
        let asset = try #require(try Store.plannedGraph(promotion: whole.promotion, dataRoot: root).assets.first { $0.id == assetID })
        let users = try shotIDs.filter { id in
            try Store.plannedDemands(for: id, promotion: whole.promotion, dataRoot: root).demands.contains { $0.assetID == assetID }
        }
        try FileManager.default.removeItem(at: root.appendingPathComponent(asset.path))

        let shown = try Store.shownPromotion(projection: planned.projection, draft: draft, dataRoot: root)
        #expect(shown.staleShotIDs == Set(users))
        // Writing and approving still need every file.
        #expect(throws: (any Error).self) { try Store.plannedGraph(promotion: whole.promotion, dataRoot: root) }
    }

    @Test func importedFootageHasASourceLengthInsteadOfAGeneratedOne() {
        #expect(ProductionPlanPresentation.nativeLengthLabel(.imported) == "Source length")
        #expect(ProductionPlanPresentation.nativeLengthLabel(.aiEnhanced) == "Generated duration")
    }

    @Test func onlyAFrameOrSketchOpensInTheImageViewer() throws {
        let home = URL(fileURLWithPath: "/fixture"), root = home.appendingPathComponent("data")
        let still = ProductionPicture(root: root, path: "sketch.png", sha256: "s")
        let image = try #require(ProductionShotPicture.sketch(still).viewerImage(shotID: "shot", number: 3, home: home))
        #expect(image.title == "Shot 3 · Sketch")
        #expect(image.path == "sketch.png" && image.sha256 == "s" && image.root == root && image.home == home)
        #expect(ProductionShotPicture.footage(.init(root: root, path: "clip.mov", sha256: "c")).viewerImage(shotID: "shot", number: 3, home: home) == nil)
        #expect(ProductionShotPicture.missing.viewerImage(shotID: "shot", number: 3, home: home) == nil)
    }

    @Test func aShotPictureSaysWhyItCannotBeShown() {
        #expect(ProductionShotPicture.missing.description(number: 2, shown: .missing) == "Shot 2, No picture yet")
        #expect(ProductionShotPicture.unavailable("Replace this sketch.").description(number: 2, shown: .unavailable)
            == "Shot 2, Picture cannot be shown, Replace this sketch.")
    }

    @Test func theMusicPlanReadsInMinutesAndSeconds() {
        #expect(MusicvideoProductionReviewView.sectionRange(12.196, 63.902) == "0:12–1:04")
        #expect(MusicvideoProductionReviewView.excerpt(0.5, 62) == "0:00.50–1:02")
        #expect(ProductionPlanPresentation.exactDuration(1.04) == "1.04 s")
        #expect(ProductionPlanPresentation.exactDuration(4) == "4 s")
    }

    // MARK: - Decoded pictures

    private struct Folder {
        let root: URL
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("shot-list-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        func write(_ data: Data, _ name: String) throws -> ProductionPicture {
            try data.write(to: root.appendingPathComponent(name), options: .atomic)
            return .init(root: root, path: name, sha256: FileDigest.sha256(of: data))
        }
        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    private static func image(_ rgb: (CGFloat, CGFloat, CGFloat), width: Int = 64, height: Int = 36) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    private static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// The channel that dominates the decoded picture.
    private static func dominant(_ image: CGImage) throws -> String {
        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn = pixel.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        #expect(drawn)
        let strongest = try #require(pixel[0..<3].max())
        let channel = try #require(pixel[0..<3].firstIndex(of: strongest))
        return ["red", "green", "blue"][channel]
    }

    @Test func theDecodedPictureComesFromExactlyTheRecordedBytes() async throws {
        let folder = try Folder(); defer { folder.remove() }
        let red = try folder.write(Self.png(Self.image((1, 0, 0))), "a.png"), blue = try folder.write(Self.png(Self.image((0, 0, 1))), "b.png")
        let first = try await ProductionPictureLoader.load(red, maxPixels: 640)
        #expect(try Self.dominant(first.image) == "red")
        #expect(first.decodeSeconds > 0)
        let second = try await ProductionPictureLoader.load(blue, maxPixels: 640)
        #expect(try Self.dominant(second.image) == "blue")
        // The wrong picture under the right name is refused.
        let wrong = ProductionPicture(root: folder.root, path: "b.png", sha256: red.sha256)
        await #expect(throws: (any Error).self) { _ = try await ProductionPictureLoader.load(wrong, maxPixels: 640) }
        // A cached picture is not shown once its file has changed.
        let cached = try await ProductionPictureLoader.load(red, maxPixels: 640)
        #expect(cached.decodeSeconds == 0)
        _ = try folder.write(Self.png(Self.image((0, 1, 0))), "a.png")
        await #expect(throws: (any Error).self) { _ = try await ProductionPictureLoader.load(red, maxPixels: 640) }
    }

    @Test func aFileThatIsNoPictureFails() async throws {
        let folder = try Folder(); defer { folder.remove() }
        let broken = try folder.write(Data("not an image".utf8), "broken.png")
        await #expect(throws: (any Error).self) { _ = try await ProductionPictureLoader.load(broken, maxPixels: 640) }
        let video = try folder.write(Data("not a video".utf8), "broken.mov")
        await #expect(throws: (any Error).self) { _ = try await ProductionPictureLoader.load(video, maxPixels: 640) }
    }

    @Test func aStillShowsTheExactStartOfItsRange() async throws {
        let folder = try Folder(); defer { folder.remove() }
        let source = try await FixtureVideo.write(scenes: [.init(rgb: (255, 0, 0), seconds: 2), .init(rgb: (0, 255, 0), seconds: 2),
                                                           .init(rgb: (0, 0, 255), seconds: 2)])
        defer { try? FileManager.default.removeItem(at: source) }
        var picture = try folder.write(Data(contentsOf: source), "clip.mp4")
        for (start, color) in [(Int64(47), "red"), (48, "green"), (96, "blue")] {
            picture.range = .init(timebase: Self.timebase, startTicks: start, durationTicks: 24)
            let still = try await ProductionPictureLoader.load(picture, maxPixels: 640)
            #expect(try Self.dominant(still.image) == color, "start \(start)")
        }
        picture.range = .init(timebase: Self.timebase, startTicks: 240, durationTicks: 24)
        await #expect(throws: (any Error).self) { _ = try await ProductionPictureLoader.load(picture, maxPixels: 640) }
    }

    @Test func aRequiredLengthNeverShowsLowerThanItIs() {
        #expect(ProductionPlanPresentation.minimumDuration(1.004) == "1.01 s")
        #expect(ProductionPlanPresentation.minimumDuration(2) == "2 s")
        #expect(ProductionPlanPresentation.minimumDuration(4.1) == "4.1 s")
    }

    @Test func anUnknownModelNeverShowsItsIdentifier() {
        func name(_ displayName: String, loaded: Bool) -> String? {
            ProductionPlanPresentation.modelName("vendor/model-1", displayName: displayName, catalogLoaded: loaded)
        }
        #expect(name("Model One", loaded: true) == "Model One")
        #expect(name("vendor/model-1", loaded: true) == "Model no longer available")
        #expect(name("vendor/model-1", loaded: false) == nil)
    }

    @Test func helpAndVoiceOverNameThePictureAndTheConsequence() throws {
        var tile = ProductionShotTile(id: "shot", number: 3, sourceMode: .generated, time: "0:07 · 5 s", songSeconds: nil,
            picture: .sketch(.init(root: URL(fileURLWithPath: "/fixture"), path: "sketch.png", sha256: "s")))
        #expect(tile.description(.loading) == ["Sketch"])
        #expect(tile.description(.unavailable) == ["Picture cannot be shown"])
        tile.hasProblem = true
        #expect(tile.description(.loading) == ["Sketch", ProductionPlanPresentation.problemConsequence])
    }
}
