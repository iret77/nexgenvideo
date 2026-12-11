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
    static func videoPayload(prompt: String, shotID: String = "s001") async throws -> (GenerationPackageV1.Payload, BackendGenerationParams) {
        let editor = EditorViewModel()
        let (_, imagePackage) = try await GenerationPackageFixture.prepare(editor: editor)
        #expect(imagePackage.payload.renderSlate == nil)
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
            routeReceipt: imagePackage.payload.routeReceipt,
            estimate: imagePackage.payload.estimate,
            pricingFailure: nil
        )
        return (payload, params)
    }

    @Test func legacyPackagesCarryNoSlateAndKeepTheirBytes() async throws {
        let editor = EditorViewModel()
        let (_, package) = try await GenerationPackageFixture.prepare(editor: editor)
        #expect(try GenerationPackageV1.knowledgeRevision(home: nil) == .v3_1_1)
        #expect(package.payload.renderSlate == nil)
        let json = try #require(
            JSONSerialization.jsonObject(with: GenerationPackageV1.canonicalData(package)) as? [String: Any]
        )
        let payload = try #require(json["payload"] as? [String: Any])
        #expect(payload["renderSlate"] == nil)
    }

    @Test func aSlatedPackageRecountsItsLintRowFromTheStoredPrompt() async throws {
        let (built, params) = try await Self.videoPayload(prompt: Self.prompt)
        var payload = built
        let slate = try #require(try GenerationPackageV1.renderSlate(
            payload: payload, parameters: params, projectTitle: "Lightcat", modelName: "Seedance 2.5",
            facts: Self.facts, authorship: .agent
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

    @Test func anAgentPromptThatFailsItsLintRowGetsNoPackage() async throws {
        let failing = Self.prompt.replacingOccurrences(of: "No dialogue, no subtitles, no music.",
                                                       with: "No dialogue. No music. The lamp is 3 m above the floor.")
        let (payload, params) = try await Self.videoPayload(prompt: failing)
        #expect(throws: RenderSlateV1.ValidationError.self) {
            try GenerationPackageV1.renderSlate(payload: payload, parameters: params, projectTitle: "Lightcat",
                modelName: "Seedance 2.5", facts: Self.facts, authorship: .agent)
        }
        let director = try #require(try GenerationPackageV1.renderSlate(payload: payload, parameters: params,
            projectTitle: "Lightcat", modelName: "Seedance 2.5", facts: nil, authorship: .director))
        #expect(director.lint?.fails == ["negations 2/1", "absolute measures 1/0"])
        #expect(director.renderID == nil)
        #expect(director.crewChoices == nil)
        #expect(director.intent == "Relight the lamp")
    }

    @Test func aSlateMustMatchItsPackageMedium() async throws {
        let (built, params) = try await Self.videoPayload(prompt: Self.prompt)
        var payload = built
        let videoSlate = try #require(try GenerationPackageV1.renderSlate(payload: payload, parameters: params,
            projectTitle: nil, modelName: "Seedance 2.5", facts: nil, authorship: .director))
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
            projectTitle: "Lightcat", modelName: "Seedance 2.5", facts: Self.facts, authorship: .agent))
        #expect(slate.renderID == nil)
    }
}
