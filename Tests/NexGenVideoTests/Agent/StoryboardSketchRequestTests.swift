import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Storyboard sketch requests carry cast, place, look, references and the user's model")
struct StoryboardSketchRequestTests {
    private typealias Context = StoryboardSketchContext

    // MARK: - Fixture: two cartoon animals, a 1960s western town, one recurring prop

    private func bible(rexAppearance: String = "short brown cartoon dog in a sheriff vest", extraLocation: Bool = false) throws -> Bible {
        var locations = [try Location(id: "main_street", name: "Main Street",
            visualPrompt: "dusty main street of a small 1960s western town", referenceImages: ["bible/locations/street.png"])]
        if extraLocation {
            locations.append(try Location(id: "saloon", name: "Saloon", visualPrompt: "wooden saloon interior",
                referenceImages: ["bible/locations/saloon.png"]))
        }
        return try Bible(project: "demo", generated: "2026-12-21", generator: "test",
            look: LookGuide(style: "flat 1960s television cartoon"),
            characters: [
                try .init(id: "cleo", name: "Cleo", visualPrompt: "tall grey cartoon cat, a slim lady in a red hat",
                    hardRecognitionTrait: "torn left ear", sheets: ["front": "bible/characters/cleo-front.png", "back": "bible/characters/cleo-back.png"]),
                try .init(id: "rex", name: "Rex", visualPrompt: rexAppearance, sheets: ["front": "bible/characters/rex-front.png"]),
            ],
            props: [try Prop(id: "letter", name: "Sealed letter", visualPrompt: "cream envelope with a red wax seal, still sealed",
                referenceImages: ["bible/props/letter.png"])],
            locations: locations)
    }

    private func header() -> PlanningArtifactHeaderV1 {
        .init(projectID: "demo", revision: 1, origin: .agentProposal, inputs: [])
    }

    private struct Beat {
        let id: String
        let scene: String
        let action: String
        let intent: String
        var composition = "centered"
    }

    private func moments(_ beats: [Beat], bible: Bible, sceneText: String = "On Main Street",
                         rows: [ContinuityRowV1]? = nil, meant: [String: [String: String]] = [:]) -> [Context.Moment] {
        let scenes = Array(Set(beats.map(\.scene))).sorted()
        let script = ScriptV1(header: header(), summary: "Story", scenes: scenes.map { scene in
            ScriptV1.Scene(id: scene, title: scene, adaptation: sceneText,
                events: beats.filter { $0.scene == scene }.map { .init(id: "event-" + $0.id, action: $0.action, treatmentBeatIDs: ["b"]) })
        })
        let board = StoryboardV2(header: header(), summary: "Story", steps: beats.map {
            .init(id: "step-" + $0.id, sceneID: $0.scene, eventIDs: ["event-" + $0.id], function: .story, action: $0.action)
        })
        let timing = StoryboardTimingV1(header: header(), timebase: .init(ticksPerSecond: 24, fpsNumerator: 24), mode: .generic,
            rangeDurationTicks: Int64(beats.count * 24), shots: beats.enumerated().map { index, beat in
                .init(id: "shot-" + beat.id, primaryStepID: "step-" + beat.id, startTicks: Int64(index * 24), durationTicks: 24,
                    framing: .init(scale: "wide", composition: beat.composition, cameraView: "eye level"),
                    moments: [.init(id: beat.id, offsetTicks: 0, intent: beat.intent)])
            })
        let entities = Context.entities(bible)
        guard let rows else { return Context.moments(storyboard: board, timing: timing, script: script, entities: entities) }
        return Context.moments(storyboard: board, timing: timing, script: script, entities: entities, rows: rows, meant: meant)
    }

