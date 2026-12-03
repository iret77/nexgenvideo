import AVFoundation
import CoreGraphics
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import NexGenVideo

@Suite("Still video color through the compositor")
@MainActor
struct StillVideoColorFidelityTests {
    /// Opaque (H.264) and alpha (ProRes 4444) stills must show the source colors after the compositor's Rec. 709 output.
    @Test(arguments: [false, true])
    func stillReproducesSourceColors(alpha: Bool) async throws {
        let size = CompositorFixtures.renderSize
        let patches: [(x: Int, y: Int, w: Int, h: Int, rgb: (Int, Int, Int))] = [
            (0, 0, 80, 180, (0, 255, 0)), (80, 0, 80, 180, (255, 0, 0)),
            (160, 0, 160, 90, (140, 140, 140)), (160, 90, 160, 90, (42, 145, 146)),
        ]
        let png = FileManager.default.temporaryDirectory.appendingPathComponent("still-color-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: png) }
        let context = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue))
        for patch in patches {
            context.setFillColor(CGColor(srgbRed: CGFloat(patch.rgb.0) / 255, green: CGFloat(patch.rgb.1) / 255,
                blue: CGFloat(patch.rgb.2) / 255, alpha: 1))
            context.fill(CGRect(x: patch.x, y: Int(size.height) - patch.y - patch.h, width: patch.w, height: patch.h))
        }
        let destination = try #require(CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))
        let source = try #require(CGImageSourceCreateWithURL(png as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        try #require(((properties[kCGImagePropertyHasAlpha] as? Bool) ?? false) == alpha)

        let reference = "still-color-\(UUID().uuidString)"
        let clip = Fixtures.clip(id: "still", mediaRef: reference, mediaType: .image, start: 0, duration: 30)
        let frame = try await CompositorRenderTests.render(CompositorFixtures.timeline([Fixtures.videoTrack(clips: [clip])]),
            frame: 10, imageURLs: [reference: png])
        for patch in patches {
            let actual = frame.at(patch.x + patch.w / 2, patch.y + patch.h / 2)
            let deviation = max(abs(actual.r - patch.rgb.0), abs(actual.g - patch.rgb.1), abs(actual.b - patch.rgb.2))
            #expect(deviation <= 6, "alpha \(alpha): source \(patch.rgb) rendered \(actual)")
        }
    }
}
