import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

private let namedSubjects: [(String, StoryNameMatcher.Kind, String)] = [
    ("Easel", .object, "She leaves the easels behind."),
    ("The painter's easel", .object, "Her easel falls."),
    ("Easel with a blank canvas", .object, "An easel stands by the window."),
    ("Staffelei", .object, "Die Holzstaffelei kippt um."),
    ("Kerze", .object, "Drei Kerzen brennen."),
    ("Knife", .object, "Two knives lie on the table."),
    ("street_lamp", .object, "A streetlamp flickers."),
    ("Cleo Marsh", .character, "Cleo waits."),
    ("Main Street", .location, "The dusty main street is empty."),
]

private let absentSubjects: [(String, StoryNameMatcher.Kind, String)] = [
    ("Easel", .object, "A painter paints the wall."),
    ("Easel", .object, "Die Malerin stellt die Staffelei ans Fenster."),
    ("The painter's easel", .object, "The painter waits."),
    ("Lamp and chair", .object, "A lamp burns."),
    ("Street musician", .character, "He crosses an empty street."),
    ("Gramophone", .object, "Music fills the room."),
]

@MainActor
@Suite("Only what the film shows gets a reference image")
struct StoryEvidenceTests {
    private typealias Fixture = ProductionPlanningAcceptanceFixture
    private typealias Obligation = ShotPlanningDraftV1.Obligation
    private typealias Row = ContinuityRowV1.Appearance

    // MARK: - Names in story text

    @Test(arguments: namedSubjects) func aSubjectIsFoundInItsStoryWords(subject: String, kind: StoryNameMatcher.Kind, text: String) {
        #expect(StoryNameMatcher.names(subject, kind: kind, in: text))
    }

    @Test(arguments: absentSubjects) func anAbsentSubjectIsNotFound(subject: String, kind: StoryNameMatcher.Kind, text: String) {
        #expect(!StoryNameMatcher.names(subject, kind: kind, in: text))
    }

    // MARK: - One request against the approved facts

    private func obligation(_ id: String, _ kind: Obligation.Kind, _ subject: String, _ requirement: String = "Show it.") -> Obligation {
        .init(id: id, kind: kind, subject: subject, requirement: requirement, required: true)
    }

    private func check(_ obligations: [Obligation], story: String, shown: [Row] = [], planned: [Row] = [],
                       decisions: [StoryEvidenceV1.Decision] = [], chat: [String] = []) -> StoryImageRequestCheck {
        let shot = ShotPlanningDraftV1.ShotIntent(shotID: "shot-1", sourceMode: .generated,
            camera: .init(framing: .init(scale: "wide", composition: "centered", cameraView: "eye level"), movement: .static), obligations: obligations)
        let context = StoryContext(projectID: "demo",
            draft: .init(header: .init(projectID: "demo", revision: 1, origin: .agentProposal, inputs: []), storyboardRevision: 1, shots: [shot]),
            draftReference: .init(id: "shot-planning", role: "core.shot-planning", path: ShotPlanningDraftV1.versionPath(1), sha256: "draft"),
            passages: [.init(text: story, source: .init(kind: .storyboardMoment, id: "moment-1", shotID: "shot-1"))],
            appearances: shown.map { (shotID: "shot-1", targetID: "moment-1", item: $0) }, planned: planned, confirmed: [])
        return .init(context: context, decisions: decisions, designPaths: ["production_design/refs/look.png"], skipped: ["shot-1:skipped"], userTexts: chat)
    }

    private func request(_ obligationID: String?, _ kind: String, _ name: String, view: String, expected: String,
                         extra: [String: Any] = [:]) -> [String: Any] {
        var subject: [String: Any] = ["kind": kind, "name": name, "view": view]
        if let state = extra["stateID"] { subject["stateID"] = state }
        var args: [String: Any] = ["prompt": "Unsent.", "shotId": "none", "expected": expected, "referenceSubject": subject]
        if let obligationID { args["referenceShotID"] = "shot-1"; args["obligationID"] = obligationID }
        for (key, value) in extra where key != "stateID" { args[key] = value }
        return args
    }

