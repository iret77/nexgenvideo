import Foundation

extension ToolExecutor {
    /// The runnable project preference for the task, else the setup's first runnable model.
    func routedModelID(for task: GenerationTask, editor: EditorViewModel) throws -> String? {
        let index = try modelIndex()
        let state = ModelSetupState(index: index, choices: modelSetupChoices(), protectedIDs: [])
        return ProjectModelRouting.route(
            for: task, preferences: editor.projectModelPreferences, state: state, isEnabled: { self.isModelEnabled($0) }
        ).modelID
    }

    struct GenerationModel {
        let id: String
        /// The user's choice this request deviates from; the user confirms the request then.
        let replacedChoice: SpendModelRequirement?
    }

    /// A model the agent names; without one the user's one-time choice for the task in this chat session, then the
    /// routed model, when the tool offers it, else `fallback`. The job uses up a one-time choice either way. Any
    /// result that isn't the user's one-time or project choice names that choice; a setup default is none.
    func generationModel(
        requested: String?,
        task: GenerationTask?,
        editor: EditorViewModel,
        origin: ToolCallOrigin,
        available: [String],
        fallback: String?
    ) throws -> GenerationModel? {
        let oneTime = task.flatMap { reserveOneTimeModelID(for: $0, editor: editor, origin: origin) }
        let offered = [oneTime, try task.flatMap { try routedModelID(for: $0, editor: editor) }].compactMap { $0 }
        guard let id = requested ?? offered.first(where: available.contains) ?? fallback else { return nil }
        let preferences = editor.projectModelPreferences
        guard let task, let chosen = oneTime ?? (preferences.isUnreadable ? nil : preferences.modelID(for: task)) else {
            return GenerationModel(id: id, replacedChoice: nil)
        }
        let index = try modelIndex()
        guard !PipelineStoryboardSketchModel.isSameModel(id, chosen, index: index) else {
            return GenerationModel(id: id, replacedChoice: nil)
        }
        return GenerationModel(id: id, replacedChoice: SpendModelRequirement(
            modelId: chosen, modelName: index.listing(chosen)?.displayName ?? ModelCatalog.deriveLogicalId(chosen),
            source: oneTime == nil ? "this project" : "this time only", unavailableReason: nil, isUserChoice: true))
    }

    /// The chat session's one-time model for the task, reserved for the current generation job; none outside a job.
    func reserveOneTimeModelID(for task: GenerationTask, editor: EditorViewModel, origin: ToolCallOrigin) -> String? {
        guard let job = OneTimeModelJob.current else { return nil }
        return editor.agentService.reserveOneTimeModelChoice(for: task, sessionID: origin.chatSessionID, job: job.id)
    }

    /// Runs a generation tool call as one job. Its result ends the one-time model choices it reserved, unless a spend
    /// approval took the job over; then the approved run's result does. Batch entries are jobs of their own.
    func finishingOneTimeModelChoices(
        _ editor: EditorViewModel,
        _ generation: @MainActor () async throws -> ToolResult
    ) async throws -> ToolResult {
        let job = OneTimeModelJob()
        do {
            let result = try await OneTimeModelJob.$current.withValue(job) { try await generation() }
            if !job.isHandedOff { editor.agentService.finishOneTimeModelJob(job.id, succeeded: !result.isError) }
            return result
        } catch {
            if !job.isHandedOff { editor.agentService.finishOneTimeModelJob(job.id, succeeded: false) }
            throw error
        }
    }

    /// A spend approval's run settles the job that opened it: the approved generation's result ends its one-time
    /// choices, a failure, decline or cancellation releases them.
    static func settlingOneTimeModelJob(
        _ job: OneTimeModelJob?,
        _ editor: EditorViewModel,
        _ run: @MainActor () async throws -> ToolResult
    ) async throws -> ToolResult {
        guard let job else { return try await run() }
        do {
            let result = try await run()
            editor.agentService.finishOneTimeModelJob(job.id, succeeded: !result.isError)
            return result
        } catch {
            editor.agentService.finishOneTimeModelJob(job.id, succeeded: false)
            throw error
        }
    }

    /// The model's main use case, for a request whose inputs don't name one.
    func primaryTask(of modelID: String) throws -> GenerationTask? {
        try modelIndex().listing(modelID)?.tasks.first
    }

    /// The use cases of the model the call's valid compile token was made for.
    func compiledModelTasks(_ args: [String: Any]) throws -> [GenerationTask] {
        guard let token = args.string("compileToken"), let prompt = args.string("prompt"),
              let modelID = PromptCompiler.rememberedModelID(token: token, text: prompt) else { return [] }
        return try modelIndex().listing(modelID)?.tasks ?? []
    }

    /// The use case of a generate_video call. Its inputs can't tell extending a source video from editing it,
    /// so the model its prompt was compiled for decides.
    func videoRequestTask(compiled args: [String: Any]) throws -> GenerationTask {
        try Self.videoRequestTask(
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

    /// An audio call that gives only a video source names no use case: the chat session's unused one-time choice
    /// of a model that scores video names it.
    static func videoSourcedAudioTask(
        _ args: [String: Any],
        choices: [OneTimeModelChoice],
        sessionID: UUID?,
        scoresVideo: (String) -> Bool
    ) -> GenerationTask? {
        guard args.string("videoSourceMediaRef") != nil
                || (args.int("videoSourceStartFrame") != nil && args.int("videoSourceEndFrame") != nil) else {
            return nil
        }
        return choices.first(where: {
            $0.sessionID == sessionID && $0.task.medium == .audio && $0.reservedBy == nil && scoresVideo($0.modelID)
        })?.task
    }

    /// The use case of a generate_audio call. A model the agent names decides it, so a pending one-time choice for
    /// another use case stays unused; without one the inputs, the compiled prompt, then a one-time choice name it.
    func audioRequestTask(
        _ args: [String: Any],
        requestedModelID: String?,
        choices: [OneTimeModelChoice],
        sessionID: UUID?,
        scoresVideo: (String) -> Bool
    ) throws -> GenerationTask? {
        let named = Self.audioRequestTask(args)
        if let requestedModelID {
            let tasks = try modelIndex().listing(requestedModelID)?.tasks.filter { $0.medium == .audio } ?? []
            return tasks.first { $0 == named } ?? tasks.first
        }
        return try named
            ?? compiledModelTasks(args).first(where: { $0.medium == .audio })
            ?? Self.videoSourcedAudioTask(args, choices: choices, sessionID: sessionID, scoresVideo: scoresVideo)
    }

    static func audioRequestTask(_ args: [String: Any]) -> GenerationTask? {
        GenerationTaskInference.audio(
            voice: args.string("voice") != nil,
            lyrics: args.string("lyrics") != nil,
            instrumental: args.bool("instrumental") != nil
        )
    }
}
