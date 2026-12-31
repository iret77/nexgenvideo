import AVFoundation
import Foundation
import NexGenEngine

@MainActor
enum PipelineProductionRenderWriter {
    struct Record: Codable, Sendable, Equatable {
        let schema: String
        let projectKey: String
        let shotID: String
        let takeID: String
        let projection: CanonicalArtifactReferenceV1
        let generation: CanonicalArtifactReferenceV1
        let submission: CanonicalArtifactReferenceV1
        let output: CanonicalArtifactReferenceV1
        let durationValue: Int64
        let durationTimescale: Int32
    }

    struct StillRecord: Codable, Sendable, Equatable {
        let schema: String
        var projectKey: String
        let shotID: String
        let projection: CanonicalArtifactReferenceV1
        let frameReceipt: CanonicalArtifactReferenceV1
        let renderReview: CanonicalArtifactReferenceV1
        let output: CanonicalArtifactReferenceV1
        let framesApproval: Gate
    }

    struct Selection: Codable, Sendable, Equatable {
        let schema: String
        let projectKey: String
        let shotID: String
        let takeID: String
        let record: CanonicalArtifactReferenceV1
        let review: CanonicalArtifactReferenceV1
        let durationValue: Int64
        let durationTimescale: Int32
        let lastFrame: RenderLastFrameProofV1?
        let nativeRange: CanonicalArtifactReferenceV1?
    }

    nonisolated static func recordPath(_ takeID: String) -> String { "renders/production-records/\(takeID).v1.json" }
    nonisolated static func currentPath(_ shotID: String) -> String { "renders/production-records/current-\(shotID).v1.json" }
    nonisolated static func selectionPath(_ shotID: String) -> String { "renders/selections/\(shotID)/current.v1.json" }

