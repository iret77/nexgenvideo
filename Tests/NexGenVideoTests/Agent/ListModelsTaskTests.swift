import Foundation
import Testing

@testable import NexGenVideo

@MainActor
@Suite("list_models: setups, tag search and compact summary")
struct ListModelsTaskTests {
    private static let modelIDs = [
        "bytedance/seedance-2.5/text-to-video",
        "bytedance/seedance-2.0/text-to-video",
        "fal-ai/bytedance/seedance/v1/pro/text-to-video",
        "fal-ai/kling-video/v2.5-turbo/pro/text-to-video",
        "fal-ai/minimax/hailuo-02/standard/text-to-video",
        "fal-ai/veo3",
    ]
    /// Newest generation of each known family: Seedance 2.5 (production, verified) leads, Kling 2.5 Turbo Pro
    /// covers premium, then the remaining families.
    private static let automatic = [
        "bytedance/seedance-2.5/text-to-video",
        "fal-ai/kling-video/v2.5-turbo/pro/text-to-video",
        "fal-ai/minimax/hailuo-02/standard/text-to-video",
        "fal-ai/veo3",
    ]

    private func harness(
        choices: ModelSetupChoices = ModelSetupChoices(),
        enabled: Set<String> = Set(ListModelsTaskTests.automatic),
        discoveryRunning: Bool = false
    ) throws -> ToolHarness {
        let catalog = ModelCatalog()
        catalog.load(entries: try Self.modelIDs.map { id in try #require(FalModelRegistry.model(for: id)?.entry) })
        if discoveryRunning {
            catalog.setRuntimeCatalogDiscoveryState(RuntimeCatalogDiscoveryState(phase: .refreshing), for: .fal)
        }
        let editor = EditorViewModel()
        let executor = ToolExecutor(
            editor: editor,
            enforceHardGates: false,
            providerActivation: { ProviderActivation(active: [.init(provider: .fal, transport: .api)]) },
            modelCatalog: catalog,
            catalogReadiness: {
                Issue.record("list_models waited for model discovery")
                return false
            },
            catalogDiscoveryProgress: { CatalogDiscovery.progress(isRunning: discoveryRunning, checking: [.fal]) },
            isModelEnabled: { enabled.contains($0) },
            modelSetupChoices: { choices }
        )
        return ToolHarness(editor: editor, executor: executor)
    }

    private func body(_ harness: ToolHarness, _ args: [String: Any]) async throws -> [String: Any] {
        try #require(try await harness.runOK("list_models", args: args) as? [String: Any])
    }

    private func models(_ response: [String: Any]) -> [[String: Any]] {
        response["models"] as? [[String: Any]] ?? []
    }

    private func ids(_ response: [String: Any]) -> [String] {
        models(response).compactMap { $0["id"] as? String }
    }

    private static func logical(_ ids: [String]) -> [String] {
        ids.map(ModelCatalog.deriveLogicalId)
    }

    @Test("Production routes expose only verified unit prices and keep provider preference separate")
    func productionRoutePrices() async throws {
        let catalog = ModelCatalog(preferences: ModelPreferences())
        let runway = RunwayModelRegistry.discoveredEntries(availableModelIds: ["gen4_image_turbo", "gpt_image_2"])
        let fal = FalModelRegistry.discoveredEntries(availableModelIds: ["fal-ai/nano-banana"])
        catalog.setDiscovered([.runway: runway, .fal: fal])
        catalog.setProviderDiscoveryState(.ready(modelCount: runway.count), for: .runway)
        let activation = ProviderActivation(active: [
            .init(provider: .runway, transport: .api), .init(provider: .fal, transport: .api),
        ])
        let candidates = catalog.productionRouteCandidates(activation: activation)
        let direct = try #require(candidates.first { $0.modelID == "runway/gen4_image_turbo" })
        let hosted = try #require(candidates.first { $0.modelID == "fal-ai/nano-banana" })
        #expect(direct.candidate.preferenceScore > hosted.candidate.preferenceScore)
        #expect(candidates.allSatisfy { $0.candidate.estimatedCost == nil })

        let tools = ToolHarness(providerActivation: { activation }, modelCatalog: catalog, isModelEnabled: { _ in true })
        let response = try await body(tools, [:])
        let routes = try #require(response["production_routes"] as? [[String: Any]])
        func route(_ id: String) throws -> [String: Any] {
            try #require(routes.first { row in
                let capabilities = row["capabilities"] as? [String: Any]
                let offering = capabilities?["offering"] as? [String: Any]
                return offering?["catalog_model_id"] as? String == id
            })
        }
        for id in ["fal-ai/nano-banana", "runway/gpt_image_2"] {
            let unknown = try route(id)
            #expect(unknown["estimated_cost"] is NSNull)
            #expect(unknown["cost_status"] as? String == "unknown")
            #expect(unknown["cost_currency"] == nil)
        }
        let priced = try route("runway/gen4_image_turbo")
        #expect(priced["estimated_cost"] as? Double == 0.02)
        #expect(priced["cost_currency"] as? String == "USD")
        #expect(priced["cost_unit"] as? String == "image")
        #expect(priced["cost_status"] as? String == "known")
    }