    private func moment(_ intent: String, action: String, composition: String = "centered", bible: Bible,
                        sceneText: String = "On Main Street") throws -> Context.Moment {
        try #require(moments([.init(id: "m1", scene: "s1", action: action, intent: intent, composition: composition)],
            bible: bible, sceneText: sceneText).first)
    }

    // MARK: - Who and where

    @Test func aPronounBecomesTheCharacterOfItsAction() throws {
        let value = try moment("She walks past the shop windows", action: "Cleo crosses the street", bible: bible())
        #expect(value.cast.map(\.id) == ["cleo"])
        #expect(value.location?.id == "main_street")
        #expect(value.issues.isEmpty)
    }

    @Test func aPronounBesideANamedCharacterMeansTheOtherOne() throws {
        let value = try moment("Her back and hat at left foreground, Rex small at the far right end",
            action: "Cleo follows Rex", bible: bible(rexAppearance: "short brown cartoon dog in a vest"))
        #expect(Set(value.cast.map(\.id)) == ["cleo", "rex"])
        #expect(value.pronouns == ["cleo": "she"])
    }

    @Test func theContinuityRowDecidesWhoAndWhatIsShown() throws {
        let value = try #require(moments([.init(id: "m1", scene: "s1", action: "Cleo and Rex argue", intent: "She turns away, Rex off screen")],
            bible: bible(extraLocation: true), rows: [.init(targetID: "m1", shows: [
                .init(kind: .character, entityID: "cleo"), .init(kind: .location, entityID: "saloon"),
                .init(kind: .prop, entityID: "letter", holderEntityID: "cleo", holding: .held),
            ])]).first)
        #expect(value.cast.map(\.id) == ["cleo"])
        #expect(value.pronouns == ["cleo": "she"])
        #expect(value.location?.id == "saloon")
        #expect(value.props.map(\.id) == ["letter"])
        #expect(value.issues.isEmpty)
        #expect(value.notes.contains { $0.contains("Rex") })
    }

    @Test func theLockedDecisionsOfTheShownSubjectsAndNoOthersAreStated() async throws {
        func lock(_ text: String) -> [String: Attribute] { ["decision": Attribute(tag: text, locked: true)] }
        let project = try PromptComposerShotTests.project(
            ledger: Ledger(objects: ["character:cleo": lock("Cleo keeps her red hat on"), "character:cleo_base": lock("Cleo has a torn ear"), "location:saloon": lock("green saloon lamps"),
                "prop:letter": lock("the letter stays sealed"), "character:rex": lock("Rex wears a tin star"),
                "location:main_street": lock("the street clock reads noon")]))
        let editor = EditorViewModel(); editor.projectURL = project
        defer { PromptComposerShotTests.removeProject(project, editor: editor) }
        let value = try #require(moments([.init(id: "m1", scene: "s1", action: "Cleo waits", intent: "Cleo waits at the bar")],
            bible: bible(extraLocation: true), rows: [.init(targetID: "m1", shows: [
                .init(kind: .character, entityID: "cleo"), .init(kind: .location, entityID: "saloon"),
                .init(kind: .prop, entityID: "letter", holderEntityID: "cleo", holding: .held),
            ])]).first)
        let families = ContinuityFamiliesV1(variants: [.init(baseEntityID: "cleo_base", variantEntityID: "cleo", changedAttributes: [:],
            inheritedIdentityPaths: [])])
        let text = try await PromptCompiler.compile(intent: "Cleo waits at the bar", modelId: "openai/gpt-image-2", modality: .image,
            editor: editor, subjects: Context.ledgerSubjects(value, families: families)).text
        for shown in ["Cleo keeps her red hat on", "Cleo has a torn ear", "green saloon lamps", "the letter stays sealed"] { #expect(text.contains(shown)) }
        for absent in ["Rex wears a tin star", "the street clock reads noon"] { #expect(!text.contains(absent)) }
    }

    @Test func theHeldPropAndItsStateAreStatedInThePrompt() throws {
        var value = try moment("Cleo walks away", action: "Cleo walks away", bible: bible())
        value.stateText = "Sealed letter: still sealed; held by Cleo."
        let framing = StoryboardTimingV1.FramingIntent(scale: "wide", composition: "centered", cameraView: "eye level")
        for detail in Context.Detail.allCases {
            #expect(Context.setting(value, framing: framing, detail: detail).contains("held by Cleo"), "\(detail)")
        }
    }

    @Test func anAmbiguousPronounIsReportedInsteadOfGuessed() throws {
        let unclear = try Bible(project: "demo", generated: "2026-12-21", generator: "test",
            characters: [
                try .init(id: "ada", name: "Ada", visualPrompt: "round yellow cartoon bird", referenceImages: ["a.png"]),
                try .init(id: "bea", name: "Bea", visualPrompt: "thin blue cartoon bird", referenceImages: ["b.png"]),
            ],
            locations: [try Location(id: "yard", name: "Yard", visualPrompt: "yard", referenceImages: ["y.png"])])
        let value = try moment("She waves", action: "Ada meets Bea", bible: unclear)
        #expect(value.cast.isEmpty)
        #expect(value.issues.contains { $0.contains("Ada") && $0.contains("Bea") })
    }

    @Test func anUnnamedPlaceIsReportedWhenTheBibleHasSeveral() throws {
        let value = try moment("Cleo waves", action: "Cleo waves", bible: bible(extraLocation: true), sceneText: "Somewhere")
        #expect(value.location == nil)
        #expect(value.issues.contains { $0.contains("Main Street") && $0.contains("Saloon") })
    }

    @Test func aContinuityRowWithTwoPossibleCharactersAsksWhoIsMeant() throws {
        let both = try Bible(project: "demo", generated: "2026-12-21", generator: "test", characters: [
            try .init(id: "ada", name: "Ada", visualPrompt: "old lady", referenceImages: ["a.png"]),
            try .init(id: "bea", name: "Bea", visualPrompt: "young woman", referenceImages: ["b.png"]),
        ])
        let beats = [Beat(id: "m1", scene: "s1", action: "Ada meets Bea", intent: "She waves")]
        let rows = [ContinuityRowV1(targetID: "m1", shows: [.init(kind: .character, entityID: "ada"), .init(kind: .character, entityID: "bea")])]
        let open = try #require(moments(beats, bible: both, rows: rows).first)
        #expect(open.issues.contains { $0.contains("Ada or Bea") })
        let settled = try #require(moments(beats, bible: both, rows: rows, meant: ["m1": ["she": "bea"]]).first)
        #expect(settled.issues.isEmpty)
        #expect(settled.pronouns == ["bea": "she"])
    }

    @Test func aPronounAfterTwoPossibleNamesIsNeverGuessed() throws {
        let both = try Bible(project: "demo", generated: "2026-12-21", generator: "test", characters: [
            try .init(id: "ada", name: "Ada", visualPrompt: "old lady", referenceImages: ["a.png"]),
            try .init(id: "bea", name: "Bea", visualPrompt: "young woman", referenceImages: ["b.png"]),
        ])
        let beats = [Beat(id: "m1", scene: "s1", action: "Ada waves", intent: "Ada and Bea stand together. She waves")]
        let rows = [ContinuityRowV1(targetID: "m1", shows: [.init(kind: .character, entityID: "ada"), .init(kind: .character, entityID: "bea")])]
        for value in [moments(beats, bible: both, rows: rows), moments(beats, bible: both)] {
            #expect(value.first?.issues.contains { $0.contains("Ada or Bea") } == true)
        }
    }

    @Test func anExclusionTheMomentMentionsIsNamedForACheck() throws {
        let bible = try bible(rexAppearance: "brown cartoon dog, no gloves")
        #expect(Context.mentionedExclusions(try moment("Rex, wearing gloves, waves", action: "Rex waits", bible: bible)) == ["Rex: no gloves"])
        #expect(Context.mentionedExclusions(try moment("Rex waves", action: "Rex waits", bible: bible)).isEmpty)
    }

    @Test func theShortestWordingStillNamesCastAndPlaceWithinRunwaysLimit() async throws {
        let value = try moment("Cleo and Rex walk past the saloon at noon", action: "Cleo and Rex walk", bible: bible())
        let framing = StoryboardTimingV1.FramingIntent(scale: "wide", composition: "both figures left of centre", cameraView: "eye level, static")
        let references = StoryboardSketchReferences.plan(shotID: "shot-1", wanted: [binding("cleo.png", role: "character", name: "Cleo"),
            binding("rex.png", role: "character", name: "Rex"), binding("street.png", role: "location", name: "Main Street")], capacity: 3)
        let compiled = try await PromptCompiler.compile(intent: "Cleo and Rex walk past the saloon at noon", modelId: "runway/gen4_image",
            modality: .image, editor: nil, setting: Context.setting(value, framing: framing, hasReferences: true, detail: .names),
            style: String(repeating: "layered haze ", count: 45), medium: "Storyboard sketch.", referencePlan: references)
        #expect(compiled.text.contains("Location: Main Street") && compiled.text.contains("In frame: Rex"))
    }

    // MARK: - Compiled prompt

    @Test func theCompiledPromptStatesCastAppearancePlaceEraAndLook() async throws {
        let value = try moment("She walks past the shop windows", action: "Cleo crosses the street", bible: bible())
        let framing = StoryboardTimingV1.FramingIntent(scale: "wide", composition: "Cleo left of centre", cameraView: "eye level")
        let references = StoryboardSketchReferences.plan(shotID: "shot-1", wanted: [binding("cleo-front.png", role: "character", name: "Cleo")],
            capacity: 14)
        let compiled = try await PromptCompiler.compile(intent: "She walks past the shop windows",
            modelId: "fal-ai/nano-banana-2/edit", modality: .image, editor: nil,
            setting: Context.setting(value, framing: framing), style: "2D animation; flat 1960s television cartoon",
            medium: "Storyboard sketch, simply rendered in the project's own look.", referencePlan: references)
        for expected in ["Cleo", "tall grey cartoon cat", "torn left ear", "Main Street", "1960s western town",
                         "flat 1960s television cartoon", "Storyboard sketch", "Cleo left of centre", "Image 1:"] {
            #expect(compiled.text.contains(expected), "\(expected)")
        }
        #expect(!compiled.text.contains("illustration style"))
    }

    @Test func shorterWordingKeepsNamesAndDropsExclusions() throws {
        let long = String(repeating: "striped scarf, ", count: 40) + "no gloves"
        let value = try moment("Rex waits", action: "Rex waits", bible: bible(rexAppearance: "brown cartoon dog, " + long))
        let framing = StoryboardTimingV1.FramingIntent(scale: "wide", composition: "centered", cameraView: "eye level")
        let full = Context.setting(value, framing: framing), compact = Context.setting(value, framing: framing, detail: .compact)
        #expect(!full.contains("gloves"))
        #expect(Context.exclusions(value) == ["Rex: no gloves"])
        #expect(compact.contains("Rex") && compact.contains("brown cartoon dog") && !compact.contains("gloves"))
        #expect(compact.count < full.count)
    }

    // MARK: - References and order

    private func binding(_ file: String, role: String, name: String) -> FrameReferenceBindingV1 {
        .init(path: "bible/" + file, sha256: String(repeating: "a", count: 64), role: role, entityID: name.lowercased(), viewID: "",
            purpose: "match", requirementIDs: [name], isRequired: false, priority: 0)
    }

    private func project(_ paths: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sketch-refs-" + UUID().uuidString, isDirectory: true)
        for path in paths {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ProductionPlanningAcceptanceFixture.imageBytes(index: 0).write(to: url)
        }
        return root
    }

    @Test func aCarriedPropMakesTheNextSketchReferenceTheEarlierOne() throws {
        let bible = try bible()
        let all = moments([
            .init(id: "hand-over", scene: "s1", action: "Rex hands Cleo the letter", intent: "Rex hands Cleo the letter"),
            .init(id: "elsewhere", scene: "s2", action: "Rex waits", intent: "Rex waits on Main Street"),
            .init(id: "carry", scene: "s3", action: "Cleo leaves", intent: "Cleo walks away with the letter"),
        ], bible: bible)
        #expect(all[0].predecessors.isEmpty)
        #expect(all[1].predecessors.isEmpty)
        #expect(all[2].predecessors.map(\.momentID) == ["hand-over"])

        let root = try project(["bible/characters/cleo-front.png", "bible/characters/cleo-back.png", "bible/characters/rex-front.png",
            "bible/locations/street.png", "bible/props/letter.png", "storyboard/sketches/hand-over.png"])
        defer { try? FileManager.default.removeItem(at: root) }
        let earlier = try PlanningWriterIO.reference("storyboard/sketches/hand-over.png", id: "sketch", role: "core.storyboard-sketch", dataRoot: root)
        let wanted = try StoryboardSketchReferences.wanted(all[2],
            previous: [.init(predecessor: all[2].predecessors[0], label: "Previous sketch, shot 1", image: earlier)], dataRoot: root)
        #expect(wanted.map(\.path) == ["bible/characters/cleo-front.png", "bible/locations/street.png",
            "storyboard/sketches/hand-over.png", "bible/props/letter.png"])
        #expect(Context.setting(all[2], framing: .init(scale: "wide", composition: "centered", cameraView: "eye level"))
            .contains("still sealed"))
    }

    @Test func aModelLimitDropsTheLastPrioritiesVisibly() {
        let wanted = [binding("cleo.png", role: "character", name: "Cleo"), binding("street.png", role: "location", name: "Main Street"),
            binding("earlier.png", role: "previous sketch", name: "Previous sketch, shot 1"), binding("letter.png", role: "prop", name: "Sealed letter")]
        let plan = StoryboardSketchReferences.plan(shotID: "shot-1", wanted: wanted, capacity: 2)
        #expect(plan.isExecutable)
        #expect(plan.bindings.compactMap(\.requirementIDs.first) == ["Cleo", "Main Street"])
        #expect(StoryboardSketchReferences.missing(plan) == ["Previous sketch, shot 1", "Sealed letter"])
        #expect(StoryboardSketchReferences.plan(shotID: "shot-1", wanted: wanted, capacity: 0).bindings.isEmpty)
    }

    @Test func aCharacterWithoutAnApprovedImageBlocksTheSketch() throws {
        let value = try moment("Cleo waves on Main Street", action: "Cleo waves", bible: bible())
        let root = try project(["bible/locations/street.png"])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: GateBlocked.self) { try StoryboardSketchReferences.wanted(value, previous: [], dataRoot: root) }
    }

    @Test func aBatchRefusesASketchThatContinuesAnotherOfItsSketches() throws {
        func selection(_ id: String, after: [String]) -> PipelineStoryboardSketchGeneration.CompileSelection {
            let reference = CanonicalArtifactReferenceV1(id: id, role: "test", path: "script/v1.v1.json", sha256: String(repeating: "b", count: 64))
            return .init(schema: "storyboard-sketch-compilation/v1", projectKey: "demo",
                workflow: HostWorkflowKey(packID: nil, packVersion: nil, projectSchema: "core/1", manifestSchema: "test",
                    contractID: "core.production.v2", engineContract: 12),
                shotID: "shot", momentID: id, intentSHA256: "", framingSHA256: "", script: reference, compiled: reference,
                modelID: "m", modelSource: .project, references: [], predecessorMomentIDs: after)
        }
        try ToolExecutor.requireIndependentSketches([selection("a", after: []), selection("b", after: ["earlier"])])
        #expect(throws: ToolError.self) {
            try ToolExecutor.requireIndependentSketches([selection("a", after: []), selection("b", after: ["a"])])
        }
    }

    @Test func anOutputServesOnlyTheMomentAndStoryActionsItWasGeneratedFor() throws {
        func selection(_ moment: String, actions: String?) -> PipelineStoryboardSketchGeneration.CompileSelection {
            let reference = CanonicalArtifactReferenceV1(id: moment, role: "test", path: "script/v1.v1.json", sha256: String(repeating: "b", count: 64))
            return .init(schema: "storyboard-sketch-compilation/v1", projectKey: "demo",
                workflow: HostWorkflowKey(packID: nil, packVersion: nil, projectSchema: "core/1", manifestSchema: "test",
                    contractID: "core.production.v2", engineContract: 12),
                shotID: "shot", momentID: moment, intentSHA256: "same", framingSHA256: "same", script: reference, compiled: reference,
                modelID: "m", modelSource: .project, references: [], predecessorMomentIDs: [], actionsSHA256: actions)
        }
        func check(_ generated: String?, _ target: String, moment: String = "a", isAssigned: Bool = false) throws {
            try PipelineStoryboardSketchGeneration.requireSameMoment(selection("a", actions: generated), selection(moment, actions: target), isAssigned: isAssigned)
        }
        try check("run", "run")
        #expect(throws: GateBlocked.self) { try check("run", "run", moment: "b") }
        #expect(throws: GateBlocked.self) { try check("run", "hide") }
        // Compiled before story steps were recorded: a new assignment is refused, a sketch assigned that way stays.
        #expect(throws: GateBlocked.self) { try check(nil, "run") }
        try check(nil, "run", isAssigned: true)
        #expect(throws: GateBlocked.self) { try check(nil, "run", moment: "b", isAssigned: true) }

        let current = selection("a", actions: "run")
        func isCurrent(_ value: PipelineStoryboardSketchGeneration.CompileSelection, shown: String?) -> Bool {
            PipelineStoryboardSketchGeneration.requestIsCurrent(value, actionsSHA256: "run", shownSHA256: shown)
        }
        #expect(isCurrent(current, shown: nil))
        // The Storyboard has rows, but the request does not say what it showed.
        #expect(!isCurrent(current, shown: "resolved-now"))
        #expect(!isCurrent(selection("a", actions: nil), shown: nil))
        #expect(!isCurrent(selection("a", actions: "hide"), shown: nil))
        var recorded = current
        recorded.shownSHA256 = "resolved-now"
        #expect(isCurrent(recorded, shown: "resolved-now"))
        #expect(!isCurrent(recorded, shown: "resolved-later"))
    }

    @Test func aSketchReopensWhenOnlyTheHolderOfItsPropChanges() throws {
        let image = CanonicalArtifactReferenceV1(id: "sketch", role: "core.storyboard-sketch", path: "storyboard/sketches/carry.png",
            sha256: String(repeating: "c", count: 64))
        let moment = StoryboardTimingV1.Moment(id: "carry", offsetTicks: 0, intent: "Cleo walks away with the letter")
        func row(holder: String) -> ContinuityRowV1 {
            .init(targetID: "carry", shows: [.init(kind: .character, entityID: "cleo"), .init(kind: .character, entityID: "rex"),
                .init(kind: .prop, entityID: "letter", holderEntityID: holder, holding: .held)])
        }
        typealias Shown = PipelineStoryboardSketchAssignments.Shown
        let canon = ContinuityCanonV1(bible: nil)
        let cleo = try Shown(row(holder: "cleo"), canon: canon), rex = try Shown(row(holder: "rex"), canon: canon)
        func stands(_ recorded: String?, now: Shown?) -> Bool {
            PipelineStoryboardSketchAssignments.stands(entry(shown: recorded), moment: moment, actionsSHA256: "actions", shown: now)
        }
        func entry(shown: String?) -> PipelineStoryboardSketchAssignments.Entry {
            .init(shotID: "shot", momentID: "carry", asset: .init(image: image, proof: image), replacedProofSHA256: nil,
                actionsSHA256: "actions", shownSHA256: shown)
        }
        #expect(stands(cleo.sha256, now: cleo))
        #expect(!stands(cleo.sha256, now: rex))
        #expect(!stands(cleo.sha256, now: nil))
        // Recorded by a build that knew only the row: the row decides.
        #expect(stands(cleo.rowSHA256, now: cleo))
        #expect(!stands(cleo.rowSHA256, now: rex))
        // Assigned before the row was recorded: text, framing and story steps decide, and what its request stated.
        #expect(stands(nil, now: rex))
    }

    @Test func aSketchReopensWhenTheHolderOrStateComesFromTheBibleAndChangesThere() throws {
        let row = ContinuityRowV1(targetID: "carry", shows: [.init(kind: .prop, entityID: "letter", stateID: "letter_sealed")])
        func shown(holder: String, condition: String = "sealed") throws -> String {
            try PipelineStoryboardSketchAssignments.Shown(row, canon: ContinuityCanonV1(bible: nil, states: [
                .init(stateID: "letter_sealed", entityID: "letter", description: "cream envelope", condition: condition, holderEntityID: holder)])).sha256
        }
        #expect(try shown(holder: "cleo") == shown(holder: "cleo"))
        #expect(try shown(holder: "cleo") != shown(holder: "rex"))
        #expect(try shown(holder: "cleo") != shown(holder: "cleo", condition: "opened"))
    }

    @Test func anEarlierAssignmentReopensOnlyWhenItsRequestStatedAnotherStateOrHolder() throws {
        let bible = try bible()
        let row = ContinuityRowV1(targetID: "carry", shows: [.init(kind: .character, entityID: "cleo"),
            .init(kind: .prop, entityID: "letter", stateID: "letter_sealed")])
        func canon(holder: String?, condition: String = "sealed") -> ContinuityCanonV1 {
            ContinuityCanonV1(bible: bible, states: [.init(stateID: "letter_sealed", entityID: "letter", description: "cream envelope",
                condition: condition, holderEntityID: holder)])
        }
        func shown(_ canon: ContinuityCanonV1) throws -> PipelineStoryboardSketchAssignments.Shown { try .init(row, canon: canon) }
        /// The setting a request recorded in its compiled prompt.
        func recorded(_ stateText: String) throws -> String {
            var value = try moment("Cleo walks away", action: "Cleo walks away", bible: bible)
            value.stateText = stateText
            let setting = Context.setting(value, framing: .init(scale: "wide", composition: "centered", cameraView: "eye level"), look: "ink")
            return try ProductionCompiledPromptStore.imageSetting(ProductionCompiledPromptStore.imageIR(payload: PromptPayload(subject: "Cleo walks away", setting: setting)))
        }
        func text(_ canon: ContinuityCanonV1) -> String { ContinuityTextV1.lines(row.appearances(role: nil), canon: canon).joined(separator: " ") }
        let request = try recorded(text(canon(holder: "cleo")))
        #expect(request.contains("held by"))
        #expect(try !shown(canon(holder: "cleo")).isContradicted(by: request))
        #expect(try shown(canon(holder: "rex")).isContradicted(by: request))
        #expect(try shown(canon(holder: nil)).isContradicted(by: request))
        #expect(try shown(canon(holder: "cleo", condition: "opened")).isContradicted(by: request))
        #expect(try shown(canon(holder: "cleo")).isContradicted(by: recorded(text(canon(holder: "cleo", condition: "sealed with wax")))))
        #expect(try shown(canon(holder: "cleo")).isContradicted(by: recorded(text(canon(holder: nil)))))
        // Nothing stated, or a holder name the Bible no longer has: no evidence of a change.
        #expect(try !shown(canon(holder: "rex")).isContradicted(by: recorded("")))
        let former = ContinuityCanonV1(bible: bible, states: [.init(stateID: "letter_sealed", entityID: "letter", description: "cream envelope",
            condition: "sealed", holderEntityID: "former name")])
        #expect(try !shown(canon(holder: "rex")).isContradicted(by: recorded(text(former))))
    }

    @Test func aOneTimeModelThatNoLongerRunsGivesWayInCompilationAndReservation() throws {
        let service = AgentService(refreshBackendStatusOnInit: false), session = UUID()
        func choice(isRunnable: (String) -> Bool) -> OneTimeModelChoice? {
            PipelineStoryboardSketchModel.oneTimeChoice(service: service, sessionID: session, references: true, isRunnable: isRunnable)
        }
        service.rememberOneTimeModelChoice(.init(sessionID: session, task: .imageEdit, modelID: "off/edit"))
        #expect(choice { _ in true }?.modelID == "off/edit")
        #expect(choice { $0 != "off/edit" } == nil)
        service.rememberOneTimeModelChoice(.init(sessionID: session, task: .imageConcept, modelID: "on/concept"))
        #expect(choice { _ in true }?.task == .imageEdit)
        #expect(choice { $0 != "off/edit" }?.task == .imageConcept)
        #expect(PipelineStoryboardSketchModel.oneTimeChoice(service: service, sessionID: UUID(), references: true, isRunnable: { _ in true }) == nil)

        // The project's own choice counts once the one-time model is off.
        let editor = EditorViewModel(agentService: service)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sketch-once-" + UUID().uuidString, isDirectory: true)
        editor.setPreferredModel("on/project", for: .imageConcept)
        #expect(PipelineStoryboardSketchModel.choice(editor: editor, sessionID: session, dataRoot: root, references: true, catalog: ModelCatalog(),
            isRunnable: { $0 == "on/project" }) == PipelineStoryboardSketchModel.Choice(modelID: "on/project", source: .project))
    }

    @Test func aSketchReopensWhenAnAnchorItReferencedChanged() throws {
        let bible = try bible()
        let root = try project(["bible/characters/rex-front.png"])
        defer { try? FileManager.default.removeItem(at: root) }
        let sheet = root.appendingPathComponent("bible/characters/rex-front.png")
        let rex = FrameReferenceBindingV1(path: "bible/characters/rex-front.png", sha256: try FileDigest.sha256(of: sheet), role: "character",
            entityID: "rex", viewID: "front", purpose: "match", requirementIDs: ["Rex"], isRequired: false, priority: 0)
        let earlier = FrameReferenceBindingV1(path: "storyboard/sketches/missing.png", sha256: String(repeating: "d", count: 64),
            role: StoryboardSketchReferences.previousSketchRole, entityID: "hand-over", viewID: "", purpose: "keep",
            requirementIDs: ["Previous sketch, shot 1"], isRequired: false, priority: 2)
        #expect(PipelineStoryboardSketchAssignments.anchorsCurrent([rex, earlier], bible: bible, dataRoot: root))
        #expect(!PipelineStoryboardSketchAssignments.anchorsCurrent([rex], bible: nil, dataRoot: root))
        let moved = FrameReferenceBindingV1(path: rex.path, sha256: rex.sha256, role: "character", entityID: "cleo", viewID: "front",
            purpose: "match", requirementIDs: ["Cleo"], isRequired: false, priority: 0)
        #expect(!PipelineStoryboardSketchAssignments.anchorsCurrent([moved], bible: bible, dataRoot: root))
        try ProductionPlanningAcceptanceFixture.imageBytes(index: 1).write(to: sheet)
        #expect(!PipelineStoryboardSketchAssignments.anchorsCurrent([rex], bible: bible, dataRoot: root))
    }

    // MARK: - Model

    private func catalog() throws -> ModelCatalog {
        let catalog = ModelCatalog()
        catalog.load(entries: try ["fal-ai/nano-banana-2", "fal-ai/nano-banana-2/edit", "fal-ai/nano-banana-pro/edit", "fal-ai/flux/schnell"]
            .map { id in try #require(FalModelRegistry.model(for: id)?.entry) })
        catalog.applyDiscovered(FalModelRegistry.liveEntries(availableModelIds: Set(catalog.image.map(\.id))), for: .fal)
        return catalog
    }

    private func index(_ catalog: ModelCatalog) async -> ModelCatalogIndex {
        await catalog.currentIndex(activation: ProviderActivation(active: [.init(provider: .fal, transport: .api)]))
    }

    @Test func referencesUseTheReferenceEndpointOfTheChosenModelOnly() async throws {
        let catalog = try catalog(), index = await index(catalog)
        let variant = PipelineStoryboardSketchModel.variant(of: "fal-ai/nano-banana-2", references: true, index: index, catalog: catalog, isEnabled: { _ in true })
        #expect(variant?.id == "fal-ai/nano-banana-2/edit")
        let back = PipelineStoryboardSketchModel.variant(of: "fal-ai/nano-banana-2/edit", references: false, index: index, catalog: catalog, isEnabled: { _ in true })
        #expect(back?.id == "fal-ai/nano-banana-2")
        let none = PipelineStoryboardSketchModel.variant(of: "fal-ai/flux/schnell", references: true, index: index, catalog: catalog, isEnabled: { _ in true })
        #expect(none?.id == "fal-ai/flux/schnell")
        #expect(!PipelineStoryboardSketchModel.isSameModel("fal-ai/nano-banana-pro/edit", "fal-ai/nano-banana-2", index: index))
    }

    @Test func aDisabledReferenceEndpointIsNotChosenForTheSketch() async throws {
        let catalog = try catalog(), index = await index(catalog)
        let variant = PipelineStoryboardSketchModel.variant(of: "fal-ai/nano-banana-2", references: true, index: index, catalog: catalog,
            isEnabled: { $0 != "fal-ai/nano-banana-2/edit" })
        #expect(variant?.id == "fal-ai/nano-banana-2")
        for (model, references) in [("fal-ai/nano-banana-2", false), ("fal-ai/flux/schnell", true), ("fal-ai/nano-banana-pro/edit", true)] {
            #expect(PipelineStoryboardSketchModel.variant(of: model, references: references, index: index, catalog: catalog,
                isEnabled: { $0 != model }) == nil, "\(model) is disabled")
        }
    }

    @Test func withoutAnEditingModelTheChoiceOffersTextToImageModels() async throws {
        let catalog = ModelCatalog()
        catalog.load(entries: [try #require(FalModelRegistry.model(for: "fal-ai/flux/schnell")?.entry)])
        catalog.applyDiscovered(FalModelRegistry.liveEntries(availableModelIds: Set(catalog.image.map(\.id))), for: .fal)
        let state = ModelSetupState(index: await index(catalog), choices: ModelSetupChoices(), protectedIDs: [])
        let offered = PipelineStoryboardSketchModel.offeredChoices(references: true, state: state)
        #expect(offered?.task == .imageConcept)
        #expect(offered?.choices.contains("fal-ai/flux/schnell") == true)
    }

    @Test func onlyAUserChoiceNamesTheSketchModel() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sketch-model-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = try catalog()
        let editor = EditorViewModel(agentService: AgentService(refreshBackendStatusOnInit: false))
        func brief(_ model: FrameImageModel?, other: String? = nil) throws {
            let value = try Brief(project: "demo", generated: "2026-12-21", mission: .demo, targetPlatform: "web", aspectRatio: .landscape16x9,
                projectMode: "beat", frameImageModel: model ?? .googleGemini3Pro, frameImageModelOther: other, conceptType: .abstract,
                visualMedium: .liveActionRealistic, figures: .none, lyricsIntegration: .ignored)
            try YAMLArtifactStore(dataRoot: root).save(value, to: PipelineLayout.briefFile)
        }
        func standing() -> PipelineStoryboardSketchModel.Choice? {
            PipelineStoryboardSketchModel.standing(editor: editor, dataRoot: root, references: true, catalog: catalog)
        }
        try brief(nil)
        #expect(standing() == nil)
        try brief(.other, other: "fal-ai/nano-banana-pro/edit")
        #expect(standing() == PipelineStoryboardSketchModel.Choice(modelID: "fal-ai/nano-banana-pro/edit", source: .brief))
        editor.setPreferredModel("fal-ai/nano-banana-2", for: .imageConcept)
        #expect(standing() == PipelineStoryboardSketchModel.Choice(modelID: "fal-ai/nano-banana-2", source: .project))
        // A preferred editing model that no longer runs gives way to the text-to-image model the user chose instead.
        editor.setPreferredModel("fal-ai/nano-banana-pro/edit", for: .imageEdit)
        #expect(standing() == PipelineStoryboardSketchModel.Choice(modelID: "fal-ai/nano-banana-pro/edit", source: .project))
        #expect(PipelineStoryboardSketchModel.standing(editor: editor, dataRoot: root, references: true, catalog: catalog,
            isRunnable: { $0 != "fal-ai/nano-banana-pro/edit" }) == PipelineStoryboardSketchModel.Choice(modelID: "fal-ai/nano-banana-2", source: .project))
    }

    // MARK: - The tools in Shot List

    private typealias Fixture = ProductionPlanningAcceptanceFixture

    /// Stands in for the agent runtime: a host follow-up handed to it starts the chat's next turn.
    @MainActor
    private final class HostFollowUps {
        private(set) var sent: [String] = []

        func send(_ text: String, imageBlocks: [[String: Any]]) -> Bool {
            sent.append(text)
            return true
        }
    }

    /// A project in Shot List whose first shot has two moments, so the second continues the first.
    private func shotListProject(agentService: AgentService? = nil) async throws -> Fixture.Context {
        let context = try await Fixture.makeScript(agentService: agentService)
        var ready = false
        defer { if !ready { context.document.close() } }
        try await Fixture.approve("script", in: context)
        let board = try await Fixture.writeStoryboard(in: context)
        let shots = board.timing.shots.enumerated().map { index, shot in
            let extra = index == 0
                ? [StoryboardTimingV1.Moment(id: "moment-1b", offsetTicks: shot.durationTicks / 2, intent: "The circle rests at the right edge")] : []
            return PipelineStoryboardBundleWriter.ShotProposal(id: shot.id, primaryStepID: shot.primaryStepID,
                additionalStepIDs: shot.additionalStepIDs, startTicks: shot.startTicks, durationTicks: shot.durationTicks,
                cameraID: shot.cameraID, framing: shot.framing, moments: shot.moments + extra)
        }
        let proposal = PipelineStoryboardBundleWriter.Proposal(summary: board.storyboard.summary, steps: board.storyboard.steps,
            bindings: board.causality.bindings, timebase: board.timing.timebase, mode: board.timing.mode,
            rangeStartTicks: board.timing.rangeStartTicks, rangeDurationTicks: board.timing.rangeDurationTicks, audio: nil, shots: shots,
            continuity: shots.flatMap(\.moments).map { .init(targetID: $0.id, shows: []) })
        try await Fixture.run("write_storyboard_bundle", args: ["origin": "agentRevision", "proposal": try Fixture.object(proposal)], in: context)
        try await Fixture.approve("storyboard", in: context)
        _ = try await Fixture.writeShotPlanning(in: context)
        try await Fixture.approve("shot_planning", in: context)
        try await Fixture.writeBible(in: context)
        _ = try await Fixture.prepareAssets(in: context)
        try await Fixture.approve("bible", in: context)
        ready = true
        return context
    }

    @Test func sketchesRunOnTheUsersModelAndReferenceTheirAcceptedPredecessor() async throws {
        let followUps = HostFollowUps()
        let context = try await shotListProject(agentService: AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            embeddedHostFollowUpSender: followUps.send, runtimeReadinessOverride: { nil }))
        defer { context.document.close() }
        let editor = context.editor, service = editor.agentService
        let catalog = ModelCatalog()
        let entries = FalModelRegistry.liveEntries(availableModelIds: ["fal-ai/nano-banana-2", "fal-ai/nano-banana-2/edit", "fal-ai/flux/schnell"])
            .filter { $0.kind == .image }
        catalog.load(entries: entries)
        catalog.applyDiscovered(entries, for: .fal)
        let executor = ToolExecutor(editor: editor,
            providerActivation: { ProviderActivation(active: [.init(provider: .fal, transport: .api)]) },
            modelCatalog: catalog, catalogReadiness: { true }, catalogDiscoveryProgress: { .idle }, modelAvailability: ModelAvailabilityGate(),
            isModelEnabled: { _ in true }, modelSetupChoices: { ModelSetupChoices() },
            generationQuoteLoader: { _, _ in GenerationPackageFixture.money(0.1) })
        let board = try PlanningWriterIO.sketchedStoryboard(dataRoot: context.dataRoot)
        let shot = try #require(board.timing.shots.first)
        func compile(_ moment: String, model: String? = nil) async -> ToolResult {
            var args: [String: Any] = ["shot_id": shot.id, "moment_id": moment, "expected_fingerprint": board.fingerprint]
            args["model"] = model
            return await executor.execute(name: "compile_storyboard_sketch", args: args)
        }
        func object(_ result: ToolResult) throws -> [String: Any] {
            #expect(!result.isError, "\(ToolHarness.textOf(result))")
            return try #require(try JSONSerialization.jsonObject(with: Data(ToolHarness.textOf(result).utf8)) as? [String: Any])
        }

        // Without a choice the user is asked, whatever the agent names.
        let asked = await compile("moment-1", model: "fal-ai/flux/schnell")
        #expect(asked.turnDisposition == .suspendTurn, "\(ToolHarness.textOf(asked))")
        #expect(service.pendingDialog?.modelChoice != nil)
        #expect(service.dialogChoiceSelections[ProjectModelChoicePlan.scopeSection] == [ProjectModelChoicePlan.Scope.always.rawValue])
        service.abandonDialog()

        // "This Time Only" pays for one sketch, not for a batch of them.
        if service.currentSessionId == nil { service.newChat() }
        let session = try #require(service.currentSessionId), origin = ToolCallOrigin.inAppChat(sessionID: session)
        service.rememberOneTimeModelChoice(.init(sessionID: session, task: .imageConcept, modelID: "fal-ai/nano-banana-2"))
        var once: [[String: Any]] = []
        for (shotID, momentID) in [(shot.id, "moment-1"), (board.timing.shots[1].id, "moment-2")] {
            let value = try object(await executor.execute(name: "compile_storyboard_sketch", args: ["shot_id": shotID,
                "moment_id": momentID, "expected_fingerprint": board.fingerprint], origin: origin))
            once.append(["tool": "generate_image", "purpose": momentID, "request": ["prompt": try #require(value["compiledPrompt"]),
                "compileToken": try #require(value["compileToken"]), "shotId": "none", "aspectRatio": "16:9", "numImages": 1,
                "storyboardCompileReceipt": try #require(value["storyboardCompileReceipt"])]])
        }
        let single = await executor.execute(name: "prepare_generation_batch",
            args: ["requestID": UUID().uuidString, "items": [once[0]]], origin: origin)
        #expect(!single.isError, "\(ToolHarness.textOf(single))")
        #expect(service.oneTimeModelChoices.first?.reservedBy != nil)
        editor.generationBatchCoordinator.decline(editor: editor)
        #expect(service.oneTimeModelChoices.first?.reservedBy == nil)
        // The decline goes back to this chat as a host follow-up; only the agent's next turn may call tools again.
        var waits = 0
        while followUps.sent.isEmpty, waits < 1_000 { await Task.yield(); waits += 1 }
        #expect(followUps.sent.count == 1)
        #expect(followUps.sent.first?.contains("The user declined the generation batch") == true)
        #expect(!service.hasPendingHostFollowUp)
        let both = await executor.execute(name: "prepare_generation_batch", args: ["requestID": UUID().uuidString, "items": once], origin: origin)
        #expect(both.isError)
        #expect(ToolHarness.textOf(both).contains("covers one sketch"))
        #expect(editor.generationBatchCoordinator.pending == nil)

        editor.setPreferredModel("fal-ai/nano-banana-2", for: .imageConcept)
        let refused = await compile("moment-1", model: "fal-ai/flux/schnell")
        #expect(refused.isError)
        #expect(ToolHarness.textOf(refused).contains("the user chose"))

        // The later moment waits for the earlier one.
        let early = await compile("moment-1b")
        #expect(early.isError)
        #expect(ToolHarness.textOf(early).contains("moment-1 in shot 1"))
        let first = try object(await compile("moment-1"))
        #expect((first["compiledPrompt"] as? String)?.contains("realistic live action") == true)
        #expect((first["references"] as? [String])?.isEmpty == true)

        let image = FileManager.default.temporaryDirectory.appendingPathComponent("sketch-" + UUID().uuidString + ".png")
        try Fixture.imageBytes(index: 0).write(to: image)
        defer { try? FileManager.default.removeItem(at: image) }
        let accepted = try await PipelineStoryboardEditor.attachImage(from: image, shotID: shot.id, momentID: "moment-1",
            expectedFingerprint: board.fingerprint, editor: editor)
        let sketch = try #require(accepted.timing.shots.first?.moments.first?.asset).image
        let second = try object(await compile("moment-1b"))
        #expect(second["continues_moments"] as? [String] == ["moment-1"])
        #expect(second["references"] as? [String] == ["Previous sketch, shot 1"])

        // The request itself carries the image, although the agent passed none.
        let request: [String: Any] = ["prompt": try #require(second["compiledPrompt"]), "compileToken": try #require(second["compileToken"]),
            "shotId": "none", "storyboardCompileReceipt": try #require(second["storyboardCompileReceipt"]),
            "aspectRatio": "16:9", "numImages": 1]
        let prepared = await executor.execute(name: "prepare_generation_batch", args: ["requestID": UUID().uuidString,
            "items": [["tool": "generate_image", "purpose": "Shot 1, moment 2", "request": request]]])
        #expect(!prepared.isError, "\(ToolHarness.textOf(prepared))")
        let item = try #require(editor.generationBatchCoordinator.pending?.payload.items.first)
        #expect(item.package.payload.target.modelId == "fal-ai/nano-banana-2/edit")
        #expect(item.package.payload.references.map(\.sourceSHA256) == [sketch.sha256])
        try await item.package.requireCurrentContext(editor: editor)

        // A prepared request is not sent once its earlier sketch was replaced.
        editor.generationBatchCoordinator.decline(editor: editor)
        try Fixture.imageBytes(index: 1).write(to: image)
        _ = try await PipelineStoryboardEditor.attachImage(from: image, shotID: shot.id, momentID: "moment-1",
            expectedFingerprint: board.fingerprint, editor: editor)
        await #expect(throws: (any Error).self) { try await item.package.requireCurrentContext(editor: editor) }
    }

    @Test func approvingASketchRevealsTheStoryboardWhereItLandsNotTheShotList() async throws {
        let suite = "ngv-sketch-reveal-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let followUps = HostFollowUps()
        let context = try await shotListProject(agentService: AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            embeddedHostFollowUpSender: followUps.send, runtimeReadinessOverride: { nil }))
        defer { context.document.close() }
        let editor = context.editor, service = editor.agentService
        let catalog = ModelCatalog()
        let entries = FalModelRegistry.liveEntries(availableModelIds: ["fal-ai/nano-banana-2", "fal-ai/nano-banana-2/edit"])
            .filter { $0.kind == .image }
        catalog.load(entries: entries)
        catalog.applyDiscovered(entries, for: .fal)
        let executor = ToolExecutor(editor: editor,
            providerActivation: { ProviderActivation(active: [.init(provider: .fal, transport: .api)]) },
            modelCatalog: catalog, catalogReadiness: { true }, catalogDiscoveryProgress: { .idle }, modelAvailability: ModelAvailabilityGate(),
            isModelEnabled: { _ in true }, modelSetupChoices: { ModelSetupChoices() },
            generationQuoteLoader: { _, _ in GenerationPackageFixture.money(0.1) }, spendApprovalDefaults: defaults)
        editor.setPreferredModel("fal-ai/nano-banana-2", for: .imageConcept)
        if service.currentSessionId == nil { service.newChat() }
        let origin = ToolCallOrigin.inAppChat(sessionID: try #require(service.currentSessionId))
        let board = try PlanningWriterIO.sketchedStoryboard(dataRoot: context.dataRoot)
        let shot = try #require(board.timing.shots.first)
        func sketchRequest() async throws -> [String: Any] {
            let compiled = await executor.execute(name: "compile_storyboard_sketch", args: ["shot_id": shot.id, "moment_id": "moment-1",
                "expected_fingerprint": board.fingerprint], origin: origin)
            #expect(!compiled.isError, "\(ToolHarness.textOf(compiled))")
            let value = try #require(try JSONSerialization.jsonObject(with: Data(ToolHarness.textOf(compiled).utf8)) as? [String: Any])
            return ["prompt": try #require(value["compiledPrompt"]), "compileToken": try #require(value["compileToken"]),
                "shotId": "none", "storyboardCompileReceipt": try #require(value["storyboardCompileReceipt"]),
                "aspectRatio": "16:9", "numImages": 1]
        }

        let prepared = await executor.execute(name: "prepare_generation_batch", args: ["requestID": UUID().uuidString,
            "items": [["tool": "generate_image", "purpose": "Shot 1, moment 1", "request": try await sketchRequest()]]], origin: origin)
        #expect(!prepared.isError, "\(ToolHarness.textOf(prepared))")
        let batch = try #require(editor.generationBatchCoordinator.pending)
        #expect(batch.payload.phase == "shotlist")
        #expect(batch.resultSurfacePhase == "storyboard")
        editor.selectProductionPhase("shotlist")
        editor.revealPendingGenerationResult()
        #expect(editor.productionSelectedPhase == "storyboard")
        editor.generationBatchCoordinator.decline(editor: editor)
        var waits = 0
        while followUps.sent.isEmpty, waits < 1_000 { await Task.yield(); waits += 1 }
        #expect(!service.hasPendingHostFollowUp)

        // The same sketch approved on its own card reveals the Storyboard too.
        let single = await executor.execute(name: "generate_image", args: try await sketchRequest(), origin: origin)
        #expect(single.turnDisposition == .suspendTurn, "\(ToolHarness.textOf(single))")
        #expect(service.pendingSpendApproval != nil)
        #expect(service.pendingSpendPhase == "shotlist")
        #expect(service.pendingSpendResultPhase == "storyboard")
        editor.selectProductionPhase("shotlist")
        editor.revealPendingGenerationResult()
        #expect(editor.productionSelectedPhase == "storyboard")
        service.declineSpend()
        #expect(service.pendingSpendResultPhase == nil)
    }

    @MainActor private final class QuoteStep {
        var run: (() throws -> Void)?
    }

    @Test func aBibleChangedWhileABatchIsPreparedNeverReachesTheReview() async throws {
        let context = try await shotListProject()
        defer { context.document.close() }
        let editor = context.editor, root = context.dataRoot, step = QuoteStep()
        let catalog = ModelCatalog()
        let entries = FalModelRegistry.liveEntries(availableModelIds: ["fal-ai/nano-banana-2", "fal-ai/nano-banana-2/edit"])
            .filter { $0.kind == .image }
        catalog.load(entries: entries)
        catalog.applyDiscovered(entries, for: .fal)
        let executor = ToolExecutor(editor: editor,
            providerActivation: { ProviderActivation(active: [.init(provider: .fal, transport: .api)]) },
            modelCatalog: catalog, catalogReadiness: { true }, catalogDiscoveryProgress: { .idle }, modelAvailability: ModelAvailabilityGate(),
            isModelEnabled: { _ in true }, modelSetupChoices: { ModelSetupChoices() },
            generationQuoteLoader: { _, _ in
                try step.run?()
                step.run = nil
                return GenerationPackageFixture.money(0.1)
            })
        editor.setPreferredModel("fal-ai/nano-banana-2", for: .imageConcept)
        let board = try PlanningWriterIO.sketchedStoryboard(dataRoot: root)
        let shot = try #require(board.timing.shots.first)
        let compiled = await executor.execute(name: "compile_storyboard_sketch", args: ["shot_id": shot.id, "moment_id": "moment-1",
            "expected_fingerprint": board.fingerprint])
        #expect(!compiled.isError, "\(ToolHarness.textOf(compiled))")
        let value = try #require(try JSONSerialization.jsonObject(with: Data(ToolHarness.textOf(compiled).utf8)) as? [String: Any])
        let request: [String: Any] = ["prompt": try #require(value["compiledPrompt"]), "compileToken": try #require(value["compileToken"]),
            "shotId": "none", "storyboardCompileReceipt": try #require(value["storyboardCompileReceipt"]), "aspectRatio": "16:9", "numImages": 1]
        func prepare() async -> ToolResult {
            await executor.execute(name: "prepare_generation_batch", args: ["requestID": UUID().uuidString,
                "items": [["tool": "generate_image", "purpose": "Shot 1, moment 1", "request": request]]])
        }

        let look = try ProjectLocalFile.resolve("production_design/refs/lighting.png", dataRoot: root), bytes = try Data(contentsOf: look)
        step.run = { try Data("changed".utf8).write(to: look) }
        let refused = await prepare()
        #expect(step.run == nil, "The price was not read while the batch was prepared")
        #expect(refused.isError)
        #expect(editor.generationBatchCoordinator.pending == nil)

        try bytes.write(to: look)
        let prepared = await prepare()
        #expect(!prepared.isError, "\(ToolHarness.textOf(prepared))")
        let pending = try #require(editor.generationBatchCoordinator.pending)

        // Sending: the check away from the main actor is the one that counts, so the images are not read a second time.
        editor.generationBatchCoordinator.providerActivation = { ProviderActivation(active: [.init(provider: .fal, transport: .api)]) }
        editor.generationBatchCoordinator.modelCatalog = catalog
        editor.generationBatchCoordinator.decline(editor: editor)
        _ = try await GenerationBatchStore.approve(pending, editor: editor)
        let item = try #require(pending.payload.items.first)
        let authorization = GenerationBatchAuthorization(batchID: pending.id, itemID: item.id)
        _ = try await GenerationController.restoreApprovedBatchItem(authorization, editor: editor)
        let confirmed = try #require(try await authorization.confirmedBible(editor: editor))
        try Data("changed".utf8).write(to: look)
        try authorization.requireQueued(package: item.package, editor: editor, bible: confirmed)
        #expect(throws: ToolError.self) { try authorization.requireQueued(package: item.package, editor: editor) }
        await #expect(throws: ToolError.self) { try await GenerationController.restoreApprovedBatchItem(authorization, editor: editor) }
    }

    @Test func aSketchOfAnEarlierMomentTextIsJudgedAndRepeatedButNotAssigned() async throws {
        let context = try await shotListProject()
        defer { context.document.close() }
        let editor = context.editor, root = context.dataRoot
        let shot = try #require(PlanningWriterIO.sketchedStoryboard(dataRoot: root).timing.shots.first)
        var input = GenerationInput(prompt: "The circle rests.", model: "fixture-image", duration: 0, aspectRatio: "16:9")
        input.promptShotId = "none"
        input.storyboardCompileReceipt = try PipelineStoryboardSketchGeneration.CompileSelection.store(shotID: shot.id, momentID: "moment-1",
            intentSHA256: FileDigest.sha256(of: Data("The circle rests".utf8)), dataRoot: root)
        let url = try #require(editor.workingRoot).appendingPathComponent(Project.mediaDirectoryName).appendingPathComponent("earlier-sketch.png")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Fixture.imageBytes(index: 0).write(to: url)
        let sha256 = try FileDigest.sha256(of: url)
        let earlier = MediaAsset(id: "earlier-sketch", url: url, type: .image, name: "Sketch", generationInput: input)
        editor.mediaAssets.append(earlier)
        editor.recordFixtureRun(of: earlier)

        var next = input
        next.prompt = "The circle leaves."
        next.retake = GenerationRetake(previousAssetID: "earlier-sketch", previousSHA256: sha256, cause: .wording,
            finding: "The sketch shows the earlier moment.", change: "The new moment text.")
        let history = try #require(await GenerationRunHistory.load(editor: editor))
        func check() throws {
            try GenerationRetake.requireChecked(target: .moment(shotID: shot.id, momentID: "moment-1"), input: next, history: history)
        }
        #expect(throws: GenerationRequestError.self) { try check() }
        try await ImageVerdictFixture.recordMatches([(media: "earlier-sketch",
            subject: .init(kind: .sketch, entityID: "moment-1", name: "moment-1"))], in: context)
        try check()
        #expect(throws: GateBlocked.self) {
            try ImageVerdictReview.load(dataRoot: root).requireSketch(sha256: sha256, mediaID: "earlier-sketch", shotID: shot.id, momentID: "moment-1")
        }
    }

    @Test func aGeneratedSketchIsNotAssignedToAnotherMoment() async throws {
        let context = try await shotListProject()
        defer { context.document.close() }
        let editor = context.editor
        let catalog = ModelCatalog()
        let entries = FalModelRegistry.liveEntries(availableModelIds: ["fal-ai/nano-banana-2", "fal-ai/nano-banana-2/edit"])
            .filter { $0.kind == .image }
        catalog.load(entries: entries)
        catalog.applyDiscovered(entries, for: .fal)
        let executor = ToolExecutor(editor: editor,
            providerActivation: { ProviderActivation(active: [.init(provider: .fal, transport: .api)]) },
            modelCatalog: catalog, catalogReadiness: { true }, catalogDiscoveryProgress: { .idle }, modelAvailability: ModelAvailabilityGate(),
            isModelEnabled: { _ in true }, modelSetupChoices: { ModelSetupChoices() },
            generationQuoteLoader: { _, _ in GenerationPackageFixture.money(0.1) })
        editor.setPreferredModel("fal-ai/nano-banana-2", for: .imageConcept)
        let board = try PlanningWriterIO.sketchedStoryboard(dataRoot: context.dataRoot)
        func compile(_ momentID: String, shot index: Int) async throws -> [String: Any] {
            let result = await executor.execute(name: "compile_storyboard_sketch", args: ["shot_id": board.timing.shots[index].id,
                "moment_id": momentID, "expected_fingerprint": board.fingerprint])
            try #require(!result.isError, "\(ToolHarness.textOf(result))")
            return try #require(try JSONSerialization.jsonObject(with: Data(ToolHarness.textOf(result).utf8)) as? [String: Any])
        }
        let first = try await compile("moment-1", shot: 0), other = try await compile("moment-2", shot: 1)
        let request: [String: Any] = ["prompt": try #require(first["compiledPrompt"]), "compileToken": try #require(first["compileToken"]),
            "shotId": "none", "storyboardCompileReceipt": try #require(first["storyboardCompileReceipt"]), "aspectRatio": "16:9", "numImages": 1]
        let prepared = await executor.execute(name: "prepare_generation_batch", args: ["requestID": UUID().uuidString,
            "items": [["tool": "generate_image", "purpose": "Shot 1, moment 1", "request": request]]])
        try #require(!prepared.isError, "\(ToolHarness.textOf(prepared))")
        let package = try #require(editor.generationBatchCoordinator.pending?.payload.items.first).package

        let media = try await completedGeneration(package, id: "generated-sketch", editor: editor)

        let anotherMoment = GateBlocked("This image was generated for another Storyboard moment or story action. Generate this moment's own sketch, then assign it.")
        let path = try #require(other["storyboardCompileReceipt"] as? String)
        #expect(throws: anotherMoment) {
            try PipelineStoryboardSketchGeneration.assign(media: media, compilationPath: path, expectedFingerprint: board.fingerprint, editor: editor)
        }
    }

    /// The completed host generation of a prepared request, without a provider.
    private func completedGeneration(_ package: GenerationPackageV1, id: String, editor: EditorViewModel) async throws -> MediaAsset {
        try package.persist(editor: editor)
        var input = package.payload.generationInput
        input.generationPackageID = package.id
        input.spendTransactionId = "sketch"
        input.createdAt = Date()
        let url = try #require(editor.workingRoot).appendingPathComponent(Project.mediaDirectoryName).appendingPathComponent(id + ".png")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Fixture.imageBytes(index: 0).write(to: url)
        let media = MediaAsset(id: id, url: url, type: .image, name: "Sketch", generationInput: input)
        editor.mediaAssets.append(media)
        let target = package.payload.target
        editor.generationLog.entries.append(.init(model: input.model, costCredits: nil, createdAt: input.createdAt, spendTransactionId: "sketch"))
        for kind in [GenerationSpendEvent.Kind.reserved, .submitted] {
            editor.generationLog.spendEvents.append(.init(transactionId: "sketch", kind: kind, model: input.model,
                provider: target.provider, transport: target.transport, endpoint: target.endpoint, generationPackageID: package.id))
        }
        try await GenerationOutputReceipt.record(asset: media, editor: editor)
        return media
    }

    @Test func anAssignedSketchReopensWhileTheBibleImageOfItsRequestIsChanged() async throws {
        let followUps = HostFollowUps()
        let context = try await Fixture.makeScript(agentService: AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            embeddedHostFollowUpSender: followUps.send, runtimeReadinessOverride: { nil }))
        defer { context.document.close() }
        try await Fixture.approve("script", in: context)
        _ = try await OwnerFlowData.writeStoryboard(in: context, variant: .core)
        try await Fixture.approve("storyboard", in: context)
        _ = try await Fixture.writeShotPlanning(in: context, continuity: { OwnerFlowData.continuity($0, variant: .core) })
        try await Fixture.approve("shot_planning", in: context)
        try await Fixture.writeBible(in: context)
        try await OwnerFlowData.writeTypedEntities(in: context, sheet: try await OwnerFlowData.importedSheet(in: context))
        try await OwnerFlowData.prepareReferences(in: context)
        try await OwnerFlowData.resolveObligations(in: context, includingLook: true)
        try await Fixture.approve("bible", in: context)

        let editor = context.editor, root = context.dataRoot
        let catalog = ModelCatalog()
        let entries = FalModelRegistry.liveEntries(availableModelIds: ["fal-ai/nano-banana-2", "fal-ai/nano-banana-2/edit"])
            .filter { $0.kind == .image }
        catalog.load(entries: entries)
        catalog.applyDiscovered(entries, for: .fal)
        let executor = ToolExecutor(editor: editor,
            providerActivation: { ProviderActivation(active: [.init(provider: .fal, transport: .api)]) },
            modelCatalog: catalog, catalogReadiness: { true }, catalogDiscoveryProgress: { .idle }, modelAvailability: ModelAvailabilityGate(),
            isModelEnabled: { _ in true }, modelSetupChoices: { ModelSetupChoices() },
            generationQuoteLoader: { _, _ in GenerationPackageFixture.money(0.1) })
        editor.setPreferredModel("fal-ai/nano-banana-2", for: .imageConcept)
        let board = try PlanningWriterIO.sketchedStoryboard(dataRoot: root)
        let shot = try #require(board.timing.shots.first)
        let result = await executor.execute(name: "compile_storyboard_sketch", args: ["shot_id": shot.id, "moment_id": "moment-1",
            "expected_fingerprint": board.fingerprint])
        try #require(!result.isError, "\(ToolHarness.textOf(result))")
        let compiled = try #require(try JSONSerialization.jsonObject(with: Data(ToolHarness.textOf(result).utf8)) as? [String: Any])
        let receipt = try #require(compiled["storyboardCompileReceipt"] as? String)
        let request: [String: Any] = ["prompt": try #require(compiled["compiledPrompt"]), "compileToken": try #require(compiled["compileToken"]),
            "shotId": "none", "storyboardCompileReceipt": receipt, "aspectRatio": "16:9", "numImages": 1]
        let prepared = await executor.execute(name: "prepare_generation_batch", args: ["requestID": UUID().uuidString,
            "items": [["tool": "generate_image", "purpose": "Shot 1, moment 1", "request": request]]])
        try #require(!prepared.isError, "\(ToolHarness.textOf(prepared))")
        let package = try #require(editor.generationBatchCoordinator.pending?.payload.items.first).package
        let sent = try #require(package.payload.generationInput.frameReferencePlan?.bindings.first)
        #expect(sent.entityID == ProductionBibleEntityAcceptance.performerID)
        editor.generationBatchCoordinator.decline(editor: editor)

        let media = try await completedGeneration(package, id: "performer-sketch", editor: editor)
        try await ImageVerdictFixture.recordMatches([(media: media.id,
            subject: .init(kind: .sketch, entityID: "moment-1", name: "moment-1"))], in: context)
        func assigned(_ board: StoryboardBundleSnapshot) -> StoryboardTimingV1.SketchAsset? {
            board.timing.shots.first?.moments.first { $0.id == "moment-1" }?.asset
        }
        let accepted = try PipelineStoryboardSketchGeneration.assign(media: media, compilationPath: receipt,
            expectedFingerprint: board.fingerprint, editor: editor)
        let sketch = try #require(assigned(accepted))

        let sheet = try ProjectLocalFile.resolve(sent.path, dataRoot: root)
        let approved = try Data(contentsOf: sheet)
        try Fixture.imageBytes(index: 0).write(to: sheet)
        let changed = try PlanningWriterIO.sketchedStoryboard(dataRoot: root)
        #expect(assigned(changed) == nil)
        #expect(changed.sketchProblems["moment-1"] == nil)
        try approved.write(to: sheet)
        #expect(try assigned(PlanningWriterIO.sketchedStoryboard(dataRoot: root)) == sketch)
    }

    @Test func aPreparedSketchIsNotSentOnceTheUserChoseThatMomentsImage() async throws {
        let followUps = HostFollowUps()
        let context = try await shotListProject(agentService: AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            embeddedHostFollowUpSender: followUps.send, runtimeReadinessOverride: { nil }))
        defer { context.document.close() }
        let editor = context.editor
        let catalog = ModelCatalog()
        let entries = FalModelRegistry.liveEntries(availableModelIds: ["fal-ai/nano-banana-2", "fal-ai/nano-banana-2/edit"])
            .filter { $0.kind == .image }
        catalog.load(entries: entries)
        catalog.applyDiscovered(entries, for: .fal)
        let executor = ToolExecutor(editor: editor,
            providerActivation: { ProviderActivation(active: [.init(provider: .fal, transport: .api)]) },
            modelCatalog: catalog, catalogReadiness: { true }, catalogDiscoveryProgress: { .idle }, modelAvailability: ModelAvailabilityGate(),
            isModelEnabled: { _ in true }, modelSetupChoices: { ModelSetupChoices() },
            generationQuoteLoader: { _, _ in GenerationPackageFixture.money(0.1) })
        editor.setPreferredModel("fal-ai/nano-banana-2", for: .imageConcept)
        let board = try PlanningWriterIO.sketchedStoryboard(dataRoot: context.dataRoot)
        let shot = try #require(board.timing.shots.first)
        let compiled = await executor.execute(name: "compile_storyboard_sketch", args: ["shot_id": shot.id, "moment_id": "moment-1",
            "expected_fingerprint": board.fingerprint])
        #expect(!compiled.isError, "\(ToolHarness.textOf(compiled))")
        let value = try #require(try JSONSerialization.jsonObject(with: Data(ToolHarness.textOf(compiled).utf8)) as? [String: Any])
        let request: [String: Any] = ["prompt": try #require(value["compiledPrompt"]), "compileToken": try #require(value["compileToken"]),
            "shotId": "none", "storyboardCompileReceipt": try #require(value["storyboardCompileReceipt"]),
            "aspectRatio": "16:9", "numImages": 1]
        let prepared = await executor.execute(name: "prepare_generation_batch", args: ["requestID": UUID().uuidString,
            "items": [["tool": "generate_image", "purpose": "Shot 1, moment 1", "request": request]]])
        #expect(!prepared.isError, "\(ToolHarness.textOf(prepared))")
        let item = try #require(editor.generationBatchCoordinator.pending?.payload.items.first)
        try await item.package.requireCurrentContext(editor: editor)
        editor.generationBatchCoordinator.decline(editor: editor)

        // A paused or restarted batch checks again before sending; the user's own image wins over the paid request.
        let image = FileManager.default.temporaryDirectory.appendingPathComponent("sketch-" + UUID().uuidString + ".png")
        try Fixture.imageBytes(index: 1).write(to: image)
        defer { try? FileManager.default.removeItem(at: image) }
        _ = try await PipelineStoryboardEditor.attachImage(from: image, shotID: shot.id, momentID: "moment-1",
            expectedFingerprint: board.fingerprint, editor: editor)
        let receipt = try #require(item.package.payload.generationInput.storyboardCompileReceipt)
        #expect(throws: GateBlocked("The user chose the image of this Storyboard moment. Keep it, or ask the user to replace it in the Storyboard.")) {
            try PipelineStoryboardSketchGeneration.requireCurrentRequest(path: receipt,
                plan: item.package.payload.generationInput.frameReferencePlan, editor: editor)
        }
        await #expect(throws: (any Error).self) { try await item.package.requireCurrentContext(editor: editor) }
    }
}
