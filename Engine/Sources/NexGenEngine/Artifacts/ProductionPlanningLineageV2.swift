import Foundation

public typealias BiblePlanningEvidenceReferences = @Sendable (Bible, URL) throws -> [CanonicalArtifactReferenceV1]

/// Phase artifact paths of one synchronous read pass. A phase's artifacts are read and checked once per pass; every
/// snapshot looks for the optional files again and hashes each file, so a change inside the pass changes the fingerprint.
/// A listing is read again when a file it was built around appeared or disappeared.
public final class ProductionPlanningLineagePathMemo: @unchecked Sendable {
    private let lock = NSLock()
    private var listings: [String: ProductionPlanningLineageV2.PathListing] = [:]

    public init() {}

    func listing(profile: String, phase: String, dataRoot: URL,
                 compute: () throws -> ProductionPlanningLineageV2.PathListing) throws -> ProductionPlanningLineageV2.PathListing {
        let key = profile + "\u{0}" + dataRoot.standardizedFileURL.path + "\u{0}" + phase
        if let cached = lock.withLock({ listings[key] }), cached.isCurrent(dataRoot: dataRoot) { return cached }
        let value = try compute()
        lock.withLock { listings[key] = value }
        return value
    }
}

/// Marks a Bible whose References lineage binds the bytes of every reference image, so replacing one at the same path
/// makes the approval outdated. The Bible writer adds it, or the approval of a Bible written before it existed;
/// a Bible approved without it keeps its recorded lineage.
public enum BibleReferenceLineageV1 {
    public static let path = "bible/reference-lineage.v1.json"
    public static let bytes = Data(#"{"schema":"bible-reference-lineage/v1"}"#.utf8)

    public static func isEnabled(dataRoot: URL) -> Bool {
        FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path)
    }

    public static func referenceImagePaths(_ bible: Bible) -> [String] {
        bible.characters.flatMap(\.referenceImages) + bible.ensembles.flatMap(\.referenceImages)
            + bible.props.flatMap(\.referenceImages) + bible.locations.flatMap(\.referenceImages)
    }
}

public enum ProductionPlanningLineageV2 {
    private static let affectProfilePath = "analysis/affect.json"
    /// Set only around one synchronous read pass that has no writes.
    @TaskLocal public static var pathMemo: ProductionPlanningLineagePathMemo?

    public static let phases = ["project_init", "brief", "production_design", "treatment", "script", "storyboard",
                                "shot_planning", "bible", "shotlist", "sanity", "frames", "render_review", "render"]

    public static func snapshot(phase: String, dataRoot: URL) throws -> PhaseLineageSnapshot {
        try snapshot(phase: phase, dataRoot: dataRoot, evidenceReferences: nil)
    }

    public static func snapshot(phase: String, dataRoot: URL,
                                evidenceReferences: StoryboardSketchEvidenceReferences?) throws -> PhaseLineageSnapshot {
        try snapshot(phase: phase, dataRoot: dataRoot, evidenceReferences: evidenceReferences, bibleEvidenceReferences: nil)
    }

    public static func snapshot(phase: String, dataRoot: URL,
                                evidenceReferences: StoryboardSketchEvidenceReferences?,
                                bibleEvidenceReferences: BiblePlanningEvidenceReferences?) throws -> PhaseLineageSnapshot {
        try snapshot(phase: phase, dataRoot: dataRoot, evidenceReferences: evidenceReferences,
                     bibleEvidenceReferences: bibleEvidenceReferences, memoProfile: nil)
    }

    /// `memoProfile` names the evidence closures for `pathMemo`; one profile must always mean the same closures.
    /// Without a profile only the closure-free form uses the memo.
    public static func snapshot(phase: String, dataRoot: URL,
                                evidenceReferences: StoryboardSketchEvidenceReferences?,
                                bibleEvidenceReferences: BiblePlanningEvidenceReferences?,
                                memoProfile: String?) throws -> PhaseLineageSnapshot {
        guard let index = phases.firstIndex(of: phase) else { throw ProductionPlanningError.invalid("lineage.phase") }
        let profile = memoProfile ?? (evidenceReferences == nil && bibleEvidenceReferences == nil ? "core" : nil)
        let memo = ProductionPlanningLineageV2.pathMemo
        func paths(_ phase: String) throws -> [String] {
            func compute() throws -> PathListing {
                try ProductionPlanningLineageV2.artifactListing(phase: phase, dataRoot: dataRoot, evidenceReferences: evidenceReferences,
                                                                bibleEvidenceReferences: bibleEvidenceReferences)
            }
            guard let profile, let memo else { return try compute().existing(dataRoot: dataRoot) }
            return try memo.listing(profile: profile, phase: phase, dataRoot: dataRoot, compute: compute).existing(dataRoot: dataRoot)
        }
        let inputs = try phases.prefix(index).flatMap { try paths($0) }
        let artifacts = try paths(phase)
        return PhaseLineageSnapshot(inputFingerprint: try fingerprint(inputs, dataRoot: dataRoot),
            artifactFingerprint: try fingerprint(artifacts, dataRoot: dataRoot))
    }

