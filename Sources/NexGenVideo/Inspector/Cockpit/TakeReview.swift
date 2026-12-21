import AVFoundation
import Foundation
import NexGenEngine

struct TakeReview: Codable, Sendable, Equatable {
    enum Pass: String, Codable, Sendable, CaseIterable {
        case identity, continuity, timing, camera, audio, style
        var label: String {
            switch self {
            case .identity: String(localized: "Identity")
            case .continuity: String(localized: "Continuity")
            case .timing: String(localized: "Timing")
            case .camera: String(localized: "Camera")
            case .audio: String(localized: "Audio")
            case .style: String(localized: "Style")
            }
        }
    }
    enum Verdict: String, Codable, Sendable { case conforms, acceptedDeviation, rejected, notApplicable }
    struct Finding: Codable, Sendable, Equatable {
        let pass: Pass
        let verdict: Verdict
        let observation: String
        let startSeconds: Double
        let endSeconds: Double
    }
    struct Snapshot: Sendable {
        let home: URL
        let take: PipelineRenderTakeV1
        let mediaURL: URL
        /// Where the take's media library entry lives; a V2 take reviews a byte-identical render copy.
        let libraryURL: URL
        let durationValue: Int64
        let durationTimescale: Int32
        let referenceImages: [RenderInputProof]
        let shotNumber: Int?
        let shotName: String?
        /// The results the plan requires of this shot; nil where the project's knowledge asks for none.
        let requirements: [Requirement]?
        let filmRange: FilmRange?
        var durationSeconds: Double { Double(durationValue) / Double(durationTimescale) }

        init(home: URL, take: PipelineRenderTakeV1, mediaURL: URL, durationValue: Int64, durationTimescale: Int32,
             referenceImages: [RenderInputProof], shotNumber: Int? = nil, shotName: String? = nil, libraryURL: URL? = nil,
             requirements: [Requirement]? = nil, filmRange: FilmRange? = nil) {
            self.home = home
            self.take = take
            self.mediaURL = mediaURL
            self.libraryURL = libraryURL ?? mediaURL
            self.durationValue = durationValue
            self.durationTimescale = durationTimescale
            self.referenceImages = referenceImages
            self.shotNumber = shotNumber
            self.shotName = shotName
            self.requirements = requirements
            self.filmRange = filmRange
        }
    }
    let schema: String
    let takeID: String
    let outputSHA256: String
    let durationValue: Int64
    let durationTimescale: Int32
    let reviewer: String
    var requirements: [RequirementResult]? = nil
    let findings: [Finding]
    let reviewedAt: String
    /// Set on load when the plan no longer asks for exactly the reviewed requirements; never stored.
    var planChanged = false

    private enum CodingKeys: String, CodingKey {
        case schema, takeID, outputSHA256, durationValue, durationTimescale, reviewer, requirements, findings, reviewedAt
    }

    var accepted: Bool { state == .accepted }
    static func path(takeID: String) -> String { "renders/takes/reviews/\(takeID)/current.v1.json" }

