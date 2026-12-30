import Foundation
import NexGenEngine
import Testing

@testable import NexGenVideo

/// Catalog listings with full control over family, generation, tier, knowledge and runnability.
enum ModelSetupFixture {
    static func listing(
        _ id: String,
        family: String,
        generation: String?,
        tier: ModelTier = .production,
        tasks: [GenerationTask] = [.videoFromText],
        known: Bool = true,
        knowledge: ModelKnowledgeConfidence? = nil,
        price: Double? = nil,
        status: ModelEndpointStatus = .active,
        promptInput: Bool? = nil
    ) -> ModelListing {
        ModelListing(
            id: id,
            displayName: id,
            kind: .video,
            tasks: tasks,
            isWorldModel: false,
            identity: ModelIdentity(
                familyKey: family, familyName: family, generation: generation, tier: tier, variantLabel: nil
            ),
            metadata: ModelEndpointMetadata(status: status),
            coverage: ModelCapabilityCoverage(),
            card: knowledge.map { ModelFamilyCard(familyKey: family, confidence: $0) },
            isRecognizedFamily: known,
            promptInput: promptInput,
            capabilities: [],
            maxDurationSeconds: nil,
            maxResolution: nil,
            unitPrice: price
        )
    }

    /// Video-from-text models: two known families with several tiers and generations, plus models the
    /// heuristic must skip (unknown family, tool, deprecated, unrunnable).
    static let base: [ModelListing] = [
        listing("kling/v3-pro", family: "kling", generation: "3", tier: .premium),
        listing("kling/v3-std", family: "kling", generation: "3"),
        listing("kling/v2-std", family: "kling", generation: "2"),
        listing("seedance/2.5", family: "seedance", generation: "2.5", knowledge: .verified),
        listing("seedance/2.5-lite", family: "seedance", generation: "2.5", tier: .draft),
        listing("seedance/2.0", family: "seedance", generation: "2.0"),
        listing("acme/x1", family: "acme-x", generation: "1", known: false),
        listing("acme/relight", family: "acme-relight", generation: nil, known: false, promptInput: false),
        listing("veo/4", family: "veo", generation: "4", status: .deprecated),
        listing("wan/3", family: "wan", generation: "3"),
    ]
    static let unrunnable: Set<String> = ["wan/3"]
    static let automatic = ["seedance/2.5", "kling/v3-pro", "seedance/2.5-lite", "kling/v3-std"]
    static let klingFour = listing("kling/v4-pro", family: "kling", generation: "4", tier: .premium)

    static func index(
        _ listings: [ModelListing] = ModelSetupFixture.base,
        unrunnable: Set<String> = ModelSetupFixture.unrunnable,
        hidden: Set<String> = []
    ) -> ModelCatalogIndex {
        ModelCatalogIndex(
            overview: ModelOverview(listings: listings, hiddenIDs: hidden),
            runnableIDs: Set(listings.map(\.id)).subtracting(unrunnable),
            providers: [:],
            now: Date()
        )
    }

    static func automaticIDs(_ listings: [ModelListing], excluded: Set<String> = []) -> [String] {
        ModelSetupHeuristic.automaticIDs(for: .videoFromText, index: index(listings), excluded: excluded)
    }

    static func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "model-setups." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }
}

/// A setup source the test can change, like a catalog refresh or a project opening.
@MainActor
final class ModelSetupSource {
    var index: ModelCatalogIndex
    var protectedIDs: Set<String> = []
    private(set) var reads = 0

    init(_ index: ModelCatalogIndex = ModelSetupFixture.index()) { self.index = index }

    func preferences(_ defaults: UserDefaults) -> ModelPreferences {
        ModelPreferences(
            defaults: defaults,
            setupSource: {
                self.reads += 1
                return self.index
            },
            routeProtection: { self.protectedIDs }
        )
    }
}

@Suite("Model setups: automatic heuristic")
struct ModelSetupHeuristicTests {
    @Test("automatic setups are deterministic and cover the production, premium and draft tiers")
    func deterministicTierCoverage() throws {
        let base = ModelSetupFixture.base
        for listings in [base, Array(base.reversed()), Array(base[5...] + base[..<5])] {
            #expect(ModelSetupFixture.automaticIDs(listings) == ModelSetupFixture.automatic)
        }
        let index = ModelSetupFixture.index()
        let tiers = ModelSetupFixture.automatic.compactMap { index.listing($0)?.identity.tier }
        #expect(tiers.first == .production)
        #expect(Set(tiers) == Set(ModelTier.allCases))
    }