    public static func artifactPaths(phase: String, dataRoot: URL) throws -> [String] {
        try artifactPaths(phase: phase, dataRoot: dataRoot, evidenceReferences: nil)
    }

    public static func artifactPaths(phase: String, dataRoot: URL,
                                     evidenceReferences: StoryboardSketchEvidenceReferences?) throws -> [String] {
        try artifactPaths(phase: phase, dataRoot: dataRoot, evidenceReferences: evidenceReferences, bibleEvidenceReferences: nil)
    }

    public static func artifactPaths(phase: String, dataRoot: URL,
                                     evidenceReferences: StoryboardSketchEvidenceReferences?,
                                     bibleEvidenceReferences: BiblePlanningEvidenceReferences?) throws -> [String] {
        try artifactListing(phase: phase, dataRoot: dataRoot, evidenceReferences: evidenceReferences,
                            bibleEvidenceReferences: bibleEvidenceReferences).existing(dataRoot: dataRoot)
    }

    /// A phase's files: those it must have, and those that count only while they exist.
    struct PathListing: Sendable {
        var required: [String]
        var optional: [String] = []
        /// Files whose presence decided what the listing holds, with that presence.
        var decidedBy: [String: Bool] = [:]

        static func presence(_ paths: [String], dataRoot: URL) -> [String: Bool] {
            Dictionary(paths.map { ($0, FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent($0).path)) },
                       uniquingKeysWith: { first, _ in first })
        }

        func isCurrent(dataRoot: URL) -> Bool {
            Self.presence(Array(decidedBy.keys), dataRoot: dataRoot) == decidedBy
        }

