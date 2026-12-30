import Foundation

enum EditAction: Equatable {
    case upscale
    case edit
    case generateMusic
    case generateSFX
    case rerun
    case createVideo

    static let editMaxDurationSeconds: Double = 10.0

    @MainActor
    static func available(for asset: MediaAsset, effectiveDurationOverride: Double? = nil,
                          in project: EditorViewModel) -> [EditAction] {
        let candidates: [EditAction]
        switch asset.type {
        case .image: candidates = [.upscale, .edit, .rerun, .createVideo]
        case .video: candidates = [.upscale, .edit, .generateMusic, .generateSFX, .rerun]
        case .audio, .text: candidates = [.upscale, .edit, .rerun]
        case .lottie, .subtitle, .document: candidates = []
        }
        return candidates.filter {
            $0.availability(for: asset, effectiveDurationOverride: effectiveDurationOverride, in: project).isAvailable
        }
    }

    @MainActor
    func availability(for asset: MediaAsset, effectiveDurationOverride: Double? = nil, in project: EditorViewModel,
                      isModelRunnable: ((String) -> Bool)? = nil,
                      audioModels: [AudioModelConfig]? = nil,
                      isModelEnabled: ((String) -> Bool)? = nil) -> EditActionAvailability {
        let isModelEnabled = isModelEnabled ?? { ModelPreferences.shared.isEnabled($0, in: project) }
        switch self {
        case .upscale:
            guard asset.type == .video || asset.type == .image else {
                return .disabled(reason: "Upscale only works on video or images")
            }
            if asset.type == .video {
                guard let h = asset.sourceHeight, h > 0 else {
                    return .disabled(reason: "Loading video metadata…")
                }
            }
            if Self.isUpscaleResult(asset) {
                return .disabled(reason: "Already upscaled")
            }
            if asset.isGenerating {
                return .disabled(reason: "Generation in progress")
            }
            let models = UpscaleModelConfig.availableModels(in: UpscaleModelConfig.allModels, for: asset.type,
                isEnabled: isModelEnabled,
                canRun: isModelRunnable ?? { GenerationProvider.canRun(modelId: $0) })
            guard models.contains(where: { !$0.selections(sourceType: asset.type, sourceWidth: asset.sourceWidth,
                sourceHeight: asset.sourceHeight, durationSeconds: effectiveDurationOverride ?? asset.duration).isEmpty }) else {
                return .disabled(reason: "No enabled upscaler supports this source")
            }
            return .available

        case .edit:
            switch asset.type {
            case .video:
                let duration = effectiveDurationOverride ?? Self.effectiveDuration(of: asset)
                guard duration > 0 else {
                    return .disabled(reason: "Loading video metadata…")
                }
                guard duration <= EditAction.editMaxDurationSeconds else {
                    return .disabled(reason: "Edit supports up to \(Int(EditAction.editMaxDurationSeconds))s (this is \(Int(duration.rounded()))s)")
                }
            case .image:
                break // images have no duration constraint
            case .audio:
                return .disabled(reason: "Edit doesn't support audio")
            case .text:
                return .disabled(reason: "Edit doesn't support text")
            case .lottie:
                return .disabled(reason: "Edit doesn't support Lottie")
            case .subtitle:
                return .disabled(reason: "Edit doesn't support caption files")
            case .document:
                return .disabled(reason: "Edit doesn't support documents")
            }
            if asset.isGenerating {
                return .disabled(reason: "Generation in progress")
            }
            guard EditSubmitter.editSeed(for: asset, in: project) != nil else {
                return .disabled(reason: "No enabled editing model accepts this source")
            }
            return .available

        case .generateMusic:
            return Self.videoAudioAvailability(
                for: asset,
                kind: .music, effectiveDurationOverride: effectiveDurationOverride,
                models: audioModels, isModelRunnable: isModelRunnable, isModelEnabled: isModelEnabled
            )

        case .generateSFX:
            return Self.videoAudioAvailability(
                for: asset,
                kind: .sfx, effectiveDurationOverride: effectiveDurationOverride,
                models: audioModels, isModelRunnable: isModelRunnable, isModelEnabled: isModelEnabled
            )

        case .createVideo:
            guard asset.type == .image else {
                return .disabled(reason: "Create Video only works on images")
            }
            if asset.isGenerating {
                return .disabled(reason: "Generation in progress")
            }
            guard EditSubmitter.createVideoSeed(for: asset, asReference: false) != nil
                    || EditSubmitter.createVideoSeed(for: asset, asReference: true) != nil else {
                return .disabled(reason: "No enabled video model accepts this image")
            }
            return .available

        case .rerun:
            guard asset.isGenerated else {
                return .disabled(reason: "Only available for AI-generated media")
            }
            if asset.isGenerating {
                return .disabled(reason: "Generation in progress")
            }
            // A production result goes to the agent, which can propose another model.
            guard let modelId = asset.generationInput?.model, ModelRegistry.exists(id: modelId) else {
                return project.isProductionResult(asset) ? .available : .disabled(reason: "Model no longer available")
            }
            guard isModelRunnable?(modelId) ?? (isModelEnabled(modelId) && GenerationProvider.canRun(modelId: modelId)) else {
                return project.isProductionResult(asset) ? .available : .disabled(reason: "Enable an available provider and this model before rerunning")
            }
            return .available
        }
    }

    @MainActor
    private static func isUpscaleResult(_ asset: MediaAsset) -> Bool {
        guard let modelId = asset.generationInput?.model else { return false }
        return UpscaleModelConfig.allIds.contains(modelId)
    }

    /// Falls back to the recorded generation duration when AVAsset metadata hasn't loaded.
    @MainActor
    private static func effectiveDuration(of asset: MediaAsset) -> Double {
        if asset.duration > 0 { return asset.duration }
        if let gd = asset.generationInput?.duration, gd > 0 { return Double(gd) }
        return 0
    }

    @MainActor
    private static func videoAudioAvailability(
        for asset: MediaAsset,
        kind: VideoToAudioEditKind,
        effectiveDurationOverride: Double?, models: [AudioModelConfig]? = nil,
        isModelRunnable: ((String) -> Bool)? = nil, isModelEnabled: (String) -> Bool
    ) -> EditActionAvailability {
        guard asset.type == .video else {
            return .disabled(reason: "\(kind.title) only works on video")
        }
        if asset.isGenerating {
            return .disabled(reason: "Generation in progress")
        }
        let duration = effectiveDurationOverride ?? effectiveDuration(of: asset)
        guard duration > 0 else {
            return .disabled(reason: "Loading video metadata…")
        }
        guard let model = kind.select(in: models ?? AudioModelConfig.allModels, spanSeconds: duration,
            isEnabled: isModelEnabled,
            canRun: isModelRunnable ?? { GenerationProvider.canRun(modelId: $0) }) else {
            return .disabled(reason: "No enabled model accepts this video range for \(kind.title).")
        }
        if let err = model.validate(spanSeconds: duration) {
            return .disabled(reason: err)
        }
        return .available
    }
}

enum EditActionAvailability: Equatable {
    case available
    case disabled(reason: String)

    var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    var reason: String? {
        if case .disabled(let r) = self { return r }
        return nil
    }
}
