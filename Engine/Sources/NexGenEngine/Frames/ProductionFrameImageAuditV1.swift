import Foundation

/// Picture format and size of production frames, read from the image files whenever they are needed.
public struct ProductionFrameImageAuditV1: Sendable {
    private static let ratioTolerance = 0.02
    private static let minimumShortEdge = 1024

    let brief: Brief
    /// The bound video model of each provider-video shot.
    let modelIdentityByShotID: [String: String]

    init(brief: Brief, modelIdentityByShotID: [String: String]) {
        self.brief = brief
        self.modelIdentityByShotID = modelIdentityByShotID
    }

    public init(projection: ProductionPlanProjectionV1, dataRoot: URL) throws {
        brief = try YAMLArtifactStore(dataRoot: dataRoot).load(Brief.self, at: PipelineLayout.briefFile)
        var identities: [String: String] = [:]
        for shot in projection.shots {
            identities[shot.id] = try ProductionPlanFilesV1.route(for: shot, projection: projection, dataRoot: dataRoot)
                .map(ProductionPlanFilesV1.modelIdentity)
        }
        modelIdentityByShotID = identities
    }

    public func findings(_ manifest: FramesManifest, dataRoot: URL) throws -> [Finding] {
        guard manifest.shots.contains(where: { !$0.frames.isEmpty }) else { return [] }
        do { _ = try targetRatio() } catch let unresolved as Aspect.Unresolvable {
            return [.init(.briefAspectUnresolved, message: "The Brief's aspect ratio has no width and height: \(unresolved.message)")]
        }
        return try manifest.shots.flatMap { shot in
            try shot.frames.flatMap { try findings(shotID: shot.shotId, frame: $0, dataRoot: dataRoot) }
        }
    }

    /// The findings on one image; none while the Brief has no usable aspect ratio.
    public func findings(shotID: String, frame: FrameEntry, dataRoot: URL) throws -> [Finding] {
        guard let size = FrameRasterizer.pixelSize(of: try ProjectLocalFile.resolve(frame.path, dataRoot: dataRoot)),
              size.width > 0, size.height > 0 else { return [] }
        var out: [Finding] = []
        let actual = Double(size.width) / Double(size.height)
        if let target = try? targetRatio(), max(actual / target, target / actual) > 1 + Self.ratioTolerance {
            out.append(.init(.frameRatioMismatch, shotId: shotID, message:
                "The \(frame.role) frame \(frame.path) is \(size.width)x\(size.height) (\(String(format: "%.3f", actual))); "
                + "the Brief wants \(String(format: "%.3f", target)). Generate it again in the format of the Brief."))
        }
        let shortEdge = min(size.width, size.height)
        if shortEdge < Self.minimumShortEdge, modelIdentityByShotID[shotID]?.lowercased().contains("seedance") == true {
            out.append(.init(.frameTooSmall, shotId: shotID, message:
                "The short edge of the \(frame.role) frame \(frame.path) is \(shortEdge) px; Seedance needs \(Self.minimumShortEdge) px. "
                + "Low resolution amplifies identity drift in image-to-video."))
        }
        return out
    }

    /// Nil when the format is concrete but has no known ratio.
    private func targetRatio() throws -> Double? {
        Aspect.toFloat[try Aspect.resolveBriefAspect(aspectRatio: brief.aspectRatio.rawValue, aspectRatioOther: brief.aspectRatioOther)]
    }
}
