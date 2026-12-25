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

private let otherNames: [(String, String, StoryNameMatcher.Kind, Bool)] = [
    ("main_street", "Main Street", .location, true),
    ("Main Street", "Side Street", .location, false),
    ("Main Street", "Main Street Saloon", .location, false),
    ("Letter", "Sealed letter", .object, true),
    ("Red hat", "Blue hat", .object, false),
    ("Bank of England", "Bank of America", .location, false),
    ("Easel with a blank canvas", "Easel", .object, true),
    ("street_lamp", "Streetlamp", .object, true),
    ("The painter's easel", "Easel", .object, true),
    ("Cleo", "Cleo Marsh", .character, true),
    ("Cleo", "Cleo's brother", .character, false),
    ("Street musician", "Street vendor", .character, false),
]

/// A picture on the fox painting, the approved text about it, and whether the user has to decide.
private let paintedPictures: [(String, String, Bool)] = [
    ("One fox seen from behind, looking at the sea", foxPainting, false),
    ("One fox seen from behind, its face not visible, looking at the sea", foxPainting, false),
    ("A single fox, visible from behind, sitting", foxPainting, false),
    ("A fox looking at the sea, without any text", foxPainting, false),
    ("A crab at the sea", foxPainting, true),
    ("The fox and a boat", foxPainting, true),
    ("Two foxes seen from behind", foxPainting, true),
    ("The fox seen from the front", foxPainting, true),
    ("The fox running at the sea", foxPainting, true),
    ("The fox sitting at the sea", "The painting shows the fox running along the sea.", true),
]

/// A picture the user approved, and one with the same words that they never saw.
private let oppositePictures: [(String, String)] = [
    ("A fox seen from behind", "A fox from the front"),
    ("A fox behind a tree", "A fox in front of a tree"),
    ("A fox from behind and a cat from the front", "A fox from the front and a cat from behind"),
    ("A moon, no ship", "A moon and a ship"),
]