        func existing(dataRoot: URL) throws -> [String] {
            let paths = required + optional.filter { FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent($0).path) }
            for path in paths { _ = try ProjectLocalFile.resolve(path, dataRoot: dataRoot) }
            return Array(Set(paths)).sorted()
        }
    }

    private static func artifactListing(phase: String, dataRoot: URL,
                                        evidenceReferences: StoryboardSketchEvidenceReferences?,
                                        bibleEvidenceReferences: BiblePlanningEvidenceReferences?) throws -> PathListing {
        var paths: [String]
        var optional: [String] = []
        var decidedBy: [String: Bool] = [:]
        switch phase {
        case "project_init": paths = [PipelineLayout.projectFile]
        case "brief":
            let source = try json(StorySourceV1.self, path: StorySourceV1.currentPath, dataRoot: dataRoot)
            try source.requireCurrentBytes(dataRoot: dataRoot)
            paths = [PipelineLayout.briefFile, StorySourceV1.currentPath] + source.header.inputs.map(\.path)
                + [source.source, source.declineReceipt].compactMap { $0?.path }
                + source.sourceDecisions.map(\.confirmationReceipt.path)
            optional = [PlaybackRangeV1.currentPath, affectProfilePath]
        case "production_design":
            let design = try YAMLArtifactStore(dataRoot: dataRoot).load(ProductionDesign.self, at: PipelineLayout.productionDesignFile)
            try design.validate()
            decidedBy = PathListing.presence([ProductionSpatialInventoryV1.directory], dataRoot: dataRoot)
            let spatial = try ProductionSpatialInventoryV1.loadIfPresent(dataRoot: dataRoot)
            paths = [PipelineLayout.productionDesignFile] + design.refs.map(\.path)
                + (design.lightingAnchor.isEmpty ? [] : [design.lightingAnchor])
                + (spatial.map { [ProductionSpatialInventoryV1.currentPath] + $0.references.map(\.path) } ?? [])
            optional = [PipelineLayout.assetProofFile(scope: "production_design"), ResolvedProductionStyleV1.relativePath]
        case "treatment":
            let value = try TreatmentCausalityStoreV2.requireCurrent(dataRoot: dataRoot, approval: false)
            let authorship = StoryCausalityAuthorshipStoreV1.artifactPaths(revision: value.header.revision)
            paths = [PipelineLayout.treatmentCurrentFile, PipelineLayout.treatmentVersionFile(value.header.revision),
                TreatmentCausalityV2.currentPath, TreatmentCausalityV2.versionPath(value.header.revision)] + value.header.inputs.map(\.path)
                + authorship
        case "script":
            let value = try script(dataRoot: dataRoot)
            paths = [ScriptV1.currentPath, ScriptV1.versionPath(value.header.revision)] + value.header.inputs.map(\.path)
        case "storyboard":
            paths = try storyboard(dataRoot: dataRoot, evidenceReferences: evidenceReferences).references.map(\.path)
        case "shot_planning":
            let value = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: storyboard(dataRoot: dataRoot, evidenceReferences: evidenceReferences))
            paths = [ShotPlanningDraftV1.currentPath, ShotPlanningDraftV1.versionPath(value.header.revision)] + value.header.inputs.map(\.path)
        case "bible":
            guard let bible = try loadBible(dataRoot: dataRoot) else { throw ProductionPlanningError.invalid("lineage.bibleMissing") }
            try bible.validate()
            let evidence = try bibleEvidenceReferences?(bible, dataRoot) ?? []
            for reference in evidence {
                _ = try ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: dataRoot)
            }
            decidedBy = PathListing.presence([BibleReferenceLineageV1.path], dataRoot: dataRoot)
            paths = evidence.map(\.path) + [PipelineLayout.bibleFile] + BibleViewProvenanceRequirementsV1.make(bible: bible).map(\.path)
                + (BibleReferenceLineageV1.isEnabled(dataRoot: dataRoot) ? BibleReferenceLineageV1.referenceImagePaths(bible) : [])
            optional = [PipelineLayout.assetProofFile(scope: "bible"), PipelineLayout.bibleIdentityVariantsFile,
                PipelineLayout.bibleEntityStatesFile, PipelineLayout.confirmedIdentityAdoptionsFile, BibleReferenceLineageV1.path]
        case "shotlist":
            let projection = try projection(dataRoot: dataRoot)
            let promotion = try json(ShotPlanningPromotionV1.self, path: ShotPlanningPromotionV1.currentPath, dataRoot: dataRoot)
            let archived = try json(ShotPlanningPromotionV1.self, path: ShotPlanningPromotionV1.versionPath(promotion.header.revision), dataRoot: dataRoot)
            guard promotion == archived, promotion.header.revision == projection.header.revision,
                  promotion.projection.path == ProductionPlanProjectionV1.versionPath(projection.header.revision) else {
                throw ProductionPlanningError.invalid("lineage.promotion")
            }
            try promotion.header.requireCurrentInputs(dataRoot: dataRoot)
            paths = [ProductionPlanProjectionV1.versionPath(projection.header.revision), ShotPlanningPromotionV1.currentPath,
                ShotPlanningPromotionV1.versionPath(promotion.header.revision)] + projection.header.inputs.map(\.path)
                + projection.sourceBindings.map(\.path) + [projection.executionPlan.creativeContext.path]
                + projection.executionPlan.extensionReferences.map(\.path) + promotion.artifactReferences.map(\.path)
            decidedBy = PathListing.presence(SceneContinuityPlanStoreV1.possiblePaths(projection: projection), dataRoot: dataRoot)
            paths += try SceneContinuityPlanStoreV1.artifactPaths(projection: projection, dataRoot: dataRoot)
        case "sanity":
            let projection = try projection(dataRoot: dataRoot)
            decidedBy = PathListing.presence(SceneContinuityPlanStoreV1.possiblePaths(projection: projection), dataRoot: dataRoot)
            paths = [PipelineLayout.sanityReportFile] + (try ProductionPlanAuditV1.artifactReferences(projection: projection, dataRoot: dataRoot)).map(\.path)
        case "frames":
            let frames = try loadFramesManifest(dataRoot: dataRoot)
            paths = [PipelineLayout.framesManifestFile] + frames.shots.flatMap(\.frames).map(\.path)
            optional = [PipelineLayout.renderManifestFile(phase: "frames"), RenderRecordPublicationV1.artifactPath(phase: "frames"),
                RenderShotProvenancePublicationV1.artifactPath(phase: "frames")]
            for shot in frames.shots {
                for frame in shot.frames {
                    let receiptPath = "frames/production-receipts/\(shot.shotId)-\(frame.role).v1.json"
                    let receipt = try json(FrameReceiptInputs.self, path: receiptPath, dataRoot: dataRoot)
                    guard receipt.schema == "production-frame-receipt/v1" else { throw ProductionPlanningError.invalid("lineage.frameReceipt") }
                    for input in receipt.inputs { _ = try ProjectLocalFile.requireHash(input.sha256, at: input.path, dataRoot: dataRoot) }
                    paths += [receiptPath, FrameReferenceUsageStoreV1.path(shotID: shot.shotId, role: frame.role)] + receipt.inputs.map(\.path)
                    let image = try ProjectLocalFile.resolve(frame.path, dataRoot: dataRoot), sha256 = try FileDigest.sha256(of: image)
                    func file(_ kind: FrameAuditFile) -> String {
                        kind.path(shotId: shot.shotId, role: frame.role, image: image, sha256: sha256, dataRoot: dataRoot)
                    }
                    let evidence = file(.evidence)
                    decidedBy.merge(PathListing.presence([evidence], dataRoot: dataRoot)) { _, new in new }
                    optional += FrameAuditFile.allCases.map(file)
                        + (try FrameAuditEvidenceV1.loadIfPresent(at: evidence, dataRoot: dataRoot)?.paths ?? [])
                }
            }
        case "render_review":
            let review = try json(RenderReviewV1.self, path: RenderReviewV1.currentPath, dataRoot: dataRoot)
            paths = [RenderReviewV1.currentPath, RenderReviewV1.versionPath(review.header.revision)] + review.references.map(\.path)
        case "render":
            let manifest = try loadRenderManifest(dataRoot: dataRoot, phase: "final")
            paths = [PipelineLayout.renderManifestFile(phase: "final"), PipelineLayout.renderProofFile(phase: "final"),
                RenderRecordPublicationV1.artifactPath(phase: "final"), RenderShotProvenancePublicationV1.artifactPath(phase: "final")]
                + manifest.entries.values.compactMap(\.output)
        default: throw ProductionPlanningError.invalid("lineage.phase")
        }
        return PathListing(required: paths, optional: optional, decidedBy: decidedBy)
    }

    public static func script(dataRoot: URL) throws -> ScriptV1 {
        let cause = try TreatmentCausalityStoreV2.requireCurrent(dataRoot: dataRoot, approval: true)
        let source = try json(StorySourceV1.self, path: StorySourceV1.currentPath, dataRoot: dataRoot)
        var bytes: [String: Data] = [:]
        if let original = source.source {
            bytes[original.id] = try Data(contentsOf: ProjectLocalFile.requireHash(original.sha256, at: original.path, dataRoot: dataRoot))
        }
        return try ProductionPlanningStoreV1.readScript(dataRoot: dataRoot,
            treatmentBeatIDs: Set(cause.beats.map(\.id)), sourceBytes: bytes)
    }

    public static func storyboard(dataRoot: URL) throws -> StoryboardBundleSnapshot {
        try storyboard(dataRoot: dataRoot, evidenceReferences: nil)
    }

    public static func storyboard(dataRoot: URL, evidenceReferences: StoryboardSketchEvidenceReferences?) throws -> StoryboardBundleSnapshot {
        try ProductionPlanningStoreV1.readStoryboard(dataRoot: dataRoot, script: script(dataRoot: dataRoot), requireVisuals: false,
            evidenceReferences: evidenceReferences)
    }

    /// nil before the first Shot List was written.
    public static func latestProjectionRevision(dataRoot: URL) throws -> Int? {
        let directory = dataRoot.appendingPathComponent("shotlist")
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw ProductionPlanningError.invalid("productionPlan.directory") }
        return try FileManager.default.contentsOfDirectory(atPath: directory.path).compactMap { projectionRevision(filename: $0) }.max()
    }

    static func projectionRevision(filename: String) -> Int? {
        guard filename.hasPrefix("v"), filename.hasSuffix(".v5.yaml"),
              let revision = Int(filename.dropFirst().dropLast(".v5.yaml".count)), revision > 0 else { return nil }
        return revision
    }

    public static func projection(dataRoot: URL) throws -> ProductionPlanProjectionV1 {
        let value = try storedProjection(dataRoot: dataRoot)
        try value.requireCurrentInputs(dataRoot: dataRoot)
        return value
    }

    /// The latest Shot List as stored; whether its input files still match is up to the caller.
    static func storedProjection(dataRoot: URL) throws -> ProductionPlanProjectionV1 {
        guard let revision = try latestProjectionRevision(dataRoot: dataRoot) else { throw ProductionPlanningError.invalid("productionPlan.missing") }
        let bytes = try Data(contentsOf: ProjectLocalFile.resolve(ProductionPlanProjectionV1.versionPath(revision), dataRoot: dataRoot))
        guard let text = String(data: bytes, encoding: .utf8) else { throw ProductionPlanningError.invalid("productionPlan.utf8") }
        return try YAMLCoding.decode(ProductionPlanProjectionV1.self, from: text)
    }

    private static func fingerprint(_ paths: [String], dataRoot: URL) throws -> String {
        let values = try Set(paths).sorted().map { path in
            ["path": path, "sha256": try FileDigest.sha256(of: ProjectLocalFile.resolve(path, dataRoot: dataRoot))]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return FileDigest.sha256(of: try encoder.encode(values))
    }

    private static func json<T: Decodable>(_ type: T.Type, path: String, dataRoot: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: ProjectLocalFile.resolve(path, dataRoot: dataRoot)))
    }
    private struct FrameReceiptInputs: Decodable {
        let schema: String
        let inputs: [CanonicalArtifactReferenceV1]
    }

}
