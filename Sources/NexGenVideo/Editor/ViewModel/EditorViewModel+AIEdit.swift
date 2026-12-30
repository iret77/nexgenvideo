import Foundation
import NexGenEngine

extension EditorViewModel {
    var aiEditAllowed: Bool { true }

    func aiEditActions(clipId: String) -> [EditAction] {
        guard let (clip, asset) = aiEditClipAsset(clipId), clip.mediaType.isVisual else { return [] }
        return EditAction.available(
            for: asset,
            effectiveDurationOverride: aiEditTrimmedSource(clip: clip, asset: asset)?.durationSeconds,
            in: self
        )
    }

    func aiEditUpscaleSelections(clipId: String) -> [UpscaleSelection] {
        guard let (clip, asset) = aiEditClipAsset(clipId) else { return [] }
        let duration = aiEditTrimmedSource(clip: clip, asset: asset)?.durationSeconds
        return UpscaleModelConfig.selections(for: asset, effectiveDuration: duration, in: self)
    }

    func aiEditUpscaleLabel(clipId: String, selection: UpscaleSelection) -> String {
        guard let (clip, asset) = aiEditClipAsset(clipId) else {
            return selection.displayName
        }
        let duration = aiEditTrimmedSource(clip: clip, asset: asset)?.durationSeconds
            ?? asset.duration
        return selection.label(durationSeconds: duration)
    }

    // MARK: - Clip-aware actions (trim + replace-on-complete where applicable)

    /// Edit: seed the panel with the trimmed range, replacing the clip's source on completion.
    func beginAIEdit(clipId: String) {
        guard let (clip, asset) = aiEditClipAsset(clipId), clip.mediaType.isVisual,
              let stored = EditSubmitter.editSeed(for: asset, in: self) else { return }
        seedGenerationPanel(
            asset: asset,
            stored: stored,
            replacementClipId: clipId,
            trimmedSource: aiEditTrimmedSource(clip: clip, asset: asset)
        )
    }

    func runAIUpscale(clipId: String, selection: UpscaleSelection) {
        guard let (clip, asset) = aiEditClipAsset(clipId) else { return }
        let trim = aiEditTrimmedSource(clip: clip, asset: asset)
        let replacement = GenerationClipReplacement.Snapshot(clipID: clipId, resetTrim: trim != nil, editor: self)
        Task { @MainActor in
            _ = await EditSubmitter.submitUpscale(
                asset: asset,
                model: selection.model,
                targetResolution: selection.targetResolution,
                editor: self,
                trimmedSource: trim,
                replacementTarget: replacement
            )
        }
    }

    /// Music/SFX: output is new audio, so no source replacement — place it on the timeline at the clip.
    func beginAIVideoAudio(clipId: String, kind: VideoToAudioEditKind) {
        guard let (clip, asset) = aiEditClipAsset(clipId) else { return }
        let trim = aiEditTrimmedSource(clip: clip, asset: asset)
        guard let stored = EditSubmitter.videoAudioSeed(for: asset, kind: kind, effectiveDuration: trim?.durationSeconds,
                                                        services: .live.scoped(to: self)) else { return }
        let span = trim?.durationSeconds
            ?? (asset.duration > 0 ? asset.duration : Double(clip.durationFrames) / Double(max(1, timeline.fps)))
        let placement = PendingAudioPlacement(
            startFrame: clip.startFrame,
            spanSeconds: max(span, 1 / Double(max(1, timeline.fps))),
            actionName: kind.timelineActionName
        )
        seedGenerationPanel(asset: asset, stored: stored, trimmedSource: trim, audioPlacement: placement)
    }

    /// Whether `startProductionRerun` hands this result to the agent, by the same record for one asset.
    func isProductionResult(_ asset: MediaAsset) -> Bool {
        guard let input = asset.generationInput, let transaction = input.spendTransactionId,
              let dataRoot = workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
              let submitted = generationLog.spendEvents.first(where: { $0.transactionId == transaction && $0.kind == .submitted }) else { return false }
        var packageID = submitted.generationPackageID, batchItem: GenerationBatchAuthorization?
        for snapshot in generationBatchCoordinator.snapshots {
            guard let execution = snapshot.journal.executions.first(where: { $0.transactionID == transaction }),
                  let item = snapshot.batch.payload.items.first(where: { $0.id == execution.itemID }) else { continue }
            packageID = item.package.id; batchItem = .init(batchID: snapshot.batch.id, itemID: item.id)
        }
        guard let packageID else { return false }
        return GenerationRetakeTarget(type: asset.type, input: input, frameRole: nil,
            story: try? StoryEvidenceStore.imageRequest(packageID: packageID, batch: batchItem, dataRoot: dataRoot), dataRoot: dataRoot) != nil
    }

