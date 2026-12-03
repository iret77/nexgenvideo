import AVFoundation
import CoreGraphics
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import NexGenVideo

@Suite("ImageVideoGenerator")
struct ImageVideoGeneratorTests {
    /// An opaque still (the screenshot case) is converted to the Rec. 709 encoding the compositor outputs,
    /// so its transfer tag names that encoding; tagging 709 without converting made preview apply the wrong EOTF.
    @Test func stillVideoTagsSRGBTransfer() async throws {
        let imageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("srgb-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: imageURL) }
        try Self.writeOpaquePNG(rgb: (30, 92, 158), to: imageURL)

        let videoURL = try await ImageVideoGenerator.stillVideo(
            for: imageURL, mediaRef: "srgb-\(UUID().uuidString)", size: CGSize(width: 64, height: 64)
        )
        defer { try? FileManager.default.removeItem(at: videoURL) }

        let asset = AVURLAsset(url: videoURL)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        let ext = try #require(CMFormatDescriptionGetExtensions(format) as? [CFString: Any])
        #expect(ext[kCMFormatDescriptionExtension_TransferFunction] as? String == AVVideoTransferFunction_ITU_R_709_2)
    }

    /// End-to-end: an opaque sRGB image round-trips through the still-encode path with its color
    /// preserved (within H.264 4:2:0 chroma residual). Guards the screenshot → re-import path.
    @Test func opaqueStillRoundTripsColor() async throws {
        let src: (UInt8, UInt8, UInt8) = (30, 92, 158)
        let imageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rt-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: imageURL) }
        try Self.writeOpaquePNG(rgb: src, to: imageURL)

        let videoURL = try await ImageVideoGenerator.stillVideo(
            for: imageURL, mediaRef: "rt-\(UUID().uuidString)", size: CGSize(width: 64, height: 64)
        )
        defer { try? FileManager.default.removeItem(at: videoURL) }

        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: videoURL))
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        let (r, g, b) = Self.centerPixel(of: try await gen.image(at: .zero).image)
        #expect(abs(Int(r) - Int(src.0)) <= 6)
        #expect(abs(Int(g) - Int(src.1)) <= 6)
        #expect(abs(Int(b) - Int(src.2)) <= 6)
    }

    @Test func capturedImageFlatteningRemovesAlphaAndPreservesColor() throws {
        let canvas = CGSize(width: 64, height: 64)
        let video = try Self.solidCGImage(rgb: (30, 92, 158), size: canvas)
        let result = try #require(OpaqueImage.flatten(video))
        let alpha = result.alphaInfo
        #expect(alpha == .none || alpha == .noneSkipLast || alpha == .noneSkipFirst)
        let (r, g, b) = Self.centerPixel(of: result)
        #expect(abs(Int(r) - 30) <= 1 && abs(Int(g) - 92) <= 1 && abs(Int(b) - 158) <= 1)
    }

    @Test func capturedTransparentImageFlattensAgainstBlack() throws {
        let context = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 0.5)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let source = try #require(context.makeImage())
        let flattened = try #require(OpaqueImage.flatten(source))
        #expect(flattened.alphaInfo == .noneSkipLast)
        let (r, g, b) = Self.centerPixel(of: flattened)
        #expect(abs(Int(r) - 128) <= 1 && g == 0 && b == 0)
    }

    @Test func alphaStillVideoDeclaresPremultipliedPixels() async throws {
        let imageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("alpha-mode-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: imageURL) }
        let context = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0, green: 1, blue: 0, alpha: 0.5)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let destination = try #require(CGImageDestinationCreateWithURL(
            imageURL as CFURL, UTType.png.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))

        let videoURL = try await ImageVideoGenerator.stillVideo(
            for: imageURL, mediaRef: "alpha-mode-\(UUID().uuidString)", size: CGSize(width: 16, height: 16)
        )
        defer { try? FileManager.default.removeItem(at: videoURL) }
        let asset = AVURLAsset(url: videoURL)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        let mode = CMFormatDescriptionGetExtension(
            format, extensionKey: kCMFormatDescriptionExtension_AlphaChannelMode
        ) as? String
        #expect(mode == kCMFormatDescriptionAlphaChannelMode_PremultipliedAlpha as String)
        #expect(try await AlphaVideoNormalizer.premultipliedVideo(
            for: videoURL, mediaRef: "already-premultiplied"
        ) == nil)
    }

    private static func centerPixel(of cg: CGImage) -> (UInt8, UInt8, UInt8) {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(
            data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.interpolationQuality = .none
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (px[0], px[1], px[2])
    }

    private static func solidCGImage(rgb: (UInt8, UInt8, UInt8), size: CGSize) throws -> CGImage {
        let ctx = try #require(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        ctx.setFillColor(red: CGFloat(rgb.0)/255, green: CGFloat(rgb.1)/255, blue: CGFloat(rgb.2)/255, alpha: 1)
        ctx.fill(CGRect(origin: .zero, size: size))
        return try #require(ctx.makeImage())
    }

    private static func writeOpaquePNG(rgb: (UInt8, UInt8, UInt8), to url: URL) throws {
        let image = try solidCGImage(rgb: rgb, size: CGSize(width: 64, height: 64))
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }
}