    @Test("older generations, tools, deprecated, unrunnable and legacy-disabled models never enter automatically")
    func exclusions() {
        let skipped: Set<String> = ["kling/v2-std", "seedance/2.0", "acme/relight", "veo/4", "wan/3"]
        #expect(Set(ModelSetupFixture.automatic).isDisjoint(with: skipped))
        #expect(ModelSetupFixture.automaticIDs(ModelSetupFixture.base, excluded: ["seedance/2.5"])
            == ["kling/v3-std", "kling/v3-pro", "seedance/2.5-lite", "acme/x1"],
            "an unknown family only fills what known families leave open")
    }

    @Test("a newer generation replaces its family's older one")
    func newerGenerationTakesOver() {
        let withoutUnknown = ModelSetupFixture.base.filter { $0.id != "acme/x1" }
        #expect(ModelSetupFixture.automaticIDs(withoutUnknown) == ModelSetupFixture.automatic)
        #expect(ModelSetupFixture.automaticIDs(withoutUnknown + [ModelSetupFixture.klingFour])
            == ["seedance/2.5", "kling/v4-pro", "seedance/2.5-lite"])
    }

    @Test("every known family gets a place before a second model of a family or a missing tier")
    func familyDiversity() {
        let listing = { (id: String, family: String, tier: ModelTier) in
            ModelSetupFixture.listing(id, family: family, generation: "1", tier: tier)
        }
        let listings = [
            listing("d/m1", "d", .production), listing("a/m1-fast", "a", .draft), listing("c/m1", "c", .production),
            listing("a/m1", "a", .production), listing("b/m1", "b", .production),
        ]
        #expect(ModelSetupFixture.automaticIDs(listings) == ["a/m1", "b/m1", "c/m1", "d/m1"])
        #expect(ModelSetupFixture.automaticIDs(Array(listings.prefix(4))) == ["a/m1", "a/m1-fast", "c/m1", "d/m1"],
                "a free place covers the missing draft tier")
    }

    @Test("verified knowledge outranks unrated, and price only breaks ties")
    func knowledgeThenPrice() {
        let listing = { (id: String, knowledge: ModelKnowledgeConfidence?, price: Double?) in
            ModelSetupFixture.listing(id, family: String(id.prefix(1)), generation: "1", knowledge: knowledge, price: price)
        }
        #expect(ModelSetupFixture.automaticIDs([listing("a/m1", nil, 1), listing("z/m1", .verified, 9)])
            == ["z/m1", "a/m1"])
        #expect(ModelSetupFixture.automaticIDs([listing("a/m1", nil, 5), listing("b/m1", nil, 2)]) == ["b/m1", "a/m1"])
        #expect(ModelSetupFixture.automaticIDs([listing("a/m1", nil, nil), listing("b/m1", nil, 2)]) == ["b/m1", "a/m1"])
    }

    @Test("without a known family the newest unknown families lead")
    func unknownFamiliesOnly() {
        let listings = [
            ModelSetupFixture.listing("y/sfx", family: "y", generation: nil, tasks: [.soundEffect], known: false),
            ModelSetupFixture.listing("x/sfx-1", family: "x", generation: "1", tasks: [.soundEffect], known: false),
            ModelSetupFixture.listing("x/sfx-0", family: "x", generation: "0.9", tasks: [.soundEffect], known: false),
        ]
        let index = ModelSetupFixture.index(listings)
        #expect(ModelSetupHeuristic.automaticIDs(for: .soundEffect, index: index, excluded: []) == ["x/sfx-1", "y/sfx"])
    }
}

@Suite("Model setups: manual choices, fallback and the enabled set")
struct ModelSetupStateTests {
    @Test("a setup exists for each use case with a runnable model or a manual choice")
    func setupsPerUseCase() throws {
        let music = ModelSetupFixture.listing("music/x", family: "music", generation: "1", tasks: [.music])
        let state = ModelSetupState(
            index: ModelSetupFixture.index(ModelSetupFixture.base + [music], unrunnable: ["wan/3", "music/x"]),
            choices: ModelSetupChoices(manual: [.speech: ["tts/gone"]]),
            protectedIDs: []
        )
        #expect(state.setups.map(\.task) == [.videoFromText, .speech])
        let video = try #require(state.setup(for: .videoFromText))
        #expect(video.mode == .automatic)
        #expect(video.modelIDs == ModelSetupFixture.automatic)
        #expect(video.effectiveIDs == ModelSetupFixture.automatic)
        let speech = try #require(state.setup(for: .speech))
        #expect(speech.mode == .manual)
        #expect(speech.usesAutomaticFallback)
        #expect(speech.effectiveIDs.isEmpty)
    }

