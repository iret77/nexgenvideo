import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

/// Pricing is the last step before a provider. Refused prompts never get there, clean ones do (#1572, #1071).
@MainActor
@Suite("A finished prompt is checked before anything is spent", .serialized)
struct FinishedPromptGateTests {
    private typealias Fixture = ProductionPlanningAcceptanceFixture

    private static let model = "fal-ai/nano-banana-2"
    private static let easel = "Painter's easel: the fox painted from behind"
    private static let slabs = "Several stone slabs lie on a sunlit plaza; each slab is 2 cm thick"

    /// Counts the requests that reach pricing and never returns a price, so none goes further.
    @MainActor
    private final class Pricing {
        private(set) var requests = 0

        func quote(_ target: ResolvedGenerationTarget, _ input: GenerationPricingInput) async throws -> GenerationMoney {
            requests += 1
            throw CancellationError()
        }

        func price(_ target: ResolvedGenerationTarget, _ input: GenerationPricingInput) async throws -> GenerationMoney {
            requests += 1
            return GenerationPackageFixture.money(0.1)
        }
    }

    private static let activation = ProviderActivation(active: [.init(provider: .fal, transport: .api)])

    private func catalog() -> ModelCatalog {
        let catalog = ModelCatalog()
        let entries = FalModelRegistry.liveEntries(availableModelIds: [Self.model]).filter { $0.kind == .image }
        catalog.load(entries: entries)
        catalog.applyDiscovered(entries, for: .fal)
        return catalog
    }

    /// The phase gates need a pipeline; a project without one is tested without them.
    private func makeExecutor(_ editor: EditorViewModel, pricing: Pricing, phaseGates: Bool = true) -> ToolExecutor {
        ToolExecutor(editor: editor, enforceHardGates: phaseGates, providerActivation: { Self.activation }, modelCatalog: catalog(),
            catalogReadiness: { true }, catalogDiscoveryProgress: { .idle }, modelAvailability: ModelAvailabilityGate(),
            isModelEnabled: { _ in true }, modelSetupChoices: { ModelSetupChoices() }, generationQuoteLoader: pricing.price)
    }