    @Test("a task lists its automatic setup as the pool to pick from by fit, with mode and reason")
    func automaticSetup() async throws {
        let response = try await body(try harness(), ["task": "video_from_text"])
        #expect(response["task"] as? String == "video_from_text")
        #expect(ids(response) == Self.logical(Self.automatic))
        #expect(models(response).allSatisfy { $0["default"] == nil })
        #expect(response["choice"] as? String == "fit")
        let setup = try #require(response["setup"] as? [String: Any])
        #expect(setup["mode"] as? String == "automatic")
        #expect((setup["reason"] as? String)?.isEmpty == false)
        #expect(response["skipped"] == nil)
        let seedance = try #require(models(response).first)
        #expect(seedance["generation"] as? String == "2.5")
        #expect(seedance["status"] as? String == "newest")
        #expect(seedance["kind"] as? String == "model")
        #expect(seedance["capabilityTags"] as? [String] == ["native_audio"])
        #expect(seedance["offerings"] is [Any], "a task answer carries each model's capabilities")
        let pick = try #require(response["pick"] as? String)
        #expect(pick.contains("Pick by fit") && pick.contains("propose_model") && !pick.contains("models[0]"))
    }

    @Test("while discovery runs, every call answers at once from the current catalog and names unfinished providers")
    func answersDuringDiscovery() async throws {
        let tools = try harness(discoveryRunning: true)
        let calls: [[String: Any]] = [[:], ["task": "video_from_text"], ["task": "video_from_text", "tier": "premium"]]
        for args in calls {
            let response = try await body(tools, args)
            let discovery = try #require(response["discovery"] as? [String: Any])
            #expect(discovery["running"] as? Bool == true)
            #expect(discovery["pendingProviders"] as? [String] == ["fal"])
            #expect((discovery["note"] as? String)?.contains("Do not call list_models again") == true)
            #expect(!ids(response).isEmpty, "the current catalog is listed instead of waiting for discovery")
        }

        let idle = try await body(try harness(), ["task": "video_from_text"])
        let discovery = try #require(idle["discovery"] as? [String: Any])
        #expect(discovery["running"] as? Bool == false)
        #expect(discovery["pendingProviders"] == nil)
    }

    @Test("a manual setup keeps the user's order and reports the models the agent skips")
    func manualSetup() async throws {
        let choices = ModelSetupChoices(manual: [.videoFromText: [
            "fal-ai/veo3", "fal-ai/runway-gone", "bytedance/seedance-2.0/text-to-video",
        ]])
        let response = try await body(
            try harness(choices: choices, enabled: ["fal-ai/veo3", "bytedance/seedance-2.0/text-to-video"]),
            ["task": "video_from_text"]
        )
        let setup = try #require(response["setup"] as? [String: Any])
        #expect(setup["mode"] as? String == "manual")
        #expect(response["skipped"] as? [String] == ["runway-gone"])
        #expect(ids(response) == ["veo3", "bytedance/seedance-2.0/text-to-video"])
        #expect(response["choice"] as? String == "fit")
    }