    nonisolated static func prepare(access: PipelinePlanningWriteAccess) throws {
        guard access.phase == "render" else { throw changed() }
        try access.revalidate()
        let root = access.dataRoot
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: root)
        let path = PipelineLayout.renderManifestFile(phase: "final")
        guard !FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) else {
            return try reconcile(projection: projection, dataRoot: root, declaration: access.declaration)
        }
        _ = try PipelineRenderRecordWriter.publish(manifest: RenderManifest(project: projection.header.projectID, phase: "final"),
            proof: RenderProofManifest(project: projection.header.projectID, phase: "final"),
            routingProof: PipelineRenderRoutingProofManifestV1(project: projection.header.projectID, phase: "final"),
            framesManifest: nil, replacingShotID: nil, preparedLastFrame: nil, reconciledLastFrames: [:],
            expectedPublicationTransactionID: nil, dataRoot: root,
            declaredPack: access.declaration.packName, declaredBinding: access.declaration.binding,
            declaredProductionContract: access.declaration.productionContract)
    }

    /// Takes shots out of the current renders that the plan no longer has, or now delivers another way. Their takes stay archived.
    nonisolated static func reconcile(projection: ProductionPlanProjectionV1, dataRoot: URL,
                                      declaration: ProjectPackGate.MutationDeclaration) throws {
        let snapshot = try PipelineRenderRecordWriter.loadMutationSnapshot(dataRoot: dataRoot, phase: "final",
            declaredPack: declaration.packName, declaredBinding: declaration.binding,
            declaredProductionContract: declaration.productionContract)
        guard let publication = snapshot.publication else { return }
        guard var proof = snapshot.proof, var routing = snapshot.routingProof else { throw changed() }
        let planned = Dictionary(uniqueKeysWithValues: projection.shots.compactMap { shot -> (String, ShotDeliveryModeV1)? in
            ShotDeliveryModeResolverV1.resolve(shot).map { (shot.id, $0) }
        })
        let stills = Set(publication.stillShotIDs)
        var manifest = snapshot.manifest
        let kept = Set(manifest.entries.keys.filter { shotID in
            let recorded: ShotDeliveryModeV1 = stills.contains(shotID) ? .timelineAnimatedStill : .providerVideo
            return planned[shotID] == recorded
        })
        guard kept.count != manifest.entries.count else { return }
        manifest.entries = manifest.entries.filter { kept.contains($0.key) }
        proof.entries = proof.entries.filter { kept.contains($0.key) }
        routing.entries = routing.entries.filter { kept.contains($0.key) }
        _ = try PipelineRenderRecordWriter.publish(manifest: manifest, proof: proof, routingProof: routing,
            framesManifest: nil, replacingShotID: nil, preparedLastFrame: nil,
            reconciledLastFrames: publication.lastFrames.filter { kept.contains($0.key) },
            stillShotIDs: stills.intersection(kept),
            expectedPublicationTransactionID: publication.transactionID, dataRoot: dataRoot,
            declaredPack: declaration.packName, declaredBinding: declaration.binding,
            declaredProductionContract: declaration.productionContract)
    }

    nonisolated static func nextPending(dataRoot: URL) throws -> ExecutionShotV1? {
        try PipelineRenderRecordWriter.reading {
            let projection = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot)
            _ = try PipelineRenderRecordWriter.requireCurrentPublicationIfPresent(dataRoot: dataRoot, phase: "final")
            return projection.shots.first {
                guard $0.sourceMode != .imported else { return false }
                if case .delivered = delivery(of: $0, dataRoot: dataRoot) { return false }
                return true
            }
        }
    }

    enum Delivery {
        case missing
        /// Something is recorded, but its record, evidence or output no longer matches.
        case invalid(String)
        case delivered(CanonicalArtifactReferenceV1)
    }

    /// What is recorded for a shot itself. The caller checks the publication all shots share, once.
    nonisolated static func delivery(of shot: ExecutionShotV1, dataRoot: URL) -> Delivery {
        let still = ShotDeliveryModeResolverV1.resolve(shot) == .timelineAnimatedStill
        do {
            let path = still ? stillPath(shot.id) : currentPath(shot.id)
            guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path) else {
                guard try loadRenderManifest(dataRoot: dataRoot, phase: "final").entries[shot.id]?.status == .rendered else { return .missing }
                return .invalid("This shot was rendered, but the record of its result is missing.")
            }
            return .delivered(still ? try recordedStill(shotID: shot.id, dataRoot: dataRoot).record.output
                : try recorded(shotID: shot.id, dataRoot: dataRoot).output)
        } catch { return .invalid(error.localizedDescription) }
    }

    nonisolated static func stillPath(_ shotID: String) -> String { "renders/still-deliveries/\(shotID)/current.v1.json" }

    nonisolated private static func stillCandidate(shotID: String, dataRoot: URL) throws -> StillRecord {
        let home = FrameInventory.projectHome(of: dataRoot)
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot)
        guard let shot = projection.shots.first(where: { $0.id == shotID }),
              ShotDeliveryModeResolverV1.resolve(shot) == .timelineAnimatedStill,
              let key = ProjectIdentity.existingUUID(for: home),
              let review = try PipelineRenderReviewWriter.loadIfPresent(dataRoot: dataRoot) else { throw changed() }
        try PipelineRenderReviewWriter.requireCurrent(review, dataRoot)
        _ = try ProductionPlanFramesV1.requireCurrent(projection: projection, dataRoot: dataRoot)
        let frame = try PipelineProductionFramesWriter.requireFrame(shotID: shotID, role: "start", projection: projection, dataRoot: dataRoot)
        let gates = try YAMLArtifactStore(dataRoot: dataRoot).load(Gates.self, at: PipelineLayout.gatesFile)
        let declaration = try ProjectPackGate.captureMutationDeclaration(projectURL: home)
        guard let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaration.binding,
            expectedProductionContract: declaration.productionContract) else { throw changed() }
        try GateGuard.requirePriorApproved(gates, order: PhaseContractRuntime.order(workflow: workflow), phase: "render")
        if let provider = try PhaseContractRuntime.lineageProvider(workflow: workflow, phase: "frames",
            registry: PackCatalog.registry(activePack: declaration.packName)) {
            try PipelineLineageStore.requireCurrent(phase: "frames", snapshot: provider(dataRoot), dataRoot: dataRoot)
        } else { throw changed() }
        let url = try ProjectLocalFile.resolve(frame.path, dataRoot: dataRoot)
        return StillRecord(schema: "production-still-delivery/v1", projectKey: key, shotID: shotID,
            projection: try PlanningWriterIO.reference(ProductionPlanProjectionV1.versionPath(projection.header.revision),
                id: "production-plan", role: "core.production-plan", dataRoot: dataRoot),
            frameReceipt: try PlanningWriterIO.reference(PipelineProductionFramesWriter.receiptPath(shotID: shotID, role: "start"),
                id: shotID, role: "host.production-frame-receipt", dataRoot: dataRoot),
            renderReview: try PlanningWriterIO.reference(RenderReviewV1.versionPath(review.header.revision),
                id: "render-review", role: "core.render-review", dataRoot: dataRoot),
            output: .init(id: shotID, role: "host.approved-still-delivery", path: FrameInventory.relativePath(of: url, to: home),
                sha256: try FileDigest.sha256(of: url)), framesApproval: gates.get("frames"))
    }

    nonisolated static func requireStill(shotID: String, dataRoot: URL) throws -> (record: StillRecord, reference: CanonicalArtifactReferenceV1) {
        let still = try recordedStill(shotID: shotID, dataRoot: dataRoot)
        _ = try PipelineRenderRecordWriter.requireCurrentPublicationIfPresent(dataRoot: dataRoot, phase: "final")
        return still
    }

    nonisolated private static func recordedStill(shotID: String, dataRoot: URL) throws -> (record: StillRecord, reference: CanonicalArtifactReferenceV1) {
        var expected = try stillCandidate(shotID: shotID, dataRoot: dataRoot)
        let recordedKey = try PlanningWriterIO.read(StillRecord.self, at: stillPath(shotID), dataRoot: dataRoot).projectKey
        guard ProjectIdentity.recognizesEvidence(of: recordedKey, in: FrameInventory.projectHome(of: dataRoot)) else { throw changed() }
        expected.projectKey = recordedKey
        let bytes = try PlanningWriterIO.json(expected)
        let hash = FileDigest.sha256(of: bytes)
        let path = "renders/still-deliveries/\(shotID)/\(hash).v1.json"
        guard try Data(contentsOf: ProjectLocalFile.resolve(stillPath(shotID), dataRoot: dataRoot)) == bytes,
              try Data(contentsOf: ProjectLocalFile.resolve(path, dataRoot: dataRoot)) == bytes,
              try loadRenderManifest(dataRoot: dataRoot, phase: "final").entries[shotID]?.output == expected.output.path else { throw changed() }
        return (expected, .init(id: hash, role: "host.approved-still-delivery", path: path, sha256: hash))
    }

    nonisolated static func recordStill(shotID: String, access: PipelinePlanningWriteAccess) throws -> CanonicalArtifactReferenceV1 {
        try access.revalidate()
        let root = access.dataRoot
        let record = try stillCandidate(shotID: shotID, dataRoot: root)
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: root)
        let frame = try PipelineProductionFramesWriter.requireFrame(shotID: shotID, role: "start", projection: projection, dataRoot: root)
        let bytes = try PlanningWriterIO.json(record)
        let hash = FileDigest.sha256(of: bytes)
        let path = "renders/still-deliveries/\(shotID)/\(hash).v1.json"
        let snapshot = try PipelineRenderRecordWriter.loadMutationSnapshot(dataRoot: root, phase: "final",
            declaredPack: access.declaration.packName, declaredBinding: access.declaration.binding,
            declaredProductionContract: access.declaration.productionContract)
        guard var proof = snapshot.proof, var routing = snapshot.routingProof else { throw changed() }
        var manifest = snapshot.manifest
        manifest.entries[shotID] = .init(shotId: shotID, phase: "final", status: .rendered, output: record.output.path,
            costEur: 0, updatedAt: currentTimestamp())
        proof.entries[shotID] = .init(shotId: shotID, output: record.output.path, outputSha256: record.output.sha256,
            providerPrompt: frame.providerPrompt, generationModel: frame.runwayModel)
        routing.entries.removeValue(forKey: shotID)
        _ = try PipelineRenderRecordWriter.publish(manifest: manifest, proof: proof, routingProof: routing,
            framesManifest: nil, replacingShotID: shotID, preparedLastFrame: nil,
            additionalArtifacts: [path: bytes, stillPath(shotID): bytes],
            stillShotIDs: Set(snapshot.publication?.stillShotIDs ?? []).union([shotID]),
            expectedPublicationTransactionID: snapshot.publication?.transactionID, dataRoot: root,
            declaredPack: access.declaration.packName, declaredBinding: access.declaration.binding,
            declaredProductionContract: access.declaration.productionContract)
        try PipelinePhaseMutationRecorder.record(phase: "render", dataRoot: root, captureLineage: false,
            declaredPack: access.declaration.packName, declaredBinding: access.declaration.binding,
            declaredProductionContract: access.declaration.productionContract)
        return try requireStill(shotID: shotID, dataRoot: root).reference
    }

    static func record(shotID: String, media: MediaAsset, access: PipelinePlanningWriteAccess,
                       editor: EditorViewModel) async throws -> Record {
        guard access.phase == "render", media.type == .video, media.generationStatus == .none,
              editor.mediaAssets.contains(where: { $0 === media }), let input = media.generationInput,
              let routing = input.productionRouting, routing.shotID == shotID else { throw changed() }
        let root = access.dataRoot
        let home = FrameInventory.projectHome(of: root)
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: root)
        guard let shot = projection.shots.first(where: { $0.id == shotID }), shot.sourceMode != .imported,
              ShotDeliveryModeResolverV1.resolve(shot) == .providerVideo else { throw changed() }
        let completed = try GenerationOutputReceipt.load(assetID: media.id, home: home)
        let takeID = PipelineRenderTakeStore.identity(eventID: media.id, outputSHA256: completed.output.sha256)
        let record: Record
        var submissionFiles: [(path: String, bytes: Data)] = []
        let existingPath = root.appendingPathComponent(recordPath(takeID))
        if FileManager.default.fileExists(atPath: existingPath.path) {
            // The take keeps the submission it was recorded with, also after the review of another shot was renewed.
            record = try requireRecord(takeID: takeID, dataRoot: root)
            guard record.shotID == shotID, record.generation.id == media.id,
                  completed.input == GenerationPackageV1.normalized(input) else { throw changed() }
            if (try? PipelineRenderTakeStore.take(id: takeID, dataRoot: root, phase: "final")) != nil,
               (try? requireRecorded(shotID: shotID, dataRoot: root)) != nil { return record }
        } else {
            let submission = try PipelineProductionSubmissionAuthority.prepare(media: media, editor: editor, dataRoot: root)
            submissionFiles = submission.files
            let source = try ProjectLocalFile.requireHash(completed.output.sha256, at: completed.output.path, dataRoot: home)
            guard media.url.standardizedFileURL == source.standardizedFileURL else { throw changed() }
            let (destination, duration) = try await Task.detached(priority: .userInitiated) {
                let path = try ProductionOutputNamespace.publishCopy(of: source, sha256: completed.output.sha256, area: "renders",
                    leaf: takeID + "." + source.pathExtension.lowercased(), dataRoot: root)
                let destination = root.appendingPathComponent(path)
                let asset = AVURLAsset(url: destination)
                let duration = try await asset.load(.duration)
                guard duration.isNumeric, duration.value > 0, duration.timescale > 0,
                      !(try await asset.loadTracks(withMediaType: .video)).isEmpty else { throw changed() }
                if routing.requirement.requiresOutputAudio, (try await asset.loadTracks(withMediaType: .audio)).isEmpty { throw changed() }
                _ = try await AVAssetImageGenerator(asset: asset).image(at: .zero)
                return (destination, duration)
            }.value
            try access.revalidate()
            guard editor.workingRoot == home, media.generationInput == input,
                  try ProductionPlanningLineageV2.projection(dataRoot: root) == projection else { throw changed() }
            let projectionRef = try PlanningWriterIO.reference(ProductionPlanProjectionV1.versionPath(projection.header.revision),
                id: "production-plan", role: "core.production-plan", dataRoot: root)
            record = Record(schema: "production-render-record/v1", projectKey: completed.projectKey,
                shotID: shotID, takeID: takeID, projection: projectionRef,
                generation: try PlanningWriterIO.reference(GenerationOutputReceipt.path(assetID: media.id),
                    id: media.id, role: "host.generation-output-receipt", dataRoot: home),
                submission: submission.reference,
                output: .init(id: takeID, role: "host.production-video", path: FrameInventory.relativePath(of: destination, to: home),
                    sha256: completed.output.sha256), durationValue: duration.value, durationTimescale: duration.timescale)
        }
        try publish(record: record, input: input, eventID: media.id, submissionFiles: submissionFiles,
            reviewedSelection: false, selection: nil, preparedLastFrame: nil, access: access)
        return record
    }

    static func selectNative(snapshot: TakeReview.Snapshot, editor: EditorViewModel) async throws {
        guard editor.workingRoot == snapshot.home else { throw changed() }
        try await select(snapshot: snapshot, nativeRange: nil, editor: editor)
    }

    static func selectRangeNative(reviewID: String, editor: EditorViewModel) async throws {
        guard let home = editor.workingRoot, let root = DataRootResolver.dataRoot(of: home) else { throw changed() }
        let range = try await Task.detached(priority: .userInitiated) {
            try ReviewedTakeRange.load(id: reviewID, dataRoot: root)
        }.value
        if let problem = range.range.useProblem(shotLength: nil, timelineFPS: editor.timeline.fps) { throw ToolError(problem) }
        let snapshot = try await TakeReview.capture(takeID: range.takeID, home: home, editor: editor)
        guard snapshot.take.output == range.source, snapshot.durationValue == range.sourceDurationValue,
              snapshot.durationTimescale == range.sourceDurationTimescale else { throw changed() }
        _ = try await TakeReview.retainedAsset(snapshot: snapshot, editor: editor)
        try await select(snapshot: snapshot, nativeRange: (reviewID, range), editor: editor)
    }

    private static func select(snapshot: TakeReview.Snapshot, nativeRange: (id: String, range: ReviewedTakeRange)?,
                               editor: EditorViewModel) async throws {
        guard editor.workingRoot == snapshot.home else { throw changed() }
        let access = try PipelineNativeEditAccess(editor: editor, label: nativeRange == nil ? "Select reviewed take" : "Select reviewed take range")
        defer { access.end(editor: editor) }
        let timelineFPS = editor.timeline.fps
        let preparation = Task.detached(priority: .userInitiated) {
            _ = try PipelinePlanningWriteAccess(dataRoot: access.root, declaration: access.declaration, phase: "render")
            let sourceFence = try PipelineSpatialSceneAuthority.SourceFence.capture(dataRoot: access.root,
                additionalCanonicalPaths: [recordPath(snapshot.take.id), TakeReview.path(takeID: snapshot.take.id)]
                    + (nativeRange.map { [ReviewedTakeRange.path(id: $0.id)] } ?? []))
            let record = try requireRecord(takeID: snapshot.take.id, dataRoot: access.root)
            guard record.output.path == snapshot.take.output.path, record.output.sha256 == snapshot.take.output.sha256,
                  record.durationValue == snapshot.durationValue, record.durationTimescale == snapshot.durationTimescale else { throw changed() }
            let completed = try GenerationOutputReceipt.load(assetID: record.generation.id, home: access.home)
            let generationFence = try PipelineNativeTakeSourceFence.capture([
                try ProjectLocalFile.resolve(record.generation.path, dataRoot: access.home),
                try ProjectLocalFile.resolve(completed.output.path, dataRoot: access.home),
                try ProjectLocalFile.resolve(completed.package.path, dataRoot: access.home)])
            let projection = try ProductionPlanningLineageV2.projection(dataRoot: access.root)
            let reviewReference: CanonicalArtifactReferenceV1
            let endsAtSourceEnd: Bool
            if let nativeRange {
                let range = nativeRange.range
                guard let length = try ReviewedTakeRange.ShotLength(shotID: record.shotID, projection: projection) else { throw changed() }
                if let problem = length.problem(with: range.range) { throw ToolError(problem) }
                guard try ReviewedTakeRange.load(id: nativeRange.id, dataRoot: access.root) == range,
                      range.range.fps == timelineFPS,
                      CMTimeCompare(CMTime(value: Int64(range.range.endFrame), timescale: Int32(range.range.fps)),
                        CMTime(value: record.durationValue, timescale: record.durationTimescale)) <= 0,
                      range.source == snapshot.take.output, record.durationValue == range.sourceDurationValue,
                      record.durationTimescale == range.sourceDurationTimescale else { throw changed() }
                endsAtSourceEnd = CMTimeCompare(CMTime(value: Int64(range.range.endFrame), timescale: Int32(range.range.fps)),
                    CMTime(value: record.durationValue, timescale: record.durationTimescale)) == 0
                reviewReference = try PlanningWriterIO.reference(ReviewedTakeRange.path(id: nativeRange.id), id: nativeRange.id,
                    role: "host.native-take-range", dataRoot: access.root)
            } else {
                guard let review = try TakeReview.load(take: snapshot.take, dataRoot: access.root), review.accepted,
                      review.durationValue == record.durationValue, review.durationTimescale == record.durationTimescale else { throw changed() }
                let bytes = try Data(contentsOf: ProjectLocalFile.resolve(TakeReview.path(takeID: record.takeID), dataRoot: access.root))
                let hash = FileDigest.sha256(of: bytes)
                reviewReference = .init(id: record.takeID, role: "host.native-take-review",
                    path: "renders/takes/reviews/\(record.takeID)/\(hash).v1.json", sha256: hash)
                endsAtSourceEnd = true
            }
            let lastFrame: PipelineRenderRecordWriter.PreparedLastFrame?
            if endsAtSourceEnd, projection.chains.contains(where: { $0.predecessorShotID == record.shotID }) {
                lastFrame = try await prepareLastFrame(record: record, dataRoot: access.root)
            } else { lastFrame = nil }
            let selection = Selection(schema: "production-take-selection/v1", projectKey: record.projectKey,
                shotID: record.shotID, takeID: record.takeID,
                record: try PlanningWriterIO.reference(recordPath(record.takeID), id: record.takeID,
                    role: "host.production-render-record", dataRoot: access.root), review: reviewReference,
                durationValue: record.durationValue, durationTimescale: record.durationTimescale,
                lastFrame: lastFrame?.proof, nativeRange: nativeRange == nil ? nil : reviewReference)
            let transaction = try ProjectWorkingCopy.preparePipelineTransaction(at: access.root) { staging in
                let writer = try PipelinePlanningWriteAccess(dataRoot: staging, declaration: access.declaration, phase: "render")
                guard try requireRecord(takeID: record.takeID, dataRoot: staging) == record else { throw changed() }
                try publish(record: record, input: snapshot.take.generationInput, eventID: snapshot.take.generationEventID,
                    submissionFiles: [], reviewedSelection: true, selection: selection, preparedLastFrame: lastFrame, access: writer)
                _ = try requireSelected(shotID: record.shotID, dataRoot: staging)
                return selection
            }
            do {
                try sourceFence.requireUnchanged()
                try generationFence.requireUnchanged()
                return (transaction, sourceFence, generationFence)
            } catch { transaction.discard(); throw error }
        }
        let result = try await withTaskCancellationHandler { try await preparation.value } onCancel: { preparation.cancel() }
        defer { Task.detached { result.0.discard() } }
        try Task.checkCancellation()
        _ = try result.0.commit { _ in
            try access.requireCurrent(editor: editor)
            if let nativeRange, editor.timeline.fps != nativeRange.range.range.fps { throw changed() }
            try result.1.requireCanonicalRootsUnchanged()
            try result.2.requireUnchanged()
            try ProjectWorkingCopy.markDirty(key: access.key)
        }
        access.end(editor: editor)
        editor.onPipelineChanged?()
        await editor.refreshEngineState()
    }

    /// The shots with a paid take recorded under this revision of the plan.
    nonisolated static func shotsWithRecordedTakes(planRevision: Int, dataRoot: URL) throws -> Set<String> {
        let folder = dataRoot.appendingPathComponent((recordPath("take") as NSString).deletingLastPathComponent, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let plan = ProductionPlanProjectionV1.versionPath(planRevision)
        // The folder also holds each shot's pointer to its current record.
        return Set(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).compactMap { file -> String? in
            guard let record = try? JSONDecoder().decode(Record.self, from: Data(contentsOf: file)),
                  record.projection.path == plan else { return nil }
            return record.shotID
        })
    }

    nonisolated static func requireRecord(takeID: String, dataRoot: URL) throws -> Record {
        let record = try PlanningWriterIO.read(Record.self, at: recordPath(takeID), dataRoot: dataRoot)
        let home = FrameInventory.projectHome(of: dataRoot)
        let completed = try GenerationOutputReceipt.load(assetID: record.generation.id, home: home)
        guard record.schema == "production-render-record/v1", record.takeID == takeID,
              ProjectIdentity.recognizesEvidence(of: record.projectKey, in: home), record.durationValue > 0, record.durationTimescale > 0,
              record.takeID == PipelineRenderTakeStore.identity(eventID: completed.assetID, outputSHA256: completed.output.sha256),
              record.output.sha256 == completed.output.sha256,
              record.shotID == completed.input.promptShotId else { throw changed() }
        for ref in [record.projection, record.generation, record.submission, record.output] {
            _ = try ProjectLocalFile.requireHash(ref.sha256, at: ref.path, dataRoot: dataRoot)
        }
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot)
        guard record.projection.path == ProductionPlanProjectionV1.versionPath(projection.header.revision) else { throw changed() }
        let binding = try PlanningWriterIO.read(RenderSubmissionBindingV1.self, at: record.submission.path, dataRoot: dataRoot)
        guard binding.shotID == record.shotID, binding.requestID == "host-event:" + completed.assetID else { throw changed() }
        try PipelineContinuationChain.predecessorsFirst(of: record.shotID, chains: projection.chains, dataRoot: dataRoot,
            select: { try requireSelected(shotID: $0, dataRoot: dataRoot) }) {
            try PipelineProductionSubmissionAuthority.requireBinding(binding, dataRoot)
        }
        return record
    }

    nonisolated static func requireRecorded(shotID: String, dataRoot: URL) throws -> Record {
        let record = try recorded(shotID: shotID, dataRoot: dataRoot)
        _ = try PipelineRenderRecordWriter.requireCurrentPublicationIfPresent(dataRoot: dataRoot, phase: "final")
        return record
    }

    nonisolated private static func recorded(shotID: String, dataRoot: URL) throws -> Record {
        let ref = try PlanningWriterIO.read(CanonicalArtifactReferenceV1.self, at: currentPath(shotID), dataRoot: dataRoot)
        guard ref.path == recordPath(ref.id) else { throw changed() }
        _ = try ProjectLocalFile.requireHash(ref.sha256, at: ref.path, dataRoot: dataRoot)
        let record = try requireRecord(takeID: ref.id, dataRoot: dataRoot)
        let manifest = try loadRenderManifest(dataRoot: dataRoot, phase: "final")
        guard record.shotID == shotID, manifest.entries[shotID]?.output == record.output.path,
              manifest.entries[shotID]?.status == .rendered else { throw changed() }
        return record
    }

    nonisolated static func requireSelected(shotID: String, dataRoot: URL) throws -> (record: Record, selection: Selection, reference: CanonicalArtifactReferenceV1) {
        try PipelineContinuationChain.selected(shotID, dataRoot: dataRoot) {
            guard let pass = PipelineEvidenceReadPass.current else { return try verifiedSelection(shotID: shotID, dataRoot: dataRoot) }
            return try pass.once(.selectedTake(shotID: shotID), dataRoot: dataRoot) {
                try verifiedSelection(shotID: shotID, dataRoot: dataRoot)
            }
        }
    }

    nonisolated private static func verifiedSelection(shotID: String, dataRoot: URL) throws -> (record: Record, selection: Selection, reference: CanonicalArtifactReferenceV1) {
        let selection = try PlanningWriterIO.read(Selection.self, at: selectionPath(shotID), dataRoot: dataRoot)
        let bytes = try PlanningWriterIO.json(selection)
        let hash = FileDigest.sha256(of: bytes)
        let path = "renders/selections/\(shotID)/\(hash).v1.json"
        guard try Data(contentsOf: ProjectLocalFile.resolve(selectionPath(shotID), dataRoot: dataRoot)) == bytes,
              try Data(contentsOf: ProjectLocalFile.resolve(path, dataRoot: dataRoot)) == bytes else { throw changed() }
        let record = try requireRecorded(shotID: shotID, dataRoot: dataRoot)
        let take = try PipelineRenderTakeStore.take(id: selection.takeID, dataRoot: dataRoot, phase: "final")
        let index = try PipelineRenderTakeStore.load(dataRoot: dataRoot, project: take.project, phase: "final")
        guard selection.schema == "production-take-selection/v1", selection.shotID == shotID,
              selection.takeID == record.takeID, selection.projectKey == record.projectKey,
              index.selected[shotID] == record.takeID,
              selection.record.path == recordPath(record.takeID),
              selection.durationValue == record.durationValue, selection.durationTimescale == record.durationTimescale else { throw changed() }
        for ref in [selection.record, selection.review] { _ = try ProjectLocalFile.requireHash(ref.sha256, at: ref.path, dataRoot: dataRoot) }
        if let nativeRange = selection.nativeRange {
            let range = try ReviewedTakeRange.load(id: nativeRange.id, dataRoot: dataRoot)
            guard selection.review == nativeRange, nativeRange.path == ReviewedTakeRange.path(id: nativeRange.id),
                  range.takeID == take.id, range.source == take.output, range.sourceDurationValue == record.durationValue,
                  range.sourceDurationTimescale == record.durationTimescale else { throw changed() }
        } else {
            let evidence = try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot).appliesEvidenceDoctrine
            let projection = evidence ? try ProductionPlanningLineageV2.projection(dataRoot: dataRoot) : nil
            let expected = try projection.flatMap { try TakeReview.requiredResults(shotID: shotID, projection: $0, dataRoot: dataRoot) }
            guard let review = try TakeReview.recorded(take: take, dataRoot: dataRoot)?.checked(against: expected), review.accepted,
                  review.durationValue == record.durationValue, review.durationTimescale == record.durationTimescale,
                  try PlanningWriterIO.read(TakeReview.self, at: selection.review.path, dataRoot: dataRoot) == review else { throw changed() }
            if let projection, let problem = TakeReview.FilmRange(shotID: shotID, projection: projection)?.problem(for: review) {
                throw GateBlocked(problem)
            }
        }
        if let frame = selection.lastFrame {
            let publication = try PipelineRenderRecordWriter.requireCurrentPublicationIfPresent(dataRoot: dataRoot, phase: "final")
            guard publication?.lastFrames[shotID] == frame, frame.sourceOutput == record.output.path,
                  frame.sourceOutputSHA256 == record.output.sha256, frame.extractor == RenderLastFrameProofV1.extractorID else { throw changed() }
            _ = try ProjectLocalFile.requireHash(frame.sha256, at: frame.path, dataRoot: dataRoot)
        }
        return (record, selection, .init(id: hash, role: "host.native-take-selection", path: path, sha256: hash))
    }

    struct SourceRange: Sendable {
        let timebase: SourceMediaTimebaseV1
        let fullDurationTicks: Int64
        let startTicks: Int64
        let endTicks: Int64
    }

    nonisolated static func sourceRange(record: Record, selection: Selection, dataRoot: URL) throws -> SourceRange {
        guard let reference = selection.nativeRange else {
            return .init(timebase: .init(ticksPerSecond: Int64(record.durationTimescale)),
                fullDurationTicks: record.durationValue, startTicks: 0, endTicks: record.durationValue)
        }
        let range = try ReviewedTakeRange.load(id: reference.id, dataRoot: dataRoot)
        guard range.takeID == record.takeID, range.sourceDurationValue == record.durationValue,
              range.sourceDurationTimescale == record.durationTimescale else { throw changed() }
        var a = Int64(range.range.fps), b = Int64(record.durationTimescale)
        while b != 0 { let next = a % b; a = b; b = next }
        let clockValue = (Int64(range.range.fps) / a).multipliedReportingOverflow(by: Int64(record.durationTimescale))
        guard !clockValue.overflow else { throw changed() }
        let clock = SourceMediaTimebaseV1(ticksPerSecond: clockValue.partialValue)
        try clock.validate()
        let full = record.durationValue.multipliedReportingOverflow(by: clock.ticksPerSecond / Int64(record.durationTimescale))
        let start = Int64(range.range.startFrame).multipliedReportingOverflow(by: clock.ticksPerSecond / Int64(range.range.fps))
        let end = Int64(range.range.endFrame).multipliedReportingOverflow(by: clock.ticksPerSecond / Int64(range.range.fps))
        guard !full.overflow, !start.overflow, !end.overflow, start.partialValue >= 0,
              start.partialValue < end.partialValue, end.partialValue <= full.partialValue else { throw changed() }
        return .init(timebase: clock, fullDurationTicks: full.partialValue, startTicks: start.partialValue, endTicks: end.partialValue)
    }

    nonisolated private static func publish(record: Record, input: GenerationInput, eventID: String,
        submissionFiles: [(path: String, bytes: Data)], reviewedSelection: Bool, selection: Selection?,
        preparedLastFrame: PipelineRenderRecordWriter.PreparedLastFrame?, access: PipelinePlanningWriteAccess) throws {
        let root = access.dataRoot
        try access.revalidate()
        let snapshot = try PipelineRenderRecordWriter.loadMutationSnapshot(dataRoot: root, phase: "final",
            declaredPack: access.declaration.packName, declaredBinding: access.declaration.binding,
            declaredProductionContract: access.declaration.productionContract)
        guard var proof = snapshot.proof, var routingProof = snapshot.routingProof,
              let routing = input.productionRouting else { throw changed() }
        var manifest = snapshot.manifest
        let selectedTakeID = selection == nil ? (try? requireSelected(shotID: record.shotID, dataRoot: root))?.record.takeID : nil
        let isAlternative = selectedTakeID != nil && selectedTakeID != record.takeID
        let entry = try renderProof(record: record, input: input)
        let routingEntry = PipelineRenderRoutingProofEntryV1(shotID: record.shotID, output: record.output.path,
            outputSHA256: record.output.sha256, generation: routing)
        let render = RenderEntry(shotId: record.shotID, phase: "final", status: .rendered,
            output: record.output.path, costEur: 0, updatedAt: currentTimestamp(), lastFramePath: preparedLastFrame?.proof.path,
            startFramePath: entry.startFrame?.path, referencePaths: entry.referenceImages.map(\.path))
        if !isAlternative {
            proof.entries[record.shotID] = entry
            routingProof.entries[record.shotID] = routingEntry
            manifest.entries[record.shotID] = render
        }
        var files = Dictionary(uniqueKeysWithValues: submissionFiles.map { ($0.path, $0.bytes) })
        let recordBytes = try PlanningWriterIO.json(record)
        files[recordPath(record.takeID)] = recordBytes
        if !isAlternative {
            files[currentPath(record.shotID)] = try PlanningWriterIO.json(PlanningWriterIO.reference(recordPath(record.takeID),
                id: record.takeID, role: "host.production-render-record", bytes: recordBytes))
        }
        if let selection {
            let bytes = try PlanningWriterIO.json(selection)
            files[selectionPath(record.shotID)] = bytes
            files["renders/selections/\(record.shotID)/\(FileDigest.sha256(of: bytes)).v1.json"] = bytes
        }
        _ = try PipelineRenderRecordWriter.publish(manifest: manifest, proof: proof, routingProof: routingProof,
            framesManifest: nil, replacingShotID: record.shotID, preparedLastFrame: preparedLastFrame,
            completedTake: .init(eventID: eventID, generationInput: input, reviewedSelection: reviewedSelection),
            alternativeTake: isAlternative ? .init(entry: render, proof: entry, routing: routingEntry) : nil,
            additionalArtifacts: files,
            stillShotIDs: Set(snapshot.publication?.stillShotIDs ?? []).subtracting([record.shotID]),
            expectedPublicationTransactionID: snapshot.publication?.transactionID, dataRoot: root,
            declaredPack: access.declaration.packName, declaredBinding: access.declaration.binding,
            declaredProductionContract: access.declaration.productionContract)
        try PipelinePhaseMutationRecorder.record(phase: "render", dataRoot: root, captureLineage: false,
            declaredPack: access.declaration.packName, declaredBinding: access.declaration.binding,
            declaredProductionContract: access.declaration.productionContract)
    }

    nonisolated static func prepareLastFrame(record: Record, dataRoot: URL) async throws -> PipelineRenderRecordWriter.PreparedLastFrame {
        let source = try ProjectLocalFile.requireHash(record.output.sha256, at: record.output.path, dataRoot: dataRoot)
        let proofPath = PipelineRenderTakeStore.lastFrameProofPath(id: record.takeID)
        if FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(proofPath).path) {
            let frame = try PlanningWriterIO.read(RenderLastFrameProofV1.self, at: proofPath, dataRoot: dataRoot)
            guard frame.shotID == record.shotID, frame.sourceOutput == record.output.path,
                  frame.sourceOutputSHA256 == record.output.sha256, frame.extractor == RenderLastFrameProofV1.extractorID else { throw changed() }
            let bytes = try Data(contentsOf: ProjectLocalFile.requireHash(frame.sha256, at: frame.path, dataRoot: dataRoot))
            return .init(proof: frame, data: bytes)
        }
        return try await Task.detached(priority: .userInitiated) {
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: temporary) }
            try await LastFrameExtractor.extractLastFrame(video: source, dest: temporary)
            let bytes = try Data(contentsOf: temporary)
            _ = try FrameRasterizer.loadImage(at: temporary)
            guard try FileDigest.sha256(of: source) == record.output.sha256 else { throw changed() }
            let path = try ProductionOutputNamespace.outputPath(area: "renders",
                leaf: record.takeID + ".last_frame.png", dataRoot: dataRoot)
            try ProductionOutputNamespace.requireNewOutput(path, dataRoot: dataRoot)
            let homePath = FrameInventory.relativePath(of: dataRoot.appendingPathComponent(path), to: FrameInventory.projectHome(of: dataRoot))
            return .init(proof: .init(shotID: record.shotID, phase: "final", path: homePath,
                sha256: FileDigest.sha256(of: bytes), sourceOutput: record.output.path,
                sourceOutputSHA256: record.output.sha256, extractor: RenderLastFrameProofV1.extractorID,
                extractedAt: currentTimestamp()), data: bytes)
        }.value
    }

    nonisolated private static func renderProof(record: Record, input: GenerationInput) throws -> RenderProofEntry {
        guard let routing = input.productionRouting else { throw changed() }
        var source: RenderInputProof?, start: RenderInputProof?, end: RenderInputProof?
        var images: [RenderInputProof] = [], videos: [RenderInputProof] = [], audio: [RenderInputProof] = []
        for binding in routing.orderedBindings {
            let ref = RenderInputProof(path: binding.path, sha256: binding.sha256)
            switch binding.semanticJobID {
            case CoreReferenceSemanticJobIDV1.sourceVideo: guard source == nil else { throw changed() }; source = ref
            case CoreReferenceSemanticJobIDV1.firstFrame, CoreReferenceSemanticJobIDV1.predecessorLastFrame:
                guard start == nil else { throw changed() }; start = ref
            case CoreReferenceSemanticJobIDV1.lastFrame: guard end == nil else { throw changed() }; end = ref
            default:
                switch binding.modalityID {
                case "image": images.append(ref)
                case "video": videos.append(ref)
                case "audio": audio.append(ref)
                default: throw changed()
                }
            }
        }
        return RenderProofEntry(shotId: record.shotID, output: record.output.path, outputSha256: record.output.sha256,
            providerPrompt: input.prompt, generationModel: input.model, sourceVideo: source, startFrame: start, endFrame: end,
            referenceImages: images, referenceVideos: videos, referenceAudio: audio)
    }

    nonisolated private static func changed() -> GateBlocked {
        GateBlocked("The rendered take or its approved inputs changed. Refresh the actual take and Render Review before recording or selecting it.")
    }
}