    /// A project without a pack has no pipeline.
    private func project(withPipeline: Bool = false) throws -> (root: URL, editor: EditorViewModel) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-prompt-\(UUID().uuidString).ngv")
        if withPipeline {
            let dataRoot = try ProjectScaffold.initProject(home: root, name: "prompt-check")
            try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: dataRoot, revision: .current)
        }
        try Fixtures.prepareProjectPackage(at: root)
        let editor = EditorViewModel()
        editor.projectURL = root
        return (root, editor)
    }

    private func cleanup(_ root: URL) {
        if let projectKey = ProjectIdentity.existingUUID(for: root),
           let authority = try? GenerationExecutionAuthorityStore.live(),
           let records = try? authority.all(projectKey: projectKey) {
            for record in records { try? authority.removeForTesting(projectKey: projectKey, batchID: record.batch.id) }
        }
        if let key = ProjectIdentity.existingKey(for: root) { ProjectWorkingCopy.discard(key: key) }
        try? FileManager.default.removeItem(at: root)
    }

    private func request(_ prompt: String, origin: GenerationRequest.Origin, editor: EditorViewModel) async throws -> GenerationRequest {
        let models = catalog()
        let binding = try #require(ProviderManifest.bindings(forModelId: Self.model, catalog: models)
            .first { Self.activation.isActive($0.provider, $0.transport) })
        let target = ResolvedGenerationTarget(modelId: Self.model, provider: binding.provider,
            endpoint: binding.providerRef, binding: binding)
        let compiled = try await PromptCompiler.compile(intent: prompt, modelId: Self.model, modality: .image,
            editor: editor, modelCatalog: models)
        return GenerationRequest(modality: .image, modelId: Self.model, intent: prompt, aspectRatio: "16:9",
            placement: .mediaLibrary(folderId: nil), origin: origin, target: target,
            precompiled: origin == .agentTool ? (text: compiled.text, token: compiled.token, binding: compiled.binding) : nil,
            submission: .image { text in
                ImageGenerationSubmission(genInput: .init(prompt: text, model: Self.model, duration: 0, aspectRatio: "16:9"),
                    references: [], name: "Fixture", numImages: 1, folderId: nil,
                    buildParams: { slots in
                        .image(.init(prompt: text, aspectRatio: "16:9", resolution: nil, quality: nil, imageURLs: slots, numImages: 1))
                    })
            })
    }

    private func reachesPricing(_ prompt: String, origin: GenerationRequest.Origin = .agentTool,
                                editor: EditorViewModel) async throws -> Bool {
        let pricing = Pricing()
        let result = await GenerationController.submit(try await request(prompt, origin: origin, editor: editor),
            editor: editor, quoteLoader: pricing.quote)
        if case .success = result { Issue.record("Nothing may be submitted in this test: \(prompt)") }
        #expect(editor.mediaAssets.isEmpty)
        #expect(editor.generationLog.spendEvents.isEmpty)
        return pricing.requests > 0
    }

    // MARK: - One request

    @Test(arguments: [
        ("Painter's easel: the fox painted from behind", false),
        ("A singer in front of the poster from the side. The poster shows a red moon.", false),
        ("A poster hangs on the brick wall, street light.", false),
        ("The fox stands before a mirror, soft light.", false),
        ("A hand holds a phone, the screen in the middle of the picture, night light.", false),
        ("Der Fuchs steht vor der Staffelei und malt ein Bild.", false),
        ("The fox seen from behind, the camera behind the fox, its face not visible. Loose watercolour style.", true),
        ("A wooden easel holds a painting that shows the fox from behind. The camera faces the easel.", true),
        ("The easel photographed from above, soft daylight.", true),
        ("The fox beside the easel, cool rim light from behind.", true),
        ("A wooden easel with a blank canvas on it, morning light.", true),
        ("A shop sign reads “Heute ist der Laden geschlossen und wir sind nicht da”, dusk light.", true),
    ])
    func onlyAClearEnglishPromptReachesPricing(prompt: String, passes: Bool) async throws {
        let (root, editor) = try project()
        defer { cleanup(root) }
        #expect(try await reachesPricing(prompt, editor: editor) == passes, "\(prompt)")
    }

    @Test(arguments: [
        ("Painter's easel: the fox painted from behind", false),
        ("Paint the fox from behind", false),
        ("Male den Fuchs von hinten", false),
        ("Make it dark and draw the fox in a wide shot from behind", false),
        ("The fox is painted in red, white and blue, from behind", false),
        ("Der Fuchs, von hinten gemalt", false),
        ("Paint the fence behind the fox green", true),
        ("The fox paints a harbour on a canvas", true),
        ("Show the fox from behind", true),
        ("Der Fuchs steht vor der Staffelei und malt ein Bild.", true),
        ("A poster hangs on the brick wall, street light.", true),
    ])
    func aPromptTheUserSendsIsOnlyRefusedForAPaintedView(prompt: String, passes: Bool) async throws {
        let (root, editor) = try project()
        defer { cleanup(root) }
        #expect(try await reachesPricing(prompt, origin: .panel, editor: editor) == passes, "\(prompt)")
    }

    private func panelRefusal(_ prompt: String, own: String) -> String {
        let error = #expect(throws: GenerationRequestError.self) {
            try FinishedPromptGate.requireShownView(prompt, own: own, modality: .image, modelID: Self.model)
        }
        return error?.errorDescription ?? ""
    }

    @Test func theRefusalTellsTheUserWhatToWriteInstead() {
        let typed = panelRefusal("Paint the fox from behind. Soft light.", own: "Paint the fox from behind.")
        #expect(typed.contains("“Paint the fox from behind”") && typed.contains("“seen from behind”"), "\(typed)")
        #expect(!typed.contains("Bible"), "\(typed)")
        let saved = panelRefusal("A fox on a stage. The stage is painted from above.", own: "A fox on a stage.")
        #expect(saved.contains("Bible"), "\(saved)")
    }

    @Test(arguments: [true, false])
    func theEightStillChecksRefuseWithAndWithoutAPipeline(withPipeline: Bool) async throws {
        let (root, editor) = try project(withPipeline: withPipeline)
        defer { cleanup(root) }
        #expect(try await !reachesPricing(Self.slabs, editor: editor))
    }

    /// A saved batch or a request reviewed earlier is sent without a new compile.
    @Test func aPreparedRequestWithAPaintedViewIsRefusedWhenItIsSent() async throws {
        let (root, editor) = try project()
        defer { cleanup(root) }
        for (prompt, passes) in [("Paint the fox from directly behind.", false), ("Show the fox from directly behind.", true)] {
            let made = try await GenerationController.prepare(
                try await request("Show the fox on a stage.", origin: .panel, editor: editor), editor: editor).get()
            let saved = GenerationController.PreparedGeneration(request: made.request, submission: made.submission,
                target: made.target, compiledPrompt: prompt, notes: made.notes, home: made.home, scope: made.scope,
                binding: made.binding, compilerInputsSHA256: made.compilerInputsSHA256, destination: made.destination,
                recipe: made.recipe, repairPlanID: made.repairPlanID, references: made.references, preflight: made.preflight)
            let pricing = Pricing()
            let result = await GenerationController.submitPrepared(saved, editor: editor, quoteLoader: pricing.quote)
            guard case .failure(let error) = result else { Issue.record("Nothing may be submitted in this test."); return }
            #expect((pricing.requests > 0) == passes, "\(prompt)")
            #expect((error.errorDescription?.contains("“seen from behind”") == true) != passes, "\(prompt)")
            #expect(editor.mediaAssets.isEmpty)
        }
    }

    // MARK: - What counts as the agent's own text

    @Test func approvedTextInAnotherLanguageIsAReadingTaskAndPaintedFromBehindIsAlwaysRefused() throws {
        let own = "A fox sits on a wooden stage, warm light."
        let saved = "Der Hintergrund ist ruhig und die Farben sind warm."
        for source in [FinishedPromptGate.Source.agent(text: own), .plan(step: "Storyboard")] {
            let review = FinishedPromptGate.review(own + "\n" + saved, modality: .image, modelID: Self.model, source: source)
            #expect(review.refusals.isEmpty)
            #expect(review.readingTasks.contains { $0.contains("PROMPT_NOT_ENGLISH") && $0.contains(saved) })
        }
        let planned = FinishedPromptGate.review("The fox painted from behind.", modality: .video, modelID: Self.model,
            source: .plan(step: "Storyboard"))
        #expect(planned.refusals.map(\.code) == ["AMBIGUOUS_DEPICTION"])
        #expect(planned.summary.contains("approved Storyboard"))
    }

    @Test func theCameraLineTheAgentWroteCountsAsItsOwnText() {
        let camera = "Die Kamera steht hinter dem Mann und bewegt sich langsam."
        let recipe = GenerationCompileRecipe(intent: "A man walks along the pier.", setting: "", lighting: "", style: "",
            preserveComposition: false, styleFingerprint: "",
            steering: [.init(axis: .camera, reason: .canon, basis: "Fixture", camera: camera)])
        let binding = PromptBinding(projectKey: "fixture", shotId: "none", shotFingerprint: "none")
        let source = FinishedPromptGate.source(binding: binding, modality: .video, isStoryboardSketch: false, recipe: recipe)
        let review = FinishedPromptGate.review("A man walks along the pier.\n" + camera, modality: .video, modelID: "fixture",
            source: source)
        #expect(review.refusals.map(\.code) == ["PROMPT_NOT_ENGLISH"])
    }

    @Test(arguments: ["A few foxes wait under a willow in soft light.", "A  few foxes wait under a willow in soft light."])
    func spacingNeverChangesTheVerdict(intent: String) {
        let recipe = GenerationCompileRecipe(intent: intent, setting: "", lighting: "", style: "", preserveComposition: false, styleFingerprint: "")
        let binding = PromptBinding(projectKey: "fixture", shotId: "none", shotFingerprint: "none")
        let source = FinishedPromptGate.source(binding: binding, modality: .image, isStoryboardSketch: false, recipe: recipe)
        let review = FinishedPromptGate.review("A few foxes wait under a willow in soft light.", modality: .image, modelID: Self.model, source: source)
        #expect(review.refusals.contains { $0.code == "STILL_PROMPT_CHECK_4" })
    }

    @Test func whatTheWordsDoNotSettleIsAReadingTaskAndNoRefusal() {
        for prompt in ["The king beside the easel from behind.", "Die Katze sitzt am Fenster.",
                       "A poster hangs on the wall. A second poster shows a red moon.", "Paint the fence behind the fox green."] {
            let review = FinishedPromptGate.review(prompt, modality: .image, modelID: Self.model, source: .agent(text: nil))
            #expect(review.refusals.isEmpty, "\(review.summary)")
            #expect(review.readingTasks.contains { $0.hasPrefix("The words alone do not settle this") }, "\(prompt)")
        }
    }

    @Test func aMovementOfAPersonIsReadAndNeverRefused() {
        let prompt = "The singer tilts up her chin."
        for (modality, source) in [(PromptComposer.Modality.image, FinishedPromptGate.Source.plan(step: "Shot List")),
                                   (.video, .plan(step: "Shot Planning or Shot List"))] {
            let review = FinishedPromptGate.review(prompt, modality: modality, modelID: "fixture", source: source)
            #expect(review.refusals.isEmpty)
            #expect(review.readingTasks.contains { $0.contains("“The singer tilts up”") }, "\(review.readingTasks)")
        }
        // A free video may move its camera, so nothing has to be read.
        #expect(!FinishedPromptGate.review(prompt, modality: .video, modelID: "fixture", source: .agent(text: nil))
            .readingTasks.contains { $0.contains("“The singer tilts up”") })
    }

    /// Whether something painted belongs in the scene is the agent's to read, not a word rule's.
    @Test func anOrderToPaintAsksWhetherSomethingPaintedIsMeant() throws {
        let review = FinishedPromptGate.review("Paint the harbour at dawn.", modality: .video, modelID: "fixture", source: .agent(text: nil))
        let task = try #require(review.readingTasks.first)
        #expect(review.refusals.isEmpty && review.readingTasks.count == 1)
        #expect(task.contains("“Paint the harbour at dawn”") && task.contains("Something painted") && task.contains("“Show …”"), "\(task)")
    }

    @Test func aPromptForA3DWorldIsNotChecked() throws {
        let marble = try #require(MarbleModelRegistry.models.first).entry.id
        let prompt = "A hall with a mirror at the far end."
        let review = { FinishedPromptGate.review(prompt, modality: .image, modelID: $0, source: .agent(text: nil)) }
        #expect(review(Self.model).refusals.count == 1)
        #expect(review(marble) == FinishedPromptGate.Review())
    }

    // MARK: - compile_prompt

    private func compile(_ intent: String, rewriteOf: String? = nil, with executor: ToolExecutor) async -> ToolResult {
        var args: [String: Any] = ["intent": intent, "model": Self.model, "shotId": "none"]
        args["rewriteOf"] = rewriteOf
        return await executor.execute(name: "compile_prompt", args: args)
    }

    private func refusalID(_ result: ToolResult) throws -> String {
        let text = ToolHarness.textOf(result)
        #expect(result.isError)
        #expect(!text.contains("compileToken"))
        return String(text[try #require(text.range(of: "refusal-[0-9a-f]{8}", options: .regularExpression), "\(text)")])
    }

    @Test func aRewriteThatIsStillAmbiguousAsksTheUserWithBothReadings() async throws {
        let (root, editor) = try project()
        defer { cleanup(root) }
        let executor = makeExecutor(editor, pricing: Pricing(), phaseGates: false)
        let id = try refusalID(await compile(Self.easel, with: executor))
        #expect(editor.agentService.pendingDialog == nil)

        let second = await compile("An easel with the fox drawn from behind", rewriteOf: id, with: executor)
        #expect(second.turnDisposition == .suspendTurn, "\(ToolHarness.textOf(second))")
        #expect(!ToolHarness.textOf(second).contains("compileToken"))
        let section = try #require(editor.agentService.pendingDialog?.sections.first)
        guard case .choices(let options, let multiSelect) = section.kind else {
            Issue.record("The question has no choices."); return
        }
        #expect(options.count == 2 && !multiSelect)
        #expect(options.map(\.label).allSatisfy { $0.contains("from behind") })
    }

    @Test func aRewriteThatFailsWithoutTwoReadingsGetsNoFurtherRewrite() async throws {
        let (root, editor) = try project()
        defer { cleanup(root) }
        let executor = makeExecutor(editor, pricing: Pricing(), phaseGates: false)
        let id = try refusalID(await compile("Der Fuchs steht vor der Staffelei.", with: executor))
        let second = await compile("Der Fuchs sitzt neben der Staffelei.", rewriteOf: id, with: executor)
        #expect(second.isError)
        #expect(ToolHarness.textOf(second).contains("PROMPT_NOT_ENGLISH"), "\(ToolHarness.textOf(second))")
        #expect(!ToolHarness.textOf(second).contains("refusal-"))
        #expect(editor.agentService.pendingDialog == nil)
    }

    @Test func aClearRewriteCompilesWithoutAQuestion() async throws {
        let (root, editor) = try project()
        defer { cleanup(root) }
        let executor = makeExecutor(editor, pricing: Pricing(), phaseGates: false)
        let id = try refusalID(await compile(Self.easel, with: executor))
        let second = await compile("The fox seen from behind, the camera behind the fox, its face not visible.", rewriteOf: id, with: executor)
        #expect(!second.isError, "\(ToolHarness.textOf(second))")
        #expect(ToolHarness.textOf(second).contains("compileToken"))
        #expect(editor.agentService.pendingDialog == nil)
    }

    @Test func aTrimmedSourceIsBoundWithTheFrameRateItsFramesAreCountedIn() async throws {
        let (root, editor) = try project()
        defer { cleanup(root) }
        let executor = makeExecutor(editor, pricing: Pricing(), phaseGates: false)
        let file = root.appendingPathComponent("clip.mov")
        try Data("clip".utf8).write(to: file)
        editor.mediaAssets = [MediaAsset(id: "source", url: file, type: .video, name: "Clip", duration: 10)]
        editor.timeline = Fixtures.timeline(fps: 25, tracks: [Fixtures.videoTrack(clips: [
            Fixtures.clip(id: "clip", mediaRef: "source", start: 0, duration: 50, trimStart: 25)])])
        func inputs() async throws -> CompileRequestInputsV1 {
            let text = ToolHarness.textOf(await executor.execute(name: "compile_prompt", args: ["intent": "A wooden stage in soft side light.",
                "model": Self.model, "shotId": "none", "sourceVideoMediaRef": "source", "sourceClipId": "clip"]))
            let value = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], "\(text)")
            let token = try #require(value["compileToken"] as? String), prompt = try #require(value["compiledPrompt"] as? String)
            return try #require(PromptCompiler.rememberedBinding(token: token, text: prompt, modelId: Self.model)?.requestInputs)
        }
        let compiled = try await inputs()
        #expect(try await inputs() == compiled)
        editor.timeline.fps = 30
        let changed = try await inputs()
        #expect(changed != compiled)
        #expect(changed.references.map(\.startFrame) == compiled.references.map(\.startFrame))
    }

    // MARK: - Batches

    /// One look reference for the obligation `look` of the given shot.
    private func item(_ prompt: String, shotID: String, inputs: CompileRequestInputsV1, editor: EditorViewModel) async throws -> [String: Any] {
        let compiled = try await PromptCompiler.compile(intent: prompt, modelId: Self.model, modality: .image,
            editor: editor, modelCatalog: catalog(), requestInputs: inputs)
        return ["tool": "generate_image", "title": "Side light", "request": ["prompt": compiled.text, "compileToken": compiled.token,
            "shotId": "none", "model": Self.model, "aspectRatio": "16:9", "numImages": 1,
            "expected": "Soft side light on a wooden stage.", "referenceShotID": shotID, "obligationID": "look",
            "referenceSubject": ["kind": "look", "name": "Side lighting", "view": "wide"]] as [String: Any]]
    }

    /// What compile_prompt binds beside the prompt for that look reference.
    private func lookInputs(shotID: String, with executor: ToolExecutor) async throws -> CompileRequestInputsV1 {
        let result = await executor.execute(name: "compile_prompt", args: ["intent": "A wooden stage in soft side light.",
            "model": Self.model, "shotId": "none", "referenceShotID": shotID, "obligationID": "look"])
        let text = ToolHarness.textOf(result)
        let value = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], "\(text)")
        let token = try #require(value["compileToken"] as? String), prompt = try #require(value["compiledPrompt"] as? String)
        return try #require(PromptCompiler.rememberedBinding(token: token, text: prompt, modelId: Self.model)?.requestInputs)
    }

    private func prepare(_ items: [[String: Any]], with executor: ToolExecutor) async -> ToolResult {
        await executor.execute(name: "prepare_generation_batch", args: ["requestID": UUID().uuidString, "items": items])
    }

    /// A production in References whose shots ask for one look image each.
    private func productionWithLook() async throws -> (context: Fixture.Context, shotID: String) {
        let context = try await Fixture.makeScript()
        var ready = false
        defer { if !ready { context.document.close() } }
        try await Fixture.approve("script", in: context)
        let board = try await Fixture.writeStoryboard(in: context)
        try await Fixture.approve("storyboard", in: context)
        let shots = board.timing.shots.map {
            ShotPlanningDraftV1.ShotIntent(shotID: $0.id, sourceMode: .generated, camera: .init(framing: $0.framing, movement: .static),
                obligations: [.init(id: "look", kind: .look, subject: "Side lighting", requirement: "Show the soft side light.", required: true)])
        }
        try await Fixture.run("write_shot_planning_draft", args: ["origin": "agentProposal", "shots": try Fixture.object(shots),
            "continuity": try Fixture.object(Fixture.emptyContinuity(shots))], in: context)
        try await Fixture.approve("shot_planning", in: context)
        let shotID = try #require(shots.first?.shotID)
        ready = true
        return (context, shotID)
    }

    @Test func aBatchUnderAnActivePhaseApprovalIsRefusedBeforePricing() async throws {
        let (context, shotID) = try await productionWithLook()
        defer { context.document.close() }
        let editor = context.editor, coordinator = editor.generationBatchCoordinator
        let pricing = Pricing()
        let executor = makeExecutor(editor, pricing: pricing)
        coordinator.startsApprovedBatches = false
        let inputs = try await lookInputs(shotID: shotID, with: executor)
        _ = try #require(editor.phaseSpendApproval.grant(phase: "bible", editor: editor, coversUnknownPrices: true))

        let refused = await prepare([try await item(Self.easel, shotID: shotID, inputs: inputs, editor: editor)], with: executor)
        #expect(refused.isError)
        #expect(ToolHarness.textOf(refused).contains("painted from behind"), "\(ToolHarness.textOf(refused))")
        #expect(pricing.requests == 0)
        #expect(coordinator.pending == nil && coordinator.autoApprovingPhase == nil)

        let accepted = await prepare([try await item("One fox sits on a wooden stage, warm light.", shotID: shotID, inputs: inputs, editor: editor)], with: executor)
        #expect(!accepted.isError, "\(ToolHarness.textOf(accepted))")
        #expect(pricing.requests > 0)
        #expect(coordinator.autoApprovingPhase == "bible")
        editor.phaseSpendApproval.withdraw(editor: editor)
        coordinator.decline(editor: editor)
    }

    // MARK: - Planning texts

    @Test func planningTextsAreRefusedWhereTheyAreWrittenAndNothingIsSaved() async throws {
        let context = try await Fixture.makeScript()
        defer { context.document.close() }
        try await Fixture.approve("script", in: context)
        let board = try await Fixture.writeStoryboard(in: context)
        for (intent, code) in [("The circle painted from behind rests at the edge", "AMBIGUOUS_DEPICTION"),
                               ("Der Kreis ist rot und liegt auf dem Boden", "PROMPT_NOT_ENGLISH")] {
            let shots = board.timing.shots.map { shot in
                PipelineStoryboardBundleWriter.ShotProposal(id: shot.id, primaryStepID: shot.primaryStepID,
                    additionalStepIDs: shot.additionalStepIDs, startTicks: shot.startTicks, durationTicks: shot.durationTicks,
                    cameraID: shot.cameraID, framing: shot.framing,
                    moments: shot.moments.map { .init(id: $0.id, offsetTicks: $0.offsetTicks, intent: intent) })
            }
            let proposal = PipelineStoryboardBundleWriter.Proposal(summary: board.storyboard.summary, steps: board.storyboard.steps,
                bindings: board.causality.bindings, timebase: board.timing.timebase, mode: board.timing.mode,
                rangeStartTicks: board.timing.rangeStartTicks, rangeDurationTicks: board.timing.rangeDurationTicks, audio: nil, shots: shots)
            let result = await context.executor.execute(name: "write_storyboard_bundle",
                args: ["origin": "agentRevision", "proposal": try Fixture.object(proposal)])
            #expect(result.isError)
            #expect(ToolHarness.textOf(result).contains(code), "\(ToolHarness.textOf(result))")
            #expect(try PlanningWriterIO.storyboard(dataRoot: context.dataRoot, requireVisuals: false).fingerprint == board.fingerprint)
        }

        try await Fixture.approve("storyboard", in: context)
        let shots = board.timing.shots.map {
            ShotPlanningDraftV1.ShotIntent(shotID: $0.id, sourceMode: .generated,
                camera: .init(framing: $0.framing, movement: .static, blocking: ["The circle painted from behind"]), obligations: [])
        }
        let easels = board.timing.shots.map {
            ShotPlanningDraftV1.ShotIntent(shotID: $0.id, sourceMode: .generated, camera: .init(framing: $0.framing, movement: .static),
                obligations: [.init(id: "easel", kind: .prop, subject: "Easel", requirement: "The fox painted from behind", required: true)])
        }
        for shots in [shots, easels] {
            let result = await context.executor.execute(name: "write_shot_planning_draft",
                args: ["origin": "agentProposal", "shots": try Fixture.object(shots)])
            #expect(result.isError)
            #expect(ToolHarness.textOf(result).contains("AMBIGUOUS_DEPICTION"), "\(ToolHarness.textOf(result))")
        }
    }

    /// The texts before Storyboard are where a painted view starts, and what is said about a picture carries it on.
    @Test func aPaintedViewIsRefusedInEveryTextLaterPromptsAreWrittenFrom() throws {
        let bad = "The fox is painted from behind", good = "We see the fox from behind"
        func arguments(_ text: String) -> [(ToolName, [String: Any])] {
            [(.writeBrief, ["mission": text]),
             (.recordStoryVariants, ["variants": [["id": "one", "key_images": [text]]]]),
             (.writeTreatment, ["origin": "agent_proposal", "body_markdown": text]),
             (.writeScript, ["scenes": [["events": [["action": text, "dialogue": bad]]]]]),
             (.writeProductionDesign, ["color_script": [["section": "Verse", "description": text]]]),
             (.writeBible, ["props": [["name": "Easel", "visual_prompt": text]]]),
             (.setLedgerAttribute, ["value": text]),
             (.renameMedia, ["entries": [["mediaRef": "one", "name": text]]]),
             (.generateImage, ["prompt": bad, "expected": text, "retake": ["finding": bad]]),
             (.prepareGenerationBatch, ["items": [["request": ["prompt": bad, "expected": text]]]])]
        }
        for (tool, args) in arguments(bad) {
            let error = #expect(throws: ToolError.self, "\(tool)") { try ToolExecutor.requireShownViews(tool, args) }
            #expect(error?.message.contains("“seen from behind”") == true, "\(tool)")
        }
        for (tool, args) in arguments(good) { try ToolExecutor.requireShownViews(tool, args) }
        // The user's own words stay as they are.
        try ToolExecutor.requireShownViews(.writeTreatment, ["origin": "user_supplied", "body_markdown": bad])
        try FinishedPromptGate.requireShownViews(in: ["beats": [["author": "director", "directorQuote": bad]]], label: "Storyboard")
    }

    @Test func theAgentCannotSaveATreatmentWithAPaintedView() async throws {
        let context = try await Fixture.makeScript(stopBeforeTreatment: true)
        defer { context.document.close() }
        let treatment = try Fixture.treatmentArguments()
        let body = try #require(treatment["body_markdown"] as? String) + "\n\nPaint the red square from above."
        let result = await context.executor.execute(name: "write_treatment", args: treatment.merging(["body_markdown": body]) { $1 })
        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("AMBIGUOUS_DEPICTION"), "\(ToolHarness.textOf(result))")
        #expect(!FileManager.default.fileExists(atPath: context.dataRoot.appendingPathComponent(PipelineLayout.treatmentCurrentFile).path))
    }
}
