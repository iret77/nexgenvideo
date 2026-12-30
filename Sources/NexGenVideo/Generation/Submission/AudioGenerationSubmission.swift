import Foundation

struct AudioGenerationSubmission {
    let genInput: GenerationInput
    let model: AudioModelConfig
    let params: AudioGenerationParams
    let placeholderDuration: Double
    let name: String?
    let folderId: String?
    let references: [MediaAsset]
    let trimmedSourceOverride: TrimmedSource?
    let preprocessRef: (@Sendable (Int, MediaAsset) async throws -> URL?)?
    /// Why the rendered source no longer shows the cut; asked once more after its upload.
    var staleSource: (@MainActor @Sendable () -> String?)? = nil

    @MainActor
    @discardableResult
    func submit(
        service: GenerationService,
        projectURL: URL?,
        editor: EditorViewModel,
        authorization: GenerationAuthorization,
        preparedParameters: PreparedProviderParameters? = nil,
        onComplete: (@MainActor (MediaAsset) -> Void)? = nil,
        onFailure: (@MainActor () -> Void)? = nil
    ) -> String {
        var authorization = authorization
        authorization.staleSource = staleSource
        return service.generate(
            genInput: genInput,
            assetType: .audio,
            placeholderDuration: placeholderDuration,
            references: references,
            trimmedSourceOverride: trimmedSourceOverride,
            name: name,
            folderId: folderId,
            buildParams: { [params] uploaded in
                var resolvedParams = params
                if resolvedParams.videoURL == nil {
                    resolvedParams.videoURL = uploaded.first
                }
                return .audio(resolvedParams)
            },
            preparedParameters: preparedParameters,
            preprocessRef: preprocessRef,
            fileExtension: "mp3",
            projectURL: projectURL,
            editor: editor,
            authorization: authorization,
            onComplete: onComplete,
            onFailure: onFailure
        )
    }

    static func placeholderDuration(model: AudioModelConfig, params: AudioGenerationParams) -> Double {
        if let secs = params.durationSeconds { return Double(secs) }
        return model.category == .music
            ? Defaults.audioMusicDurationSeconds
            : Defaults.audioTTSDurationSeconds
    }

    static func make(
        genInput: GenerationInput,
        model: AudioModelConfig,
        params: AudioGenerationParams,
        name: String? = nil,
        folderId: String? = nil,
        references: [MediaAsset] = [],
        trimmedSourceOverride: TrimmedSource? = nil,
        preprocessRef: (@Sendable (Int, MediaAsset) async throws -> URL?)? = nil
    ) -> AudioGenerationSubmission {
        var input = genInput
        if !references.isEmpty {
            input.sourceRange = GenerationSourceRange(trim: trimmedSourceOverride?.hasTrim == true ? trimmedSourceOverride?.record : nil)
        }
        return AudioGenerationSubmission(
            genInput: input,
            model: model,
            params: params,
            placeholderDuration: placeholderDuration(model: model, params: params),
            name: name,
            folderId: folderId,
            references: references,
            trimmedSourceOverride: trimmedSourceOverride,
            preprocessRef: preprocessRef
        )
    }
}