/// A picture, the approved text that says something ahead of the subject, and whether the user has to decide.
private let describedAhead: [(String, String, Bool)] = [
    ("A sitting fox", "The painting shows a running fox.", true),
    ("Ein sitzender Fuchs", "Das Gemälde zeigt einen rennenden Fuchs.", true),
    ("A sitting fox", "A small running red fox crosses the picture.", true),
    ("A sitting fox", "Cleo is sitting at the easel. The painting shows a running fox.", true),
    ("A standing fox", "The painting shows a seated fox.", true),
    ("A fox from the front", "Show the painting from the front. The painting shows the rear view of a fox.", true),
    ("A running fox", "The painting shows a running fox.", false),
    ("A sitting fox", "The painting shows a seated fox.", false),
    ("A sitting fox", "Cleo is running past the fox painting.", false),
    ("A sitting fox", "Cleo, riding a horse, passes the fox.", false),
]
private let foxPainting = "Show the finished painting from the front. The painting shows the fox from behind, looking at the sea."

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

    @Test(arguments: otherNames) func anotherNameMaySayMoreButNothingDifferent(left: String, right: String, kind: StoryNameMatcher.Kind, isSame: Bool) {
        #expect(StoryNameMatcher.isSame(left, right, kind: kind) == isSame)
        #expect(StoryNameMatcher.isSame(right, left, kind: kind) == isSame)
    }

    // MARK: - One request against the approved facts

    private func obligation(_ id: String, _ kind: Obligation.Kind, _ subject: String, _ requirement: String = "Show it.") -> Obligation {
        .init(id: id, kind: kind, subject: subject, requirement: requirement, required: true)
    }

    private func check(_ obligations: [Obligation], story: String, shown: [Row] = [], planned: [Row] = [],
                       decisions: [StoryEvidenceV1.Decision] = []) -> StoryImageRequestCheck {
        let shot = ShotPlanningDraftV1.ShotIntent(shotID: "shot-1", sourceMode: .generated,
            camera: .init(framing: .init(scale: "wide", composition: "centered", cameraView: "eye level"), movement: .static), obligations: obligations)
        let context = StoryContext(projectID: "demo",
            draft: .init(header: .init(projectID: "demo", revision: 1, origin: .agentProposal, inputs: []), storyboardRevision: 1, shots: [shot]),
            draftReference: .init(id: "shot-planning", role: "core.shot-planning", path: ShotPlanningDraftV1.versionPath(1), sha256: "draft"),
            passages: [.init(text: story, source: .init(kind: .storyboardMoment, id: "moment-1", shotID: "shot-1"))],
            appearances: shown.map { (shotID: "shot-1", targetID: "moment-1", item: $0) }, planned: planned, confirmed: [])
        return .init(context: context, decisions: decisions, designPaths: ["production_design/refs/look.png"], skipped: ["shot-1:skipped"])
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
        try outcome(check, args).questions.isEmpty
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
            extra: ["referenceProjectPaths": ["production_design/refs/look.png"]])))

        // The story text names none of these; the approved continuity row shows them.
        let torn = Row(kind: .prop, entityID: "letter", stateID: "letter_torn")
        let shown = check([obligation("continuity.band", .characterIdentity, "band"), obligation("continuity.letter_torn", .stateVariant, "letter_torn")],
            story: "The evening goes on.", shown: [.init(kind: .ensemble, entityID: "band"), torn], planned: [torn])
        #expect(try passes(shown, request("continuity.band", "ensemble", "Band", view: "front", expected: "The band from the front.")))
        #expect(try passes(shown, request("continuity.letter_torn", "prop", "Letter torn", view: "front", expected: "The torn letter from the front.",
            extra: ["stateID": "letter_torn"])))
    }

    @Test func aReferenceImageStatesTheLockedDecisionsOfItsSubjectAndItsState() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-subjects-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let lock = ["decision": Attribute(tag: "decided", locked: true)]
        try YAMLArtifactStore(dataRoot: root).save(Ledger(objects: ["prop:sealed_letter": lock, "prop:letter_open": lock,
            "prop:easel": lock, "location:sealed_letter_office": lock]), to: PipelineLayout.ledgerFile)
        let named = obligation("letter", .prop, "Sealed letter")
        let opened = obligation("state", .stateVariant, "letter_open")
        let context = check([named, opened], story: "Cleo reads the letter.", planned: [
            Row(kind: .prop, entityID: "sealed_letter", stateID: "letter_open")]).context
        #expect(try context.ledgerSubjects(of: named, dataRoot: root).map(\.propRefs) == [["sealed_letter"]])
        #expect(try context.ledgerSubjects(of: opened, dataRoot: root).map(\.propRefs) == [["sealed_letter"], ["letter_open"]])
        #expect(try context.ledgerSubjects(of: obligation("look", .look, "Easel"), dataRoot: root).isEmpty)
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
        #expect(refusal(plan, request(nil, "look", "Look", view: "any", expected: "A look.", extra: ["referenceProjectPaths": ["other.png"]])).contains("approved Production Design"))
        #expect(refusal(plan, ["prompt": "Unsent.", "shotId": "none"]).contains("expected:"))
        let back = check([obligation("letter", .prop, "Letter", "Back view only.")], story: "She reads the letter.")
        #expect(refusal(back, request("letter", "prop", "Letter", view: "front", expected: letter)).contains("asks for another view"))
        let lit = check([obligation("letter", .prop, "Letter", "Show the letter lit from above.")], story: "She reads the letter.")
        #expect(try passes(lit, request("letter", "prop", "Letter", view: "front", expected: letter)))
    }

    @Test func anotherNameUnderAnObligationIsDecidedOnce() throws {
        let plan = [obligation("letter", .prop, "Letter")], story = "She reads the letter."
        let hat = request("letter", "prop", "Hat", view: "front", expected: "A hat from the front.")
        let asked = try outcome(check(plan, story: story), hat).questions
        #expect(asked.map(\.topic) == [.name])
        func answered(_ answer: String) throws -> StoryImageRequestCheck {
            check(plan, story: story, decisions: try StoryDecisionPlan(context: check(plan, story: story).context, phase: "bible", questions: asked)
                .decisions(from: ["story-0": [answer]]))
        }
        #expect(try passes(answered("keep"), hat))
        #expect(try refusal(answered("leaveOut"), hat).contains("is not \"Letter\""))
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

    @Test(arguments: paintedPictures) func onlyNewPictureContentIsDecided(depicts: String, requirement: String, isAsked: Bool) throws {
        let plan = check([obligation("painting", .prop, "Fox painting", requirement)], story: "The attic is quiet.")
        let args = request("painting", "prop", "Fox painting", view: "front", expected: "Fox painting from the front: \(depicts).", extra: ["depicts": depicts])
        #expect(try outcome(plan, args).questions.map(\.topic) == (isAsked ? [.picture] : []))
    }

    @Test(arguments: describedAhead) func whatIsSaidAheadOfTheSubjectCounts(depicts: String, requirement: String, isAsked: Bool) throws {
        try onlyNewPictureContentIsDecided(depicts: depicts, requirement: requirement, isAsked: isAsked)
    }

    private func easelPicture(_ depicts: String) -> [String: Any] {
        request("easel", "prop", "Easel", view: "front", expected: "An easel from the front, on it: \(depicts).", extra: ["depicts": depicts])
    }

    /// The question about a picture on the easel, and the check after the user approved it, for a story that may have changed since.
    private func approving(_ depicts: String, story: String = "The easel stands ready.") throws
        -> (question: StoryDecisionPlan.Question, check: StoryImageRequestCheck) {
        let plan = [obligation("easel", .prop, "Easel", "Show easel")]
        let open = check(plan, story: "The easel stands ready.")
        let question = try #require(try outcome(open, easelPicture(depicts)).questions.first)
        let decisions = try StoryDecisionPlan(context: open.context, phase: "bible", questions: [question]).decisions(from: ["story-0": ["keep"]])
        return (question, check(plan, story: story, decisions: decisions))
    }

    @Test(arguments: oppositePictures) func anApprovedPictureCoversNoOther(approved: String, other: String) throws {
        let answered = try approving(approved)
        #expect(try passes(answered.check, easelPicture(approved)))
        #expect(try outcome(answered.check, easelPicture(other)).questions.count == 1)
        #expect(try !answered.question.isSame(as: approving(other).question))
    }

    @Test func anApprovedPictureIsNotAskedAboutAgainWithoutItsView() throws {
        #expect(try passes(approving("A fox seen from behind").check, easelPicture("One fox")))
        #expect(try passes(approving("One fox").check, easelPicture("A fox seen from behind")))
        #expect(try outcome(approving("One fox", story: "The easel shows a fox seen from behind.").check,
            easelPicture("A fox from the front")).questions.count == 1)
    }

    @Test func aQuoteCountsOnlyWordForWord() throws {
        let plan = check([obligation("easel", .prop, "Easel")], story: "Die Malerin stellt die Staffelei ans Fenster.")
        #expect(plan.context.open.map(\.subject) == ["Easel"])
        let story = StoryEvidenceQuestions(context: plan.context, decisions: [], userTexts: ["Please add an easel."])
        func question(_ quote: String?) throws -> StoryDecisionPlan.Question? {
            try story.questions(claims: [.init(shotID: "shot-1", obligationID: "easel", quote: quote)]).first
        }
        #expect(throws: ToolError.self) { try question("stellt eine Staffelei ans Fenster") }
        #expect(throws: ToolError.self) { try question("Die Maler") }
        #expect(throws: ToolError.self) { try story.questions(claims: []) }
        #expect(try question("stellt die Staffelei ans Fenster")?.quote?.source.id == "moment-1")
        #expect(try question("add an easel")?.quote?.source.kind == .chat)
        #expect(try question(nil)?.quote == nil)
    }

    // MARK: - The tools in a production

    /// Cleo, the sealed letter and Main Street are in the story; the easel is there in another language, the gramophone is not.
    private func planned(agentService: AgentService? = nil) async throws -> Fixture.Context {
        let context = try await Fixture.makeScript(agentService: agentService)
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

    private func makeExecutor(_ editor: EditorViewModel, model: String = "fal-ai/nano-banana-2") -> ToolExecutor {
        let catalog = ModelCatalog()
        let entries = FalModelRegistry.liveEntries(availableModelIds: [model]).filter { $0.kind == .image }
        catalog.load(entries: entries)
        catalog.applyDiscovered(entries, for: .fal)
        editor.generationBatchCoordinator.modelCatalog = catalog
        editor.generationBatchCoordinator.providerActivation = { ProviderActivation(active: [.init(provider: .fal, transport: .api)]) }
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
        let text = try await context.executor.applyStoryDecision(plan, selections: selections, editor: context.editor)
        context.editor.agentService.abandonDialog()
        await context.editor.refreshEngineState()
        return text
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

    /// The user kept the easel and the gramophone, and Shot Planning is approved.
    private func approved(agentService: AgentService? = nil) async throws -> Fixture.Context {
        let context = try await planned(agentService: agentService)
        var ready = false
        defer { if !ready { context.document.close() } }
        try await Fixture.keepUnnamedSubjects(in: context)
        try await Fixture.approve("shot_planning", in: context)
        ready = true
        return context
    }

    @Test func everyProductionDesignImageNamesItsLook() async throws {
        let context = try await Fixture.makeScript(presentation: .editorSession, beforeDesignStart: { context in
            let executor = makeExecutor(context.editor)
            var image: [String: Any] = ["prompt": "Unsent.", "shotId": "none", "expected": "A wet street under lamps."]
            for (tool, args) in [("generate_image", image), ("prepare_generation_batch", batch([image]))] {
                let result = await executor.execute(name: tool, args: args)
                #expect(result.isError && ToolHarness.textOf(result).contains("look: name the look"), "\(tool): \(ToolHarness.textOf(result))")
            }
            image["look"] = "Night street light"
            guard case .ready(let records) = try await executor.checkStoryRequests([image], editor: context.editor, origin: .direct) else {
                Issue.record("A named look was not accepted."); return
            }
            #expect(records == [StoryImageRequestV1(expected: "A wet street under lamps.", look: "Night street light")])
        }, stopBeforeTreatment: true)
        context.document.close()
    }

    @Test func aRejectedLookDoesNotBlockTheNextImageOfProductionDesign() async throws {
        let model = "fal-ai/nano-banana-2/edit", finding = "does not match: The light is wrong."
        let context = try await Fixture.makeScript(presentation: .editorSession, beforeDesignApproval: { context in
            let editor = context.editor, root = context.dataRoot, executor = makeExecutor(editor, model: model)
            let project = try YAMLArtifactStore(dataRoot: root).load(ProjectMeta.self, at: PipelineLayout.projectFile).project
            // A staged look the draft does not bind, looked at and rejected.
            let staged = "production_design/refs/night.png", url = root.appendingPathComponent(staged)
            try OwnerFlowData.distinctImage(from: Fixture.imageBytes(index: 1)).write(to: url)
            let sha256 = try FileDigest.sha256(of: url)
            var made = GenerationInput(prompt: "A wet street.", model: model, duration: 0, aspectRatio: "16:9")
            made.generationPackageID = "package-night"
            try StoryEvidenceStore.save(.init(expected: "A wet street under lamps.", look: "Night street light"), id: "package-night", dataRoot: root)
            let rejected = MediaAsset(id: "night", url: url, type: .image, name: "Night", generationInput: made)
            editor.mediaAssets.append(rejected)
            let log = editor.generationLog, proof = root.appendingPathComponent(PipelineLayout.assetProofFile(scope: "production_design"))
            editor.recordFixtureRun(of: rejected)
            // The proof belongs to the written design, so approving it needs the files write_production_design recorded.
            defer {
                editor.mediaAssets.removeAll { $0.id == rejected.id }
                editor.generationLog = log
                try? FileManager.default.removeItem(at: proof)
            }
            try JSONArtifactStore(dataRoot: root).save(PipelineAssetProof(project: project, scope: "production_design", entries: [
                staged: PipelineAssetProofEntry(path: staged, sha256: sha256, providerPrompt: "A wet street.", generationModel: model,
                    sourceMediaId: rejected.id)]), to: PipelineLayout.assetProofFile(scope: "production_design"))
            var document = try ImageVerdictDocument.load(dataRoot: root)
            try document.record(ImageVerdictFixture.verdict(media: rejected.id, sha256: sha256,
                subject: .init(kind: .look, entityID: "Night street light", name: "Night street light"), mismatch: "The light is wrong."))
            try document.save(dataRoot: root)

            @MainActor func compile(_ references: [String: Any]) async -> ToolResult {
                var args = references
                args["intent"] = "A wet street under lamps at night."
                args["shotId"] = "none"
                args["model"] = model
                return await executor.execute(name: "compile_prompt", args: args)
            }
            @MainActor func compiled(_ result: ToolResult) throws -> (prompt: String, token: String, references: [String]) {
                try #require(!result.isError, "\(ToolHarness.textOf(result))")
                let value = try #require(try JSONSerialization.jsonObject(with: Data(ToolHarness.textOf(result).utf8)) as? [String: Any])
                let prompt = try #require(value["compiledPrompt"] as? String), token = try #require(value["compileToken"] as? String)
                let binding = try #require(PromptCompiler.rememberedBinding(token: token, text: prompt, modelId: model))
                return (prompt, token, binding.requestInputs?.references.map(\.id) ?? [])
            }
            // Without a named reference the draft's own one goes along, not every staged file.
            let unnamed = try compiled(await compile([:]))
            #expect(unnamed.references == ["pipeline-reference:production_design/refs/lighting.png"])
            let broken = "production_design/refs/broken.jpg"
            try Data([0]).write(to: root.appendingPathComponent(broken))
            let unreadable = await compile(["referenceProjectPaths": [broken]])
            #expect(unreadable.isError && ToolHarness.textOf(unreadable).contains(broken), "\(ToolHarness.textOf(unreadable))")
            try FileManager.default.removeItem(at: root.appendingPathComponent(broken))

            // The rejected look itself is sent only by the repeat that corrects it, whatever that is called. compile_prompt cannot know
            // whether the request will be that repeat, so the request without the check is refused.
            let media: [String: Any] = ["referenceMediaRefs": [rejected.id]]
            let files: [String: Any] = ["referenceProjectPaths": [staged, "production_design/refs/lighting.png"]]
            let edit = try compiled(await compile(media)), named = try compiled(await compile(files))
            #expect(edit.references == [rejected.id])
            #expect(Set(named.references) == ["pipeline-reference:" + staged, "pipeline-reference:production_design/refs/lighting.png"])
            for (order, sent, isChecked) in [(named, files, false), (edit, media, false), (edit, media, true)] {
                var args: [String: Any] = ["prompt": order.prompt, "compileToken": order.token,
                    "shotId": "none", "model": model, "aspectRatio": "16:9", "numImages": 1, "expected": "A wet street under lamps.",
                    "look": "Night street light, fourth try"]
                args.merge(sent) { $1 }
                if isChecked {
                    args["retake"] = ["media": rejected.id, "cause": "wording", "finding": "The light is wrong.", "change": "Warmer light"]
                }
                let result = await executor.execute(name: "generate_image", args: args)
                #expect(ToolHarness.textOf(result).contains(finding) != isChecked, "\(ToolHarness.textOf(result))")
                if editor.agentService.pendingSpendApproval != nil { editor.agentService.declineSpend() }
            }
        }, stopBeforeTreatment: true)
        context.document.close()
    }

    @Test func noImageIsSubmittedForWhatIsNotInTheFilmEvenUnderAPhaseApproval() async throws {
        let context = try await approved()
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

        var easel = request("easel", "prop", "Music stand", view: "front", expected: "A blank music stand from the front.", extra: ["depicts": "blank"])
        easel["referenceShotID"] = shots[1]
        var plan: StoryDecisionPlan?
        for (tool, args) in [("generate_image", easel), ("prepare_generation_batch", batch([easel]))] {
            let result = await executor.execute(name: tool, args: args)
            #expect(result.turnDisposition == .suspendTurn, "\(tool): \(ToolHarness.textOf(result))")
            plan = service.pendingDialog?.storyDecision
            #expect(plan?.questions.map(\.topic) == [.name])
            #expect(nothingIsWaiting())
            service.abandonDialog()
        }

        // One answer; the question does not come back and the approved work is untouched.
        _ = try await decide(#require(plan), keeping: ["Easel"], in: context)
        guard case .ready(let records) = try await executor.checkStoryRequests([easel], editor: editor, origin: .direct) else {
            Issue.record("The decided name was asked about again."); return
        }
        #expect(records.first??.obligationID == "easel")
        #expect(try files.map { try Data(contentsOf: context.dataRoot.appendingPathComponent($0)) } == before)
    }

    @Test func theUsersAnswerInTheAgentsDialogDecidesThePicture() async throws {
        let service = AgentService(refreshBackendStatusOnInit: false, runtimeReadinessOverride: { .upstream("No agent in this test.") })
        let context = try await approved(agentService: service)
        defer { context.document.close() }
        let editor = context.editor, executor = makeExecutor(editor)
        let story = try StoryContext.load(dataRoot: context.dataRoot), shot = story.draft.shots[1].shotID

        func isAsked(_ depicts: String) async throws -> Bool {
            var easel = request("easel", "prop", "Easel", view: "front", expected: "An easel from the front, on it: \(depicts).", extra: ["depicts": depicts])
            easel["referenceShotID"] = shot
            defer { service.abandonDialog() }
            guard case .asked = try await executor.checkStoryRequests([easel], editor: editor, origin: .direct) else { return false }
            return true
        }
        func present(obligationID: String = "easel") async -> ToolResult {
            let section: [String: Any] = ["id": "picture", "label": "What does the picture on the easel show?", "type": "choices",
                "allowsCustom": true, "referenceShotID": shot, "obligationID": obligationID,
                "options": [["id": "fox", "label": "A fox seen from behind"], ["id": "moon", "label": "A red moon over the sea"]]]
            return await executor.execute(name: "show_dialog", args: ["title": "Choose the easel picture", "sections": [section]])
        }
        func answer(chosen: Set<String> = [], written: String? = nil) async throws {
            let shown = await present()
            #expect(shown.turnDisposition == .suspendTurn, "\(ToolHarness.textOf(shown))")
            service.submitDialog(try #require(service.pendingDialog), result: .init(selectedLabels: [:], toggles: [:], direction: "",
                customValues: written.map { ["picture": $0] } ?? [:], selectedOptionIDs: chosen.isEmpty ? [:] : ["picture": chosen]))
            try await savedInTheBackground(service)
            #expect(service.dialogSubmissionError == nil)
            #expect(service.pendingDialog == nil)
        }

        #expect(await present(obligationID: "hat").isError)
        // A question the user has not answered decides nothing.
        _ = await present()
        service.abandonDialog()
        #expect(try await isAsked("A red moon over the sea"))

        try await answer(written: "A red moon over the sea, but no ship")
        #expect(try await !isAsked("A red moon over the sea, without any text"))
        #expect(try await isAsked("A ship on the sea"))

        // The next answer about the same picture replaces the first one.
        try await answer(chosen: ["fox"])
        #expect(try await !isAsked("One fox seen from behind, its face not visible"))
        #expect(try await isAsked("One fox seen from the front"))
        #expect(try await isAsked("A red moon over the sea"))
        let decisions = try StoryEvidenceStore.load(projectID: story.projectID, dataRoot: context.dataRoot)?.decisions ?? []
        #expect(decisions.filter { $0.topic == .picture }.map(\.value) == ["A fox seen from behind"])
    }

    /// The app stays usable while the story is read and the answer is saved.
    private func savedInTheBackground(_ service: AgentService) async throws {
        #expect(service.submittingDialogID != nil)
        let deadline = ContinuousClock.now + .seconds(30)
        while service.submittingDialogID != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(service.submittingDialogID == nil)
    }

    @Test func theAnswerToTheHostsQuestionIsSavedInTheBackground() async throws {
        let service = AgentService(refreshBackendStatusOnInit: false, runtimeReadinessOverride: { .upstream("No agent in this test.") })
        let context = try await approved(agentService: service)
        defer { context.document.close() }
        let editor = context.editor, executor = makeExecutor(editor)
        var easel = easelPicture("A fox seen from behind")
        easel["referenceShotID"] = try StoryContext.load(dataRoot: context.dataRoot).draft.shots[1].shotID
        _ = try await executor.checkStoryRequests([easel], editor: editor, origin: .direct)
        service.submitDialog(try #require(service.pendingDialog), result: .init(selectedLabels: [:], toggles: [:], direction: "",
            selectedOptionIDs: ["story-0": ["keep"]]))
        try await savedInTheBackground(service)
        #expect(service.dialogSubmissionError == nil)
        #expect(service.pendingDialog == nil)
        guard case .ready = try await executor.checkStoryRequests([easel], editor: editor, origin: .direct) else {
            Issue.record("The answer was not saved."); return
        }
    }

    @Test func anAnswerIsNotSavedForAPlanThatChangedMeanwhile() async throws {
        let context = try await planned()
        defer { context.document.close() }
        let earlier = try StoryContext.load(dataRoot: context.dataRoot)
        try await writeDraft(removing: ["Gramophone"], origin: "agentRevision", in: context)
        let access = try PipelinePlanningWriteAccess(dataRoot: context.dataRoot,
            declaration: context.executor.mutationPackDeclaration(context.editor, dataRoot: context.dataRoot), phase: "shot_planning")
        let saved = try StoryEvidenceStore.load(projectID: earlier.projectID, dataRoot: context.dataRoot)
        #expect(throws: StoryPlanChanged.self) { try StoryEvidenceStore.record(earlier, access: access) }
        #expect(try StoryEvidenceStore.load(projectID: earlier.projectID, dataRoot: context.dataRoot) == saved)
    }

    @Test func aBatchKeepsItsExpectedLineBesideItAndAnOutdatedRequestIsNotSent() async throws {
        let context = try await approved()
        defer { context.document.close() }
        let editor = context.editor, executor = makeExecutor(editor), root = context.dataRoot
        let shot = try #require(try StoryContext.load(dataRoot: root).draft.shots.first?.shotID)
        let model = "fal-ai/nano-banana-2"
        func compile(_ obligation: [String: Any]) async throws -> [String: Any] {
            var args = obligation
            args["intent"] = "One sealed envelope on a pale surface."
            args["shotId"] = "none"
            args["model"] = model
            let compiled = await executor.execute(name: "compile_prompt", args: args)
            #expect(!compiled.isError, "\(ToolHarness.textOf(compiled))")
            return try #require(try JSONSerialization.jsonObject(with: Data(ToolHarness.textOf(compiled).utf8)) as? [String: Any])
        }
        var letter = request("letter", "prop", "Sealed letter", view: "front", expected: "The sealed letter from the front.",
            extra: ["model": model, "aspectRatio": "16:9", "numImages": 1])
        letter["referenceShotID"] = shot
        let unnamed = try await compile([:])
        letter["prompt"] = try #require(unnamed["compiledPrompt"])
        letter["compileToken"] = try #require(unnamed["compileToken"])
        let unbound = await executor.execute(name: "prepare_generation_batch", args: batch([letter]))
        #expect(unbound.isError && ToolHarness.textOf(unbound).contains("differ from the ones its prompt was compiled with"))
        let value = try await compile(["referenceShotID": shot, "obligationID": "letter"])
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

        // A restored batch is checked with its stored request, and without one nothing is sent.
        _ = try await GenerationBatchStore.approve(pending, editor: editor)
        let restored = try await GenerationController.restoreApprovedBatchItem(.init(batchID: pending.id, itemID: item.id), editor: editor)
        try await StoryImageRequestCheck.requireCurrent(restored, editor: editor)
        try FileManager.default.removeItem(at: root.appendingPathComponent("shot-planning/image-requests/\(item.id).v1.json"))
        await #expect(throws: GateBlocked.self) { try await StoryImageRequestCheck.requireCurrent(restored, editor: editor) }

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

    @Test func aRejectedImageIsSentOnlyToCorrectItForTheSameReference() async throws {
        let context = try await approved()
        defer { context.document.close() }
        let model = "fal-ai/nano-banana-2/edit", finding = "does not match: The seal is broken."
        let editor = context.editor, service = editor.agentService, executor = makeExecutor(editor, model: model), root = context.dataRoot
        let story = try StoryContext.load(dataRoot: root), shots = story.draft.shots.map(\.shotID)
        let home = try #require(editor.workingRoot), folder = home.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // The first front view of the letter was generated, looked at and rejected.
        func addResult(_ id: String, minute: Double, bytes: Data) throws -> MediaAsset {
            let url = folder.appendingPathComponent(id + ".png")
            try bytes.write(to: url)
            var made = GenerationInput(prompt: "A sealed letter.", model: model, duration: 0, aspectRatio: "16:9")
            made.generationPackageID = "package-" + id
            try StoryEvidenceStore.save(.init(expected: "The sealed letter from the front.", referenceShotID: shots[0], obligationID: "letter",
                subject: "Sealed letter", name: "Sealed letter", kind: "prop", view: "front"), id: "package-" + id, dataRoot: root)
            let asset = MediaAsset(id: id, url: url, type: .image, name: "Letter", generationInput: made)
            editor.mediaAssets.append(asset)
            editor.recordFixtureRun(of: asset, minute: minute)
            return asset
        }
        let bytes = try OwnerFlowData.distinctImage(from: Fixture.imageBytes(index: 0)), sha256 = FileDigest.sha256(of: bytes)
        let rejected = try addResult("letter-one", minute: 1, bytes: bytes)
        try JSONArtifactStore(dataRoot: root).save(PipelineAssetProof(project: story.projectID, scope: "bible", entries: [
            "bible/letter-one.png": PipelineAssetProofEntry(path: "bible/letter-one.png", sha256: sha256, providerPrompt: "A sealed letter.",
                generationModel: model, sourceMediaId: rejected.id)]), to: PipelineLayout.assetProofFile(scope: "bible"))
        let subject = ImageVerdictV1.Subject(kind: .prop, entityID: "letter", name: "Sealed letter", view: "front")
        let serving = try #require(try ImageVerdictReview.load(dataRoot: root).obligations(for: subject).first)
        var document = try ImageVerdictDocument.load(dataRoot: root)
        try document.record(ImageVerdictFixture.verdict(media: rejected.id, sha256: sha256, subject: subject, serving: serving, mismatch: "The seal is broken."))
        try document.save(dataRoot: root)

        func compile(shotID: String, obligationID: String) async -> ToolResult {
            await executor.execute(name: "compile_prompt", args: ["intent": "One envelope with an intact wax seal on a pale surface.",
                "shotId": "none", "model": model, "referenceMediaRefs": [rejected.id], "referenceShotID": shotID, "obligationID": obligationID])
        }
        let foreign = await compile(shotID: shots[1], obligationID: "easel")
        #expect(foreign.isError && ToolHarness.textOf(foreign).contains(finding), "\(ToolHarness.textOf(foreign))")
        let compiled = await compile(shotID: shots[0], obligationID: "letter")
        #expect(!compiled.isError, "\(ToolHarness.textOf(compiled))")
        let value = try #require(try JSONSerialization.jsonObject(with: Data(ToolHarness.textOf(compiled).utf8)) as? [String: Any])
        let prompt = try #require(value["compiledPrompt"] as? String), token = try #require(value["compileToken"] as? String)
        func order(checked: Bool) -> [String: Any] {
            var extra: [String: Any] = ["model": model, "aspectRatio": "16:9", "numImages": 1, "referenceMediaRefs": [rejected.id],
                "prompt": prompt, "compileToken": token, "referenceShotID": shots[0]]
            if checked {
                extra["retake"] = ["media": rejected.id, "cause": "wording", "finding": "The seal is broken.", "change": "Intact seal"]
            }
            return request("letter", "prop", "Sealed letter", view: "front", expected: "The sealed letter from the front.", extra: extra)
        }

        // Without the check, the image is a reference like any other.
        let unchecked = order(checked: false), edit = order(checked: true)
        for (tool, args) in [("generate_image", unchecked), ("prepare_generation_batch", batch([unchecked]))] {
            let result = await executor.execute(name: tool, args: args)
            #expect(result.isError && ToolHarness.textOf(result).contains(finding), "\(tool): \(ToolHarness.textOf(result))")
            #expect(service.pendingSpendApproval == nil && editor.generationBatchCoordinator.pending == nil)
        }
        let single = await executor.execute(name: "generate_image", args: edit)
        #expect(single.turnDisposition == .suspendTurn, "\(ToolHarness.textOf(single))")
        #expect(service.pendingSpendApproval != nil)
        service.declineSpend()
        let prepared = await executor.execute(name: "prepare_generation_batch", args: batch([edit]))
        #expect(!prepared.isError, "\(ToolHarness.textOf(prepared))")
        let pending = try #require(editor.generationBatchCoordinator.pending), item = try #require(pending.payload.items.first)
        editor.generationBatchCoordinator.decline(editor: editor)

        // Both ways repeat the check right before the request is sent.
        _ = try await GenerationBatchStore.approve(pending, editor: editor)
        let restored = try await GenerationController.restoreApprovedBatchItem(.init(batchID: pending.id, itemID: item.id), editor: editor)
        guard case .ready(let records) = try await executor.checkStoryRequests([edit], editor: editor, origin: .direct),
              let record = records.first ?? nil else { Issue.record("The edit was asked about."); return }
        let retake = try #require(item.package.payload.generationInput.retake)
        let direct = try await GenerationController.prepare(.init(modality: .image, modelId: model, intent: "", aspectRatio: "16:9",
            placement: .mediaLibrary(folderId: nil), origin: .agentTool,
            target: .init(modelId: model, provider: .fal, endpoint: model, binding: nil), submission: .image { text in
                var input = GenerationInput(prompt: text, model: model, duration: 0, aspectRatio: "16:9")
                input.retake = retake
                return ImageGenerationSubmission(genInput: input, references: [rejected], name: "Letter", numImages: 1, folderId: nil, buildParams: {
                    .image(.init(prompt: text, aspectRatio: "16:9", resolution: nil, quality: nil, imageURLs: $0, numImages: 1))
                })
            }), editor: editor, storyRequest: record).get()
        _ = try await GenerationController.prepareReviewPackage(direct, editor: editor, quoteLoader: { _, _ in GenerationPackageFixture.money() })
        for generation in [restored, direct] { try await StoryImageRequestCheck.requireCurrent(generation, editor: editor) }

        // A newer result of the same view takes the rejected image's place.
        _ = try addResult("letter-two", minute: 2, bytes: Fixture.imageBytes(index: 1))
        for generation in [restored, direct] {
            do {
                try await StoryImageRequestCheck.requireCurrent(generation, editor: editor)
                Issue.record("An older rejected image was sent.")
            } catch { #expect(error.localizedDescription.contains(finding)) }
        }
        #expect(Set(editor.generationLog.spendEvents.map(\.transactionId)) == ["run-letter-one", "run-letter-two"])
    }
}