    @Test("a manual setup is never changed by the heuristic")
    func manualSetupIsStable() throws {
        let manual = ["kling/v2-std", "seedance/2.0"]
        let choices = ModelSetupChoices(manual: [.videoFromText: manual])
        let before = try #require(ModelSetupState(index: ModelSetupFixture.index(), choices: choices, protectedIDs: [])
            .setup(for: .videoFromText))
        let after = try #require(ModelSetupState(
            index: ModelSetupFixture.index(ModelSetupFixture.base + [ModelSetupFixture.klingFour]),
            choices: choices,
            protectedIDs: []
        ).setup(for: .videoFromText))
        for setup in [before, after] {
            #expect(setup.mode == .manual)
            #expect(setup.modelIDs == manual)
            #expect(setup.effectiveIDs == manual)
        }
        #expect(!before.automaticIDs.contains("kling/v4-pro"))
        #expect(after.automaticIDs.contains("kling/v4-pro"))
    }

    @Test("an unrunnable model in a manual setup stays listed and is skipped")
    func unrunnableManualModelIsSkipped() throws {
        let state = ModelSetupState(
            index: ModelSetupFixture.index(),
            choices: ModelSetupChoices(manual: [.videoFromText: ["wan/3", "kling/v2-std"]]),
            protectedIDs: []
        )
        let setup = try #require(state.setup(for: .videoFromText))
        #expect(setup.modelIDs == ["wan/3", "kling/v2-std"])
        #expect(setup.runnableIDs == ["kling/v2-std"])
        #expect(setup.effectiveIDs == ["kling/v2-std"])
        #expect(!setup.usesAutomaticFallback)
    }

    @Test("a manual setup without a runnable model falls back to the automatic result")
    func manualFallback() throws {
        let state = ModelSetupState(
            index: ModelSetupFixture.index(),
            choices: ModelSetupChoices(manual: [.videoFromText: ["wan/3"]]),
            protectedIDs: []
        )
        let setup = try #require(state.setup(for: .videoFromText))
        #expect(setup.mode == .manual)
        #expect(setup.modelIDs == ["wan/3"])
        #expect(setup.usesAutomaticFallback)
        #expect(setup.effectiveIDs == ModelSetupFixture.automatic)
        #expect(state.isEnabled("seedance/2.5"))
        #expect(state.isEnabled("wan/3"), "a listed member stays enabled; runnability decides whether it is used")
    }

    @Test("setup members, protected routes and use cases without a setup are enabled; hidden models never")
    func enabledSet() {
        let music = ModelSetupFixture.listing("music/x", family: "music", generation: "1", tasks: [.music])
        let index = ModelSetupFixture.index(
            ModelSetupFixture.base + [music], unrunnable: ["wan/3", "music/x"], hidden: ["hidden/x"]
        )
        let state = ModelSetupState(index: index, choices: ModelSetupChoices(), protectedIDs: ["kling/v2-std", "hidden/x"])
        #expect(state.enabledIDs == Set(ModelSetupFixture.automatic))
        #expect(state.isEnabled("seedance/2.5"))
        #expect(!state.isEnabled("seedance/2.0"))
        #expect(state.isEnabled("kling/v2-std"))
        #expect(!state.isEnabled("hidden/x"))
        #expect(state.isEnabled("music/x"))
        let excluded = ModelSetupState(index: index, choices: ModelSetupChoices(excluded: ["music/x"]), protectedIDs: [])
        #expect(!excluded.isEnabled("music/x"))
    }
}

@MainActor
@Suite("Model setups: preferences, persistence and route protection")
struct ModelPreferencesPolicyTests {
    private let task = GenerationTask.videoFromText

