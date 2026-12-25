import AppKit
import ImageIO
import NexGenEngine
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import NexGenVideo

@Suite("Render Review places findings, names inputs and states the AI review's terms")
struct RenderReviewPresentationTests {
    private typealias Presentation = RenderReviewPresentation
    private let order = ["opening", "middle", "end"]

    private func reference(_ path: String, role: String = "fixture", sha256: String? = nil) -> CanonicalArtifactReferenceV1 {
        .init(id: "ref:" + path, role: role, path: path, sha256: sha256 ?? "hash:" + path)
    }

    private func finding(_ id: String, _ kind: RenderReviewV1.Finding.Kind, shots: [String], accepted: Bool = false) -> RenderReviewV1.Finding {
        .init(id: id, kind: kind, category: .camera, shotIDs: shots, message: id, evidence: [],
            acceptance: accepted ? reference("acceptance.json") : nil, acceptanceReason: accepted ? "Intended" : nil)
    }

    private func shot(source: String? = nil, range: (Int64, Int64)? = nil, evidence: [CanonicalArtifactReferenceV1] = [],
                      conditioning: [CanonicalArtifactReferenceV1] = []) -> PipelineRenderReviewWriter.CapturedShot {
        .init(shotID: "opening", sourceMode: source == nil ? .generated : .imported, compiledPrompt: nil, modelID: nil,
            sourceInput: source.map { reference($0) },
            sourceInputRange: range.map { .init(timebase: .init(ticksPerSecond: 24, fpsNumerator: 24), startTicks: $0.0, durationTicks: $0.1) },
            review: .init(shotID: "opening", evidence: evidence, conditioning: conditioning))
    }

    @Test func redIsExactlyWhatKeepsTheReviewFromBeingApproved() {
        func weight(_ kind: RenderReviewV1.Finding.Kind, accepted: Bool = false, origin: Presentation.Row.Origin = .recorded) -> Presentation.Row.Weight {
            Presentation.Row(finding: finding("f", kind, shots: ["opening"], accepted: accepted), origin: origin).weight
        }
        #expect(weight(.structuralError) == .blocking)
        #expect(weight(.unresolved) == .blocking)
        #expect(weight(.semanticConcern) == .blocking)
        #expect(weight(.semanticConcern, accepted: true) == .accepted)
        #expect(weight(.creativeAdvice) == .note)
        #expect(weight(.information) == .note)
        #expect(weight(.unresolved, origin: .unsaved) == .blocking)
        #expect(weight(.unresolved, origin: .earlier) == .note)
    }

    @Test func onlyOpenConcernsAndSuggestionsOfTheCurrentReviewCanBeKept() {
        func canKeep(_ kind: RenderReviewV1.Finding.Kind, accepted: Bool = false, origin: Presentation.Row.Origin = .recorded) -> Bool {
            Presentation.Row(finding: finding("f", kind, shots: ["opening"], accepted: accepted), origin: origin).canKeep
        }
        #expect(canKeep(.semanticConcern) && canKeep(.creativeAdvice))
        #expect(!canKeep(.structuralError) && !canKeep(.unresolved) && !canKeep(.information))
        #expect(!canKeep(.semanticConcern, accepted: true))
        #expect(!canKeep(.semanticConcern, origin: .earlier) && !canKeep(.semanticConcern, origin: .unsaved))
    }

    @Test func aFindingSitsInItsFirstShotAndMarksTheOthers() {
        let rows = [finding("later", .unresolved, shots: ["end", "middle"]), finding("advice", .creativeAdvice, shots: ["opening", "end"]),
                    finding("gone", .unresolved, shots: ["removed-shot"])].map { Presentation.Row(finding: $0, origin: .recorded) }
        let cards = Presentation.cards(rows, order: order)
        #expect(cards["middle"]?.map(\.finding.id) == ["later"])
        #expect(cards["opening"]?.map(\.finding.id) == ["advice"])
        #expect(cards["end"] == nil)
        #expect(cards[String?.none]?.map(\.finding.id) == ["gone"], "A finding without a shot in this plan must stay visible.")
        #expect(Presentation.elsewhere("end", rows: rows, order: order) == .init(blocking: true, shotNumbers: [2]))
        #expect(Presentation.elsewhere("middle", rows: rows, order: order) == nil)
        #expect(Presentation.elsewhere("end", rows: [rows[1]], order: order) == .init(blocking: false, shotNumbers: [1]))
        #expect(Presentation.shots(of: rows[0].finding, order: order) == "Shot 2, Shot 3")
    }

