import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Render Slate bound to the generation package")
@MainActor
struct GenerationRenderSlateTests {
    static let prompt = """
    Create a 10-second stylized 3D short inside a lighthouse lamp room on a rainy night.
    0–4 s, medium-wide: the cat drops onto the floorboards and shakes off the rain.
    4–10 s, close-up: the cat pushes the brass lever until the lamp glows.
    End with the cat seated beneath the warm lamp.
    No dialogue, no subtitles, no music.
    """

    static let facts = RenderSlateCompileFactsV1(
        intent: "The wet cat relights the lamp — medium-wide → close-up on the lever",
        crewChoices: .init(leftToModel: ["the cat's body mechanics"], decidedByCrew: ["shot-size words per beat"]),
        promptRevision: 2,
        assetSubject: nil,
        operation: nil,
        inputs: nil,
        musicBleed: false,
        handoff: nil
    )

    /// A video payload for shot `s001` built on the fixture package's route and binding.
    /// `routeChecks` replaces the fixture route's catalog checks, so a test fixes the receipt state.
    static func videoPayload(
        prompt: String, shotID: String = "s001", routeChecks: [GenerationRouteReceipt.Check]? = nil
    ) async throws -> (GenerationPackageV1.Payload, BackendGenerationParams) {
        let editor = EditorViewModel()
        let (_, imagePackage) = try await GenerationPackageFixture.prepare(editor: editor)
        var bindingJSON = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(imagePackage.payload.binding)) as? [String: Any]
        )
        bindingJSON["shotId"] = shotID
        let binding = try JSONDecoder().decode(PromptBinding.self, from: JSONSerialization.data(withJSONObject: bindingJSON))
        var input = imagePackage.payload.generationInput
        input.prompt = prompt
        input.duration = 10
        input.videoDuration = .seconds(10)
        let params = BackendGenerationParams.video(.init(
            prompt: prompt, duration: .seconds(10), aspectRatio: "16:9", resolution: "720p", generateAudio: true
        ))
        let parameters = try PreparedProviderParameters(parameters: params, referenceSlots: [])
        let payload = try GenerationPackageV1.Payload(
            target: imagePackage.payload.target,
            modality: "video",
            operation: "generate_video",
            intent: "Relight the lamp",
            prompt: prompt,
            promptRevisionID: imagePackage.payload.promptRevisionID,
            generationInput: input,
            binding: binding,
            compilerInputsSHA256: imagePackage.payload.compilerInputsSHA256,
            recipe: imagePackage.payload.recipe,
            repairPlanID: imagePackage.payload.repairPlanID,
            destination: imagePackage.payload.destination,
            outputCount: 1,
            references: [],
            referenceRoles: [],
            requestParametersJSON: GenerationPackageV1.requestJSON(parameters: parameters, references: []),
            routing: imagePackage.payload.routing,
            routeReceipt: routeChecks.map {
                GenerationRouteReceipt(target: imagePackage.payload.target, checks: $0,
                                       capabilitySnapshot: imagePackage.payload.routing?.route.capabilitySnapshot)
            } ?? imagePackage.payload.routeReceipt,
            estimate: imagePackage.payload.estimate,
            pricingFailure: nil
        )
        return (payload, params)
    }

    /// Every executed prompt carries its slate; a request without a prompt has nothing to put on one.
    @Test func anImagePackageWithoutAProductionCarriesItsStillSlate() async throws {
        let editor = EditorViewModel()
        let (_, promptless) = try await GenerationPackageFixture.prepare(editor: editor)
        #expect(promptless.payload.prompt.isEmpty && promptless.payload.renderSlate == nil)
        let (_, package) = try await GenerationPackageFixture.prepare(editor: editor, intent: "a red fox")
        let slate = try #require(package.payload.renderSlate)
        #expect(slate.medium == .still)
        #expect(slate.intent == "a red fox")
        #expect(slate.renderID == nil)
        #expect(slate.lint == nil)
        let bytes = try GenerationPackageV1.canonicalData(package)
        #expect(try JSONDecoder().decode(GenerationPackageV1.self, from: bytes) == package)
    }

    @Test func aSlatedPackageRecountsItsLintRowFromTheStoredPrompt() async throws {
        let (built, params) = try await Self.videoPayload(prompt: Self.prompt)
        var payload = built
        let slate = try #require(try GenerationPackageV1.renderSlate(
            payload: payload, parameters: params, projectTitle: "Lightcat", modelName: "Seedance 2.5",
            facts: Self.facts, canonDraft: false, authorship: .agent, revision: .v3_6_0
        ))
        #expect(slate.renderID?.description == "LIGHTCAT_s001__FAL-SEEDANCE25__T2V__P02")
        #expect(slate.intent == Self.facts.intent)
        #expect(slate.settingsRow == "16:9 · 720p · 10 s · audio on")
        #expect(slate.lint?.row == VideoPromptLintV1.lint(Self.prompt).lintRow)
        #expect(slate.storeIn == "NGV media library")
        payload.renderSlate = slate
        let package = try GenerationPackageV1(payload: payload)
        let bytes = try GenerationPackageV1.canonicalData(package)
        #expect(try JSONDecoder().decode(GenerationPackageV1.self, from: bytes) == package)

        var json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var storedPayload = try #require(json["payload"] as? [String: Any])
        var storedSlate = try #require(storedPayload["renderSlate"] as? [String: Any])
        var lint = try #require(storedSlate["lint"] as? [String: Any])
        lint["row"] = (lint["row"] as? String)?.replacingOccurrences(of: "negations 1/1", with: "negations 0/1")
        storedSlate["lint"] = lint
        storedPayload["renderSlate"] = storedSlate
        json["payload"] = storedPayload
        let forged = try JSONSerialization.data(withJSONObject: json)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(GenerationPackageV1.self, from: forged) }
    }

    @Test func thePinnedRevisionChoosesTheLintRulesTheStoredPackageKeeps() async throws {
        let (built, params) = try await Self.videoPayload(prompt: Self.prompt)
        let cases: [(ProductionKnowledgeRevisionV1, VideoPromptLintV1.RuleSet, String)] = [
            (.v3_6_0, .v3_6_0, RenderSlateV1.schemaVersion),
            (.v3_8_2, .v3_8_2, RenderSlateV1.evidenceSchemaVersion),
        ]
        for (revision, rules, schema) in cases {
            var payload = built
            let slate = try #require(try GenerationPackageV1.renderSlate(
                payload: payload, parameters: params, projectTitle: "Lightcat", modelName: "Seedance 2.5",
                facts: Self.facts, canonDraft: false, authorship: .agent, revision: revision
            ))
            #expect(slate.schema == schema)
            #expect(slate.lint?.row == VideoPromptLintV1.lint(Self.prompt, rules: rules).lintRow)
            payload.renderSlate = slate
            let package = try GenerationPackageV1(payload: payload)
            #expect(try JSONDecoder().decode(GenerationPackageV1.self, from: GenerationPackageV1.canonicalData(package)) == package)
        }
    }

    @Test func aLandingPadDocumentsNoMusicBleedUnderTheLaterRules() {
        let pad = TakeReview.Finding(pass: .audio, verdict: .rejected,
            observation: "Steps thud on the landing pad.", startSeconds: 0, endSeconds: 2)
        #expect(GenerationController.musicBleedDocumented(reviewFindings: [[pad], [pad]]))
        #expect(!GenerationController.musicBleedDocumented(reviewFindings: [[pad], [pad]], rules: .v3_8_2))
    }

    @Test func anAgentPromptThatFailsItsLintRowGetsNoPackage() async throws {
        let failing = Self.prompt.replacingOccurrences(of: "No dialogue, no subtitles, no music.",
                                                       with: "No dialogue. No music. The lamp is 3 m above the floor.")
        let (payload, params) = try await Self.videoPayload(prompt: failing)
        #expect(throws: RenderSlateV1.ValidationError.self) {
            try GenerationPackageV1.renderSlate(payload: payload, parameters: params, projectTitle: "Lightcat",
                modelName: "Seedance 2.5", facts: Self.facts, canonDraft: false, authorship: .agent, revision: .v3_6_0)
        }
        let director = try #require(try GenerationPackageV1.renderSlate(payload: payload, parameters: params,
            projectTitle: "Lightcat", modelName: "Seedance 2.5", facts: nil, canonDraft: false, authorship: .director, revision: .v3_6_0))
        #expect(director.lint?.fails == ["negations 2/1", "absolute measures 1/0"])
        #expect(director.renderID == nil)
        #expect(director.crewChoices == nil)
        #expect(director.intent == "Relight the lamp")
    }

    @Test func aSlateMustMatchItsPackageMedium() async throws {
        let (built, params) = try await Self.videoPayload(prompt: Self.prompt)
        var payload = built
        let videoSlate = try #require(try GenerationPackageV1.renderSlate(payload: payload, parameters: params,
            projectTitle: nil, modelName: "Seedance 2.5", facts: nil, canonDraft: false, authorship: .director, revision: .v3_6_0))
        #expect(videoSlate.renderID == nil)
        let still = try RenderSlateV1(prompt: Self.prompt, medium: .still, authorship: .director, renderID: nil,
            intent: "Relight the lamp", crewChoices: nil, runIn: nil, settings: [], inputs: [], storeIn: nil, handoff: nil)
        payload.renderSlate = still
        #expect(throws: GenerationRequestError.self) { try GenerationPackageV1(payload: payload) }
        payload.renderSlate = videoSlate
        _ = try GenerationPackageV1(payload: payload)
    }

    @Test func renderTokensFollowTheSkillGrammar() async throws {
        #expect(GenerationPackageV1.renderPlatform(.higgsfield) == .higgsfield)
        #expect(GenerationPackageV1.renderPlatform(.google) == .gemini)
        #expect(GenerationPackageV1.renderPlatform(.elevenlabs) == nil)
        let (payload, _) = try await Self.videoPayload(prompt: Self.prompt)
        #expect(GenerationPackageV1.renderOperation(payload) == .textToVideo)
        let (unbound, params) = try await Self.videoPayload(prompt: Self.prompt, shotID: "none")
        let slate = try #require(try GenerationPackageV1.renderSlate(payload: unbound, parameters: params,
            projectTitle: "Lightcat", modelName: "Seedance 2.5", facts: Self.facts, canonDraft: false, authorship: .agent, revision: .v3_6_0))
        #expect(slate.renderID == nil)
    }

    /// Video-prompting 12b: the restated music exclusion counts once only on a documented repeat, two
    /// reviewed takes whose audio pass was rejected for music; one such take keeps the flag off.
    @Test func aDocumentedMusicBleedRepeatCountsTheRestatedExclusionOnce() async throws {
        let restated = Self.prompt.replacingOccurrences(
            of: "4–10 s, close-up: the cat pushes the brass lever until the lamp glows.",
            with: "4–10 s, close-up: the cat pushes the brass lever until the lamp glows, with no music under it.")
        let music = TakeReview.Finding(pass: .audio, verdict: .rejected,
            observation: "A synth score swells under the lever push.", startSeconds: 4, endSeconds: 8)
        let clean = TakeReview.Finding(pass: .identity, verdict: .conforms,
            observation: "The cat matches its sheet.", startSeconds: 0, endSeconds: 10)
        let speech = TakeReview.Finding(pass: .audio, verdict: .rejected,
            observation: "The cat speaks a line.", startSeconds: 0, endSeconds: 2)
        let once = GenerationController.musicBleedDocumented(reviewFindings: [[music, clean], [clean]])
        let twice = GenerationController.musicBleedDocumented(reviewFindings: [[music, clean], [clean], [music]])
        #expect(!once)
        #expect(twice)
        #expect(!GenerationController.musicBleedDocumented(reviewFindings: [[speech], [speech]]))

        let (payload, params) = try await Self.videoPayload(prompt: restated)
        let undocumented = RenderSlateCompileFactsV1.compiledVideo(intent: "Relight the lamp", steering: [], record: nil,
                                                                   musicBleed: once)
        let documented = RenderSlateCompileFactsV1.compiledVideo(intent: "Relight the lamp", steering: [], record: nil,
                                                                 musicBleed: twice)
        #expect(throws: RenderSlateV1.ValidationError.self) {
            try GenerationPackageV1.renderSlate(payload: payload, parameters: params, projectTitle: "Lightcat",
                modelName: "Seedance 2.5", facts: undocumented, canonDraft: false, authorship: .agent, revision: .v3_6_0)
        }
        let escalated = try #require(try GenerationPackageV1.renderSlate(payload: payload, parameters: params,
            projectTitle: "Lightcat", modelName: "Seedance 2.5", facts: documented, canonDraft: false, authorship: .agent, revision: .v3_6_0))
        #expect(escalated.lint?.musicBleed == true)
        #expect(escalated.lint?.fails == [])
        #expect(escalated.lint?.row.contains(
            "negations 1/1 (music-bleed escalation: the music exclusion stated 2×, counted once)") == true)
    }

    @Test func aProjectWithoutItsKnowledgePinGetsNoPackageAndRunsNoReviewedOne() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("pin-package-\(UUID().uuidString).ngv")
        defer {
            if let key = ProjectIdentity.existingKey(for: home) { ProjectWorkingCopy.discard(key: key) }
            try? FileManager.default.removeItem(at: home)
        }
        try Fixtures.prepareProjectPackage(at: home)
        _ = try ProjectScaffold.initProject(home: home, name: "pin-package")
        let editor = EditorViewModel()
        editor.projectURL = home
        let (generation, package) = try await GenerationPackageFixture.prepare(editor: editor)
        let workingRoot = try #require(editor.workingRoot)
        let root = try #require(DataRootResolver.dataRoot(of: workingRoot))
        try FileManager.default.removeItem(at: root.appendingPathComponent(ProductionKnowledgePinV1.filename))
        let missing = ProductionKnowledgeErrorV1.missingResource(ProductionKnowledgePinV1.filename)
        await #expect(throws: missing) { try await package.requireCurrentContext(editor: editor) }
        await #expect(throws: missing) {
            _ = try await GenerationController.prepareReviewPackage(generation, editor: editor,
                quoteLoader: { _, _ in GenerationPackageFixture.money() })
        }
    }

    /// SKILL rule 14: a planned shot's prompt written while the treatment is unapproved opens its
    /// Intent row with the canon DRAFT line; approval of the treatment gate removes it.
    @Test func aPromptFromAnUnapprovedTreatmentOpensItsIntentWithCanonDraft() async throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("canon-draft-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try ProjectScaffold.initProject(home: home, name: "canon-draft")
        #expect(try GenerationPackageV1.canonIsDraft(home: home, shotID: "s001"))
        #expect(try GenerationPackageV1.canonIsDraft(home: home, shotID: "none") == false)
        #expect(try GenerationPackageV1.canonIsDraft(home: nil, shotID: "s001") == false)
        let store = YAMLArtifactStore(dataRoot: root)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        gates.set("treatment", Gate(approved: true, approvedAt: "2026-12-11T01:00:00Z", approvedBy: "director"))
        try store.save(gates, to: PipelineLayout.gatesFile)
        #expect(try GenerationPackageV1.canonIsDraft(home: home, shotID: "s001") == false)

        let (payload, params) = try await Self.videoPayload(prompt: Self.prompt)
        let draft = try #require(try GenerationPackageV1.renderSlate(payload: payload, parameters: params,
            projectTitle: "Lightcat", modelName: "Seedance 2.5", facts: Self.facts, canonDraft: true, authorship: .agent, revision: .v3_6_0))
        #expect(draft.intent == "Canon: DRAFT — approve the treatment before running. "
            + "The wet cat relights the lamp — medium-wide → close-up on the lever")
        let approved = try #require(try GenerationPackageV1.renderSlate(payload: payload, parameters: params,
            projectTitle: "Lightcat", modelName: "Seedance 2.5", facts: Self.facts, canonDraft: false, authorship: .agent, revision: .v3_6_0))
        #expect(approved.intent == "The wet cat relights the lamp — medium-wide → close-up on the lever")
    }
}