    @Test("any remove, add or reorder switches the setup to manual and persists")
    func editsSwitchToManual() throws {
        try ModelSetupFixture.withDefaults { defaults in
            let source = ModelSetupSource()
            let prefs = source.preferences(defaults)
            #expect(prefs.setup(for: task)?.mode == .automatic)
            #expect(prefs.setup(for: task)?.modelIDs == ModelSetupFixture.automatic)

            prefs.remove("kling/v3-std", from: task)
            #expect(prefs.setup(for: task)?.mode == .manual)
            #expect(prefs.setup(for: task)?.modelIDs == ["seedance/2.5", "kling/v3-pro", "seedance/2.5-lite"])
            #expect(!prefs.isEnabled("kling/v3-std"))

            prefs.add("seedance/2.0", to: task)
            prefs.move("seedance/2.0", in: task, by: -1)
            let edited = ["seedance/2.5", "kling/v3-pro", "seedance/2.0", "seedance/2.5-lite"]
            #expect(prefs.setup(for: task)?.modelIDs == edited)
            #expect(prefs.isEnabled("seedance/2.0"))
            prefs.add("kling/v2-std", to: task)
            #expect(prefs.setup(for: task)?.modelIDs == edited, "a full setup takes no fifth model")

            let reloaded = source.preferences(defaults)
            #expect(reloaded.setup(for: task)?.mode == .manual)
            #expect(reloaded.setup(for: task)?.modelIDs == edited)
        }
        try ModelSetupFixture.withDefaults { defaults in
            let prefs = ModelSetupSource().preferences(defaults)
            prefs.move("kling/v3-pro", in: task, by: 1)
            #expect(prefs.setup(for: task)?.mode == .manual)
            #expect(prefs.setup(for: task)?.modelIDs == ["seedance/2.5", "seedance/2.5-lite", "kling/v3-pro", "kling/v3-std"])
        }
    }

