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
    ("信", .object, "桌上有一封 信。"),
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

private let reasonsForNoLettering: [(String, ContinuityRowV1.Kind, StoryEvidenceV2.Content.BlankReason, String, Bool)] = [
    ("Desert", .location, .nothingToRead, "Only sand and sky.", true),
    ("Living room", .location, .nothingToRead, "A plain family room.", true),
    ("Desert", .location, .nothingToRead, "", false),
    ("Saloon", .location, .nothingToRead, "Nobody has to read it.", false),
    ("Main Street", .location, .nothingToRead, "Nobody has to read it.", false),
    ("Main Street", .location, .notVisible, "Only the ground is ever in view.", true),
    ("Newspaper", .prop, .nothingToRead, "Nobody has to read it.", false),
    ("Signpost", .prop, .nothingToRead, "Nobody has to read it.", false),
    ("Signpost", .prop, .notVisible, "Nobody has to read it.", false),
    ("Main Street", .location, .saidSo, "Die Malerin stellt die Staffelei ans Fenster.", false),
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

    @Test(arguments: otherNames) func anotherNameMaySayMoreButNothingDifferent(left: String, right: String, kind: StoryNameMatcher.Kind, isSame: Bool) {
        #expect(StoryNameMatcher.isSame(left, right, kind: kind) == isSame)
        #expect(StoryNameMatcher.isSame(right, left, kind: kind) == isSame)
    }

    // MARK: - One request against the approved facts

    private func obligation(_ id: String, _ kind: Obligation.Kind, _ subject: String, _ requirement: String = "Show it.") -> Obligation {
        .init(id: id, kind: kind, subject: subject, requirement: requirement, required: true)
    }

    private func intent(_ obligations: [Obligation]) -> ShotPlanningDraftV1.ShotIntent {
        .init(shotID: "shot-1", sourceMode: .generated, camera: .init(framing: .init(scale: "wide", composition: "centered",
            cameraView: "eye level"), movement: .static), obligations: obligations)
    }

    private func content(_ entityID: String, _ shows: String, _ source: StoryEvidenceV2.Content.Source = .agent,
                         after: [UUID]? = nil) -> StoryEvidenceV2.Content {
        .init(entityID: entityID, shows: shows, source: source, answeredAfter: after)
    }

    private func check(_ obligations: [Obligation], shown: [Row] = [], names: [StoryEvidenceV2.Name] = [],
                       contents: [StoryEvidenceV2.Content] = []) -> StoryImageRequestCheck {
        .init(context: .init(draft: .init(header: .init(projectID: "demo", revision: 1, origin: .agentProposal, inputs: []),
            storyboardRevision: 1, shots: [intent(obligations)]), items: shown, evidence: .init(projectID: "demo", names: names, contents: contents)),
            designPaths: ["production_design/refs/look.png"], skipped: ["shot-1:skipped"])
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

    private func record(_ check: StoryImageRequestCheck, _ args: [String: Any]) throws -> StoryImageRequestV1 { try check.resolve(.parse(args)) }

    private func refusal(_ check: StoryImageRequestCheck, _ args: [String: Any]) -> String {
        do { _ = try record(check, args); return "accepted" }
        catch let error as ToolError { return error.message }
        catch { return "\(error)" }
    }

    @Test func plannedContinuityAndLookRequestsPass() throws {
        let named = check([obligation("cleo", .characterIdentity, "Cleo"), obligation("street", .locationAppearance, "Main Street"),
            obligation("canvas", .prop, "Canvas"), obligation("look", .look, "Hard side light")],
            contents: [content("Canvas", "blank"), try settled(.init(entityID: "Main Street", lettering: Self.signs), kind: .location)])
        _ = try record(named, request("cleo", "character", "Cleo", view: "back", expected: "Cleo from the back, with light from behind."))
        _ = try record(named, request("street", "location", "Main Street", view: "top", expected: "Main Street photographed from above."))
        for view in ["wide", "crop of the porch", "panorama"] {
            #expect(refusal(named, request("street", "location", "Main Street", view: view, expected: "Main Street, \(view).")) == "accepted", "\(view)")
        }
        #expect(try record(named, request("canvas", "prop", "Canvas", view: "front", expected: "A blank canvas from the front.")).depicts == "blank")
        _ = try record(named, request("look", "look", "Hard side light", view: "any", expected: "Hard side light on a pale wall."))
        _ = try record(named, request(nil, "look", "Look", view: "any", expected: "The approved light.",
            extra: ["referenceProjectPaths": ["production_design/refs/look.png"]]))

        let shown = check([obligation("continuity.band", .characterIdentity, "band"), obligation("continuity.letter_torn", .stateVariant, "letter_torn")],
            shown: [.init(kind: .ensemble, entityID: "band"), .init(kind: .prop, entityID: "letter", stateID: "letter_torn")],
            contents: [content("letter", "Three lines of handwriting")])
        _ = try record(shown, request("continuity.band", "ensemble", "Band", view: "front", expected: "The band from the front."))
        #expect(try record(shown, request("continuity.letter_torn", "prop", "Letter torn", view: "front", expected: "The torn letter from the front.",
            extra: ["stateID": "letter_torn"])).depicts == "Three lines of handwriting")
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
        let context = check([named, opened], shown: [.init(kind: .prop, entityID: "sealed_letter", stateID: "letter_open")]).context
        #expect(try context.ledgerSubjects(of: named, dataRoot: root).map(\.propRefs) == [["sealed_letter"]])
        #expect(try context.ledgerSubjects(of: opened, dataRoot: root).map(\.propRefs) == [["sealed_letter"], ["letter_open"]])
        #expect(try context.ledgerSubjects(of: obligation("look", .look, "Easel"), dataRoot: root).isEmpty)
    }

    @Test(arguments: [
        ("Dr. Smith from the front.", true), ("The 2. Etage seen from the U.S. side, 3.5 m high.", true),
        ("A sign that reads “Welcome! Come in.” from the front.", true),
        ("The letter. A hat.", false), ("What a letter! The hat lies beside it.", false), ("Der Brief von vorn. Ein Hut.", false),
        ("Das Tor im 3. Stock, gesehen am 12. März.", true), ("Die Tür zwischen dem 1. und 2. Stock.", true), ("Ein Zimmer mit ca. drei Betten.", true),
        ("Das Tor trägt die Nummer 12. Daneben wartet ein Fuchs.", false), ("Das Tor ist die 12. Daneben wartet ein Fuchs.", false),
        ("The door shows number 7. A fox waits.", false), ("Das Tor von vorn. daneben wartet ein Fuchs.", false),
    ])
    func theExpectedLineIsOneSentence(expected: String, passes: Bool) {
        do {
            _ = try StoryImageRequestInput.parse(["expected": expected])
            #expect(passes, "\(expected)")
        } catch { #expect(!passes && error.localizedDescription.contains("one sentence"), "\(expected)") }
    }

    @Test func aRequestThatFulfilsNoObligationIsRefused() throws {
        let written = [content("letter", "Three lines of handwriting")]
        let plan = check([obligation("letter", .prop, "Letter"), obligation("clay", .geometry, "Main Street"), obligation("skipped", .prop, "Letter")],
            contents: written)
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
        let back = check([obligation("letter", .prop, "Letter", "Back view only.")], contents: written)
        #expect(refusal(back, request("letter", "prop", "Letter", view: "front", expected: letter)).contains("asks for another view"))
        // What the letter shows says nothing about the view the plan asks for.
        let lit = check([obligation("letter", .prop, "Letter", "Show the letter lit from above.\nOn it: A fox seen from behind")], contents: written)
        #expect(refusal(lit, request("letter", "prop", "Letter", view: "front", expected: letter)) == "accepted")
        #expect(refusal(check([obligation("letter", .prop, "Letter")]), request("letter", "prop", "Letter", view: "front", expected: letter))
            .contains("Nothing says what is on \"Letter\""))
    }

    @Test func anotherNameGoesBackToTheAgentWithThePlannedName() throws {
        let plan = check([obligation("easel", .prop, "Easel")],
            names: [.init(entityID: "easel", passage: "Die Malerin stellt die Staffelei ans Fenster.", word: "Staffelei")], contents: [content("Easel", "blank")])
        #expect(refusal(plan, request("easel", "prop", "Music stand", view: "front", expected: "A music stand from the front."))
            .contains("\"Easel\", not \"Music stand\""))
        #expect(refusal(plan, request("easel", "prop", "Staffelei", view: "front", expected: "Die leere Staffelei von vorn.")) == "accepted")
    }

    // MARK: - What the Script proves

    private let script = StoryScript(ScriptV1(header: .init(projectID: "demo", revision: 1, origin: .agentProposal, inputs: []),
        summary: "One quiet gesture.", scenes: [.init(id: "scene", title: "Atelier", adaptation: "A single movement.",
            events: [.init(id: "event", action: "Die Malerin stellt die Staffelei ans Fenster.", treatmentBeatIDs: ["beat"])])]))

    @Test func onlyTheScriptProvesThatAnElementIsInTheFilm() throws {
        let elements = ["easel", "gramophone"].map { StoryElement(Row(kind: .prop, entityID: $0)) }
        func gaps(_ evidence: StoryEvidenceV2, storyboard: Set<String> = []) -> [StoryEvidenceV2.Gap] {
            var evidence = evidence
            evidence.check(.storyboard, elements: elements, script: script, storyboard: storyboard, sha256: "plan", readable: .init())
            return evidence.gaps(.storyboard)
        }
        func naming(_ word: String, in passage: String) throws -> StoryEvidenceV2 {
            var evidence = StoryEvidenceV2(projectID: "demo")
            try evidence.add([.init(entityID: "easel", passage: passage, word: word)], script: script)
            return evidence
        }
        #expect(gaps(.init(projectID: "demo")).map(\.name) == ["Easel", "Gramophone"])
        #expect(throws: ToolError.self) { try naming("Staffelei", in: "stellt eine Staffelei ans Fenster") }
        for word in ["die", "Leinwand", "Staffel"] {
            #expect(throws: ToolError.self, "\(word)") { try naming(word, in: "stellt die Staffelei ans Fenster") }
        }
        let named = try naming("Staffelei", in: "stellt die Staffelei ans Fenster")
        #expect(gaps(named).map(\.reason) == [.notInScript] && gaps(named).map(\.name) == ["Gramophone"])
        let approved = gaps(named, storyboard: ["gramophone"])
        #expect(approved.first?.detail.contains("go back to the Storyboard") == true)
    }

    // MARK: - What is on an object

    @Test func oneObjectShowsTheSameInEveryStateAndShot() throws {
        let torn = Row(kind: .prop, entityID: "letter", stateID: "letter_torn")
        let named = obligation("letter", .prop, "Letter"), state = obligation("state", .stateVariant, "letter_torn")
        let elements = [named, state].compactMap { StoryElement($0, items: [torn]) }
        func settled(_ contents: [StoryEvidenceV2.Content], after earlier: [StoryEvidenceV2.Content] = []) throws -> StoryEvidenceV2 {
            var evidence = StoryEvidenceV2(projectID: "demo", contents: earlier)
            try evidence.settle(contents, elements: elements)
            return evidence
        }
        let handwriting = content("letter", "Three lines of handwriting"), blank = content("letter", "blank", .user)
        #expect(throws: ToolError.self) { try settled([handwriting, content("Letter", "A red seal")]) }
        #expect(throws: ToolError.self) { try settled([content("hat", "A feather")]) }
        let shots = try settled([handwriting]).stating([intent([named, state]), intent([state])], items: [torn])
        #expect(shots.flatMap(\.obligations).map(\.requirement) == Array(repeating: "Show it.\nOn it: Three lines of handwriting", count: 3))
        let changed = try settled([blank], after: [handwriting]).stating(shots, items: [torn])
        #expect(changed.flatMap(\.obligations).map(\.requirement) == Array(repeating: "Show it.\nOn it: blank", count: 3))
        #expect(try settled([handwriting], after: [blank]).contents == [blank])
    }

    // MARK: - Lettering of the scene

    private static let signs: [StoryContentClaim.Lettering] = [.init(text: "SALOON", place: "the sign above the porch"),
        .init(text: "SHERIFF", place: "the sign over the office door")]

    private func settled(_ claim: StoryContentClaim, kind: ContinuityRowV1.Kind, story: String? = nil, script: StoryScript? = nil,
                         after earlier: [StoryEvidenceV2.Content] = []) throws -> StoryEvidenceV2.Content {
        var evidence = StoryEvidenceV2(projectID: "demo", contents: earlier)
        try evidence.settle([StoryUserTexts(story: story, others: []).content(claim)],
            elements: [StoryElement(Row(kind: kind, entityID: claim.entityID))], script: script ?? self.script)
        return try #require(evidence.contents.first)
    }

    @Test func theSignsOfAPlaceReachThePlanThePromptAndTheCheck() throws {
        let street = obligation("street", .locationAppearance, "Main Street")
        let signs = try settled(.init(entityID: "Main Street", lettering: Self.signs), kind: .location)
        let plan = check([street], contents: [signs]), sentences = signs.texts.map(\.sentence)
        let stated = plan.context.evidence.stating([intent([street])], items: [])[0].obligations[0].requirement
        let directive = try #require(signs.directive(name: "Main Street", isPlace: true))
        for sentence in ["the sign above the porch reads \"SALOON\"", "the sign over the office door reads \"SHERIFF\""] {
            #expect(sentences.contains(sentence) && stated.contains(sentence) && directive.contains(sentence), "\(sentence)")
        }
        func ask(_ extra: [String: Any] = [:]) -> [String: Any] {
            request("street", "location", "Main Street", view: "front", expected: "Main Street from the front.", extra: extra)
        }
        let whole = try record(plan, ask())
        #expect(whole.expected.contains("SALOON") && whole.expected.contains("SHERIFF"))
        #expect(throws: ToolError.self) { try plan.requireLettering(whole, in: "Main Street with blank signs. The porch sign reads \"SALOON\".") }
        try plan.requireLettering(whole, in: directive)
        try plan.requireCurrent(whole)

        // A view that does not show a planned sign neither orders nor expects it.
        let part = try record(plan, ask(["hiddenLettering": ["SHERIFF"]]))
        #expect(part.expected.contains("SALOON") && !part.expected.contains("SHERIFF"))
        let partial = try #require(signs.directive(name: "Main Street", isPlace: true, hiding: ["SHERIFF"]))
        #expect(partial.contains("SALOON") && !partial.contains("SHERIFF"))
        #expect(part.depicts?.contains("SALOON") == true && part.depicts?.contains("SHERIFF") == false)
        #expect(try record(plan, ask(["hiddenLettering": ["SALOON", "SHERIFF"]])).depicts == nil)
        try plan.requireLettering(part, in: partial)
        #expect(throws: ToolError.self) { try plan.requireLettering(part, in: directive) }
        #expect(refusal(plan, ask(["hiddenLettering": ["BANK"]])).contains("is no planned text"))
    }

    @Test func aPlaceWithoutItsLetteringIsAskedFor() throws {
        let street = obligation("street", .locationAppearance, "Main Street")
        let elements = [street].compactMap { StoryElement($0, items: []) }
        let word = StoryEvidenceV2.Name(entityID: "Main Street", passage: "She waits on Main Street.", word: "Main Street")
        // Also a plan written before lettering was asked for.
        for contents in [[], [content("Main Street", "A wooden porch")]] {
            var evidence = StoryEvidenceV2(projectID: "demo", names: [word], contents: contents)
            evidence.check(.shotPlanning, elements: elements, script: script, sha256: "plan", readable: .init())
            #expect(evidence.gaps(.shotPlanning).map(\.reason) == [.withoutLettering])
            #expect(refusal(check([street], names: [word], contents: contents),
                request("street", "location", "Main Street", view: "front", expected: "Main Street from the front.")).contains("which lettering belongs to"))
        }
        #expect(throws: ToolError.self) { try settled(.init(entityID: "Main Street", shows: "A wooden porch"), kind: .location) }
        #expect(throws: ToolError.self) { try settled(.init(entityID: "Newspaper", shows: "A folded page"), kind: .prop) }
        let paper = try settled(.init(entityID: "Newspaper", lettering: [.init(text: "GOLD FOUND", place: "the headline")]), kind: .prop)
        #expect(paper.text == "the headline reads \"GOLD FOUND\"")
    }

    @Test(arguments: reasonsForNoLettering)
    func onlyWhatIsNotKnownByItsWordsHasNone(name: String, kind: ContinuityRowV1.Kind, because: StoryEvidenceV2.Content.BlankReason,
                                             reason: String, isAccepted: Bool) {
        let result = try? settled(.init(entityID: name, blankBecause: because, blankReason: reason), kind: kind)
        #expect((result != nil) == isAccepted)
        if let result { #expect(result.directive(name: name, isPlace: true) == nil && result.reason == reason) }
    }

    @Test func aSignIsBlankOnlyWhenTheStoryOrTheUserSaysSoAndThenStaysBlank() throws {
        let quote = "The old sign above the door is blank"
        let blank = try settled(.init(entityID: "Sign", blankBecause: .saidSo, userQuote: quote), kind: .prop, story: quote + ".")
        #expect(blank.source == .user && blank.directive(name: "Sign", isPlace: false) == "Sign is blank")
        let later = StoryContentClaim(entityID: "Sign", lettering: [.init(text: "SALOON", place: "the board")])
        #expect(try settled(later, kind: .prop, story: quote + ".", after: [blank]) == blank)

        // An empty street says nothing about the signs in it.
        #expect(throws: ToolError.self) {
            try settled(.init(entityID: "Main Street", blankBecause: .saidSo, userQuote: "the empty street"), kind: .location, story: "Cleo crosses the empty street.")
        }
        let action = "Every sign on Main Street is blank."
        let written = StoryScript(ScriptV1(header: .init(projectID: "demo", revision: 1, origin: .agentProposal, inputs: []), summary: "A town without names.",
            scenes: [.init(id: "scene", title: "Main Street", adaptation: "One look.", events: [.init(id: "event", action: action, treatmentBeatIDs: ["beat"])])]))
        let street = try settled(.init(entityID: "Main Street", blankBecause: .saidSo, blankReason: action), kind: .location, script: written)
        #expect(street.directive(name: "Main Street", isPlace: true) == "Every sign of Main Street is blank")
    }

    @Test func theUsersExactTextDecidesInEveryView() throws {
        let quote = "a sign that reads LUCKY STAR SALOON", story = "Above the porch hangs \(quote)."
        func named(_ text: String, quote: String?) -> StoryContentClaim {
            .init(entityID: "Main Street", lettering: [.init(text: text, place: "the sign above the porch", userQuote: quote)])
        }
        #expect(throws: ToolError.self) { try settled(named("LUCKY SALOON", quote: quote), kind: .location, story: story) }
        let own = try settled(named("LUCKY STAR SALOON", quote: quote), kind: .location, story: story)
        #expect(own.source == .user)
        #expect(try settled(named("SALOON", quote: nil), kind: .location, story: story, after: [own]) == own)
        let plan = check([obligation("street", .locationAppearance, "Main Street")], contents: [own])
        for view in ["front", "top"] {
            #expect(try record(plan, request("street", "location", "Main Street", view: view, expected: "Main Street, \(view) view.")).expected.contains("“LUCKY STAR SALOON”"))
        }
        // Sketches and frames of the shot state it where it is in view.
        let shot = plan.context.lettering(shotID: "shot-1", shown: nil, names: .init())
        #expect(shot.texts == ["LUCKY STAR SALOON"])
        #expect(shot.directive?.contains("where in view: the sign above the porch reads \"LUCKY STAR SALOON\"") == true)
    }

    @Test func onlyWhatTheMomentOrFrameShowsBringsItsLettering() throws {
        let signs = try settled(.init(entityID: "Main Street", lettering: Self.signs), kind: .location)
        var context = check([obligation("street", .locationAppearance, "Main Street")], contents: [signs]).context
        func texts(moment: String? = nil, role: String? = nil, moments: [ContinuityRowV1]? = nil, skipped: Set<String> = []) -> [String] {
            context.lettering(shotID: "shot-1", shown: context.shown(shotID: "shot-1", momentID: moment, frameRole: role, moments: moments),
                skipped: skipped, names: .init()).texts
        }
        let street = Row(kind: .location, entityID: "Main Street"), all = ["SALOON", "SHERIFF"]
        // Without continuity the plan's obligations count, except the skipped ones.
        #expect(texts() == all)
        #expect(texts(skipped: ["shot-1:street"]).isEmpty)
        // An empty list says that nothing is visible.
        #expect(texts(moment: "m1", moments: [.init(targetID: "m1", shows: [])]).isEmpty)
        #expect(texts(moment: "m1", moments: [.init(targetID: "m1", shows: [street])]) == all)
        context.rows = [.init(targetID: "shot-1", shows: [], ends: [street])]
        #expect(texts(role: "start").isEmpty && texts(role: "end") == all)
    }

    @Test func aTypedAnswerReachesSketchesAndFrames() throws {
        func shot(_ answer: String) throws -> StoryContext.Lettering {
            let question = try #require(StoryDecisionPlan(waiting([content("Newspaper", "A folded page", .idea)])))
            let answers = try question.contents(selections: [:], customValues: ["content-0": answer], answeredAfter: [])
            return check([obligation("paper", .prop, "Newspaper")], contents: answers).context.lettering(shotID: "shot-1", shown: nil, names: .init())
        }
        for (answer, text) in [("BREAKING NEWS", "BREAKING NEWS"), ("The headline “Gold found”", "Gold found")] {
            let lettering = try shot(answer)
            #expect(lettering.texts == [text] && lettering.directive?.contains(answer) == true, "\(answer)")
            #expect(StoryImageRequestV1.expected("Cleo reads.", showing: lettering).contains("“\(text)”"))
        }
        // A description is passed on as said and not called readable text.
        let described = try shot("A photo of the mayor")
        #expect(described.texts.isEmpty && described.directive?.contains("A photo of the mayor") == true)
        #expect(StoryImageRequestV1.expected("Cleo reads.", showing: described).contains("A photo of the mayor"))
    }

    @Test func aQuoteProtectsOnlyTheTextItContains() throws {
        let quote = "a sign that reads SALOON", story = "Above the porch hangs \(quote)."
        func street(_ texts: [String], quoted: String? = nil) -> StoryContentClaim {
            .init(entityID: "Main Street", lettering: texts.map { .init(text: $0, place: "the \($0.lowercased()) sign", userQuote: $0 == quoted ? quote : nil) })
        }
        func next(_ claim: StoryContentClaim, after earlier: StoryEvidenceV2.Content) throws -> StoryEvidenceV2.Content {
            try settled(claim, kind: .location, story: story, after: [earlier])
        }
        let mixed = try settled(street(["SALOON", "BANK"], quoted: "SALOON"), kind: .location, story: story)
        #expect(mixed.source == .agent && mixed.texts.map(\.isUsers) == [true, nil])
        // The agent corrects its own addition, also without the quote, but not the user's text.
        let corrected = try next(street(["SALOON", "SHERIFF"]), after: mixed)
        #expect(corrected.texts.map(\.text) == ["SALOON", "SHERIFF"] && corrected.texts.map(\.isUsers) == [true, nil])
        #expect(throws: ToolError.self) { try next(street(["SHERIFF"]), after: corrected) }
        let own = try next(street(["SALOON"], quoted: "SALOON"), after: mixed)
        #expect(own.source == .user && own.texts.map(\.text) == ["SALOON"])
        #expect(try next(street(["BANK"]), after: own) == own)
        #expect(try next(street(["SALOON"]), after: own) == own)
        // One quote for the whole entry proves no invented text either.
        var whole = street(["SALOON", "BANK"])
        whole.userQuote = quote
        #expect(try settled(whole, kind: .location, story: story).texts.map(\.isUsers) == [true, nil])
    }

    @Test func besideInventedTextEachUsersTextYieldsOnlyToNewerWordsAboutIt() throws {
        func message(_ text: String) -> StoryUserTexts.Message { .init(id: UUID(), text: text) }
        func sign(_ text: String, _ place: String, _ quote: String? = nil) -> StoryContentClaim.Lettering { .init(text: text, place: place, userQuote: quote) }
        func settled(_ signs: [StoryContentClaim.Lettering], _ chat: [StoryUserTexts.Message],
                     after earlier: [StoryEvidenceV2.Content] = []) throws -> StoryEvidenceV2.Content {
            var evidence = StoryEvidenceV2(projectID: "demo", contents: earlier)
            let texts = StoryUserTexts(story: nil, others: [], chats: [chat])
            try evidence.settle([texts.content(.init(entityID: "Main Street", lettering: signs), earlier: earlier)],
                elements: [StoryElement(Row(kind: .location, entityID: "Main Street"))], script: script)
            return try #require(evidence.contents.first)
        }
        let first = message("The signs read SALOON and SHERIFF, not BANK."), change = message("Change SHERIFF to BANK.")
        let saloon = sign("SALOON", "the porch sign", first.text), hotel = sign("HOTEL", "the corner sign")
        let both = try settled([saloon, sign("SHERIFF", "the office sign", first.text)], [first])
        #expect(both.source == .user)
        // Neither an invented text, nor words that are not newer, nor newer words about another place replace SHERIFF.
        #expect(throws: ToolError.self) { try settled([saloon, sign("BANK", "the office sign")], [first], after: [both]) }
        #expect(throws: ToolError.self) { try settled([saloon, sign("BANK", "the office sign", first.text), hotel], [first], after: [both]) }
        #expect(throws: ToolError.self) { try settled([saloon, sign("BANK", "the bank sign", change.text), hotel], [first, change], after: [both]) }
        let changed = try settled([saloon, sign("BANK", "the office sign", change.text), hotel], [first, change], after: [both])
        #expect(changed.texts.map(\.text) == ["SALOON", "BANK", "HOTEL"] && changed.texts.map(\.isUsers) == [true, true, nil])
        #expect(changed.texts.allSatisfy { $0.replaces == nil })
        #expect(try settled([saloon, sign("SHERIFF", "the office sign", first.text), hotel], [first], after: [both]).texts.count == 3)
    }

    @Test func aHiddenTextLeavesTheRestOfTheCaption() throws {
        for (caption, hidden, left) in [("Portrait of Cleo above \"WANTED\"", "WANTED", "Portrait of Cleo"),
                                        ("“WANTED” above a portrait of Cleo", "WANTED", "a portrait of Cleo"),
                                        ("Ein Porträt von Cleo mit der Überschrift „Gesucht“", "Gesucht", "Ein Porträt von Cleo"),
                                        ("\"GO\" below \"STOP\"", "STOP", "\"GO\""),
                                        ("The headline “Gold found”", "Gold found", nil), ("WANTED", "WANTED", nil)] as [(String, String, String?)] {
            #expect(content("Poster", caption, .user).text(hiding: [hidden]) == left, "\(caption)")
        }
        let poster = content("Poster", "Portrait of Cleo above \"WANTED\"", .user)
        let part = try record(check([obligation("poster", .prop, "Poster")], contents: [poster]),
            request("poster", "prop", "Poster", view: "front", expected: "The poster from the front.", extra: ["hiddenLettering": ["WANTED"]]))
        #expect(part.depicts == "Portrait of Cleo" && !part.expected.contains("WANTED"))
        #expect(poster.directive(name: "Poster", isPlace: false, hiding: ["WANTED"]) == "On Poster: Portrait of Cleo")
    }

    @Test func evidenceStoredBeforeTheOriginOfEachTextStillOpens() throws {
        let stored = #"{"entityID":"Main Street","shows":"the porch sign reads \"SALOON\"","source":"user","lettering":[{"text":"SALOON","place":"the porch sign"}]}"#
        let value = try JSONDecoder().decode(StoryEvidenceV2.Content.self, from: Data(stored.utf8))
        #expect(value.source == .user && value.texts.map(\.text) == ["SALOON"] && value.userShows == nil)
    }

    @Test func anIdeaNamesPlannedElementsInReadableWords() throws {
        let elements = [Row(kind: .prop, entityID: "farewell_letter"), Row(kind: .character, entityID: "cleo_marsh")].map { StoryElement($0) }
        var evidence = StoryEvidenceV2(projectID: "demo")
        try evidence.settle([content("farewell_letter", "Portrait of cleo_marsh above the word farewell", .idea)], elements: elements,
            readable: .init(subjects: ["cleo_marsh": "Cleo Marsh"]))
        let card = try #require(StoryDecisionPlan(waiting(evidence.contents))).dialog
        #expect(card.sections.map(\.label) == ["The AI suggests: “Portrait of Cleo Marsh above the word farewell”"])
    }

    @Test func theCurrentStoryDecidesWhatIsAskedAndAnswersStay() throws {
        var evidence = StoryEvidenceV2(projectID: "demo", names: [
            .init(entityID: "easel", passage: "stellt die Staffelei ans Fenster", word: "Staffelei"),
            .init(entityID: "gramophone", passage: "dreht das Grammophon auf", word: "Grammophon"),
        ], contents: [content("letter", "Three lines of handwriting", .idea), content("easel", "blank", .user)])
        try evidence.add([], script: script)
        #expect(evidence.names.map(\.entityID) == ["easel"])
        for (story, source) in [(nil, .agent), ("Cleo reads the letter by her easel.", .idea), ("Cleo waves.", .agent)] as [(String?, StoryEvidenceV2.Content.Source)] {
            evidence.assign(.init(story: story, others: []))
            #expect(evidence.contents.map(\.source) == [source, .user], "\(story ?? "no story")")
        }
    }

    @Test func theUsersWordsDecideAndOnlyTheirOwnOpenStoryIsAskedAbout() throws {
        let german = StoryEvidenceV2.Name(entityID: "farewell_letter", passage: "Cleo liest den Abschiedsbrief.", word: "Abschiedsbrief")
        func source(_ shows: String, story: String?, quote: String? = nil, names: [StoryEvidenceV2.Name] = []) throws -> StoryEvidenceV2.Content.Source {
            let texts = StoryUserTexts(story: story, others: ["Her letter says Goodbye, Rex."])
            var evidence = StoryEvidenceV2(projectID: "demo", names: names,
                contents: [try texts.content(.init(entityID: "farewell_letter", shows: shows, userQuote: quote))])
            evidence.assign(texts)
            return evidence.contents[0].source
        }
        #expect(try source("Three lines", story: nil) == .agent)
        #expect(try source("Three lines", story: "Cleo waves.") == .agent)
        #expect(try source("Three lines", story: "Cleo reads the farewell letter.") == .idea)
        #expect(try source("Three lines", story: "Cleo liest den Abschiedsbrief.", names: [german]) == .idea)
        #expect(try source("Goodbye, Rex", story: "Cleo reads the farewell letter.", quote: "Her letter says Goodbye, Rex") == .user)
        #expect(throws: ToolError.self) { try source("Goodbye, Rex", story: nil, quote: "The letter says Goodbye, Rex") }
        #expect(throws: ToolError.self) { try source("A map", story: nil, quote: "Her letter says Goodbye, Rex") }
        #expect(try source("goodbye, rex", story: nil, quote: "Her letter says Goodbye, Rex") == .user)
        // One shared word does not make other words the user's.
        #expect(throws: ToolError.self) { try source("Goodbye, Alice", story: nil, quote: "Her letter says Goodbye, Rex") }
    }

    @Test func onlyWhatTheUserWritesAfterTheCardReplacesTheirAnswer() throws {
        func message(_ text: String) -> StoryUserTexts.Message { .init(id: UUID(), text: text) }
        let before = message("The letter says Dear Alice."), elsewhere = message("The letter says Dear Bob.")
        let answer = content("letter", "Goodbye, Rex", .user, after: [before.id, elsewhere.id])
        func settled(_ shows: String, _ quote: String, _ chats: [[StoryUserTexts.Message]], earlier: StoryEvidenceV2.Content) throws -> StoryEvidenceV2.Content {
            var evidence = StoryEvidenceV2(projectID: "demo", contents: [earlier])
            let texts = StoryUserTexts(story: "The letter says Dear Cleo.", others: [], chats: chats)
            try evidence.settle([texts.content(.init(entityID: "Letter", shows: shows, userQuote: quote), earlier: evidence.contents)],
                elements: [StoryElement(Row(kind: .prop, entityID: "letter"))])
            return try #require(evidence.contents.first)
        }
        let chats = [[before], [elsewhere]]
        #expect(try settled("Dear Alice", before.text, chats, earlier: answer) == answer)
        #expect(try settled("Dear Bob", elsewhere.text, chats, earlier: answer) == answer)
        #expect(try settled("Dear Cleo", "The letter says Dear Cleo.", chats, earlier: answer) == answer)

        let later = message("Leave the letter blank.")
        for chats in [[[before, later], [elsewhere]], [[before], [elsewhere], [later]]] {
            let blank = try settled("blank", later.text, chats, earlier: answer)
            #expect(blank == content("letter", "blank", .user, after: [before.id, elsewhere.id, later.id]))
            #expect(try settled("Dear Alice", before.text, chats, earlier: blank) == blank)
        }
        // A correction sent again does not undo the next one, and the answer itself is no later message.
        let next = message("The letter says Farewell."), typed = StoryUserTexts.Message(id: UUID(), text: "Goodbye, Rex", isCardAnswer: true)
        let all = [[before, typed, later, next], [elsewhere]]
        let farewell = try settled("Farewell", next.text, all, earlier: settled("blank", later.text, all, earlier: answer))
        #expect(farewell.shows == "Farewell")
        #expect(try settled("blank", later.text, all, earlier: farewell) == farewell)
        #expect(try settled("Rex", "Rex", all, earlier: answer) == answer)
        // An answer saved before the card recorded its place still holds against older words, chosen or typed.
        let saved = content("letter", "blank", .user)
        for old in [StoryUserTexts.Message(id: UUID(), text: "", isCardAnswer: true, about: "Letter"),
                    .init(id: UUID(), text: "blank", isCardAnswer: true, about: "Her note")] {
            #expect(try settled("Dear Alice", before.text, [[before, old]], earlier: saved) == saved)
            #expect(try settled("Farewell", next.text, [[before, old, next]], earlier: saved).shows == "Farewell")
        }
        // Without an answer on the card the user's words decide wherever they stand.
        #expect(try settled("Dear Alice", before.text, chats, earlier: content("letter", "blank", .user)).shows == "Dear Alice")
    }

    @Test func aDeniedBlankIsNoProofOfAnEmptyObject() throws {
        func source(_ quote: String) throws -> StoryEvidenceV2.Content.Source {
            try StoryUserTexts(story: quote, others: []).content(.init(entityID: "letter", shows: "blank", userQuote: quote)).source
        }
        for denied in ["The letter is not empty.", "The letter isn't quite blank.", "Der Brief ist nicht leer."] {
            #expect(throws: ToolError.self, "\(denied)") { try source(denied) }
        }
        #expect(try source("The canvas is not empty, but leave the letter blank.") == .user)
        #expect(!StoryPictureSurface.saysUnlettered("The sign is not empty."))
        #expect(StoryPictureSurface.saysUnlettered("The sign is empty."))
    }

    @Test func aCardFromAnEarlierVersionIsStillRecognized() {
        func isAnswer(_ subject: String, _ key: String) -> Bool {
            StoryDecisionPlan.isAnswer(.init(label: "Letter", values: [], questionKey: key, subject: subject))
        }
        #expect(isAnswer("dialog:" + UUID().uuidString, "content-0"))
        #expect(isAnswer("dialog:story-decision-" + UUID().uuidString, "content-0"))
        #expect(!isAnswer("dialog:" + UUID().uuidString, "ending"))
        #expect(!isAnswer("dialog:letter", "content-0"))
    }

    private func waiting(_ ideas: [StoryEvidenceV2.Content]) -> StoryEvidenceV2 {
        let gaps = ideas.map { StoryEvidenceV2.Gap(entityID: $0.entityID, name: ProductionReferenceNames().subject($0.entityID), reason: .waitsForUser) }
        return .init(projectID: "demo", contents: ideas, checks: [.init(scope: .shotPlanning, sha256: "plan", gaps: gaps)])
    }

    @Test func theCardAsksAboutEveryOpenObjectAtOnceInReadableWords() throws {
        #expect(StoryDecisionPlan(StoryEvidenceV2(projectID: "demo")) == nil)
        let letter = content("farewell_letter", "Three lines of handwriting", .idea)
        let one = try #require(StoryDecisionPlan(waiting([letter]))).dialog
        #expect(one.title == "What should “Farewell letter” show?")
        #expect(one.sections.map(\.label) == ["The AI suggests: “Three lines of handwriting”"])
        #expect(one.sections.first?.kind.options?.map(\.label) == ["Use this idea", "Leave it blank"])

        let plan = try #require(StoryDecisionPlan(waiting([letter, content("wall_map", "blank", .idea)]))), both = plan.dialog
        #expect(both.sections.map(\.label) == ["What should “Farewell letter” show? The AI suggests: “Three lines of handwriting”",
            "What should “Wall map” show? The AI suggests leaving it blank."])
        #expect(both.missingAnswers(selections: [:], customValues: [:]) == ["Farewell letter", "Wall map"])

        // Typing is an answer of its own and replaces a choice.
        let chosen: [String: Set<String>] = ["content-0": ["idea"], "content-1": ["blank"]], typed = ["content-0": "Goodbye, Rex"]
        let sent = both.submittedSelections(chosen, customValues: typed)
        #expect(sent == ["content-1": ["blank"]])
        #expect(!both.permitsSubmission(hasFiles: false, direction: "", isSubmitting: false, selections: sent))
        #expect(both.permitsSubmission(hasFiles: false, direction: "", isSubmitting: false, selections: sent, customValues: typed))
        #expect(try plan.contents(selections: sent, customValues: typed, answeredAfter: [])
            == [content("farewell_letter", "Goodbye, Rex", .user, after: []), content("wall_map", "blank", .user, after: [])])
        #expect(throws: ToolError.self) { try plan.contents(selections: ["content-0": ["idea"]], customValues: [:], answeredAfter: []) }
    }

    // MARK: - The tools in a production

    /// The Script names Cleo, her suitcase, the sealed letter and Main Street; the easel is there in another language, the gramophone is not.
    /// `story` is a story the user pasted instead of letting the AI develop one.
    private func storyboarded(story: String? = nil, agentService: AgentService? = nil) async throws -> Fixture.Context {
        let context = try await Fixture.makeScript(agentService: agentService, beforeBriefApproval: { context in
            guard let story else { return }
            try PipelineStorySourceWriter.confirmPastedSource(text: story, editor: context.editor)
            try await Fixture.run("write_brief", args: Fixture.coreBrief, in: context)
        })
        var ready = false
        defer { if !ready { context.document.close() } }
        let scenes: [ScriptV1.Scene] = [
            .init(id: "red", title: "Main Street", adaptation: "One quiet reading.",
                events: [.init(id: "event-red", action: "Cleo reads the sealed letter beside her suitcase on Main Street.", treatmentBeatIDs: ["beat-red"])]),
            .init(id: "blue", title: "Atelier", adaptation: "One quiet gesture.",
                events: [.init(id: "event-blue", action: "Die Malerin stellt die Staffelei ans Fenster.", treatmentBeatIDs: ["beat-blue"])]),
        ]
        try await Fixture.run("write_script", args: ["origin": "agentRevision", "summary": "Two quiet moments.",
            "scenes": try Fixture.object(scenes)], in: context)
        try await Fixture.approve("script", in: context)
        _ = try await Fixture.writeStoryboard(in: context)
        try await Fixture.approve("storyboard", in: context)
        ready = true
        return context
    }

    private static let story = "Cleo reads the sealed letter on Main Street."
    private static let names = [["entityID": "Easel", "passage": "stellt die Staffelei ans Fenster", "word": "Staffelei"]]
    private static let contents = [["entityID": "Sealed letter", "shows": "Three lines of handwriting"], ["entityID": "Easel", "shows": "blank"]]

    @discardableResult
    private func writeDraft(without left: Set<String> = [], names: [[String: String]] = [], contents: [[String: String]] = [],
                            origin: String = "agentRevision", from caller: ToolCallOrigin = .direct, in context: Fixture.Context) async throws -> ToolResult {
        let board = try PlanningWriterIO.storyboard(dataRoot: context.dataRoot, requireVisuals: false)
        let obligations = [[obligation("letter", .prop, "Sealed letter"), obligation("suitcase", .prop, "Suitcase"),
            obligation("gramophone", .prop, "Gramophone")], [obligation("easel", .prop, "Easel")]]
        let shots = zip(board.timing.shots, obligations).map { shot, wanted in
            ShotPlanningDraftV1.ShotIntent(shotID: shot.id, sourceMode: .generated, camera: .init(framing: shot.framing, movement: .static),
                obligations: wanted.filter { !left.contains($0.subject) })
        }
        let result = await context.executor.execute(name: "write_shot_planning_draft", args: ["origin": origin, "shots": try Fixture.object(shots),
            "continuity": try Fixture.object(Fixture.emptyContinuity(shots)), "scriptNames": names, "objectContents": contents], origin: caller)
        await context.editor.refreshEngineState()
        return result
    }

    /// Every planned element is in the Script, and the AI says what is on each of them.
    private func planned(story: String? = nil, agentService: AgentService? = nil) async throws -> Fixture.Context {
        let context = try await storyboarded(story: story, agentService: agentService)
        var ready = false
        defer { if !ready { context.document.close() } }
        let result = try await writeDraft(without: ["Gramophone"], names: Self.names, contents: Self.contents, origin: "agentProposal", in: context)
        try #require(!result.isError, "\(ToolHarness.textOf(result))")
        ready = true
        return context
    }

    private func evidence(_ context: Fixture.Context) throws -> StoryEvidenceV2 { try StoryContext.load(dataRoot: context.dataRoot).evidence }

    private func savedAnswer(_ entityID: String, _ context: Fixture.Context) throws -> String? {
        try evidence(context).contents.first { $0.entityID == entityID && $0.source == .user && $0.answeredAfter != nil }?.shows
    }

    private func save(_ evidence: StoryEvidenceV2, in context: Fixture.Context) throws {
        let file = try StoryEvidenceStore.file(evidence)
        try file.bytes.write(to: context.dataRoot.appendingPathComponent(file.path))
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

    private func approvalError(_ phase: String, _ context: Fixture.Context) async -> String? {
        do { try await Fixture.approve(phase, in: context); return nil }
        catch { return "\(error) \(error.localizedDescription)" }
    }

    private func batch(_ requests: [[String: Any]]) -> [String: Any] {
        ["requestID": UUID().uuidString, "items": requests.map { ["tool": "generate_image", "request": $0] }]
    }

    @Test func aStoryboardWithAnObjectTheScriptDoesNotNameIsNotApproved() async throws {
        let context = try await Fixture.makeScript()
        defer { context.document.close() }
        try await Fixture.approve("script", in: context)
        let board = try await Fixture.writeStoryboard(in: context)
        func write(props: [String]) async throws {
            let shots = board.timing.shots.map {
                PipelineStoryboardBundleWriter.ShotProposal(id: $0.id, primaryStepID: $0.primaryStepID, additionalStepIDs: $0.additionalStepIDs,
                    startTicks: $0.startTicks, durationTicks: $0.durationTicks, cameraID: $0.cameraID, framing: $0.framing, moments: $0.moments)
            }
            let rows = shots.flatMap(\.moments).enumerated().map { index, moment in
                ContinuityRowV1(targetID: moment.id, shows: index == 0 ? props.map { Row(kind: .prop, entityID: $0) } : [])
            }
            let proposal = PipelineStoryboardBundleWriter.Proposal(summary: board.storyboard.summary, steps: board.storyboard.steps,
                bindings: board.causality.bindings, timebase: board.timing.timebase, mode: board.timing.mode,
                rangeStartTicks: board.timing.rangeStartTicks, rangeDurationTicks: board.timing.rangeDurationTicks, audio: nil, shots: shots,
                continuity: rows)
            try await Fixture.run("write_storyboard_bundle", args: ["origin": "agentRevision", "proposal": try Fixture.object(proposal)], in: context)
        }
        try await write(props: ["circle", "gramophone"])
        let refused = await approvalError("storyboard", context) ?? "approved"
        #expect(refused.contains("“Gramophone” is not in the Script") && !refused.contains("“Circle”"), "\(refused)")
        try await write(props: ["circle"])
        #expect(await approvalError("storyboard", context) == nil)
    }

    @Test func theAgentSettlesTheGapsOfItsOwnStoryWithoutAQuestion() async throws {
        let context = try await storyboarded()
        defer { context.document.close() }
        let service = context.editor.agentService
        let first = try await writeDraft(origin: "agentProposal", in: context)
        let refused = await approvalError("shot_planning", context) ?? "approved"
        for text in [ToolHarness.textOf(first), refused] {
            #expect(text.contains("“Gramophone” is not in the Script") && text.contains("“Easel” is not in the Script"), "\(text)")
            #expect(text.contains("Nothing says what is on “Sealed letter”") && !text.contains("“Suitcase”"), "\(text)")
        }
        let twice = try await writeDraft(without: ["Gramophone"], names: Self.names,
            contents: Self.contents + [["entityID": "Sealed letter", "shows": "A map"]], in: context)
        #expect(twice.isError && ToolHarness.textOf(twice).contains("two different contents"), "\(ToolHarness.textOf(twice))")

        let settled = try await writeDraft(without: ["Gramophone"], names: Self.names, contents: Self.contents, in: context)
        #expect(!settled.isError && settled.turnDisposition == .continueTurn, "\(ToolHarness.textOf(settled))")
        #expect(service.pendingDialog == nil)
        let obligations = try StoryContext.load(dataRoot: context.dataRoot).draft.shots.flatMap(\.obligations)
        #expect(obligations.map(\.requirement) == ["Show it.\nOn it: Three lines of handwriting", "Show it.", "Show it.\nOn it: blank"])

        // Questions left from a story the user took back, and the word of a passage the Script lost, end with the next draft.
        let current = try evidence(context)
        var earlier = current
        earlier.contents = current.contents.map { content($0.entityID, $0.shows, .idea) }
        earlier.names.append(.init(entityID: "gramophone", passage: "dreht das Grammophon auf", word: "Grammophon"))
        try save(earlier, in: context)
        try await writeDraft(without: ["Gramophone"], in: context)
        #expect(service.pendingDialog == nil)
        let next = try evidence(context)
        #expect(next.contents == current.contents && next.names == current.names)
        #expect(await approvalError("shot_planning", context) == nil)
    }

    @Test func theGateReadsTheStoredComparisonOfTheCurrentDraft() async throws {
        let context = try await planned()
        defer { context.document.close() }
        let root = context.dataRoot, workflow = try #require(try PipelineProductionPromptCompiler.workflow(editor: context.editor))
        func requireCurrent() throws { try HostProductionPhaseGate.requireCurrent(phase: "shot_planning", dataRoot: root, workflow: workflow) }
        let stored = try evidence(context)
        try requireCurrent()

        // Without the easel's word a new comparison would find a gap; the draft is unchanged, so there is none.
        var other = stored
        other.names = []
        try save(other, in: context)
        try requireCurrent()

        other = stored
        other.checks = stored.checks.map { .init(scope: $0.scope, sha256: "another draft", gaps: $0.gaps) }
        try save(other, in: context)
        do { try requireCurrent(); Issue.record("A draft without its own comparison passed.") }
        catch { #expect(error.localizedDescription.contains("rewind to it first"), "\(error)") }
    }

    private func offlineService() -> AgentService {
        AgentService(refreshBackendStatusOnInit: false, runtimeReadinessOverride: { .upstream("No agent in this test.") })
    }

    @Test func anExternalSessionGetsItsQuestionAnsweredInTheApp() async throws {
        let service = offlineService(), caller = ToolCallOrigin.externalMCP(sessionID: UUID())
        let context = try await storyboarded(story: Self.story, agentService: service)
        defer { context.document.close() }
        // A question that cannot be shown is named.
        try service.presentDialog(AgentDialog.parse(["title": "Direction", "sections": [["id": "note", "label": "What should change?", "type": "text"]]]))
        let hidden = try await writeDraft(without: ["Gramophone"], names: Self.names, contents: Self.contents, origin: "agentProposal",
            from: caller, in: context)
        #expect(!hidden.isError && ToolHarness.textOf(hidden).contains("could not ask the user"), "\(ToolHarness.textOf(hidden))")
        service.abandonDialog()

        let written = try await writeDraft(without: ["Gramophone"], from: caller, in: context)
        #expect(!written.isError && written.turnDisposition == .continueTurn, "\(ToolHarness.textOf(written))")
        #expect(ToolHarness.textOf(written).contains("The app asks the user now"), "\(ToolHarness.textOf(written))")
        let dialog = try #require(service.pendingDialog), messages = service.messages.count

        // The session goes on, but the draft waits for the answer.
        let asked = try evidence(context), again = try await writeDraft(without: ["Gramophone"], from: caller, in: context)
        #expect(again.isError && ToolHarness.textOf(again).contains("The user is answering in the app"), "\(ToolHarness.textOf(again))")
        #expect(try evidence(context) == asked)

        service.submitDialog(dialog, result: .init(selectedLabels: [:], toggles: [:], direction: "", customValues: ["content-0": "Goodbye, Rex"]))
        try await savedInTheBackground(service)
        #expect(service.pendingDialog == nil && service.messages.count == messages)
        #expect(try savedAnswer("Sealed letter", context) == "Goodbye, Rex")
        #expect(await approvalError("shot_planning", context) == nil)
    }

    @Test func oneTypedAnswerAboutTheUsersOwnStorySettlesAnObjectForGood() async throws {
        let service = offlineService()
        let context = try await planned(story: Self.story, agentService: service)
        defer { context.document.close() }
        let dialog = try #require(service.pendingDialog)
        #expect(dialog.storyDecision?.questions.map(\.name) == ["Sealed letter"])
        #expect(service.dialogChoiceSelections.isEmpty)
        let open = try evidence(context)
        #expect(open.gaps(.shotPlanning).map(\.reason) == [.waitsForUser])
        #expect(throws: GateBlocked.self) {
            try StoryEvidenceStore.requireSettled(.shotPlanning, projectID: open.projectID, dataRoot: context.dataRoot)
        }

        let earlier = "The sealed letter says Dear Cleo."
        service.messages.append(AgentMessage(role: .user, blocks: [.text(earlier)]))
        let typed = AgentDialogResult(selectedLabels: [:], toggles: [:], direction: "", customValues: ["content-0": "Goodbye, Rex"])
        service.submitDialog(dialog, result: typed)
        try await savedInTheBackground(service)
        #expect(service.dialogSubmissionError == nil)
        #expect(service.pendingDialog == nil)
        let sent = AgentService.dialogResponse(from: dialog, result: typed)
        service.messages.append(AgentMessage(role: .user, blocks: [.text(sent.agentText)], userPresentation: sent.presentation))

        // Neither the agent's idea nor what the user wrote before or a part of the answer replaces it or brings the question back.
        for contents in [Self.contents, [["entityID": "Sealed letter", "shows": "Dear Cleo", "userQuote": earlier]],
                         [["entityID": "Sealed letter", "shows": "Rex", "userQuote": "Goodbye, Rex"]]] {
            let again = try await writeDraft(without: ["Gramophone"], contents: contents, in: context)
            #expect(!again.isError && again.turnDisposition == .continueTurn, "\(ToolHarness.textOf(again))")
        }
        #expect(service.pendingDialog == nil)
        let letter = try StoryContext.load(dataRoot: context.dataRoot).draft.shots.first?.obligations.first
        #expect(letter?.requirement == "Show it.\nOn it: Goodbye, Rex")
        #expect(await approvalError("shot_planning", context) == nil)
    }

    @Test func anAnswerIsSavedForItsObjectOrTheCardStaysWithTheReason() async throws {
        let service = offlineService()
        let context = try await planned(story: Self.story, agentService: service)
        defer { context.document.close() }
        // What the AI decided itself becomes a question once the user's own story names the object.
        service.abandonDialog()
        var decided = try evidence(context)
        decided.contents = decided.contents.map { content($0.entityID, $0.shows, .agent) }
        try save(decided, in: context)
        try await writeDraft(without: ["Gramophone"], in: context)
        #expect(service.pendingDialog?.storyDecision?.questions.map(\.name) == ["Sealed letter"])

        func answer(_ entityID: String) async throws -> AgentDialog {
            service.abandonDialog()
            let card = try #require(StoryDecisionPlan(waiting([content(entityID, "Three lines of handwriting", .idea)]))).dialog
            try service.presentDialog(card)
            service.submitDialog(card, result: .init(selectedLabels: [:], toggles: [:], direction: "", selectedOptionIDs: ["content-0": ["blank"]]))
            try await savedInTheBackground(service)
            return card
        }
        // Another spelling is the same object.
        _ = try await answer("sealed_letter")
        #expect(service.pendingDialog == nil && service.dialogSubmissionError == nil)
        #expect(try savedAnswer("Sealed letter", context) == "blank")

        try await writeDraft(without: ["Gramophone", "Sealed letter"], in: context)
        let before = try evidence(context), card = try await answer("Sealed letter")
        #expect(service.pendingDialog?.id == card.id)
        #expect(service.dialogSubmissionError?.contains("was not saved") == true, "\(service.dialogSubmissionError ?? "no error")")
        #expect(try evidence(context) == before)
    }

    @Test func aQuestionWhoseAnswerCannotBeSavedCanBeLeftAndComesBack() async throws {
        let service = offlineService()
        let context = try await planned(story: Self.story, agentService: service)
        defer { context.document.close() }
        let dialog = try #require(service.pendingDialog), before = try evidence(context)
        #expect(!AgentDialogCard.offersExit(dialog, submissionError: service.dialogSubmissionError))

        let runs = context.editor.pipelinePhaseRunCoordinator
        let busy = try #require(runs.beginMutation(projectRoot: context.dataRoot, label: "Another write"))
        service.submitDialog(dialog, result: .init(selectedLabels: [:], toggles: [:], direction: "", customValues: ["content-0": "Goodbye, Rex"]))
        try await savedInTheBackground(service)
        runs.endMutation(projectRoot: context.dataRoot, id: busy)
        #expect(service.pendingDialog?.id == dialog.id && service.dialogSubmissionError != nil)
        #expect(AgentDialogCard.offersExit(dialog, submissionError: service.dialogSubmissionError))
        #expect(!AgentDialogCard.offersDismiss(dialog), "The card keeps the colour of the user's turn.")

        service.cancelDialog()
        #expect(service.pendingDialog == nil && service.dialogSubmissionError == nil)
        #expect(dialog.dismissalMessage.contains("still open") && !dialog.dismissalMessage.contains("move on"))
        #expect(try evidence(context) == before)
        #expect(await approvalError("shot_planning", context) != nil)
        try await writeDraft(without: ["Gramophone"], in: context)
        #expect(service.pendingDialog?.storyDecision?.questions.map(\.name) == ["Sealed letter"])
    }

    /// Shot Planning is approved, with a blank easel and handwriting on the letter; nothing says what is on the suitcase.
    private func approved() async throws -> Fixture.Context {
        let context = try await planned()
        var ready = false
        defer { if !ready { context.document.close() } }
        try await Fixture.approve("shot_planning", in: context)
        ready = true
        return context
    }

    @Test func whatThePlanLeavesOpenIsDecidedOnceInReferences() async throws {
        let context = try await approved()
        defer { context.document.close() }
        let executor = makeExecutor(context.editor), shot = try #require(try StoryContext.load(dataRoot: context.dataRoot).draft.shots.first?.shotID)
        func compile(_ depicts: String?) async -> ToolResult {
            var args: [String: Any] = ["intent": "One leather suitcase on a pale surface.", "shotId": "none", "model": "fal-ai/nano-banana-2",
                "referenceShotID": shot, "obligationID": "suitcase"]
            args["depicts"] = depicts
            return await executor.execute(name: "compile_prompt", args: args)
        }
        let first = await compile("Two round travel stickers"), changed = await compile("A red star"), later = await compile(nil)
        #expect(changed.isError && ToolHarness.textOf(changed).contains("shows the same in every image"), "\(ToolHarness.textOf(changed))")
        for result in [first, later] {
            #expect(!result.isError, "\(ToolHarness.textOf(result))")
            let value = try #require(try JSONSerialization.jsonObject(with: Data(ToolHarness.textOf(result).utf8)) as? [String: Any])
            #expect((value["compiledPrompt"] as? String)?.contains("Two round travel stickers") == true)
            let tasks = value["readingTasks"] as? [String] ?? []
            #expect(tasks.contains { $0.contains("in conflict | the plan says: On Suitcase: Two round travel stickers") }, "\(tasks)")
        }
        var suitcase = request("suitcase", "prop", "Suitcase", view: "front", expected: "The suitcase from the front.")
        suitcase["referenceShotID"] = shot
        let records = try await executor.checkStoryRequests([suitcase], editor: context.editor)
        #expect(records.map { $0?.depicts } == ["Two round travel stickers"])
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
            let records = try await executor.checkStoryRequests([image], editor: context.editor)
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

        // Another name goes back to the agent with the planned one; nobody is asked and the approved work is untouched.
        var easel = request("easel", "prop", "Music stand", view: "front", expected: "A blank music stand from the front.")
        easel["referenceShotID"] = shots[1]
        for (tool, args) in [("generate_image", easel), ("prepare_generation_batch", batch([easel]))] {
            let result = await executor.execute(name: tool, args: args)
            #expect(result.isError && ToolHarness.textOf(result).contains("\"Easel\", not \"Music stand\""), "\(tool): \(ToolHarness.textOf(result))")
            #expect(service.pendingDialog == nil && nothingIsWaiting())
        }
        easel["referenceSubject"] = ["kind": "prop", "name": "Easel", "view": "front"]
        easel["expected"] = "A blank easel from the front."
        let records = try await executor.checkStoryRequests([easel], editor: editor)
        #expect(records.map { $0?.depicts } == ["blank"])
        #expect(try files.map { try Data(contentsOf: context.dataRoot.appendingPathComponent($0)) } == before)
    }

    /// The app stays usable while the story is read and the answer is saved.
    private func savedInTheBackground(_ service: AgentService) async throws {
        #expect(service.submittingDialogID != nil)
        let deadline = ContinuousClock.now + .seconds(30)
        while service.submittingDialogID != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(service.submittingDialogID == nil)
    }

    @Test func aBatchKeepsItsExpectedLineBesideItAndAnOutdatedRequestIsNotSent() async throws {
        let service = offlineService()
        let context = try await planned(story: Self.story, agentService: service)
        defer { context.document.close() }
        service.submitDialog(try #require(service.pendingDialog), result: .init(selectedLabels: [:], toggles: [:], direction: "",
            selectedOptionIDs: ["content-0": ["idea"]]))
        try await savedInTheBackground(service)
        try await Fixture.approve("shot_planning", in: context)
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
        #expect(record.expected == item.purpose && record.obligationID == "letter" && record.depicts == "Three lines of handwriting")
        editor.generationBatchCoordinator.decline(editor: editor)

        // A resumed batch is checked with its stored request.
        _ = try await GenerationBatchStore.approve(pending, editor: editor)
        func resume() async throws {
            let resumed = try await GenerationController.restoreApprovedBatchItem(.init(batchID: pending.id, itemID: item.id), editor: editor)
            try await StoryImageRequestCheck.requireCurrent(resumed, editor: editor)
        }
        try await resume()

        // The last step before the provider refuses a request whose obligation changed meanwhile.
        var outdated = record
        outdated.obligationSHA256 = "changed"
        let (generation, _) = try await GenerationPackageFixture.prepare(editor: editor)
        generation.storyRequest = outdated
        let result = await GenerationController.submitPrepared(generation, editor: editor, quoteLoader: { _, _ in GenerationPackageFixture.money() })
        guard case .failure(let error) = result else { Issue.record("An outdated request was sent."); return }
        #expect("\(error)".contains("no longer asks for"))

        // The user goes back to Shot Planning and leaves the letter blank, so the approved batch no longer fits.
        try NativeGateWriter.rewind(projectDir: try #require(editor.workingRoot), targetPhase: "shot_planning", declaredPack: editor.declaredPluginName,
            declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract,
            executionCoordinator: editor.pipelinePhaseRunCoordinator)
        await editor.refreshEngineState()
        let words = "Leave the sealed letter blank."
        service.messages.append(AgentMessage(role: .user, blocks: [.text(words)]))
        let revised = try await writeDraft(without: ["Gramophone"], contents: [["entityID": "Sealed letter", "shows": "blank", "userQuote": words]], in: context)
        #expect(!revised.isError, "\(ToolHarness.textOf(revised))")
        try await Fixture.approve("shot_planning", in: context)
        do { try await resume(); Issue.record("A batch with the earlier content was sent.") }
        catch { #expect(error.localizedDescription.contains("no longer asks for"), "\(error)") }
        let fresh = try await executor.checkStoryRequests([letter], editor: editor)
        #expect(fresh.map { $0?.depicts } == ["blank"])

        // Without its stored request nothing is sent.
        try FileManager.default.removeItem(at: root.appendingPathComponent("shot-planning/image-requests/\(item.id).v1.json"))
        do { try await resume(); Issue.record("A batch without its request was sent.") }
        catch { #expect(error.localizedDescription.contains("names no approved Shot Planning obligation"), "\(error)") }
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
        try JSONArtifactStore(dataRoot: root).save(PipelineAssetProof(project: story.draft.header.projectID, scope: "bible", entries: [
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
        let records = try await executor.checkStoryRequests([edit], editor: editor)
        let record = try #require(records.compactMap { $0 }.first)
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