    static func capture(takeID: String, home: URL) async throws -> Snapshot {
        try await Task.detached(priority: .userInitiated) {
            guard let root = DataRootResolver.dataRoot(of: home) else { throw ToolError("Open the take's project before reviewing it.") }
            let take = try PipelineRenderTakeStore.take(id: takeID, dataRoot: root)
            let proof = try JSONDecoder().decode(RenderShotProvenanceProofV1.self,
                from: Data(contentsOf: ProjectLocalFile.requireHash(take.provenance.sha256, at: take.provenance.path, dataRoot: root)))
            let references = [proof.renderProofEntry?.startFrame, proof.renderProofEntry?.endFrame].compactMap { $0 }
                + (proof.renderProofEntry?.referenceImages ?? [])
            for reference in references {
                _ = try ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: root)
            }
            let url = try ProjectLocalFile.resolve(take.output.path, dataRoot: home)
            guard try FileDigest.sha256(of: url) == take.output.sha256 else { throw ToolError("The take's media bytes changed. Restore its original output before review.") }
            let duration = try await AVURLAsset(url: url).load(.duration)
            guard duration.isNumeric, duration.value > 0, duration.timescale > 0 else { throw ToolError("The take has no finite playable duration.") }
            let declaration = try ProjectPackGate.captureMutationDeclaration(projectURL: home)
            let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: root, expectedPack: declaration.binding,
                expectedProductionContract: declaration.productionContract)
            let number: Int?
            let name: String?
            let library: URL
            var requirements: [Requirement]?
            var filmRange: FilmRange?
            if workflow?.isProductionV2 == true {
                let projection = try ProductionPlanningLineageV2.projection(dataRoot: root)
                let index = projection.shots.firstIndex { $0.id == take.shotID }
                number = index.map { $0 + 1 }
                name = index.map { projection.shots[$0].primaryAction }
                requirements = try requiredResults(shotID: take.shotID, projection: projection, dataRoot: root)
                if requirements != nil { filmRange = FilmRange(shotID: take.shotID, projection: projection) }
                let completed = try GenerationOutputReceipt.load(assetID: take.generationEventID, home: home)
                guard completed.output.sha256 == take.output.sha256 else { throw ToolError("The take's media bytes changed. Restore its original output before review.") }
                library = try ProjectLocalFile.resolve(completed.output.path, dataRoot: home)
            } else { number = nil; name = nil; library = url }
            return Snapshot(home: home, take: take, mediaURL: url, durationValue: duration.value, durationTimescale: duration.timescale,
                referenceImages: references, shotNumber: number, shotName: name, libraryURL: library,
                requirements: requirements, filmRange: filmRange)
        }.value
    }

    static func validate(_ findings: [Finding], duration: Double, unfinished: Bool = false) throws {
        guard !findings.isEmpty, findings.map(\.pass) == Array(Pass.allCases.prefix(findings.count)),
              unfinished || findings.count == Pass.allCases.count || findings.last?.verdict == .rejected,
              duration.isFinite, duration > 0 else {
            throw ToolError("Review the six passes in order: identity, continuity, timing, camera, audio and style.")
        }
        for finding in findings {
            guard !finding.observation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !(finding.pass == .identity && [.acceptedDeviation, .notApplicable].contains(finding.verdict)),
                  finding.startSeconds.isFinite, finding.endSeconds.isFinite,
                  finding.startSeconds >= 0, finding.endSeconds > finding.startSeconds,
                  finding.endSeconds <= duration else { throw ToolError("Every review pass needs an observation and a valid range within the take.") }
        }
    }

    /// The stored review, checked against what the current plan requires of the shot.
    static func load(take: PipelineRenderTakeV1, dataRoot: URL) throws -> Self? {
        guard let review = try recorded(take: take, dataRoot: dataRoot) else { return nil }
        return review.checked(against: try requiredResults(shotID: take.shotID, dataRoot: dataRoot))
    }

    static func recorded(take: PipelineRenderTakeV1, dataRoot: URL) throws -> Self? {
        let target = path(takeID: take.id)
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(target).path) else { return nil }
        let bytes = try Data(contentsOf: ProjectLocalFile.resolve(target, dataRoot: dataRoot))
        let review = try JSONDecoder().decode(Self.self, from: bytes)
        guard review.schema == "take-review/v1", review.takeID == take.id, review.outputSHA256 == take.output.sha256,
              review.durationTimescale > 0, review.reviewer == "native-user" else { throw ToolError("The take review does not match its source.") }
        try review.validate()
        let archived = "renders/takes/reviews/\(take.id)/\(FileDigest.sha256(of: bytes)).v1.json"
        guard try Data(contentsOf: ProjectLocalFile.resolve(archived, dataRoot: dataRoot)) == bytes else {
            throw ToolError("The current take review has no matching immutable record.")
        }
        return review
    }

    func validate() throws {
        try Self.validate(findings, requirements: requirements, duration: Double(durationValue) / Double(durationTimescale))
    }

    static func requireSelected(dataRoot: URL, phase: String) throws {
        let manifest = try loadRenderManifest(dataRoot: dataRoot, phase: phase)
        let index = try PipelineRenderTakeStore.load(dataRoot: dataRoot, project: manifest.project, phase: phase)
        let recordedShots = try Set(index.takeIDs.map { try PipelineRenderTakeStore.take(id: $0, dataRoot: dataRoot).shotID })
        let home = FrameInventory.projectHome(of: dataRoot)
        for (shotID, entry) in manifest.entries where recordedShots.contains(shotID) && entry.status == .rendered {
            guard let id = index.selected[shotID] else { throw GateBlocked("Select a recorded take for \(shotID) before approving Render.") }
            let take = try PipelineRenderTakeStore.take(id: id, dataRoot: dataRoot)
            try PipelineRenderTakeStore.requirePackage(input: take.generationInput, dataRoot: dataRoot)
            guard take.output.path == entry.output,
                  try FileDigest.sha256(of: ProjectLocalFile.resolve(take.output.path, dataRoot: home)) == take.output.sha256,
                  let review = try load(take: take, dataRoot: dataRoot), review.accepted else {
                throw GateBlocked("Review the selected take for \(shotID). Unreviewed, changed or rejected media cannot pass Render approval.")
            }
        }
    }

    @MainActor
    static func retainedAsset(snapshot: Snapshot, editor: EditorViewModel) async throws -> MediaAsset {
        guard editor.workingRoot == snapshot.home else { throw ToolError("The active project changed.") }
        func existing() throws -> MediaAsset? {
            guard let asset = editor.mediaAssets.first(where: { $0.id == snapshot.take.generationEventID }) else { return nil }
            guard asset.url.standardizedFileURL == snapshot.libraryURL.standardizedFileURL,
                  asset.generationInput == snapshot.take.generationInput else {
                throw ToolError("The take's library entry no longer matches its recorded source. Restore the original entry before selecting it.")
            }
            return asset
        }
        if let asset = try existing() { return asset }
        let label = snapshot.shotNumber.map { String(localized: "Shot \($0)") } ?? snapshot.take.shotID
        let asset = MediaAsset(id: snapshot.take.generationEventID, url: snapshot.libraryURL, type: .video,
            name: "\(label) · \(snapshot.take.phase) take", duration: snapshot.durationSeconds, generationInput: snapshot.take.generationInput)
        await asset.loadMetadata()
        guard editor.workingRoot == snapshot.home, let root = DataRootResolver.dataRoot(of: snapshot.home),
              let key = editor.openWorkingCopyKey,
              let lease = editor.pipelinePhaseRunCoordinator.beginMutation(projectRoot: root, label: "Restore retained take") else {
            throw ToolError("The project or pipeline operation changed. Select the take again when Render is idle.")
        }
        defer { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: root, id: lease) }
        _ = try ProjectPackGate.requireLiveMutation(projectURL: snapshot.home, declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
        try PipelinePhaseAccess.requireCurrentPhaseAndIntake("render", dataRoot: root,
            declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
        if let asset = try existing() { return asset }
        try ProjectWorkingCopy.markDirty(key: key)
        editor.importMediaAsset(asset)
        return asset
    }

    @MainActor
    static func select(take: PipelineRenderTakeV1, home: URL, editor: EditorViewModel) async throws {
        guard editor.workingRoot == home, let root = DataRootResolver.dataRoot(of: home),
              let review = try load(take: take, dataRoot: root), review.accepted else {
            throw ToolError("Review the take before selecting it in the active project.")
        }
        try PipelinePhaseAccess.requireCurrentPhaseAndIntake("render", dataRoot: root,
            declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
        let source = try await capture(takeID: take.id, home: home)
        _ = try await retainedAsset(snapshot: source, editor: editor)
        let declaration = ProjectPackGate.MutationDeclaration(packName: editor.declaredPluginName,
            binding: editor.declaredPluginBinding, productionContract: editor.declaredProductionContract)
        if try PhaseContractRuntime.resolveWorkflow(dataRoot: root, expectedPack: declaration.binding,
            expectedProductionContract: declaration.productionContract)?.isProductionV2 == true {
            try await PipelineProductionRenderWriter.selectNative(snapshot: source, editor: editor)
            return
        }
        let proof = try JSONDecoder().decode(RenderShotProvenanceProofV1.self,
            from: Data(contentsOf: ProjectLocalFile.requireHash(take.provenance.sha256, at: take.provenance.path, dataRoot: root)))
        let result = await ToolExecutor(editor: editor).execute(name: ToolName.recordRender.rawValue, args: [
            "project_dir": root.path, "phase": take.phase, "shot_id": take.shotID,
            "output": take.generationEventID, "expected_take_id": take.id, "cost_eur": proof.renderEntry.costEur,
        ])
        if result.isError {
            throw ToolError(result.content.compactMap { block in
                if case .text(let text) = block { return text }; return nil
            }.joined(separator: "\n"))
        }
    }

    @MainActor
    static func save(snapshot: Snapshot, requirements: [RequirementResult]? = nil, findings: [Finding], editor: EditorViewModel) async throws {
        guard editor.workingRoot == snapshot.home, let root = DataRootResolver.dataRoot(of: snapshot.home),
              let key = editor.openWorkingCopyKey else { throw ToolError("The active project changed. Reopen the take review.") }
        guard requirements?.map(\.requirement) == snapshot.requirements else {
            throw ToolError("The results required in this shot changed. Reopen the take review.")
        }
        try validate(findings, requirements: requirements, duration: snapshot.durationSeconds)
        let refreshed = try await capture(takeID: snapshot.take.id, home: snapshot.home)
        guard refreshed.take == snapshot.take, refreshed.durationValue == snapshot.durationValue,
              refreshed.durationTimescale == snapshot.durationTimescale, refreshed.requirements == snapshot.requirements,
              editor.workingRoot == snapshot.home else {
            throw ToolError("The take changed during review. Inspect the current source again.")
        }
        guard let lease = editor.pipelinePhaseRunCoordinator.beginMutation(projectRoot: root, label: "Record take review") else {
            throw ToolError("Wait for the active pipeline operation before recording the review.")
        }
        defer { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: root, id: lease) }
        _ = try ProjectPackGate.requireLiveMutation(projectURL: snapshot.home, declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
        try PipelinePhaseAccess.requireCurrentPhaseAndIntake("render", dataRoot: root,
            declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
        let review = Self(schema: "take-review/v1", takeID: snapshot.take.id, outputSHA256: snapshot.take.output.sha256,
            durationValue: snapshot.durationValue, durationTimescale: snapshot.durationTimescale,
            reviewer: "native-user", requirements: requirements, findings: findings, reviewedAt: currentTimestamp())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(review)
        let current = root.appendingPathComponent(path(takeID: snapshot.take.id))
        let archive = current.deletingLastPathComponent().appendingPathComponent(FileDigest.sha256(of: bytes) + ".v1.json")
        try ProjectWorkingCopy.markDirty(key: key)
        try ArtifactTransaction.perform(paths: [current, archive], dataRoot: root) {
            try FileManager.default.createDirectory(at: current.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: archive.path) {
                guard try Data(contentsOf: archive) == bytes else { throw ToolError("An immutable review record has different bytes.") }
            } else { try bytes.write(to: archive, options: .atomic) }
            try bytes.write(to: current, options: .atomic)
        }
        editor.onPipelineChanged?()
    }
}