    @Test func inputsCarryTheirSubjectOrTheirRoleAndNeverRepeat() {
        let anchors = ["a.png", "b.png", "c.png"].map { reference($0, role: "core.reference-anchor") }
        let start = reference("start.png", role: "core.first-frame")
        let board = reference("board.png")
        let inputs = Presentation.inputs(of: shot(evidence: [board, start, reference("proof.json")], conditioning: [start] + anchors + [anchors[0]]),
            animatedStill: false, names: ["hash:b.png": "Fixture subject"])
        #expect(inputs.used.map(\.title) == ["Start frame", "Reference image", "Fixture subject", "Reference image 2"])
        #expect(inputs.planning.map(\.reference.path) == ["board.png"])
    }

    @Test func originalFootageShowsItsSelectedRangeAndAStillItsPicture() {
        let footage = Presentation.inputs(of: shot(source: "clip.mov", range: (288, 120)), animatedStill: false, names: [:])
        #expect(footage.used.map(\.title) == ["Original footage"])
        #expect(footage.used.first?.detail == "0:12 · 5 s")
        #expect(footage.used.first.map { VideoStill.Request($0, dataRoot: URL(fileURLWithPath: "/fixture")) }?.startValue == 288)
        #expect(footage.used.first.map { VideoStill.Request($0, dataRoot: URL(fileURLWithPath: "/fixture")) }?.endValue == 408)
        let picture = reference("frames/start.png", role: "host.render-review-input"), board = reference("board.png")
        let still = shot(evidence: [board, picture])
        #expect(Presentation.inputs(of: still, animatedStill: true, names: [:]).used.map(\.reference.path) == ["frames/start.png"])
        #expect(Presentation.inputs(of: still, animatedStill: false, names: [:]).used.isEmpty)
    }

    @Test func aNameNeedsAnApprovedFileOfAKnownSubject() throws {
        func asset(_ id: String, entity: String?, approval: AssetApprovalStateV1 = .approved, sha256: String) -> AssetGraphNodeV1 {
            .init(id: id, version: 1, path: id + ".png", sha256: sha256, modality: .image, entityID: entity, approval: approval,
                provenance: .init(kindID: "fixture", recordedAt: "fixture"), allowedUseIDs: [])
        }
        let bible = try Bible(project: "p", generated: "t", generator: "g", characters: [
            .init(id: "one", name: "First subject", visualPrompt: "fixture"), .init(id: "two", name: "Second subject", visualPrompt: "fixture")])
        let names = Presentation.names(assets: [
            asset("approved", entity: "one", sha256: "s1"), asset("unknown", entity: "gone", sha256: "s2"),
            asset("style", entity: nil, sha256: "s3"), asset("draft", entity: "one", approval: .pending, sha256: "s4"),
            asset("shared-a", entity: "one", sha256: "s5"), asset("shared-b", entity: "two", sha256: "s5")], bible: bible)
        #expect(names == ["s1": "First subject"])
    }

    @Test func aPredecessorIsNotMadeUntilASelectionExistsAndABrokenOneIsAProblem() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let recipe = RenderReviewV1.PredecessorRecipe(strategy: .frameContinuation, predecessorShotID: "middle")
        #expect(Presentation.predecessor(recipe, dataRoot: root) == .notMade)
        let url = root.appendingPathComponent(PipelineProductionRenderWriter.selectionPath("middle"))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: url)
        #expect(Presentation.predecessor(recipe, dataRoot: root) == .unavailable)
        #expect(Presentation.title(.frameContinuation, shotNumber: 2) == "End frame of Shot 2")
        #expect(Presentation.title(.nativeExtension, shotNumber: 2) == "Video of Shot 2")
    }

    @Test func progressNamesThePageBeingReadAndThenTheRunnersStage() {
        #expect(Presentation.progress(completedPages: 2, pageCount: 12, stage: "Review page 3 of 12") == "Page 3 of 12")
        #expect(Presentation.progress(completedPages: 12, pageCount: 12, stage: "Synthesize review findings") == "Synthesize review findings")
        #expect(Presentation.progress(completedPages: 0, pageCount: nil, stage: "Review recorded") == "Review recorded")
    }

    @Test func theProposalNamesOpenPagesCoverageAndBilling() {
        func proposal(remaining: Int, backend: AgentBackend) -> PipelineRenderReviewRun.Proposal {
            .init(manifestID: "m", pageCount: 12, remainingPages: remaining, maximumSynthesisContexts: 2, estimatedInputTokens: 10,
                backend: backend.displayName, modelID: nil, costDescription: "fixture", isResume: remaining < 12)
        }
        #expect(Presentation.pages(proposal(remaining: 12, backend: .claudeCode)) == "12 pages to review")
        #expect(Presentation.pages(proposal(remaining: 5, backend: .claudeCode)) == "5 of 12 pages left")
        #expect(Presentation.summary(proposal(remaining: 5, backend: .claudeCode)) == "The summary covers all 12 pages")
        #expect(Presentation.billing(proposal(remaining: 5, backend: .claudeCode)) == "Claude plan · price unknown")
        #expect(Presentation.billing(proposal(remaining: 5, backend: .anthropicAPI)) == "Anthropic API key · price unknown")
    }
}

