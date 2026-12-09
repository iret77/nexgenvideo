import Foundation

extension ToolExecutor {
    /// The runnable project preference for the task, else the setup's first runnable model.
    func routedModelID(for task: GenerationTask, editor: EditorViewModel) -> String? {
        let index = ModelCatalogOverview.index(catalog: modelCatalog, activation: providerActivation())
        let state = ModelSetupState(index: index, choices: modelSetupChoices(), protectedIDs: [])
        return ProjectModelRouting.route(
            for: task, preferences: editor.projectModelPreferences, state: state, isEnabled: { self.isModelEnabled($0) }
        ).modelID
    }

    /// An explicit model wins; without one the routed model for the task, when the tool offers it, else `fallback`.
    func generationModelID(
        requested: String?,
        task: GenerationTask?,
        editor: EditorViewModel,
        available: [String],
        fallback: String?
    ) -> String? {
        if let requested { return requested }
        if let task, let routed = routedModelID(for: task, editor: editor), available.contains(routed) { return routed }
        return fallback
    }

    /// The model's main use case, for a request whose inputs don't name one.
    func primaryTask(of modelID: String) -> GenerationTask? {
        ModelCatalogOverview.index(catalog: modelCatalog, activation: providerActivation()).listing(modelID)?.tasks.first
    }

    static func videoRequestTask(_ args: [String: Any]) -> GenerationTask {
        GenerationTaskInference.video(
            startFrame: args.string("startFrameMediaRef") != nil,
            endFrame: args.string("endFrameMediaRef") != nil,
            references: !args.stringArray("referenceImageMediaRefs").isEmpty
                || !args.stringArray("referenceVideoMediaRefs").isEmpty
                || !args.stringArray("referenceAudioMediaRefs").isEmpty,
            sourceVideo: args.string("sourceVideoMediaRef") != nil
        )
    }

    static func audioRequestTask(_ args: [String: Any]) -> GenerationTask? {
        GenerationTaskInference.audio(
            voice: args.string("voice") != nil,
            lyrics: args.string("lyrics") != nil,
            instrumental: args.bool("instrumental") != nil
        )
    }
}