    @Test("needs ranks the setup by the knowledge tags a request depends on and reports each model's fit")
    func needsRankTheSetup() async throws {
        let order = ["fal-ai/veo3", "fal-ai/kling-video/v2.5-turbo/pro/text-to-video", "bytedance/seedance-2.5/text-to-video"]
        let tools = try harness(choices: ModelSetupChoices(manual: [.videoFromText: order]), enabled: Set(order))
        let plain = try await body(tools, ["task": "video_from_text"])
        #expect(ids(plain) == Self.logical(order), "without needs the setup keeps its order")
        let ranked = try await body(tools, ["task": "video_from_text", "needs": ["native-audio"]])
        #expect(ids(ranked).first == "bytedance/seedance-2.5/text-to-video",
                "the model whose card covers the need leads")
        #expect(models(ranked).first?["fit"] as? [String] == ["native-audio"])
        let wide = await tools.runRaw("list_models", args: ["needs": ["native-audio"]])
        #expect(wide.isError, "needs ranks one use case")
    }

    @Test("a tag filter keeps the setup's order, and the fit order when needs are given")
    func tagFilterKeepsFitOrder() async throws {
        let order = ["fal-ai/veo3", "bytedance/seedance-2.5/text-to-video"]
        let tools = try harness(choices: ModelSetupChoices(manual: [.videoFromText: order]), enabled: Set(order))
        let filter: [String: Any] = ["task": "video_from_text", "capabilities": ["native_audio"]]
        let plain = try await body(tools, filter)
        #expect(Array(ids(plain).prefix(2)) == Self.logical(order))
        let ranked = try await body(tools, filter.merging(["needs": ["native-audio"]]) { $1 })
        #expect(Array(ids(ranked).prefix(2)) == Self.logical(order.reversed()), "the setup member that fits leads")
    }

    @Test("agent instructions and tool descriptions pick by fit and never default to models[0]")
    func instructionsPickByFit() throws {
        let instructions = AgentInstructions.serverInstructions
        #expect(!instructions.contains("models[0]"))
        #expect(instructions.contains("pick from the setup by fit") && instructions.contains("never by price"))
        for name in [ToolName.listModels, .proposeModel] {
            let definition = try #require(ToolDefinitions.all.first { $0.name == name })
            #expect(!definition.description.contains("models[0]"), "\(name)")
        }
    }

    @Test("a manual setup without a runnable model answers with the automatic choice and says so")
    func manualFallback() async throws {
        let choices = ModelSetupChoices(manual: [.videoFromText: ["fal-ai/runway-gone"]])
        let response = try await body(try harness(choices: choices), ["task": "video_from_text"])
        let setup = try #require(response["setup"] as? [String: Any])
        #expect(setup["mode"] as? String == "manual")
        #expect((setup["reason"] as? String)?.contains("automatic choice") == true)
        #expect(ids(response) == Self.logical(Self.automatic))
    }

    @Test("tag filters search every runnable model of the task, setup members first, marked by setup and use")
    func tagSearch() async throws {
        let tools = try harness()
        let audio = try await body(tools, ["task": "video_from_text", "capabilities": ["native_audio"]])
        #expect(ids(audio) == ["bytedance/seedance-2.5/text-to-video", "veo3", "bytedance/seedance-2.0/text-to-video"])
        #expect(models(audio).map { $0["inSetup"] as? Bool } == [true, true, false])
        #expect(models(audio).map { $0["usable"] as? Bool } == [true, true, false])
        #expect(models(audio).allSatisfy { ($0["capabilityTags"] as? [String])?.contains("native_audio") == true })
        #expect((audio["note"] as? String)?.contains("propose_model") == true,
                "a model outside the setup is proposed to the user, who chooses it for this generation or project")

        let premium = try await body(tools, ["task": "video_from_text", "tier": "premium"])
        #expect(ids(premium) == ["kling-video/v2.5-turbo/pro/text-to-video", "bytedance/seedance/v1/pro/text-to-video"])
        #expect(models(premium).map { $0["status"] as? String } == ["newest", "older"])

        let long = try await body(tools, ["task": "video_from_text", "min_duration_seconds": 20])
        #expect(ids(long) == ["bytedance/seedance-2.5/text-to-video"])

        let sharp = try await body(tools, ["task": "video_from_text", "min_resolution": "1080p"])
        #expect(ids(sharp) == ["veo3", "bytedance/seedance/v1/pro/text-to-video"])
        let both = try await body(tools, [
            "task": "video_from_text", "min_resolution": "1080p", "capabilities": ["native_audio"],
        ])
        #expect(ids(both) == ["veo3"])

        let utilities = try await body(tools, ["task": "video_from_text", "kind": "tool"])
        #expect(ids(utilities).isEmpty)
        #expect((utilities["note"] as? String)?.contains("No usable model matches") == true)
    }

    @Test("a tag filter without a task is refused with the call to make")
    func tagFilterNeedsTask() async throws {
        let tools = try harness()
        let result = await tools.runRaw("list_models", args: ["capabilities": ["native_audio"]])
        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("Call list_models with task and the filters."))
    }

    @Test("the tool schema rejects unknown tasks, tag values and fields")
    func schemaRejection() async throws {
        let tools = try harness()
        let cases: [([String: Any], String)] = [
            (["task": "bogus"], "task: expected one of image_concept, image_edit"),
            (["task": "video_from_text", "capabilities": ["sound"]], "capabilities[0]: expected one of native_audio"),
            (["task": "video_from_text", "capabilities": [String]()], "capabilities: expected at least 1 item(s)"),
            (["task": "video_from_text", "tier": "ultra"], "tier: expected one of draft, production, premium"),
            (["task": "video_from_text", "min_duration_seconds": 0], "min_duration_seconds: expected at least 1"),
            (["task": "video_from_text", "min_resolution": "8k"], "min_resolution: expected one of 720p, 1080p, 4k"),
            (["task": "video_from_text", "family": "kling"], "unknown field 'family'"),
        ]
        for (args, message) in cases {
            let result = await tools.runRaw("list_models", args: args)
            #expect(result.isError, "\(args)")
            #expect(ToolHarness.textOf(result).contains(message), "\(ToolHarness.textOf(result))")
        }
    }

    @Test("without a task the answer is a compact list of every setup")
    func compactSummary() async throws {
        let response = try await body(try harness(), [:])
        #expect(response["hint"] is String)
        let setups = try #require(response["setups"] as? [[String: Any]])
        #expect(setups.count == 1)
        let video = try #require(setups.first)
        #expect(video["task"] as? String == "video_from_text")
        #expect(video["mode"] as? String == "automatic")
        #expect(video["models"] as? [String] == Self.logical(Self.automatic))
        #expect(ids(response) == Self.logical(Self.automatic))
        #expect(models(response).allSatisfy { $0["offerings"] == nil && $0["tasks"] is [String] })
    }

    @Test("a use case without a setup says nothing matches")
    func emptyTask() async throws {
        let response = try await body(try harness(), ["task": "music"])
        #expect(ids(response).isEmpty)
        #expect(response["setup"] == nil)
        #expect((response["note"] as? String)?.contains("No usable model matches") == true)
    }
}