@Suite("Input tiles decode the recorded picture and range", .serialized)
@MainActor
struct RenderReviewInputPictureTests {
    private func png(_ color: CGColor, width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func aPictureIsReadFromItsExactBytesAndNeverFromAnEarlierDecode() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("input.png")
        try png(CGColor(red: 1, green: 0, blue: 0, alpha: 1), width: 90, height: 160).write(to: url)
        let portrait = VideoStill.Request(dataRoot: root, path: "input.png", sha256: try FileDigest.sha256(of: url))
        let loaded = try await VideoStill.load(portrait)
        #expect(loaded.image.width == 90 && loaded.image.height == 160)
        #expect(try await VideoStill.load(portrait).decodeSeconds == 0)
        try png(CGColor(red: 0, green: 0, blue: 1, alpha: 1), width: 1920, height: 480).write(to: url)
        await #expect(throws: (any Error).self) { _ = try await VideoStill.load(portrait) }
        let wide = try await VideoStill.load(.init(dataRoot: root, path: "input.png", sha256: try FileDigest.sha256(of: url)))
        #expect(wide.image.width == VideoStill.maximumPixelSize && wide.image.height == VideoStill.maximumPixelSize / 4)
        try Data("not a picture".utf8).write(to: url)
        let unreadable = VideoStill.Request(dataRoot: root, path: "input.png", sha256: try FileDigest.sha256(of: url))
        await #expect(throws: (any Error).self) { _ = try await VideoStill.load(unreadable) }
    }

    @Test func aRangeBeyondTheVideoIsRefusedAlsoWhenItsPictureIsCached() async throws {
        let url = try await FixtureVideo.write(scenes: [.init(rgb: (255, 0, 0), seconds: 2)], fps: 10, size: 160)
        defer { try? FileManager.default.removeItem(at: url) }
        func request(end: Int64) throws -> VideoStill.Request {
            .init(dataRoot: url.deletingLastPathComponent(), path: url.lastPathComponent, sha256: try FileDigest.sha256(of: url),
                startValue: 10, startTimescale: 10, endValue: end)
        }
        _ = try await VideoStill.load(request(end: 20))
        await #expect(throws: (any Error).self) { _ = try await VideoStill.load(request(end: 30)) }
    }
}

@Suite("Render Review rows stay one line", .serialized)
@MainActor
struct RenderReviewLayoutTests {
    private func size(_ view: some View, scale: Double, width: CGFloat?) -> CGSize {
        let host = NSHostingView(rootView: view.interfaceFont(size: AppTheme.Typography.ui).frame(width: width).environment(\.interfaceScale, scale))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    private func row(_ message: String) -> some View {
        RenderReviewFindingRow(row: .init(finding: .init(id: "f", kind: .semanticConcern, category: .geographyAndScreenDirection,
            shotIDs: [], message: message, evidence: []), origin: .recorded), shots: "", writable: true, keep: {}, remove: {})
    }

    @Test func aLongFindingKeepsTheHeightOfAShortOne() {
        for scale in [AppTheme.Typography.standardScale, AppTheme.Typography.largestScale] {
            let width = CGFloat(560)
            let short = size(row("Short"), scale: scale, width: width)
            let long = size(row(String(repeating: "The prop changes hands between these shots.\n", count: 12)), scale: scale, width: width)
            #expect(short.height > 0)
            #expect(abs(long.height - short.height) <= AppTheme.BorderWidth.thin)
        }
    }

    @Test func aTileKeepsItsSheetSizeForEveryPictureAndName() throws {
        let context = try #require(CGContext(data: nil, width: 540, height: 960, bitsPerComponent: 8, bytesPerRow: 540 * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let portrait = try #require(context.makeImage())
        for scale in [AppTheme.Typography.standardScale, AppTheme.Typography.largestScale] {
            let tile = AppTheme.ComponentSize.sheetTileMinWidth * scale
            let plain = size(RenderReviewTileFace(title: "Image", picture: .missing), scale: scale, width: nil)
            let long = size(RenderReviewTileFace(title: String(repeating: "Long subject name ", count: 10), picture: .image(portrait)), scale: scale, width: nil)
            #expect(abs(plain.width - tile) <= AppTheme.BorderWidth.thin)
            #expect(abs(long.height - plain.height) <= AppTheme.BorderWidth.thin)
            #expect(long.width <= tile * 2 + AppTheme.BorderWidth.thin)
        }
    }
}
