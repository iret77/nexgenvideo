import Foundation
import Testing

@testable import NexGenVideo

@MainActor
@Suite("Project model preference: routing, list_models and propose_model")
struct ProjectModelRoutingTests {
    private static let modelIDs = [
        "bytedance/seedance-2.5/text-to-video",
        "bytedance/seedance-2.0/text-to-video",
        "fal-ai/bytedance/seedance/v1/pro/text-to-video",
        "fal-ai/kling-video/v2.5-turbo/pro/text-to-video",
        "fal-ai/minimax/hailuo-02/standard/text-to-video",
        "fal-ai/veo3",
    ]
    /// The automatic text-to-video setup for this catalog, as pinned by the list_models suite.
    private static let automatic = [
        "bytedance/seedance-2.5/text-to-video",
        "fal-ai/kling-video/v2.5-turbo/pro/text-to-video",
        "fal-ai/minimax/hailuo-02/standard/text-to-video",
        "fal-ai/veo3",
    ]
    private static let outsideSetup = "bytedance/seedance-2.0/text-to-video"
    private static let outsideSetups: Set<String> = [outsideSetup, "fal-ai/bytedance/seedance/v1/pro/text-to-video"]

    private func catalog() throws -> ModelCatalog {
        let catalog = ModelCatalog()
        catalog.load(entries: try Self.modelIDs.map { id in try #require(FalModelRegistry.model(for: id)?.entry) })
        return catalog
    }

    private func state(
        activation: ProviderActivation = ProviderActivation(active: [.init(provider: .fal, transport: .api)])
    ) async throws -> ModelSetupState {
        ModelSetupState(
            index: try await catalog().currentIndex(activation: activation),
            choices: ModelSetupChoices(),
            protectedIDs: []
        )
    }

    private func harness(enabled: Set<String> = Set(ProjectModelRoutingTests.automatic)) throws -> ToolHarness {
        let catalog = try catalog()
        let executor: @MainActor (EditorViewModel) -> ToolExecutor = { editor in
            ToolExecutor(
                editor: editor,
                enforceHardGates: false,
                providerActivation: { ProviderActivation(active: [.init(provider: .fal, transport: .api)]) },
                modelCatalog: catalog,
                catalogReadiness: { false },
                catalogDiscoveryProgress: { .idle },
                isModelEnabled: { enabled.contains($0) },
                modelSetupChoices: { ModelSetupChoices() }
            )
        }
        // The agent confirms model choices against the same catalog the tools offer them from.
        let editor = EditorViewModel(agentService: AgentService(refreshBackendStatusOnInit: false, toolExecutorFactory: executor))
        return ToolHarness(editor: editor, executor: executor(editor))
    }

    private func listModels(_ harness: ToolHarness, _ args: [String: Any]) async throws -> [String: Any] {
        try #require(try await harness.runOK("list_models", args: args) as? [String: Any])
    }

    private func ids(_ response: [String: Any]) -> [String] {
        (response["models"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }

    // MARK: - Routing precedence

    @Test("a usable project preference wins over the setup default; without one the setup default applies")
    func projectPreferenceWins() async throws {
        let state = try await state()
        let enabled = Set(Self.automatic)
        let none = ProjectModelRouting.route(
            for: .videoFromText, preferences: ProjectModelPreferences(), state: state, isEnabled: { enabled.contains($0) })
        #expect(none.source == .setup)
        #expect(none.modelID == Self.automatic[0])
        #expect(none.problem == nil && !none.fallsBack)

        let veo = ProjectModelRouting.route(
            for: .videoFromText, preferences: ProjectModelPreferences([.videoFromText: "fal-ai/veo3"]),
            state: state, isEnabled: { enabled.contains($0) })
        #expect(veo.source == .project)
        #expect(veo.modelID == "fal-ai/veo3")
        #expect(veo.setupDefaultID == Self.automatic[0])
        #expect(veo.problem == nil && !veo.fallsBack)

        let outside = ProjectModelRouting.route(
            for: .videoFromText, preferences: ProjectModelPreferences([.videoFromText: Self.outsideSetup]),
            state: state, isEnabled: { enabled.contains($0) })
        #expect(outside.source == .project && outside.modelID == Self.outsideSetup,
                "a project's choice counts as enabled for the project, also outside the setup")
        #expect(outside.problem == nil)
    }

    @Test("a preferred model that can't be used falls back to the setup default with the reason")
    func unavailablePreferenceFallsBack() async throws {
        let state = try await state()
        let enabled = Set(Self.automatic)
        let cases: [(GenerationTask, String, ProjectModelRoute.Problem, String?)] = [
            (.videoFromText, "fal-ai/retired-model", .notInCatalog, Self.automatic[0]),
            (.music, "fal-ai/veo3", .taskUnsupported, nil),
        ]
        for (task, preferred, problem, fallback) in cases {
            let route = ProjectModelRouting.route(
                for: task, preferences: ProjectModelPreferences([task: preferred]), state: state,
                isEnabled: { enabled.contains($0) })
            #expect(route.preferredID == preferred)
            #expect(route.problem == problem, "\(preferred)")
            #expect(route.fallsBack && route.source == .setup)
            #expect(route.modelID == fallback, "\(preferred)")
        }

        let offline = ProjectModelRouting.route(
            for: .videoFromText, preferences: ProjectModelPreferences([.videoFromText: "fal-ai/veo3"]),
            state: try await self.state(activation: ProviderActivation(active: [])), isEnabled: { _ in true })
        #expect(offline.problem == .notRunnable)
        #expect(offline.modelID == nil && offline.fallsBack)

        let unreadable = ProjectModelRouting.route(
            for: .videoFromText, preferences: ProjectModelPreferences.decode(Data("broken".utf8)), state: state,
            isEnabled: { enabled.contains($0) })
        #expect(unreadable.preferredID == nil && unreadable.source == .setup)
        #expect(unreadable.modelID == Self.automatic[0])
    }

    @Test("Project Settings marks a fallback and offers the setup's models, then every other runnable one")
    func settingsProjection() async throws {
        let state = try await state()
        let enabled = Set(Self.automatic)
        let preferences = ProjectModelPreferences([.videoFromText: "fal-ai/retired-model"])
        let projection = ProjectModelPreferencesProjection(
            preferences: preferences, state: state, catalogLoaded: true, isEnabled: { enabled.contains($0) })
        let row = try #require(projection.rows.first)
        #expect(projection.rows.count == 1 && row.task == .videoFromText)
        #expect(Array(row.choices.map(\.id).prefix(Self.automatic.count)) == Self.automatic)
        #expect(Set(row.choices.map(\.id).dropFirst(Self.automatic.count)) == Self.outsideSetups,
                "runnable models outside the setup follow it")
        let warning = try #require(row.warning)
        let defaultName = try #require(row.setupDefaultName)
        #expect(warning.contains("retired-model can't be used."))
        #expect(warning.contains("Using \(defaultName) from the setup."))
        #expect(projection.addable.isEmpty, "the only task with a setup already has a preference")

        let loading = ProjectModelPreferencesProjection(
            preferences: preferences, state: state, catalogLoaded: false, isEnabled: { enabled.contains($0) })
        #expect(loading.rows.first?.warning == nil, "no fallback warning before the catalog loads")

        let empty = ProjectModelPreferencesProjection(
            preferences: ProjectModelPreferences(), state: state, catalogLoaded: true, isEnabled: { enabled.contains($0) })
        #expect(empty.rows.isEmpty)
        #expect(empty.addable.map(\.task) == [.videoFromText])
        #expect(empty.addable.first?.choices.map(\.id).count == Self.modelIDs.count)
        #expect(Array(empty.addable.first?.choices.map(\.id).prefix(Self.automatic.count) ?? []) == Self.automatic)
    }

    // MARK: - list_models

    @Test("list_models lists the project's preferred model first and as binding")
    func listModelsHonorsPreference() async throws {
        let tools = try harness()
        tools.editor.projectModelPreferences = ProjectModelPreferences([.videoFromText: "fal-ai/veo3"])
        let response = try await listModels(tools, ["task": "video_from_text"])
        #expect(ids(response) == ["veo3", "bytedance/seedance-2.5/text-to-video",
                                  "kling-video/v2.5-turbo/pro/text-to-video", "minimax/hailuo-02/standard/text-to-video"])
        let first = try #require((response["models"] as? [[String: Any]])?.first)
        #expect(first["projectPreference"] as? Bool == true)
        #expect(response["choice"] as? String == "project")
        let preference = try #require(response["project_preference"] as? [String: Any])
        #expect(preference["model"] as? String == "veo3" && preference["usable"] as? Bool == true)
        #expect((response["pick"] as? String)?.contains("propose_model") == true)

        let summary = try await listModels(tools, [:])
        let setup = try #require((summary["setups"] as? [[String: Any]])?.first)
        #expect((setup["models"] as? [String])?.first == "veo3")
        #expect(setup["choice"] as? String == "project")
    }