    /// Repeating a result of a shot or of References is work for the agent, which checks that result first.
    /// False for free library media, which runs again directly.
    func startProductionRerun(asset: MediaAsset, clipId: String? = nil) async throws -> Bool {
        guard let history = await GenerationRunHistory.load(editor: self), let target = history.target(ofAsset: asset.id) else { return false }
        if let reason = agentService.newWorkBlockReason { throw ToolError(reason) }
        agentPanelVisible = true
        // Numbering the shot reads the whole plan and hashes its sources, and the project can change meanwhile.
        var selections: [AgentChoiceRecord.Selection]
        var revision: Int
        repeat {
            revision = engineStateRevision
            selections = await Task.detached(priority: .userInitiated) { target.selections(dataRoot: history.dataRoot) }.value
            guard workingRoot == history.home else { return true }
            guard mediaAssets.contains(where: { $0.id == asset.id }) else {
                throw ToolError("This result was removed while the request was prepared. Choose another one.")
            }
            if let reason = agentService.newWorkBlockReason { throw ToolError(reason) }
        } while revision != engineStateRevision
        let clip = clipId.map { " It is used by timeline clip \($0): leave the timeline as it is until the user accepts a new result." } ?? ""
        guard agentService.send(controlTurn: AgentControlTurn(
            command: "Regenerate \(target.label). The previous result is media \(asset.id)." + clip + " " + GenerationRetake.instruction,
            selections: [.init(label: "Action", values: ["Regenerate"])] + selections
        )) else { throw ToolError(agentService.workOrderRefusal ?? "The agent could not start. Check its current status and try again.") }
        return true
    }

    func beginAIRerun(clipId: String) {
        guard let (_, asset) = aiEditClipAsset(clipId) else { return }
        Task { @MainActor in
            do {
                if try await startProductionRerun(asset: asset, clipId: clipId) { return }
                if UpscaleModelConfig.allIds.contains(asset.generationInput?.model ?? "") {
                    let replacement = GenerationClipReplacement.Snapshot(clipID: clipId, resetTrim: false, editor: self)
                    _ = try await EditSubmitter.rerun(asset: asset, editor: self, replacementTarget: replacement)
                } else if let stored = asset.generationInput {
                    seedGenerationPanel(asset: asset, stored: stored, replacementClipId: clipId)
                }
            } catch {
                mediaPanelToast = MediaPanelToast(message: error.localizedDescription)
            }
        }
    }

    func beginAICreateVideo(clipId: String, asReference: Bool) {
        guard let (_, asset) = aiEditClipAsset(clipId),
              let stored = EditSubmitter.createVideoSeed(for: asset, asReference: asReference) else { return }
        seedGenerationPanel(asset: asset, stored: stored, replacementClipId: clipId)
    }

    func seedGenerationPanel(
        asset: MediaAsset,
        stored: GenerationInput,
        replacementClipId: String? = nil,
        trimmedSource: TrimmedSource? = nil,
        audioPlacement: PendingAudioPlacement? = nil
    ) {
        pendingPanelSeed = PendingPanelSeed(asset: asset, stored: stored, context: .init(editor: self),
            replacementClipID: replacementClipId, trimmedSource: trimmedSource, audioPlacement: audioPlacement)
        revealMediaTools()
        showGenerationPanel = true
    }

    private func aiEditClipAsset(_ clipId: String) -> (clip: Clip, asset: MediaAsset)? {
        guard let clip = clipFor(id: clipId),
              let asset = mediaAssets.first(where: { $0.id == clip.mediaRef }) else { return nil }
        return (clip, asset)
    }

    private func aiEditTrimmedSource(clip: Clip, asset: MediaAsset) -> TrimmedSource? {
        guard asset.type == .video, clip.trimStartFrame > 0 || clip.trimEndFrame > 0 else { return nil }
        return TrimmedSource(
            sourceURL: asset.url,
            trimStartFrame: clip.trimStartFrame,
            trimEndFrame: clip.trimEndFrame,
            sourceFramesConsumed: clip.sourceFramesConsumed,
            fps: timeline.fps
        )
    }

}
