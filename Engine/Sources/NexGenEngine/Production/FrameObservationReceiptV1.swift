import Foundation

public struct FrameObservationReceiptV1: Codable, Sendable, Equatable {
    public let id: String
    public let sourceSHA256: String
    public let transmittedImageSHA256: String
    public let mediaID: String
    public let recordedAt: String

    public static func make(sourceSHA256: String, transmittedImage: Data, mediaID: String) -> Self {
        let imageHash = FileDigest.sha256(of: transmittedImage)
        let digest = FileDigest.sha256(of: Data((sourceSHA256 + ":" + imageHash + ":" + mediaID).utf8))
        let hex = Array(digest.prefix(32))
        let id = [String(hex[0..<8]), String(hex[8..<12]), String(hex[12..<16]), String(hex[16..<20]), String(hex[20..<32])].joined(separator: "-")
        return Self(id: id, sourceSHA256: sourceSHA256, transmittedImageSHA256: imageHash,
                    mediaID: mediaID, recordedAt: ISO8601DateFormatter().string(from: Date()))
    }
}

public enum FrameObservationStoreV1 {
    public static let auditKey = "style.observation"

    public static func record(sourceSHA256: String, transmittedImage: Data, mediaID: String,
                              dataRoot: URL) throws -> FrameObservationReceiptV1 {
        try persist(.make(sourceSHA256: sourceSHA256, transmittedImage: transmittedImage, mediaID: mediaID),
                    transmittedImage: transmittedImage, dataRoot: dataRoot)
    }

    public static func persist(_ receipt: FrameObservationReceiptV1, transmittedImage: Data,
                               dataRoot: URL) throws -> FrameObservationReceiptV1 {
        _ = try ProjectLocalFile.resolve(PipelineLayout.projectFile, dataRoot: dataRoot)
        guard receipt.transmittedImageSHA256 == FileDigest.sha256(of: transmittedImage), UUID(uuidString: receipt.id) != nil else {
            throw GateBlocked("The image observation bytes do not match the receipt.")
        }
        let existing = dataRoot.appendingPathComponent("frames/observations/" + receipt.id + ".json")
        if FileManager.default.fileExists(atPath: existing.path) {
            let prior = try require(receipt.id, sourceSHA256: receipt.sourceSHA256, dataRoot: dataRoot)
            guard prior.transmittedImageSHA256 == receipt.transmittedImageSHA256, prior.mediaID == receipt.mediaID else {
                throw GateBlocked("The image observation conflicts with its stored receipt.")
            }
            return prior
        }
        let directory = dataRoot.appendingPathComponent("frames/observations")
        guard directory.resolvingSymlinksInPath() == dataRoot.resolvingSymlinksInPath().appendingPathComponent("frames/observations") else {
            throw GateBlocked("Frame observations cannot be stored through a symbolic link.")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let imageURL = directory.appendingPathComponent(receipt.id + ".image")
        try transmittedImage.write(to: imageURL, options: .withoutOverwriting)
        do {
            try encoder.encode(receipt).write(to: directory.appendingPathComponent(receipt.id + ".json"), options: .withoutOverwriting)
        } catch {
            try? FileManager.default.removeItem(at: imageURL)
            throw error
        }
        return receipt
    }

    public static func require(_ id: String, sourceSHA256: String, dataRoot: URL) throws -> FrameObservationReceiptV1 {
        guard UUID(uuidString: id) != nil else { throw GateBlocked("Invalid frame observation receipt.") }
        let url = try ProjectLocalFile.resolve("frames/observations/" + id + ".json", dataRoot: dataRoot)
        let receipt = try JSONDecoder().decode(FrameObservationReceiptV1.self, from: Data(contentsOf: url))
        guard receipt.id == id, receipt.sourceSHA256 == sourceSHA256,
              receipt.transmittedImageSHA256.count == 64 else {
            throw GateBlocked("Inspect the current frame before recording its visual findings.")
        }
        _ = try ProjectLocalFile.requireHash(receipt.transmittedImageSHA256,
            at: "frames/observations/" + id + ".image", dataRoot: dataRoot)
        return receipt
    }

    /// The stored receipt an audit names, still about exactly this image; nil for an audit from before receipts.
    @discardableResult
    public static func requireObservation(of audit: FrameAudit, dataRoot: URL) throws -> FrameObservationReceiptV1? {
        guard let observation = audit.checks[auditKey] else { return nil }
        let receipt = try require(observation.observed, sourceSHA256: audit.renderSha256, dataRoot: dataRoot)
        guard observation.expected == receipt.sourceSHA256,
              observation.note == receipt.transmittedImageSHA256 else {
            throw GateBlocked("The frame observation no longer matches its review.")
        }
        return receipt
    }

    static func artifactPaths(_ id: String) -> [String] {
        ["frames/observations/" + id + ".json", "frames/observations/" + id + ".image"]
    }

    public static func requireStyleAudit(_ audit: FrameAudit, style: ResolvedProductionStyleV1, dataRoot: URL, requireAcceptedFindings: Bool = true) throws {
        let frameCriteria = style.criteria.filter { $0.scope == .frame && $0.evidenceKind == .image }
        let allowed = Set(frameCriteria.map(\.auditKey) + [auditKey])
        guard audit.checks.keys.filter({ $0.hasPrefix("style.") }).allSatisfy(allowed.contains) else {
            throw GateBlocked("A still cannot verify temporal or audio criteria. Record those findings against the corresponding media.")
        }
        guard try requireObservation(of: audit, dataRoot: dataRoot) != nil else {
            throw GateBlocked("The frame's style review has no image observation receipt.")
        }
        for criterion in frameCriteria {
            guard let check = audit.checks[criterion.auditKey], check.expected == criterion.expected else {
                throw GateBlocked("The frame is missing its current style criterion: " + criterion.source.sourceClause)
            }
            guard [.clean, .minor, .blocking].contains(check.status), !check.observed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw GateBlocked("Inspect and report the frame's style criterion before approval: " + criterion.source.sourceClause)
            }
        }
        if requireAcceptedFindings { try FrameAuditAcceptanceStoreV1.requireResolved(audit: audit, dataRoot: dataRoot) }
    }
}
