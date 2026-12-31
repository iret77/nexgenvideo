import AVFoundation
import CoreImage
import Foundation

/// What the review film shows on both sides of one cut. A measurement points out a problem; it never clears a cut.
struct ProductionCutMeasurement: Codable, Sendable, Equatable {
    /// Mean levels of the whole picture on a 0–255 scale.
    struct Light: Codable, Sendable, Equatable {
        let luma: Double
        let red: Double
        let blue: Double

        var isValid: Bool { [luma, red, blue].allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 255 } }
    }

    // Provisional house values of skill 3.8.2, not calibrated against finished films.
    static let nearDuplicateSimilarity = 0.98
    static let lightTolerance = 15.0

    /// Structural similarity of the two whole pictures on luma.
    let similarity: Double
    let outgoing: Light
    let incoming: Light

    var isValid: Bool { similarity.isFinite && abs(similarity) <= 1 && outgoing.isValid && incoming.isValid }
    var isNearDuplicate: Bool { similarity >= Self.nearDuplicateSimilarity }
    var isLightJump: Bool {
        [outgoing.luma - incoming.luma, outgoing.red - incoming.red, outgoing.blue - incoming.blue]
            .contains { abs($0) > Self.lightTolerance }
    }
}

extension ProductionCutMeasurement {
    init?(outgoing: CGImage, incoming: CGImage) {
        guard let before = Self.reading(outgoing), let after = Self.reading(incoming),
              let similarity = PictureSimilarity.structural(before.luma, after.luma) else { return nil }
        self.init(similarity: similarity, outgoing: before.light, incoming: after.light)
        guard isValid else { return nil }
    }

    /// One entry per cut, nil where the film could not be read at exactly these frames.
    static func measure(film: URL, cuts: [ProductionPictureCut], fps: Int) async throws -> [ProductionCutMeasurement?] {
        guard !cuts.isEmpty else { return [] }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: film))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var result: [ProductionCutMeasurement?] = []
        for cut in cuts {
            var frames: [CGImage] = []
            for frame in [cut.outgoingFrame, cut.incomingFrame] {
                try Task.checkCancellation()
                let time = CMTime(value: Int64(frame), timescale: Int32(fps))
                guard let decoded = try? await generator.image(at: time),
                      CMTimeCompare(decoded.actualTime, time) == 0 else { break }
                frames.append(decoded.image)
            }
            try Task.checkCancellation()
            result.append(frames.count == 2 ? ProductionCutMeasurement(outgoing: frames[0], incoming: frames[1]) : nil)
        }
        return result
    }

    private static func reading(_ picture: CGImage) -> (luma: PicturePlane, light: Light)? {
        let width = picture.width, height = picture.height
        let image = CIImage(cgImage: picture, options: [.colorSpace: NSNull()])
        guard width > 0, height > 0, let scopes = ColorScopes.measure(image) else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes {
            ColorScopes.context.render(image, toBitmap: $0.baseAddress!, rowBytes: width * 4,
                bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBA8, colorSpace: nil)
        }
        var luma = [UInt8](repeating: 0, count: width * height)
        for index in luma.indices {
            // The same full-range luma as ffmpeg's gray format.
            let value = 0.299 * Double(pixels[index * 4]) + 0.587 * Double(pixels[index * 4 + 1]) + 0.114 * Double(pixels[index * 4 + 2])
            luma[index] = UInt8(min(255, value.rounded()))
        }
        func level(_ mean: Float) -> Double { min(255, Double(mean) * 255) }
        return (PicturePlane(width: width, height: height, samples: luma),
                Light(luma: level(scopes.lumaMean), red: level(scopes.meanRGB.x), blue: level(scopes.meanRGB.z)))
    }
}
