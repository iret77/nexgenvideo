import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import NexGenEngine

@Suite("Production frame images")
struct ProductionFrameImageAuditV1Tests {
    private func findings(_ width: Int, _ height: Int, aspect: AspectRatio = .landscape16x9, other: String? = nil,
                          model: String? = nil) throws -> [Finding] {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("frame-images-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("frames/shot-1/start.png")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))
        let brief = try Brief(project: "p", generated: "t", mission: .demo, targetPlatform: "web", aspectRatio: aspect, aspectRatioOther: other,
            projectMode: "beat", conceptType: .abstract, visualMedium: .liveActionRealistic, figures: .none, lyricsIntegration: .ignored)
        let manifest = FramesManifest(project: "p", generated: "t", shots: [ShotFrames(shotId: "shot-1", keyframeStrategy: "start",
            frames: [FrameEntry(role: "start", path: "frames/shot-1/start.png")])])
        return try ProductionFrameImageAuditV1(brief: brief, modelIdentityByShotID: model.map { ["shot-1": $0] } ?? [:])
            .findings(manifest, dataRoot: root)
    }

    @Test("a frame must have the picture format of the Brief")
    func ratio() throws {
        let square = try findings(1200, 1200)
        #expect(square.map(\.code) == ["FRAME_RATIO_MISMATCH"])
        #expect(square.first?.level == .error && square.first?.shotId == "shot-1")
        #expect(try findings(1920, 1080).isEmpty)
        #expect(try findings(1376, 768).isEmpty)
        #expect(try findings(1080, 1920, aspect: .vertical9x16).isEmpty)
        for other in ["2:1", "2.39:1"] {
            #expect(try findings(1024, 1024, aspect: .other, other: other).map(\.code) == ["FRAME_RATIO_MISMATCH"])
        }
        #expect(try findings(2048, 1024, aspect: .other, other: "2:1").isEmpty)
        #expect(try findings(2390, 1000, aspect: .other, other: "2.39:1").isEmpty)
    }

    @Test("a Brief without a clear format is an error of its own")
    func unresolvedAspect() throws {
        #expect(try findings(1920, 1080, aspect: .other, other: "widescreen-ish").map(\.code) == ["BRIEF_ASPECT_UNRESOLVED"])
        #expect(try findings(1920, 1080, aspect: .other, other: "16:9").isEmpty)
    }

    @Test("the size is checked only for the model family the limit was written for")
    func size() throws {
        let small = try findings(1280, 720, model: "seedance-2 fal/seedance")
        #expect(small.map(\.code) == ["FRAME_TOO_SMALL"])
        #expect(small.first?.level == .warn)
        #expect(try findings(1920, 1080, model: "seedance-2 fal/seedance").isEmpty)
        #expect(try findings(1280, 720, model: "veo-3 google/veo").isEmpty)
        #expect(try findings(1280, 720).isEmpty)
    }
}