    @Test("a preferred model outside the setup is listed first, usable and routed in the project")
    func preferenceOutsideSetupIsUsable() async throws {
        let tools = try harness()
        tools.editor.projectModelPreferences = ProjectModelPreferences([.videoFromText: Self.outsideSetup])
        let response = try await listModels(tools, ["task": "video_from_text"])
        #expect(ids(response) == ([Self.outsideSetup] + Self.automatic).map(ModelCatalog.deriveLogicalId))
        #expect(response["choice"] as? String == "project")
        let preference = try #require(response["project_preference"] as? [String: Any])
        #expect(preference["usable"] as? Bool == true)
        let search = try await listModels(tools, ["task": "video_from_text", "capabilities": ["native_audio"]])
        let outside = try #require((search["models"] as? [[String: Any]])?.first {
            $0["id"] as? String == ModelCatalog.deriveLogicalId(Self.outsideSetup)
        })
        #expect(outside["inSetup"] as? Bool == false && outside["usable"] as? Bool == true)
        #expect(try tools.executor.routedModelID(for: .videoFromText, editor: tools.editor) == Self.outsideSetup)
    }

    @Test("list_models falls back to a pick by fit and reports why the preference can't be used")
    func listModelsReportsFallback() async throws {
        let tools = try harness()
        tools.editor.projectModelPreferences = ProjectModelPreferences([.videoFromText: "fal-ai/retired-model"])
        let response = try await listModels(tools, ["task": "video_from_text"])
        #expect(ids(response) == Self.automatic.map(ModelCatalog.deriveLogicalId))
        #expect(response["choice"] as? String == "fit")
        let preference = try #require(response["project_preference"] as? [String: Any])
        #expect(preference["usable"] as? Bool == false)
        #expect(preference["reason"] as? String == "not_in_catalog")
        #expect((preference["note"] as? String)?.contains("pick from the setup by fit") == true)

        let plain = try await listModels(try harness(), ["task": "video_from_text"])
        #expect(plain["choice"] as? String == "fit")
        #expect(plain["project_preference"] == nil)
    }

    // MARK: - generate_* without a model

    @Test("a generate call without a model uses the runnable project preference, then the setup default")
    func generateDefaultPrecedence() async throws {
        let tools = try harness()
        try await tools.executor.awaitModelIndex()
        func pick(_ requested: String? = nil, task: GenerationTask? = .videoFromText,
                  available: [String] = ProjectModelRoutingTests.modelIDs) throws -> String? {
            try tools.executor.generationModel(
                requested: requested, task: task, editor: tools.editor, origin: .direct, available: available,
                fallback: "catalog-first")?.id
        }
        func replaced(_ requested: String?) throws -> String? {
            try tools.executor.generationModel(
                requested: requested, task: .videoFromText, editor: tools.editor, origin: .direct,
                available: Self.modelIDs, fallback: nil)?.replacedChoice?.modelId
        }
        #expect(try pick() == Self.automatic[0], "setup default without a project preference")
        #expect(try replaced(Self.automatic[1]) == nil, "a setup default is not the user's choice")

        tools.editor.projectModelPreferences = ProjectModelPreferences([.videoFromText: "fal-ai/veo3"])
        #expect(try replaced(Self.automatic[1]) == "fal-ai/veo3", "the agent's model replaces the user's choice")
        #expect(try replaced(nil) == nil)
        #expect(try replaced("fal-ai/veo3") == nil)
        #expect(try pick() == "fal-ai/veo3", "the project preference comes first")
        #expect(try tools.executor.routedModelID(for: .videoFromText, editor: tools.editor) == "fal-ai/veo3")
        #expect(try pick(Self.automatic[1]) == Self.automatic[1], "an explicit model wins")
        #expect(try pick(task: .music) == "catalog-first", "no setup serves the task")
        #expect(try pick(task: nil) == "catalog-first", "the request names no single use case")
        #expect(try pick(available: ["fal-ai/other"]) == "catalog-first", "the tool doesn't offer the routed model")

        tools.editor.projectModelPreferences = ProjectModelPreferences([.videoFromText: Self.outsideSetup])
        #expect(try pick() == Self.outsideSetup, "a preference outside the user's setups is binding in the project")
        tools.editor.projectModelPreferences = ProjectModelPreferences([.videoFromText: "fal-ai/retired-model"])
        #expect(try pick() == Self.automatic[0], "a preference missing from the catalog falls back to the setup default")
    }

    @Test("This Time Only holds the chosen model for the next generation of its use case in the asking chat session")
    func oneTimeChoiceHoldsForItsJob() async throws {
        let tools = try harness()
        try await tools.executor.awaitModelIndex()
        tools.editor.setPreferredModel("fal-ai/veo3", for: .videoFromText)
        let kling = "fal-ai/kling-video/v2.5-turbo/pro/text-to-video"
        let plan = ProjectModelChoicePlan(task: .videoFromText, modelIDs: Self.automatic,
                                          proposedID: kling, currentID: "fal-ai/veo3")
        let session = UUID()
        let always = try plan.decision(from: ["model": [kling], "scope": ["always"]])
        #expect(plan.oneTimeChoice(for: always, sessionID: session) == nil)
        let once = try plan.decision(from: ["model": [kling], "scope": ["this_time"]])
        #expect(plan.oneTimeChoice(for: once, sessionID: nil) == nil)
        let choice = try #require(plan.oneTimeChoice(for: once, sessionID: session))
        #expect(choice == OneTimeModelChoice(sessionID: session, task: .videoFromText, modelID: kling))
        tools.editor.agentService.rememberOneTimeModelChoice(choice)

        let origin = ToolCallOrigin.inAppChat(sessionID: session)
        let service = tools.editor.agentService
        /// One generation tool call: it picks its model, then ends with `result`, or hands its job to a spend card.
        func job(_ origin: ToolCallOrigin, _ result: ToolResult = .ok("Generated."),
                 handOff: Bool = false) async throws -> String? {
            var picked: String?
            _ = try await tools.executor.finishingOneTimeModelChoices(tools.editor) {
                picked = try tools.executor.generationModel(
                    requested: nil, task: .videoFromText, editor: tools.editor, origin: origin,
                    available: Self.modelIDs, fallback: nil)?.id
                if handOff { OneTimeModelJob.current?.isHandedOff = true }
                return result
            }
            return picked
        }
        #expect(try await job(.inAppChat(sessionID: UUID())) == "fal-ai/veo3", "another chat keeps the project's model")
        #expect(try await job(.direct) == "fal-ai/veo3")
        #expect(try await job(origin, .error("Provider failed.")) == kling, "the matching generation uses the one-time model")
        #expect(try await job(origin, .error("Provider failed.")) == kling, "a failed generation keeps it for the retry")

        #expect(try await job(origin, .suspended("The spend approval card is open."), handOff: true) == kling)
        let cardJob = try #require(service.oneTimeModelChoices.first?.reservedBy, "the open card keeps it for its job")
        #expect(try await job(origin) == "fal-ai/veo3", "another job meanwhile routes as usual")
        service.finishOneTimeModelJob(cardJob, succeeded: false)
        #expect(service.oneTimeModelChoices.first?.reservedBy == nil, "a failed or declined card run releases it")

        #expect(try await job(origin) == kling)
        #expect(service.oneTimeModelChoices.isEmpty, "the successful generation used it up")
        #expect(try await job(origin) == "fal-ai/veo3", "the next job uses the project's model again")
    }

    @Test("the spend card's approved run, not its opening, ends a This Time Only choice")
    func spendCardRunSettlesTheOneTimeChoice() async throws {
        let tools = try harness()
        try await tools.executor.awaitModelIndex()
        let service = tools.editor.agentService
        let session = UUID()
        let kling = "fal-ai/kling-video/v2.5-turbo/pro/text-to-video"
        let origin = ToolCallOrigin.inAppChat(sessionID: session)
        let option = SpendOption(modelId: kling, modelName: "Kling",
                                 target: .init(modelId: kling, provider: .fal, endpoint: kling, binding: nil),
                                 requiresCatalogAvailability: false)
        var outcome = ToolResult.error("Provider failed.")
        /// A generate call that takes the one-time model and opens the spend card for it.
        func openCard() async throws {
            let result = try await tools.executor.finishingOneTimeModelChoices(tools.editor) {
                #expect(try tools.executor.generationModel(
                    requested: nil, task: .videoFromText, editor: tools.editor, origin: origin,
                    available: Self.modelIDs, fallback: nil)?.id == kling)
                return try await tools.executor.withSpendApproval(
                    tools.editor, currentModelId: kling, currentModelName: "Kling", actionLabel: "Generate video",
                    selectionScope: .video, pipelineTool: .generateVideo, origin: origin,
                    alternatives: { [] }, exactOptions: { [option] }, recommendedTarget: option.target,
                    execute: { _, _ in outcome })
            }
            #expect(result.turnDisposition == .suspendTurn)
            #expect(service.oneTimeModelChoices.first?.reservedBy != nil, "the open card keeps the choice")
        }
        func approve() async {
            await service.approveSpend(option, recordSelection: false)
            for _ in 0..<1_000 where service.spendApprovalIsRunning { await Task.yield() }
            #expect(!service.spendApprovalIsRunning)
        }
        service.rememberOneTimeModelChoice(OneTimeModelChoice(sessionID: session, task: .videoFromText, modelID: kling))

        try await openCard()
        service.declineSpend()
        #expect(service.oneTimeModelChoices.first?.reservedBy == nil, "a declined card releases it")

        try await openCard()
        await approve()
        #expect(service.oneTimeModelChoices.first?.reservedBy == nil, "a failed run releases it for the retry")

        outcome = .ok("Generated.")
        try await openCard()
        await approve()
        #expect(service.oneTimeModelChoices.isEmpty, "the approved run's success used it up")
    }

    @Test("a one-time choice goes to the first matching batch entry and ends with that item's result")
    func oneTimeChoiceInABatch() {
        let service = AgentService()
        let session = UUID()
        let kling = "fal-ai/kling-video/v2.5-turbo/pro/text-to-video"
        service.rememberOneTimeModelChoice(OneTimeModelChoice(sessionID: session, task: .videoFromText, modelID: kling))
        let first = UUID(), second = UUID()
        #expect(service.reserveOneTimeModelChoice(for: .videoFromText, sessionID: session, job: first) == kling)
        #expect(service.reserveOneTimeModelChoice(for: .videoFromText, sessionID: session, job: second) == nil,
                "the second entry of the same use case routes as usual")

        service.holdOneTimeModelJobs(["item-1": first, "item-2": second], forBatch: "batch-a")
        service.replaceGenerationBatchPresentation(oldID: "batch-a", newID: "batch-b")
        service.completeGenerationBatch("batch-b", message: "Declined.")
        #expect(service.oneTimeModelChoices.first?.reservedBy == nil, "a declined batch releases it")

        #expect(service.reserveOneTimeModelChoice(for: .videoFromText, sessionID: session, job: first) == kling)
        service.holdOneTimeModelJobs(["item-1": first], forBatch: "batch-c")
        service.completeGenerationBatch("batch-c", message: "Settled.", completedItemIDs: ["item-2"])
        #expect(service.oneTimeModelChoices.first?.reservedBy == nil, "a failed item releases it for the retry")

        #expect(service.reserveOneTimeModelChoice(for: .videoFromText, sessionID: session, job: first) == kling)
        service.holdOneTimeModelJobs(["item-1": first], forBatch: "batch-d")
        service.completeGenerationBatch("batch-d", message: "Settled.", completedItemIDs: ["item-1"])
        #expect(service.oneTimeModelChoices.isEmpty, "the completed item used it up")
    }

    @Test("a blocked item whose job can still deliver keeps its one-time choice until the final result")
    func resumableItemKeepsItsOneTimeChoice() {
        let service = AgentService()
        let session = UUID(), job = UUID()
        let kling = "fal-ai/kling-video/v2.5-turbo/pro/text-to-video"
        service.rememberOneTimeModelChoice(OneTimeModelChoice(sessionID: session, task: .videoFromText, modelID: kling))
        #expect(service.reserveOneTimeModelChoice(for: .videoFromText, sessionID: session, job: job) == kling)
        service.holdOneTimeModelJobs(["item-1": job], forBatch: "batch")
        service.completeGenerationBatch("batch", message: "Settled.", openItemIDs: ["item-1"])
        #expect(service.oneTimeModelChoices.first?.reservedBy == job)
        #expect(service.reserveOneTimeModelChoice(for: .videoFromText, sessionID: session, job: UUID()) == nil,
                "another job can't take it meanwhile")
        service.completeGenerationBatchItem("item-1", batchID: "batch")
        #expect(service.oneTimeModelChoices.isEmpty)
    }

    @Test("an audio call that names its model never takes a pending choice of another use case")
    func namedAudioModelKeepsThePendingChoice() async throws {
        let effects = "fal-ai/elevenlabs/sound-effects", music = "fal-ai/elevenlabs/music"
        let catalog = ModelCatalog()
        catalog.load(entries: try [effects, music].map { id in try #require(FalModelRegistry.model(for: id)?.entry) })
        let tools = ToolHarness(
            providerActivation: { ProviderActivation(active: [.init(provider: .fal, transport: .api)]) },
            modelCatalog: catalog, catalogReadiness: { false }, isModelEnabled: { _ in true })
        try await tools.executor.awaitModelIndex()
        let session = UUID()
        let pending = [OneTimeModelChoice(sessionID: session, task: .music, modelID: music)]
        func task(_ requested: String?) throws -> GenerationTask? {
            try tools.executor.audioRequestTask(["videoSourceMediaRef": "media-1"], requestedModelID: requested,
                choices: pending, sessionID: session, scoresVideo: { $0 == music })
        }
        #expect(try task(nil) == .music)
        #expect(try task(effects) == .soundEffect)
    }

    @Test("an audio call with only a video source follows the chat's one-time choice of a model that scores video")
    func videoSourcedAudioFollowsTheOneTimeChoice() {
        let session = UUID()
        let scoring = "fal-ai/video-scoring-music", textOnly = "fal-ai/text-only-speech"
        let choices = [OneTimeModelChoice(sessionID: session, task: .speech, modelID: textOnly),
                       OneTimeModelChoice(sessionID: session, task: .music, modelID: scoring)]
        func task(_ args: [String: Any], session sessionID: UUID? = nil,
                  choices offered: [OneTimeModelChoice]? = nil) -> GenerationTask? {
            ToolExecutor.videoSourcedAudioTask(args, choices: offered ?? choices, sessionID: sessionID ?? session,
                                               scoresVideo: { $0 == scoring })
        }
        let video: [String: Any] = ["shotId": "shot-1", "videoSourceMediaRef": "media-1"]
        #expect(task(video) == .music)
        #expect(task(["videoSourceStartFrame": 0, "videoSourceEndFrame": 48]) == .music, "a timeline span is a video source")
        #expect(task(["shotId": "shot-1", "prompt": "calm strings"]) == nil, "no video source")
        #expect(task(video, session: UUID()) == nil, "another chat's choice")
        var reserved = choices[1]
        reserved.reservedBy = UUID()
        #expect(task(video, choices: [choices[0], reserved]) == nil, "a choice another job uses")
    }

    @Test("a picker starts a job with the model the agent routes to: the project preference, else the setup default")
    func pickerFollowsTheRoute() async throws {
        let tools = try harness()
        try await tools.executor.awaitModelIndex()
        let state = try await state()
        let enabled = Set(Self.automatic)
        func start(_ tasks: [GenerationTask], offered: [String] = ProjectModelRoutingTests.modelIDs) -> String? {
            ProjectModelRouting.routedModelID(
                for: tasks, offered: offered, preferences: tools.editor.projectModelPreferences, state: state,
                isEnabled: { enabled.contains($0) })
        }
        tools.editor.setPreferredModel("fal-ai/veo3", for: .videoFromText)
        #expect(start([.videoFromText]) == "fal-ai/veo3")
        #expect(try start([.videoFromText]) == tools.executor.routedModelID(for: .videoFromText, editor: tools.editor))

        tools.editor.setPreferredModel(nil, for: .videoFromText)
        #expect(start([.videoFromText]) == Self.automatic[0], "Use Setup Default hands the next job to the setup default")
        #expect(try start([.videoFromText]) == tools.executor.routedModelID(for: .videoFromText, editor: tools.editor))
        #expect(start([.music, .videoFromText]) == Self.automatic[0], "a use case without a setup yields to the next one")
        #expect(start([.videoFromText], offered: ["fal-ai/veo3"]) == nil, "the picker doesn't offer the routed model")
    }

    @Test("a model picked for one job stops overriding the route once it is the project's preference")
    func pickReleasedWhenItBecomesThePreference() async throws {
        let setup = try await state()
        let enabled = Set(Self.automatic)
        func released(_ id: String, _ preferences: ProjectModelPreferences,
                      tasks: [GenerationTask] = [.videoFromText]) -> Bool {
            ProjectModelRouting.isRoutedPreference(
                id, for: tasks, offered: Self.modelIDs, preferences: preferences, state: setup,
                isEnabled: { enabled.contains($0) })
        }
        #expect(released("fal-ai/veo3", ProjectModelPreferences([.videoFromText: "fal-ai/veo3"])),
                "Always in This Project makes the pick the route")
        #expect(!released("fal-ai/veo3", ProjectModelPreferences()), "a This Time Only pick keeps overriding")
        #expect(!released(Self.automatic[0], ProjectModelPreferences()),
                "a pick that only matches the setup default keeps overriding")
        #expect(!released("fal-ai/veo3", ProjectModelPreferences([.videoFromText: Self.automatic[1]])),
                "another preferred model leaves the pick")
        #expect(!released("fal-ai/retired-model", ProjectModelPreferences([.videoFromText: "fal-ai/retired-model"])),
                "a preference that can't be used doesn't route, so the pick stays")
    }

    @Test("an input that changes the request's use case hands the job to that use case's routed model")
    func newInputFollowsItsUseCase() {
        let listings = [
            ModelSetupFixture.listing("kling/v3-pro", family: "kling", generation: "3",
                                      tasks: [.videoFromText, .videoFromStartFrame]),
            ModelSetupFixture.listing("seedance/2.5", family: "seedance", generation: "2.5",
                                      tasks: [.videoFromText, .videoFromStartFrame, .videoFromReferences]),
        ]
        let state = ModelSetupState(index: ModelSetupFixture.index(listings, unrunnable: []),
                                    choices: ModelSetupChoices(), protectedIDs: [])
        let preferences = ProjectModelPreferences([.videoFromText: "kling/v3-pro", .videoFromStartFrame: "seedance/2.5"])
        func start(startFrame: Bool) -> String? {
            ProjectModelRouting.routedModelID(
                for: [GenerationTaskInference.video(startFrame: startFrame, endFrame: false, references: false,
                                                    sourceVideo: false)],
                offered: listings.map(\.id), preferences: preferences, state: state, isEnabled: { _ in true })
        }
        #expect(start(startFrame: false) == "kling/v3-pro")
        #expect(start(startFrame: true) == "seedance/2.5", "a start frame switches to the start-frame preference")
    }

    @Test("a video input the chosen operation would not send is refused")
    func videoInputsAreSent() throws {
        let frames = ["startFrameMediaRef": "a", "endFrameMediaRef": "b"], source = ["sourceVideoMediaRef": "clip"]
        try ToolExecutor.requireVideoInputsAreSent(frames, editsSource: false, modelName: "Fixture")
        try ToolExecutor.requireVideoInputsAreSent(source, editsSource: true, modelName: "Fixture")
        for (args, editsSource) in [(["endFrameMediaRef": "b"], false), (source, false),
                                    (source.merging(["endFrameMediaRef": "b"]) { $1 }, true)] {
            #expect(throws: ToolError.self) {
                try ToolExecutor.requireVideoInputsAreSent(args, editsSource: editsSource, modelName: "Fixture")
            }
        }
    }

    @Test("a request's inputs name the use case whose model it defaults to")
    func requestTasks() {
        #expect(ToolExecutor.videoRequestTask(["prompt": "dawn"]) == .videoFromText)
        #expect(ToolExecutor.videoRequestTask(["startFrameMediaRef": "a"]) == .videoFromStartFrame)
        #expect(ToolExecutor.videoRequestTask(["startFrameMediaRef": "a", "endFrameMediaRef": "b"]) == .videoFromFirstLastFrame)
        #expect(ToolExecutor.videoRequestTask(["referenceImageMediaRefs": ["a"]]) == .videoFromReferences)
        #expect(ToolExecutor.videoRequestTask(["sourceVideoMediaRef": "a", "startFrameMediaRef": "b"]) == .videoEdit)
        #expect(GenerationTaskInference.video(
            startFrame: false, endFrame: false, references: false, sourceVideo: true, extendsSource: true) == .videoExtend)
        func panel(_ operation: VideoSourceOperationV1?, source: Bool = true) -> GenerationTask {
            GenerationTaskInference.video(startFrame: false, endFrame: false, references: false, sourceVideo: source, operation: operation)
        }
        #expect(panel(.extendForward) == .videoExtend && panel(.extendBackward) == .videoExtend)
        #expect(panel(.transform) == .videoEdit && panel(nil) == .videoEdit)
        #expect(panel(.extendForward, source: false) == .videoFromText)
        #expect(GenerationTaskInference.image(mask: true, references: true) == .imageInpaint)
        #expect(GenerationTaskInference.image(mask: false, references: true) == .imageEdit)
        #expect(GenerationTaskInference.image(mask: false, references: false) == .imageConcept)
        #expect(ToolExecutor.audioRequestTask(["voice": "Rachel"]) == .speech)
        #expect(ToolExecutor.audioRequestTask(["lyrics": "la la"]) == .music)
        #expect(ToolExecutor.audioRequestTask(["instrumental": false]) == .music)
        #expect(ToolExecutor.audioRequestTask(["prompt": "rain on a tin roof"]) == nil)
        #expect(GenerationTaskInference.upscale(video: true) == .videoUpscale)
        #expect(GenerationTaskInference.upscale(video: false) == .imageUpscale)
        #expect(GenerationTaskInference.shot(.none) == [.videoFromText, .videoFromReferences])
        #expect(GenerationTaskInference.shot(.predecessorFrame) == [.videoFromStartFrame])
        #expect(GenerationTaskInference.shot(.startEnd) == [.videoFromFirstLastFrame])
        #expect(GenerationTaskInference.shot(.nativeExtension) == [.videoExtend])
        for task in PipelineProductionPlanWriter.Conditioning.allCases.flatMap({ GenerationTaskInference.shot($0) }) {
            #expect(ProjectModelPreferences([task: "m"]).shotVideoModelID == "m", "a preference for \(task) alone must reach shot planning")
        }
    }

    @Test("a source video is extended when the call's prompt was compiled for an extension model, else edited")
    func sourceVideoOperationFollowsTheCompilation() async throws {
        let source: [String: Any] = ["sourceVideoMediaRef": "clip"]
        #expect(ToolExecutor.videoRequestTask(source, compiledTasks: [.videoExtend]) == .videoExtend)
        #expect(ToolExecutor.videoRequestTask(source, compiledTasks: [.videoEdit]) == .videoEdit)
        #expect(ToolExecutor.videoRequestTask(source) == .videoEdit, "no compilation names the operation")
        #expect(ToolExecutor.videoRequestTask(["prompt": "dawn"], compiledTasks: [.videoExtend]) == .videoFromText)

        let compiled = try await PromptCompiler.compile(
            intent: "a lighthouse at dawn", modelId: "fal-ai/veo3", modality: .video, editor: nil)
        #expect(PromptCompiler.rememberedModelID(token: compiled.token, text: compiled.text) == "fal-ai/veo3")
        #expect(PromptCompiler.rememberedModelID(token: compiled.token, text: compiled.text + " again") == nil)

        let tools = try harness()
        try await tools.executor.awaitModelIndex()
        let call: [String: Any] = ["sourceVideoMediaRef": "clip", "compileToken": compiled.token, "prompt": compiled.text]
        let tasks = try tools.executor.compiledModelTasks(call)
        #expect(tasks.contains(.videoFromText) && !tasks.contains(.videoExtend))
        #expect(try tools.executor.videoRequestTask(compiled: call) == .videoEdit)
        #expect(try tools.executor.compiledModelTasks(["compileToken": "forged", "prompt": compiled.text]).isEmpty)
    }

    @Test("a source extension renders the requested length; a source edit keeps the source's length")
    func extensionRendersTheRequestedDuration() throws {
        func policy(_ operation: VideoSourceOperationV1) -> ProviderProductionInputPolicyV1 {
            ProviderProductionInputPolicyV1(requiresSourceVideo: true, framesCountTowardImageReferenceLimit: false,
                                            framesCountTowardTotalReferenceLimit: false, sourceOperation: operation)
        }
        func length(_ args: [String: Any], _ operation: VideoSourceOperationV1) throws -> VideoDuration {
            try ToolExecutor.sourceVideoDuration(args, policy: policy(operation),
                                                 durations: VideoDurationCapabilities(discrete: [5, 10]), sourceSeconds: 8)
        }
        #expect(try length(["duration": 4], .extendForward) == .seconds(4))
        #expect(try length([:], .extendForward) == .seconds(5), "the endpoint's default without a requested length")
        #expect(try length(["duration": "auto"], .extendBackward) == .automatic)
        #expect(try length(["duration": 4], .transform) == .seconds(8))
        #expect(throws: ToolError.self) { try length(["duration": "soon"], .extendForward) }
    }

    // MARK: - The user's own model choices

    @Test("Always in This Project is offered only for a model the use case can prefer and doesn't prefer yet")
    func alwaysScopeIsOfferedOnlyWhenItChangesSomething() async throws {
        let state = try await state()
        func offers(_ id: String, _ task: GenerationTask = .videoFromText,
                    _ preferences: ProjectModelPreferences = ProjectModelPreferences()) -> Bool {
            ProjectModelRouting.canPrefer(id, for: task, preferences: preferences, state: state)
        }
        #expect(offers("fal-ai/veo3"))
        #expect(!offers("fal-ai/veo3", .videoFromText, ProjectModelPreferences([.videoFromText: "fal-ai/veo3"])),
                "already the project's preference")
        #expect(offers(Self.automatic[0], .videoFromText, ProjectModelPreferences([.videoFromText: "fal-ai/veo3"])))
        #expect(offers(Self.outsideSetup), "a runnable model outside the user's setups")
        #expect(!offers("fal-ai/retired-model"), "not in the catalog")
        #expect(!offers("fal-ai/veo3", .music), "doesn't serve the use case")
    }

    @Test("a spend approval keeps its use case through refreshes and encoding; older approvals have none")
    func spendApprovalCarriesTheUseCase() throws {
        let approval = SpendApproval(id: "spend", recommendedOptionId: "", options: [], actionLabel: "Generate video",
                                     modelTask: .videoFromStartFrame)
        #expect(approval.replacingOptions([]).modelTask == .videoFromStartFrame)
        let decoded = try JSONDecoder().decode(SpendApproval.self, from: JSONEncoder().encode(approval))
        #expect(decoded.modelTask == .videoFromStartFrame)

        let older = SpendApproval(id: "older", recommendedOptionId: "", options: [], actionLabel: "Generate video")
        let encoded = try JSONEncoder().encode(older)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("modelTask"))
        #expect(try JSONDecoder().decode(SpendApproval.self, from: encoded).modelTask == nil)
    }

    // MARK: - propose_model

    @Test("propose_model's schema rejects unknown fields, unknown tasks and missing or empty values")
    func proposeModelSchema() async throws {
        let definition = try #require(ToolDefinitions.all.first { $0.name == .proposeModel })
        #expect(Set(definition.inputSchema["required"] as? [String] ?? []) == ["task", "model", "reason"])
        #expect(definition.inputSchema["additionalProperties"] as? Bool == false)
        #expect(!ToolName.proposeModel.isDurableWrite)

        let tools = try harness()
        let valid: [String: Any] = ["task": "video_from_text", "model": "veo3", "reason": "It renders native audio."]
        let cases: [([String: Any], String)] = [
            (valid.merging(["scope": "always"]) { $1 }, "propose_model: unknown field 'scope'"),
            (valid.merging(["task": "bogus"]) { $1 }, "propose_model.task: expected one of image_concept"),
            (valid.filter { $0.key != "reason" }, "propose_model: missing required field 'reason'"),
            (valid.filter { $0.key != "model" }, "propose_model: missing required field 'model'"),
            (valid.merging(["model": ""]) { $1 }, "propose_model.model: expected at least 1 character(s)"),
            (valid.merging(["reason": 3]) { $1 }, "propose_model.reason: expected string"),
        ]
        for (args, message) in cases {
            let result = await tools.runRaw("propose_model", args: args)
            #expect(result.isError, "\(args)")
            #expect(ToolHarness.textOf(result).contains(message), "\(ToolHarness.textOf(result))")
        }
        #expect(tools.editor.agentService.pendingDialog == nil)
    }

    @Test("propose_model refuses a model that can't run the task and names the runnable ones")
    func proposeModelRefusesUnusableModel() async throws {
        let tools = try harness()
        let result = await tools.runRaw("propose_model", args: [
            "task": "video_from_text", "model": "fal-ai/retired-model", "reason": "It renders native audio.",
        ])
        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("Runnable models: bytedance/seedance-2.5/text-to-video"))
        #expect(tools.editor.agentService.pendingDialog == nil)
    }

    @Test("propose_model presents both scopes with the proposal preselected and changes nothing yet")
    func proposeModelPresentsChoice() async throws {
        let tools = try harness()
        let result = await tools.runRaw("propose_model", args: [
            "task": "video_from_text", "model": "kling-video/v2.5-turbo/pro/text-to-video",
            "reason": "The brief needs a premium camera move.",
        ])
        #expect(!result.isError && result.turnDisposition == .suspendTurn)
        let dialog = try #require(tools.editor.agentService.pendingDialog)
        #expect(dialog.purpose == .modelChoice)
        #expect(dialog.intro == "The brief needs a premium camera move.")
        let plan = try #require(dialog.modelChoice)
        #expect(plan.task == .videoFromText)
        #expect(Array(plan.modelIDs.prefix(Self.automatic.count)) == Self.automatic)
        #expect(Set(plan.modelIDs.dropFirst(Self.automatic.count)) == Self.outsideSetups)
        #expect(plan.proposedID == "fal-ai/kling-video/v2.5-turbo/pro/text-to-video")
        #expect(plan.currentID == Self.automatic[0])
        #expect(dialog.sections.map(\.id) == ["model", "scope"])
        guard case .choices(let scopes, let multiSelect) = dialog.sections[1].kind else {
            Issue.record("scope is not a choice"); return
        }
        #expect(!multiSelect)
        #expect(scopes.map(\.id) == ["this_time", "always"])
        #expect(scopes.map(\.label) == ["This Time Only", "Always in This Project"])
        #expect(tools.editor.agentService.dialogChoiceSelections
            == ["model": ["fal-ai/kling-video/v2.5-turbo/pro/text-to-video"], "scope": ["this_time"]])
        #expect(tools.editor.projectModelPreferences == ProjectModelPreferences())

        tools.editor.agentService.submitDialog(dialog, result: AgentDialogResult(
            selectedLabels: [:], toggles: [:], direction: "",
            selectedOptionIDs: ["model": ["fal-ai/kling-video/v2.5-turbo/pro/text-to-video"]]))
        #expect(tools.editor.agentService.pendingDialog?.id == dialog.id)
        #expect(tools.editor.agentService.dialogSubmissionError
            == "Choose whether to use it this time only or always in this project.")
        #expect(tools.editor.projectModelPreferences == ProjectModelPreferences())
    }

    @Test("propose_model needs no choice when the model already is the project's preference")
    func proposeModelAlreadyPreferred() async throws {
        let tools = try harness()
        tools.editor.projectModelPreferences = ProjectModelPreferences([.videoFromText: "fal-ai/veo3"])
        let result = await tools.runRaw("propose_model", args: [
            "task": "video_from_text", "model": "veo3", "reason": "It renders native audio.",
        ])
        #expect(!result.isError && result.turnDisposition == .continueTurn)
        #expect(tools.editor.agentService.pendingDialog == nil)
    }

    // MARK: - The user's answer

    @Test("only Always in This Project changes the project's preferred model")
    func decisionScopes() throws {
        let plan = ProjectModelChoicePlan(task: .videoFromText, modelIDs: Self.automatic,
                                          proposedID: "fal-ai/veo3", currentID: Self.automatic[0])
        let editor = EditorViewModel()
        let once = try plan.decision(from: ["model": ["fal-ai/veo3"], "scope": ["this_time"]])
        plan.apply(once, editor: editor)
        #expect(editor.projectModelPreferences == ProjectModelPreferences())
        #expect(plan.agentContext(for: once).contains("generation only"))

        let always = try plan.decision(from: ["model": ["fal-ai/veo3"], "scope": ["always"]])
        plan.apply(always, editor: editor)
        #expect(editor.projectModelPreferences.modelID(for: .videoFromText) == "fal-ai/veo3")
        #expect(plan.agentContext(for: always).contains("now this project's preferred model"))

        let invalid: [[String: Set<String>]] = [
            ["model": ["fal-ai/veo3"]],
            ["scope": ["always"]],
            ["model": [Self.outsideSetup], "scope": ["always"]],
            ["model": ["fal-ai/veo3", Self.automatic[0]], "scope": ["always"]],
            ["model": ["fal-ai/veo3"], "scope": ["forever"]],
        ]
        for selections in invalid {
            #expect(throws: ToolError.self) { try plan.decision(from: selections) }
        }
    }

    @Test("a pending model choice survives encoding and a session reload")
    func pendingChoicePersists() throws {
        let plan = ProjectModelChoicePlan(task: .videoFromText, modelIDs: Self.automatic,
                                          proposedID: "fal-ai/veo3", currentID: nil)
        let dialog = plan.dialog(reason: "It renders native audio.", displayName: { ModelCatalog.deriveLogicalId($0) })
        let decoded = try JSONDecoder().decode(AgentDialog.self, from: JSONEncoder().encode(dialog))
        #expect(decoded == dialog && decoded.modelChoice == plan)
        #expect(decoded.hasSameControls(as: dialog))

        let package = FileManager.default.temporaryDirectory.appendingPathComponent("model-choice-\(UUID().uuidString).ngv")
        try Fixtures.prepareProjectPackage(at: package)
        defer { try? FileManager.default.removeItem(at: package) }
        let id = UUID()
        var session = ChatSession(id: id)
        session.decision = .init(dialog: dialog, origin: .inAppChat(sessionID: id), draft: AgentDialogDraft(),
                                 selections: plan.initialSelections)
        #expect(session.decision?.belongs(to: id) == true)
        let chat = package.appendingPathComponent(ChatSessionStore.dirName)
        try FileManager.default.createDirectory(at: chat, withIntermediateDirectories: true)
        try #require(ChatSessionStore.encodeSession(session)).write(to: chat.appendingPathComponent(id.uuidString + ".json"))
        let service = AgentService(refreshBackendStatusOnInit: false)
        service.loadSessions(from: package)
        #expect(service.pendingDialog?.modelChoice == plan)
        #expect(service.dialogChoiceSelections == plan.initialSelections)
    }
}
