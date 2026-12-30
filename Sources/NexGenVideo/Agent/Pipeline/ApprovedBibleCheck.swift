import Foundation
import NexGenEngine

/// One passed full check of the approved Bible. It holds until a file it read changes, so work that asks for the Bible
/// many times, such as a batch of sketches, reads and hashes its images once.
final class ApprovedBibleCheck: Sendable {
    struct Scope: Sendable {
        let dataRoot: URL
        let workflow: HostWorkflowKey
        /// Sketches rely on the Bible exactly as it was approved, not only on a valid one.
        let asApproved: Bool
        private let root: String
        private let packRevision: UInt64

        init(dataRoot: URL, workflow: HostWorkflowKey, asApproved: Bool) {
            self.dataRoot = dataRoot
            self.workflow = workflow
            self.asApproved = asApproved
            root = dataRoot.standardizedFileURL.resolvingSymlinksInPath().path
            packRevision = workflow.packID.map { PackCatalog.revision(named: $0) } ?? 0
        }

        fileprivate func covers(_ other: Self) -> Bool {
            root == other.root && workflow == other.workflow && packRevision == other.packRevision && (asApproved || !other.asApproved)
        }
    }

    private let scope: Scope
    private let pipeline: PipelineSpatialSceneAuthority.SourceFence
    /// The files the check read outside the pipeline folder.
    private let media: PipelineNativeTakeSourceFence.Snapshot

    private init(scope: Scope, pipeline: PipelineSpatialSceneAuthority.SourceFence, media: PipelineNativeTakeSourceFence.Snapshot) {
        self.scope = scope
        self.pipeline = pipeline
        self.media = media
    }

    /// Runs the full check. Nil when it passed but the files it read cannot be watched or changed meanwhile: the next step checks again.
    static func run(_ scope: Scope, digests: FileDigestReadinessCache) throws -> ApprovedBibleCheck? {
        try FileDigest.$readinessCache.withValue(digests) {
            let pipeline = try? PipelineSpatialSceneAuthority.SourceFence.capturePipeline(dataRoot: scope.dataRoot)
            let media = try? PipelineNativeTakeSourceFence.capture(files(scope))
            let registry = PackCatalog.registry(activePack: scope.workflow.packID)
            let requirement = try PhaseContractRuntime.gateRequirement(workflow: scope.workflow, phase: "bible", registry: registry)
            if scope.asApproved {
                try PipelineGateEvidenceValidator.requireCurrent(phase: "bible", dataRoot: scope.dataRoot,
                    requirement: requirement, workflow: scope.workflow)
            } else {
                try GateGuard.checkApprovable(phase: "bible", dataRoot: scope.dataRoot, requirement: requirement)
            }
            guard let pipeline, let media else { return nil }
            let check = ApprovedBibleCheck(scope: scope, pipeline: pipeline, media: media)
            return check.holds(for: scope) ? check : nil
        }
    }

    func covers(_ other: Scope) -> Bool { scope.covers(other) }

    /// Whether this check answers for `other` and every file it read is still the same.
    func holds(for other: Scope) -> Bool {
        guard covers(other) else { return false }
        do {
            try pipeline.requireUnchanged()
            try media.requireUnchanged()
            return true
        } catch { return false }
    }

    private static func files(_ scope: Scope) throws -> [URL] {
        let contract = try PhaseContractRuntime.contract(workflow: scope.workflow)
        let store = YAMLArtifactStore(dataRoot: scope.dataRoot)
        var paths = GeneratedImageGate.uses(try store.load(ProductionDesign.self, at: PipelineLayout.productionDesignFile)).map(\.path)
            + GeneratedImageGate.uses(try store.load(Bible.self, at: PipelineLayout.bibleFile)).map(\.path)
        for phase in contract.order.prefix(through: contract.order.firstIndex(of: "bible") ?? 0) {
            if scope.workflow.packID != nil { paths += try contract.phase(phase)?.nativeArtifactProvider?(scope.dataRoot) ?? [] }
            if ProductionPlanningLineageV2.phases.contains(phase) {
                paths += try HostProductionPhaseLineage.artifactPaths(phase: phase, dataRoot: scope.dataRoot)
            }
        }
        let pipeline = scope.dataRoot.standardizedFileURL.path + "/"
        return try Set(paths).map { try ProjectLocalFile.resolve($0, dataRoot: scope.dataRoot) }
            .filter { !$0.path.hasPrefix(pipeline) }
    }
}
