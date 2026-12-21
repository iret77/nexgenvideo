import CoreGraphics
import Foundation
import NexGenEngine

/// What the agent was shown of one still: the whole picture and, unless that was already sharp, tiles
/// that cover it. Stored beside the observation receipt of the same file.
struct FrameInspectionCoverageV1: Codable, Equatable, Sendable {
    /// One tile in pixels of the upright source picture, origin top left.
    struct Tile: Codable, Equatable, Sendable {
        let x: Int
        let y: Int
        let width: Int
        let height: Int
        let sha256: String
    }

    static let schemaVersion = "frame-inspection-coverage/v1"
    static let auditKey = "inspection_coverage"
    // Vision models shrink a picture above 1568 px or about 1.2 megapixels; a tile stays below both.
    static let tileEdge = 1092
    static let tileOverlap = 64
    static let maximumTiles = 12

    let schema: String
    let sourceSHA256: String
    let wholeImageSHA256: String
    let sourceWidth: Int
    let sourceHeight: Int
    /// Shown pixels per source pixel; below 1 the picture needed more than `maximumTiles` tiles.
    let scale: Double
    let tiles: [Tile]

    var statement: String {
        let size = "\(sourceWidth) × \(sourceHeight)"
        if tiles.isEmpty { return "The whole picture at source resolution (\(size))." }
        let shown = "The whole picture, and \(tiles.count) tiles that cover it at "
        return scale < 1
            ? shown + "\(Int(scale * 100)) percent of source resolution (\(size)). Finer detail was not shown."
            : shown + "source resolution (\(size))."
    }

    /// The tiles of the picture at `url`, whose sent whole view is `whole`. Nil when it cannot be decoded.
    static func inspect(url: URL, sourceSHA256: String, whole: Data) -> (coverage: Self, tiles: [ImageEncoder.Output])? {
        let metadata = ImageEncoder.metadata(url: url)
        guard let width = metadata.width, let height = metadata.height,
              let full = ImageEncoder.thumbnail(url: url, maxPixelSize: max(width, height)) else { return nil }
        let wholeSHA256 = FileDigest.sha256(of: whole)
        func coverage(scale: Double, tiles: [Tile]) -> Self {
            Self(schema: schemaVersion, sourceSHA256: sourceSHA256, wholeImageSHA256: wholeSHA256,
                 sourceWidth: full.width, sourceHeight: full.height, scale: scale, tiles: tiles)
        }
        if wholeSHA256 == sourceSHA256, full.width * full.height <= tileEdge * tileEdge {
            return (coverage(scale: 1, tiles: []), [])
        }
        let scale = readableScale(width: full.width, height: full.height)
        let picture: CGImage
        if scale == 1 { picture = full }
        else {
            let longest = Double(max(full.width, full.height)) * scale
            guard let reduced = ImageEncoder.thumbnail(url: url, maxPixelSize: Int(longest)) else { return nil }
            picture = reduced
        }
        var tiles: [Tile] = []
        var outputs: [ImageEncoder.Output] = []
        for y in origins(picture.height) {
            for x in origins(picture.width) {
                let rect = CGRect(x: x, y: y, width: min(tileEdge, picture.width), height: min(tileEdge, picture.height))
                guard let crop = picture.cropping(to: rect), let output = ImageEncoder.encodeWithinBudget(crop) else { return nil }
                func source(_ value: CGFloat) -> Int { Int((Double(value) / scale).rounded()) }
                tiles.append(.init(x: source(rect.minX), y: source(rect.minY), width: source(rect.width),
                                   height: source(rect.height), sha256: FileDigest.sha256(of: output.data)))
                outputs.append(output)
            }
        }
        return (coverage(scale: scale, tiles: tiles), outputs)
    }

    /// The largest scale at which at most `maximumTiles` tiles cover the picture.
    static func readableScale(width: Int, height: Int) -> Double {
        var scale = 1.0
        while origins(Int((Double(width) * scale).rounded(.up))).count
                * origins(Int((Double(height) * scale).rounded(.up))).count > maximumTiles {
            scale *= 0.95
        }
        return scale
    }

    /// Evenly spaced tile origins along one side; neighbouring tiles share at least `tileOverlap` pixels.
    static func origins(_ length: Int) -> [Int] {
        guard length > tileEdge else { return [0] }
        let step = tileEdge - tileOverlap
        let count = (length - tileOverlap + step - 1) / step
        return (0..<count).map { $0 * (length - tileEdge) / (count - 1) }
    }

    static func path(receiptID: String) -> String { "frames/observations/" + receiptID + ".coverage.json" }

    func auditCheck() throws -> AuditCheck {
        AuditCheck(status: .clean, expected: "The whole picture and every part of it, sharp enough to read.",
                   observed: statement, note: FileDigest.sha256(of: try PlanningWriterIO.json(self)))
    }

    /// Requires that the audit rests on one complete inspection of exactly its image.
    static func require(_ audit: FrameAudit, dataRoot: URL) throws {
        guard let observation = audit.checks[FrameObservationStoreV1.auditKey], let check = audit.checks[auditKey] else {
            throw GateBlocked("This still has no complete inspection. Open the recorded image with inspect_media, read the whole picture and its tiles, then save its audit again with that observationReceipt.")
        }
        let receipt = try FrameObservationStoreV1.require(observation.observed, sourceSHA256: audit.renderSha256, dataRoot: dataRoot)
        let url = try ProjectLocalFile.requireHash(check.note, at: path(receiptID: receipt.id), dataRoot: dataRoot)
        let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard observation.expected == receipt.sourceSHA256, observation.note == receipt.transmittedImageSHA256,
              value.schema == schemaVersion, value.sourceSHA256 == audit.renderSha256,
              value.wholeImageSHA256 == receipt.transmittedImageSHA256, check == (try value.auditCheck()) else {
            throw GateBlocked("The inspection behind this frame audit changed. Inspect the current image and audit it again.")
        }
    }
}
