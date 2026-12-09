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

    /// An explicit model wins; without one the user's one-time choice for the task in this chat session, then the
    /// routed model, when the tool offers it, else `fallback`. The generation uses up a one-time choice either way.
    func generationModelID(
        requested: String?,
        task: GenerationTask?,
        editor: EditorViewModel,
        origin: ToolCallOrigin,
        available: [String],
        fallback: String?
    ) -> String? {
        let oneTime = task.flatMap {
            editor.agentService.useOneTimeModelChoice(for: $0, sessionID: origin.chatSessionID)
        }
        if let requested { return requested }
        if let oneTime, available.contains(oneTime) { return oneTime }
        if let task, let routed = routedModelID(for: task, editor: editor), available.contains(routed) { return routed }
        return fallback
    }

    /// Runs a generation tool call; its success ends the one-time model choices it used.
    func finishingOneTimeModelChoices(
        _ editor: EditorViewModel,
        origin: ToolCallOrigin,
        _ generation: @MainActor () async throws -> ToolResult
    ) async throws -> ToolResult {
        let sessionID = origin.chatSessionID
        do {
            let result = try await generation()
            editor.agentService.finishOneTimeModelChoices(sessionID: sessionID, succeeded: !result.isError)
            return result
        } catch {
            editor.agentService.finishOneTimeModelChoices(sessionID: sessionID, succeeded: false)
            throw error
        }
    }

    /// The model's main use case, for a request whose inputs don't name one.
    func primaryTask(of modelID: String) -> GenerationTask? {
        ModelCatalogOverview.index(catalog: modelCatalog, activation: providerActivation()).listing(modelID)?.tasks.first
    }

    /// The use cases of the model the call's valid compile token was made for.
    func compiledModelTasks(_ args: [String: Any]) -> [GenerationTask] {
        guard let token = args.string("compileToken"), let prompt = args.string("prompt"),
              let modelID = PromptCompiler.rememberedModelID(token: token, text: prompt) else { return [] }
        return ModelCatalogOverview.index(catalog: modelCatalog, activation: providerActivation()).listing(modelID)?.tasks ?? []
    }

    /// The use case of a generate_video call. Its inputs can't tell extending a source video from editing it,
    /// so the model its prompt was compiled for decides.
    func videoRequestTask(compiled args: [String: Any]) -> GenerationTask {
        Self.videoRequestTask(
            args, compiledTasks: args.string("sourceVideoMediaRef") == nil ? [] : compiledModelTasks(args)
        )
    }

    static func videoRequestTask(_ args: [String: Any], compiledTasks: [GenerationTask] = []) -> GenerationTask {
        GenerationTaskInference.video(
            startFrame: args.string("startFrameMediaRef") != nil,
            endFrame: args.string("endFrameMediaRef") != nil,
            references: !args.stringArray("referenceImageMediaRefs").isEmpty
                || !args.stringArray("referenceVideoMediaRefs").isEmpty
                || !args.stringArray("referenceAudioMediaRefs").isEmpty,
            sourceVideo: args.string("sourceVideoMediaRef") != nil,
            extendsSource: compiledTasks.contains(.videoExtend)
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