    @Test("Automatic is enabled only for a manual setup and resets it to the current automatic result")
    func automaticButton() throws {
        try ModelSetupFixture.withDefaults { defaults in
            let source = ModelSetupSource()
            let prefs = source.preferences(defaults)
            #expect(!ModelsPaneProjection.canResetToAutomatic(try #require(prefs.setup(for: task))))
            prefs.resetToAutomatic(task)
            #expect(prefs.setup(for: task)?.modelIDs == ModelSetupFixture.automatic)

            prefs.remove("seedance/2.5", from: task)
            #expect(ModelsPaneProjection.canResetToAutomatic(try #require(prefs.setup(for: task))))
            source.index = ModelSetupFixture.index(ModelSetupFixture.base + [ModelSetupFixture.klingFour])
            prefs.invalidateSetups()
            #expect(prefs.setup(for: task)?.modelIDs == ["kling/v3-pro", "seedance/2.5-lite", "kling/v3-std"],
                "a catalog change never edits a manual setup")

            prefs.resetToAutomatic(task)
            let reset = try #require(prefs.setup(for: task))
            #expect(reset.mode == .automatic)
            #expect(reset.modelIDs == ["seedance/2.5", "kling/v4-pro", "seedance/2.5-lite", "acme/x1"])
            #expect(!ModelsPaneProjection.canResetToAutomatic(reset))
            #expect(prefs.automaticChange(for: task) == nil, "the reset result is what the user just chose")
            #expect(source.preferences(defaults).setup(for: task)?.mode == .automatic)
        }
    }

    @Test("automatic setups follow catalog changes, and the change shows until the user has seen it")
    func automaticChangeNotice() throws {
        try ModelSetupFixture.withDefaults { defaults in
            let listings = ModelSetupFixture.base.filter { $0.id != "acme/x1" }
            let source = ModelSetupSource(ModelSetupFixture.index(listings))
            let prefs = source.preferences(defaults)
            prefs.establishAutomaticBaselines()
            #expect(prefs.automaticChange(for: task) == nil)

            source.index = ModelSetupFixture.index(listings + [ModelSetupFixture.klingFour])
            prefs.invalidateSetups()
            #expect(prefs.setup(for: task)?.modelIDs == ["seedance/2.5", "kling/v4-pro", "seedance/2.5-lite"])
            let change = try #require(prefs.automaticChange(for: task))
            #expect(change.removed == ["kling/v3-pro", "kling/v3-std"])
            #expect(change.added == ["kling/v4-pro"])
            #expect(source.preferences(defaults).automaticChange(for: task) == change, "the notice survives a relaunch")

            prefs.markAutomaticChangesSeen()
            #expect(prefs.automaticChange(for: task) == nil)
            #expect(source.preferences(defaults).automaticChange(for: task) == nil)
        }
    }

    @Test("setups are computed once per revision and again after a key change")
    func setupsAreCachedPerRevision() throws {
        try ModelSetupFixture.withDefaults { defaults in
            let source = ModelSetupSource()
            let prefs = source.preferences(defaults)
            _ = prefs.isEnabled("seedance/2.5")
            _ = prefs.setups
            #expect(source.reads == 1)
            source.index = ModelSetupFixture.index(unrunnable: ["wan/3", "seedance/2.5"])
            #expect(prefs.isEnabled("seedance/2.5"))
            NotificationCenter.default.post(name: .providerKeysChanged, object: nil)
            #expect(!prefs.isEnabled("seedance/2.5"))
            #expect(source.reads == 2)
        }
    }

    @Test("the legacy disabled list keeps a model out of automatic setups; enabling adds it to its use case")
    func legacySwitch() throws {
        try ModelSetupFixture.withDefaults { defaults in
            defaults.set(["seedance/2.5"], forKey: "disabledModelIds")
            let prefs = ModelSetupSource().preferences(defaults)
            #expect(prefs.setup(for: task)?.modelIDs == ["kling/v3-std", "kling/v3-pro", "seedance/2.5-lite", "acme/x1"])
            #expect(!prefs.isEnabled("seedance/2.5"))
            #expect(prefs.setup(for: task)?.mode == .automatic)

            prefs.setEnabled("seedance/2.5", true)
            #expect(defaults.stringArray(forKey: "disabledModelIds") == [])
            #expect(prefs.isEnabled("seedance/2.5"))
            #expect(prefs.setup(for: task)?.modelIDs.first == "seedance/2.5")

            prefs.remove("kling/v3-std", from: task)
            prefs.setEnabled("seedance/2.0", true)
            #expect(prefs.setup(for: task)?.modelIDs.last == "seedance/2.0")
            prefs.setEnabled("seedance/2.0", false)
            #expect(!prefs.isEnabled("seedance/2.0"))
            #expect(prefs.setup(for: task)?.modelIDs.contains("seedance/2.0") == false)
            #expect(defaults.stringArray(forKey: "disabledModelIds") == ["seedance/2.0"])
            #expect(defaults.object(forKey: "enabledModelIds") == nil)
        }
    }

    @Test("without a setup source every model not explicitly disabled stays enabled")
    func noSourceIsUnrestricted() throws {
        try ModelSetupFixture.withDefaults { defaults in
            let prefs = ModelPreferences(defaults: defaults)
            #expect(!prefs.hasSetups)
            #expect(prefs.setups.isEmpty)
            #expect(prefs.isEnabled("any/model"))
            prefs.setEnabled("any/model", false)
            #expect(!ModelPreferences(defaults: defaults).isEnabled("any/model"))
            #expect(prefs.pinnedFalEndpointIDs.isEmpty)
        }
    }

    @Test("pinned fal endpoints are the fal ids in any setup or protected route")
    func pinnedFalEndpoints() throws {
        try ModelSetupFixture.withDefaults { defaults in
            let listing = { (id: String, family: String, task: GenerationTask) in
                ModelSetupFixture.listing(id, family: family, generation: nil, tasks: [task])
            }
            let source = ModelSetupSource(ModelSetupFixture.index([
                listing("fal-ai/flux/dev", "flux", .imageConcept),
                listing("cinematic_studio_3_0", "cinematic", .imageConcept),
                ModelSetupFixture.listing("bytedance/seedance-2.5/text-to-video", family: "seedance", generation: "2.5"),
                listing("runway/gen4.5", "runway-gen", .videoFromText),
                listing("marble/marble-1.1", "marble", .videoFromStartFrame),
                listing("elevenlabs-api/eleven_v3", "elevenlabs", .speech),
                ModelSetupFixture.listing("fal-ai/bytedance/seedance/v1/pro/text-to-video", family: "seedance",
                    generation: "1"),
            ], unrunnable: []))
            source.protectedIDs = ["fal-ai/routed/video", "runway/aleph"]
            let prefs = source.preferences(defaults)
            #expect(prefs.pinnedFalEndpointIDs
                == ["bytedance/seedance-2.5/text-to-video", "fal-ai/flux/dev", "fal-ai/routed/video"])
        }
    }

    @Test("a model an open project routes to stays enabled outside every setup")
    func routeProtection() throws {
        try ModelSetupFixture.withDefaults { defaults in
            let source = ModelSetupSource()
            let prefs = source.preferences(defaults)
            #expect(!prefs.isEnabled("seedance/2.0"))
            source.protectedIDs = ["seedance/2.0"]
            NotificationCenter.default.post(name: .projectDocumentSetChanged, object: nil)
            #expect(prefs.isEnabled("seedance/2.0"))
            #expect(prefs.setup(for: task)?.modelIDs == ModelSetupFixture.automatic, "protection never edits a setup")
        }
    }

    @Test("a project's preferred and one-time models count as enabled while it holds them")
    func chosenModelsAreProtected() throws {
        try ModelSetupFixture.withDefaults { defaults in
            let editor = EditorViewModel()
            let prefs = ModelPreferences(
                defaults: defaults,
                setupSource: { ModelSetupFixture.index() },
                routeProtection: { ModelRouteProtection.chosenModelIDs(editor: editor) }
            )
            #expect(!prefs.isEnabled("seedance/2.0"))
            editor.setPreferredModel("seedance/2.0", for: .videoFromText)
            #expect(prefs.isEnabled("seedance/2.0"), "a preferred model outside the setup is usable in the project")
            #expect(prefs.setup(for: task)?.modelIDs == ModelSetupFixture.automatic, "protection never edits a setup")
            editor.setPreferredModel(nil, for: .videoFromText)
            #expect(!prefs.isEnabled("seedance/2.0"))

            let session = UUID()
            let service = editor.agentService
            service.rememberOneTimeModelChoice(
                OneTimeModelChoice(sessionID: session, task: .videoFromText, modelID: "kling/v2-std"))
            #expect(prefs.isEnabled("kling/v2-std"), "a This Time Only choice is usable for its job")
            let job = UUID()
            #expect(service.reserveOneTimeModelChoice(for: .videoFromText, sessionID: session, job: job) == "kling/v2-std")
            service.finishOneTimeModelJob(job, succeeded: true)
            #expect(!prefs.isEnabled("kling/v2-std"))
        }
    }

    @Test("a project's preferred model stays out of every other open project")
    func preferenceStaysInItsProject() throws {
        try ModelSetupFixture.withDefaults { defaults in
            let first = EditorViewModel(), second = EditorViewModel()
            let prefs = ModelPreferences(
                defaults: defaults,
                setupSource: { ModelSetupFixture.index() },
                routeProtection: {
                    ModelRouteProtection.chosenModelIDs(editor: first).union(ModelRouteProtection.chosenModelIDs(editor: second))
                }
            )
            first.setPreferredModel("seedance/2.0", for: .videoFromText)
            #expect(prefs.isEnabled("seedance/2.0", in: first))
            #expect(!prefs.isEnabled("seedance/2.0", in: second))
            #expect(!prefs.isEnabled("seedance/2.0", in: nil))
            #expect(prefs.isEnabled(ModelSetupFixture.automatic[0], in: second), "setups count in every project")
        }
    }

    @Test("an image model named in the Brief becomes usable in the open project that asked before")
    func briefModelReachesTheOpenProject() throws {
        try ModelSetupFixture.withDefaults { defaults in
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("brief-model-" + UUID().uuidString, isDirectory: true)
            let editor = EditorViewModel()
            defer { editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: base) }
            let root = try editor.openCoreBrief(at: base.appendingPathComponent("proj", isDirectory: true))
            let model = "fal-ai/nano-banana"
            // The image setup leaves the model out, so only the Brief can enable it.
            let images = ["setup/image", model].map { ModelSetupFixture.listing($0, family: $0, generation: "1", tasks: [.imageConcept]) }
            let prefs = ModelPreferences(defaults: defaults,
                                         setupSource: { ModelSetupFixture.index(images, unrunnable: [model]) },
                                         routeProtection: { ModelRouteProtection.projectModelIDs(dataRoot: root) })
            let catalog = ModelCatalog()
            catalog.setDiscovered([.fal: FalModelRegistry.discoveredEntries(availableModelIds: [model])])
            @MainActor func offered() -> Bool {
                catalog.imageOfferingEvaluation(
                    preferredModelID: model, aspectRatio: "16:9", resolution: nil, quality: nil, referenceCount: 0,
                    numImages: 1, background: nil, outputFormat: nil, outputCompression: nil, hasMask: false,
                    activation: ProviderActivation(active: [.init(provider: .fal, transport: .api)]),
                    isEnabled: { prefs.isEnabled($0, in: editor) }
                ).offerings.contains { $0.model.id == model }
            }
            @MainActor func write(_ image: FrameImageModel?) throws {
                let coordinator = editor.pipelinePhaseRunCoordinator
                let lease = try #require(coordinator.beginMutation(projectRoot: root, label: "brief"))
                defer { coordinator.endMutation(projectRoot: root, id: lease) }
                try PipelineBriefArtifactWriter.write(try Brief(project: "demo", generated: "2026-12-30", mission: .demo,
                    targetPlatform: "web", aspectRatio: .landscape16x9, projectMode: "section", bibleImageModel: image,
                    budgetEur: 50, conceptType: .abstract, visualMedium: .liveActionRealistic, figures: .none,
                    lyricsIntegration: .ignored), dataRoot: root)
            }
            try write(nil)
            #expect(!offered() && !prefs.isEnabled(model))
            try write(.falNanoBanana)
            #expect(offered(), "the image request offers the model the Brief just named")
            #expect(prefs.isEnabled(model))
            let revision = prefs.revision
            try write(.falNanoBanana)
            #expect(prefs.revision == revision, "work that keeps the models leaves the setups alone")
            try write(nil)
            #expect(!offered() && !prefs.isEnabled(model))
        }
    }

    @Test("a new catalog renews the models projects protect")
    func catalogRenewsProtection() throws {
        try ModelSetupFixture.withDefaults { defaults in
            let source = ModelSetupSource()
            let prefs = source.preferences(defaults)
            #expect(!prefs.isEnabled("seedance/2.0"))
            source.protectedIDs = ["seedance/2.0"]
            prefs.catalogChanged()
            #expect(prefs.isEnabled("seedance/2.0"))
        }
    }

    @Test("an existing route keeps its catalog route live although setups leave the model out")
    func protectedRouteStaysLive() async throws {
        let name = "model-setups." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let newer = "bytedance/seedance-2.5/text-to-video"
        let older = "bytedance/seedance-2.0/text-to-video"
        let activation = ProviderActivation(active: [.init(provider: .fal, transport: .api)])
        let source = ModelSetupSource()
        let prefs = ModelPreferences(defaults: defaults, routeProtection: { source.protectedIDs })
        let catalog = ModelCatalog(preferences: prefs, endpointContracts: { [:] })
        catalog.load(entries: try [newer, older].map { try #require(FalModelRegistry.model(for: $0)?.entry) })
        prefs.useSetups(from: catalog, activation: { activation })
        await catalog.currentIndex(activation: activation)
        try #require(prefs.setup(for: task)?.modelIDs == [newer])
        @MainActor func live(_ id: String) -> [Bool] {
            catalog.productionRouteCandidates(activation: activation).filter { $0.modelID == id }
                .map(\.candidate.liveAvailable)
        }
        #expect(!live(newer).isEmpty && live(newer).allSatisfy { $0 })
        #expect(!live(older).isEmpty && live(older).allSatisfy { !$0 })

        source.protectedIDs = [older]
        NotificationCenter.default.post(name: .projectDocumentSetChanged, object: nil)
        #expect(live(older).allSatisfy { $0 })
        #expect(prefs.setup(for: task)?.modelIDs == [newer])
    }

    @Test("open projects protect their brief image models and every stored route")
    func projectModelIDs() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("route-protection-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let dataRoot = base.appendingPathComponent("Project.ngv", isDirectory: true)
            .appendingPathComponent(DataRootResolver.pipelineDirname, isDirectory: true)
        #expect(ModelRouteProtection.projectModelIDs(dataRoot: dataRoot).isEmpty)

        let routes = ["shot-1": "bytedance/seedance-2.0/text-to-video", "shot-2": "fal-ai/veo3"]
        for (shotID, modelID) in routes {
            let file = dataRoot.appendingPathComponent(PipelineLayout.productionRouteFile(shotID: shotID))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let offering = CapabilityOfferingIdentityV1(
                providerID: "fal", offeringID: "fal:" + modelID, endpointID: modelID, catalogModelID: modelID,
                modality: .video
            )
            try JSONEncoder().encode(["offering": offering]).write(to: file)
        }
        let unreadable = dataRoot.appendingPathComponent(PipelineLayout.productionRouteFile(shotID: "shot-3"))
        try FileManager.default.createDirectory(at: unreadable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: unreadable)

        #expect(ModelRouteProtection.projectModelIDs(dataRoot: dataRoot) == Set(routes.values))
    }
}