    private func outcome(_ check: StoryImageRequestCheck, _ args: [String: Any]) throws -> StoryImageRequestCheck.Outcome {
        try check.resolve(.parse(args))
    }

    private func passes(_ check: StoryImageRequestCheck, _ args: [String: Any]) throws -> Bool {
        let result = try outcome(check, args)
        return result.open == nil && result.questions.isEmpty
    }

    private func refusal(_ check: StoryImageRequestCheck, _ args: [String: Any]) -> String {
        do { _ = try outcome(check, args); return "accepted" }
        catch let error as ToolError { return error.message }
        catch { return "\(error)" }
    }

    @Test func storyContinuityAndLookRequestsPassWithoutAQuestion() throws {
        let named = check([obligation("cleo", .characterIdentity, "Cleo"), obligation("street", .locationAppearance, "Main Street"),
            obligation("canvas", .prop, "Canvas"), obligation("look", .look, "Hard side light")],
            story: "Cleo carries a blank canvas down Main Street.")
        #expect(try passes(named, request("cleo", "character", "Cleo", view: "back", expected: "Cleo from the back, with light from behind.")))
        #expect(try passes(named, request("street", "location", "Main Street", view: "top", expected: "Main Street photographed from above.")))
        for view in ["wide", "crop of the porch", "panorama"] {
            #expect(try passes(named, request("street", "location", "Main Street", view: view, expected: "Main Street, \(view).")), "\(view)")
        }
        #expect(try passes(named, request("canvas", "prop", "Canvas", view: "front", expected: "A blank canvas from the front.", extra: ["depicts": "blank"])))
        #expect(try passes(named, request("look", "look", "Hard side light", view: "any", expected: "Hard side light on a pale wall.")))
        #expect(try passes(named, request(nil, "look", "Look", view: "any", expected: "The approved light.",
            extra: ["designReference": "production_design/refs/look.png"])))

        // The story text names none of these; the approved continuity row shows them.
        let torn = Row(kind: .prop, entityID: "letter", stateID: "letter_torn")
        let shown = check([obligation("continuity.band", .characterIdentity, "band"), obligation("continuity.letter_torn", .stateVariant, "letter_torn")],
            story: "The evening goes on.", shown: [.init(kind: .ensemble, entityID: "band"), torn], planned: [torn])
        #expect(try passes(shown, request("continuity.band", "ensemble", "Band", view: "front", expected: "The band from the front.")))
        #expect(try passes(shown, request("continuity.letter_torn", "prop", "Letter torn", view: "front", expected: "The torn letter from the front.",
            extra: ["stateID": "letter_torn"])))
    }

    @Test func aRequestThatFulfilsNoObligationIsRefused() throws {
        let plan = check([obligation("letter", .prop, "Letter"), obligation("clay", .geometry, "Main Street"), obligation("skipped", .prop, "Letter")],
            story: "She reads the letter on Main Street.")
        let letter = "The letter from the front."
        #expect(refusal(plan, request(nil, "prop", "Hat", view: "front", expected: "A hat from the front.")).contains("names the approved Shot Planning obligation"))
        #expect(refusal(plan, request("hat", "prop", "Hat", view: "front", expected: "A hat from the front.")).contains("is no obligation"))
        #expect(refusal(plan, request("letter", "location", "Letter", view: "front", expected: letter)).contains("not for a location"))
        #expect(refusal(plan, request("clay", "location", "Main Street", view: "wide", expected: "Main Street, wide.")).contains("no generated image can fulfil"))
        #expect(refusal(plan, request("skipped", "prop", "Letter", view: "front", expected: letter)).contains("skipped"))
        #expect(refusal(plan, request("letter", "prop", "Letter", view: "front", expected: "A hat from the front.")).contains("does not name"))
        #expect(refusal(plan, request("letter", "prop", "Letter", view: "back", expected: letter)).contains("another view"))
        #expect(refusal(plan, request("letter", "prop", "Letter", view: "front", expected: letter, extra: ["stateID": "letter_torn"])).contains("not for state"))
        #expect(refusal(plan, request(nil, "look", "Look", view: "any", expected: "A look.", extra: ["designReference": "other.png"])).contains("approved Production Design"))
        #expect(refusal(plan, ["prompt": "Unsent.", "shotId": "none"]).contains("expected:"))
        // Another object under an existing obligation is the user's decision.
        #expect(try outcome(plan, request("letter", "prop", "Hat", view: "front", expected: "A hat from the front.")).questions.map(\.topic) == [.name])
    }

    @Test func aPictureOnAnObjectIsStatedOrDecided() throws {
        let plan = [obligation("easel", .prop, "Easel", "Show easel")]
        let args = request("easel", "prop", "Easel", view: "front", expected: "An easel with a harbour painting, from the front.", extra: ["depicts": "a harbour"])
        #expect(refusal(check(plan, story: "The easel stands ready."), request("easel", "prop", "Easel", view: "front",
            expected: "An easel from the front.")).contains("depicts:"))
        let asked = try outcome(check(plan, story: "The easel stands ready."), args)
        #expect(asked.questions.map(\.topic) == [.picture])
        #expect(try passes(check(plan, story: "The easel holds her picture of the harbour."), args))

        let decisions = try StoryDecisionPlan(context: check(plan, story: "The easel stands ready.").context, phase: "bible", questions: asked.questions)
            .decisions(from: ["story-0": ["keep"]])
        #expect(try passes(check(plan, story: "The easel stands ready.", decisions: decisions), args))
        let other = request("easel", "prop", "Easel", view: "front", expected: "An easel with a portrait of a sailor, from the front.",
            extra: ["depicts": "a sailor"])
        #expect(try outcome(check(plan, story: "The easel stands ready.", decisions: decisions), other).questions.count == 1)
    }

    @Test func aQuoteCountsOnlyWordForWord() throws {
        let plan = check([obligation("easel", .prop, "Easel")], story: "Die Malerin stellt die Staffelei ans Fenster.", chat: ["Please add an easel."])
        let open = plan.context.open
        #expect(open.map(\.subject) == ["Easel"])
        func question(_ quote: String?) throws -> StoryDecisionPlan.Question? {
            try plan.objectQuestions(requested: open, claims: [.init(shotID: "shot-1", obligationID: "easel", quote: quote)]).first
        }
        #expect(throws: ToolError.self) { try question("stellt eine Staffelei ans Fenster") }
        #expect(throws: ToolError.self) { try plan.objectQuestions(requested: open, claims: []) }
        #expect(try question("stellt die Staffelei ans Fenster")?.quote?.source.id == "moment-1")
        #expect(try question("add an easel")?.quote?.source.kind == .chat)
        #expect(try question(nil)?.quote == nil)
    }

    // MARK: - The tools in a production

    /// Cleo, the sealed letter and Main Street are in the story; the easel is there in another language, the gramophone is not.
    private func planned() async throws -> Fixture.Context {
        let context = try await Fixture.makeScript()
        var ready = false
        defer { if !ready { context.document.close() } }
        let scenes: [ScriptV1.Scene] = [
            .init(id: "red", title: "Main Street", adaptation: "One quiet reading.",
                events: [.init(id: "event-red", action: "Cleo reads the sealed letter on Main Street.", treatmentBeatIDs: ["beat-red"])]),
            .init(id: "blue", title: "Atelier", adaptation: "One quiet gesture.",
                events: [.init(id: "event-blue", action: "Die Malerin stellt die Staffelei ans Fenster.", treatmentBeatIDs: ["beat-blue"])]),
        ]
        try await Fixture.run("write_script", args: ["origin": "agentRevision", "summary": "Two quiet moments.",
            "scenes": try Fixture.object(scenes)], in: context)
        try await Fixture.approve("script", in: context)
        _ = try await Fixture.writeStoryboard(in: context)
        try await Fixture.approve("storyboard", in: context)
        try await writeDraft(removing: [], origin: "agentProposal", in: context)
        ready = true
        return context
    }

    private func writeDraft(removing left: Set<String>, origin: String, in context: Fixture.Context) async throws {
        let board = try PlanningWriterIO.storyboard(dataRoot: context.dataRoot, requireVisuals: false)
        let obligations = [[obligation("letter", .prop, "Sealed letter"), obligation("gramophone", .prop, "Gramophone")], [obligation("easel", .prop, "Easel")]]
        let shots = zip(board.timing.shots, obligations).map { shot, wanted in
            ShotPlanningDraftV1.ShotIntent(shotID: shot.id, sourceMode: .generated, camera: .init(framing: shot.framing, movement: .static),
                obligations: wanted.filter { !left.contains($0.subject) })
        }
        try await Fixture.run("write_shot_planning_draft", args: ["origin": origin, "shots": try Fixture.object(shots),
            "continuity": try Fixture.object(Fixture.emptyContinuity(shots))], in: context)
    }

    private func makeExecutor(_ editor: EditorViewModel) -> ToolExecutor {
        let catalog = ModelCatalog()
        let entries = FalModelRegistry.liveEntries(availableModelIds: ["fal-ai/nano-banana-2"]).filter { $0.kind == .image }
        catalog.load(entries: entries)
        catalog.applyDiscovered(entries, for: .fal)
        return ToolExecutor(editor: editor,
            providerActivation: { ProviderActivation(active: [.init(provider: .fal, transport: .api)]) },
            modelCatalog: catalog, catalogReadiness: { true }, catalogDiscoveryProgress: { .idle }, modelAvailability: ModelAvailabilityGate(),
            isModelEnabled: { _ in true }, modelSetupChoices: { ModelSetupChoices() },
            generationQuoteLoader: { _, _ in GenerationPackageFixture.money(0.1) })
    }

    private func decide(_ plan: StoryDecisionPlan, keeping kept: Set<String>, in context: Fixture.Context) async throws -> String {
        let selections = Dictionary(uniqueKeysWithValues: zip(plan.initialSelections.keys.sorted(), plan.questions).map { section, question in
            (section, Set([kept.contains(question.subject) ? "keep" : "leaveOut"]))
        })
        let text = try context.executor.applyStoryDecision(plan, selections: selections, editor: context.editor)
        context.editor.agentService.abandonDialog()
        await context.editor.refreshEngineState()
        return text
    }

    private func objects(_ context: Fixture.Context, phase: String) throws -> StoryDecisionPlan {
        let story = try StoryContext.load(dataRoot: context.dataRoot)
        return .init(context: story, phase: phase, questions: story.open.map { .init(topic: .object, open: $0) })
    }

    private func approvalError(_ phase: String, _ context: Fixture.Context) async -> String? {
        do { try await Fixture.approve(phase, in: context); return nil }
        catch { return "\(error) \(error.localizedDescription)" }
    }

    private func batch(_ requests: [[String: Any]]) -> [String: Any] {
        ["requestID": UUID().uuidString, "items": requests.map { ["tool": "generate_image", "request": $0] }]
    }

    @Test func aPlantedObjectWaitsForOneAnswerInShotPlanning() async throws {
        let context = try await planned()
        defer { context.document.close() }
        let service = context.editor.agentService
        let shots = try StoryContext.load(dataRoot: context.dataRoot).draft.shots.map(\.shotID)
        let refused = await approvalError("shot_planning", context) ?? "approved"
        #expect(refused.contains("Gramophone") && refused.contains("Easel"))
        #expect(!refused.contains("Sealed letter"))

        func ask(_ quote: String) async -> ToolResult {
            await context.executor.execute(name: "write_shot_planning_draft", args: ["origin": "agentRevision", "storyEvidence": [
                ["shotID": shots[0], "obligationID": "gramophone"], ["shotID": shots[1], "obligationID": "easel", "quote": quote]]])
        }
        let altered = await ask("stellt eine Staffelei ans Fenster")
        #expect(altered.isError)
        #expect(ToolHarness.textOf(altered).contains("word for word"))
        #expect(service.pendingDialog == nil)

        let current = context.dataRoot.appendingPathComponent(ShotPlanningDraftV1.currentPath)
        let draft = try Data(contentsOf: current)
        let asked = await ask("stellt die Staffelei ans Fenster")
        #expect(asked.turnDisposition == .suspendTurn, "\(ToolHarness.textOf(asked))")
        let plan = try #require(service.pendingDialog?.storyDecision)
        #expect(plan.questions.map(\.subject) == ["Gramophone", "Easel"])
        #expect(service.dialogChoiceSelections == plan.initialSelections)
        #expect(plan.initialSelections.values.allSatisfy { $0 == ["leaveOut"] })
        _ = try await decide(plan, keeping: ["Easel"], in: context)
        #expect(try Data(contentsOf: current) == draft)

        let left = await approvalError("shot_planning", context) ?? "approved"
        #expect(left.contains("Gramophone") && !left.contains("Easel"))
        try await writeDraft(removing: ["Gramophone"], origin: "agentRevision", in: context)
        #expect(await approvalError("shot_planning", context) == nil)
        let project = try StoryContext.load(dataRoot: context.dataRoot).projectID
        let rows = try StoryEvidenceStore.load(projectID: project, dataRoot: context.dataRoot)?.rows ?? []
        #expect(rows.first(where: { $0.subject == "Sealed letter" })?.source.shotID == shots[0])
        #expect(rows.first(where: { $0.subject == "Easel" })?.source.kind == .storyboardMoment)
    }

    /// An approval from before the check: the subjects are open, but the phase is approved.
    private func approvedBeforeTheCheck() async throws -> Fixture.Context {
        let context = try await planned()
        var ready = false
        defer { if !ready { context.document.close() } }
        _ = try await decide(objects(context, phase: "shot_planning"), keeping: ["Easel", "Gramophone"], in: context)
        try await Fixture.approve("shot_planning", in: context)
        try FileManager.default.removeItem(at: context.dataRoot.appendingPathComponent(StoryEvidenceV1.path))
        ready = true
        return context
    }

    @Test func noImageIsSubmittedForWhatIsNotInTheFilmEvenUnderAPhaseApproval() async throws {
        let context = try await approvedBeforeTheCheck()
        defer { context.document.close() }
        let editor = context.editor, service = editor.agentService, executor = makeExecutor(editor)
        let shots = try StoryContext.load(dataRoot: context.dataRoot).draft.shots.map(\.shotID)
        let files = [ShotPlanningDraftV1.currentPath, PipelineLayout.gatesFile]
        let before = try files.map { try Data(contentsOf: context.dataRoot.appendingPathComponent($0)) }
        #expect(editor.phaseSpendApproval.grant(phase: "bible", editor: editor) != nil)
        func nothingIsWaiting() -> Bool {
            editor.generationBatchCoordinator.pending == nil && service.pendingSpendApproval == nil && editor.generationLog.spendEvents.isEmpty
        }

        let hat = request(nil, "prop", "Hat", view: "front", expected: "A hat from the front.")
        for (tool, args) in [("generate_image", hat), ("prepare_generation_batch", batch([hat]))] {
            let result = await executor.execute(name: tool, args: args)
            #expect(result.isError)
            #expect(ToolHarness.textOf(result).contains("names the approved Shot Planning obligation"), "\(tool): \(ToolHarness.textOf(result))")
            #expect(nothingIsWaiting())
        }

        var easel = request("easel", "prop", "Easel", view: "front", expected: "A blank easel from the front.", extra: ["depicts": "blank"])
        easel["referenceShotID"] = shots[1]
        easel["storyEvidence"] = [["shotID": shots[0], "obligationID": "gramophone"], ["shotID": shots[1], "obligationID": "easel"]]
        for (tool, args) in [("generate_image", easel), ("prepare_generation_batch", batch([easel]))] {
            let result = await executor.execute(name: tool, args: args)
            #expect(result.turnDisposition == .suspendTurn, "\(tool): \(ToolHarness.textOf(result))")
            #expect(service.pendingDialog?.storyDecision?.questions.map(\.subject) == ["Easel", "Gramophone"])
            #expect(nothingIsWaiting())
            service.abandonDialog()
        }

        // One answer; the question does not come back and the approved work is untouched.
        _ = try await decide(objects(context, phase: "bible"), keeping: ["Easel", "Gramophone"], in: context)
        easel["storyEvidence"] = nil
        guard case .ready(let records) = try executor.checkStoryRequests([easel], editor: editor, origin: .direct) else {
            Issue.record("The decided subject was asked about again."); return
        }
        #expect(records.first??.obligationID == "easel")
        #expect(try files.map { try Data(contentsOf: context.dataRoot.appendingPathComponent($0)) } == before)
    }

    @Test func aBatchKeepsItsExpectedLineBesideItAndAnOutdatedRequestIsNotSent() async throws {
        let context = try await approvedBeforeTheCheck()
        defer { context.document.close() }
        let editor = context.editor, executor = makeExecutor(editor), root = context.dataRoot
        let shot = try #require(try StoryContext.load(dataRoot: root).draft.shots.first?.shotID)
        let model = "fal-ai/nano-banana-2"
        let compiled = await executor.execute(name: "compile_prompt", args: ["intent": "One sealed envelope on a pale surface.", "shotId": "none", "model": model])
        #expect(!compiled.isError, "\(ToolHarness.textOf(compiled))")
        let value = try #require(try JSONSerialization.jsonObject(with: Data(ToolHarness.textOf(compiled).utf8)) as? [String: Any])
        var letter = request("letter", "prop", "Sealed letter", view: "front", expected: "The sealed letter from the front.",
            extra: ["model": model, "aspectRatio": "16:9", "numImages": 1])
        letter["referenceShotID"] = shot
        letter["prompt"] = try #require(value["compiledPrompt"])
        letter["compileToken"] = try #require(value["compileToken"])
        let prepared = await executor.execute(name: "prepare_generation_batch", args: batch([letter]))
        #expect(!prepared.isError, "\(ToolHarness.textOf(prepared))")
        let pending = try #require(editor.generationBatchCoordinator.pending)
        let item = try #require(pending.payload.items.first)
        #expect(item.purpose == "The sealed letter from the front.")
        #expect(item.sheetSubject == GenerationSheetSubject(kind: .prop, name: "Sealed letter", view: "front"))
        let record = try #require(try StoryEvidenceStore.imageRequest(packageID: item.id, batch: nil, dataRoot: root))
        #expect(record.expected == item.purpose && record.obligationID == "letter")
        editor.generationBatchCoordinator.decline(editor: editor)

        let workflow = try #require(try PipelineProductionPromptCompiler.workflow(editor: editor))
        let current = try StoryImageRequestCheck.load(workflow: workflow, dataRoot: root)
        try current.requireCurrent(record)
        // Batches from before requests named an obligation only say whose sheet they make.
        try current.requireCurrent(GenerationSheetSubject(kind: .prop, name: "Sealed letter", view: "front"))
        #expect(throws: GateBlocked.self) { try current.requireCurrent(GenerationSheetSubject(kind: .prop, name: "Easel", view: "front")) }
        #expect(throws: GateBlocked.self) { try current.requireCurrent(GenerationSheetSubject(kind: .prop, name: "Hat", view: "front")) }

        // The last step before the provider refuses a request whose obligation changed meanwhile.
        var outdated = record
        outdated.obligationSHA256 = "changed"
        let (generation, _) = try await GenerationPackageFixture.prepare(editor: editor)
        generation.storyRequest = outdated
        let result = await GenerationController.submitPrepared(generation, editor: editor, quoteLoader: { _, _ in GenerationPackageFixture.money() })
        guard case .failure(let error) = result else { Issue.record("An outdated request was sent."); return }
        #expect("\(error)".contains("no longer asks for"))
        #expect(editor.generationLog.spendEvents.isEmpty)
    }

    @Test func leavingOneOutKeepsTheOtherFinishedImage() async throws {
        let context = try await approvedBeforeTheCheck()
        defer { context.document.close() }
        let editor = context.editor, root = context.dataRoot
        var paths: [String: String] = [:]
        for (index, name) in ["letter", "easel", "gramophone"].enumerated() {
            let source = FrameInventory.projectHome(of: root).appendingPathComponent(name + ".png")
            try Fixture.imageBytes(index: index).write(to: source)
            editor.mediaAssets.append(MediaAsset(id: "generated-" + name, url: source, type: .image, name: name,
                generationInput: GenerationInput(prompt: "One \(name).", model: "image-model", duration: 0, aspectRatio: "16:9")))
            let copied = try await Fixture.run("copy_project_file", args: ["media": "generated-" + name, "to": "bible/props/" + name + ".png"], in: context)
            let value = try #require(try JSONSerialization.jsonObject(with: Data(copied.utf8)) as? [String: Any])
            paths[name] = try #require(value["to"] as? String)
        }
        func writeBible(_ names: [(id: String, name: String)]) async throws {
            let design = try YAMLArtifactStore(dataRoot: root).load(ProductionDesign.self, at: PipelineLayout.productionDesignFile)
            let props: [[String: Any]] = try names.map { entry in
                ["id": entry.id, "name": entry.name, "visual_prompt": "One \(entry.id).", "attributes": [["key": "kind", "value": entry.id]],
                 "reference_images": [], "sheets": [["view": "front", "path": try #require(paths[entry.id])]]]
            }
            try await Fixture.run("write_bible", args: ["look": try Fixture.object(LookGuide(style: "Quiet realism", lightingAnchor: design.lightingAnchor)),
                "characters": [], "ensembles": [], "props": props, "locations": []], in: context)
        }
        try await writeBible([("letter", "Sealed letter"), ("easel", "Easel"), ("gramophone", "Gramophone")])
        let images = try paths.mapValues { try Data(contentsOf: root.appendingPathComponent($0)) }

        let text = try await decide(objects(context, phase: "bible"), keeping: ["Easel"], in: context)
        #expect(text.contains("Gramophone") && !text.contains("\"Easel\""))
        #expect(editor.projectState?.nextPhaseName == "shot_planning")
        try await writeDraft(removing: ["Gramophone"], origin: "agentRevision", in: context)
        #expect(await approvalError("shot_planning", context) == nil)
        #expect(editor.projectState?.nextPhaseName == "bible")

        // The same files at the same paths are bound, prepared and approved again; nothing was generated.
        try await writeBible([("letter", "Sealed letter"), ("easel", "Easel")])
        #expect(try paths.mapValues { try Data(contentsOf: root.appendingPathComponent($0)) } == images)
        try await Fixture.run("prepare_production_assets", args: ["assets": ["letter", "easel"].map { name in
            ["path": paths[name] ?? "", "modality": "image", "entity_id": name, "view_id": "front",
             "allowed_use_ids": [CoreReferenceSemanticJobIDV1.referenceAnchor]] as [String: Any]
        }], in: context)
        let snapshot = try PipelineShotPlanningPromotionStore.readSnapshot(dataRoot: root)
        for shot in snapshot.draft.shots {
            for obligation in shot.obligations {
                #expect(snapshot.eligibleAssets(shotID: shot.shotID, obligationID: obligation.id).map(\.path) == [paths[obligation.id] ?? ""])
            }
        }
        #expect(await approvalError("bible", context) == nil)
        #expect(editor.generationLog.spendEvents.isEmpty)
    }
}
