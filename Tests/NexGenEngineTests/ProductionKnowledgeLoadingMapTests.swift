import Foundation
import Testing
@testable import MusicvideoPlugin
@testable import NexGenEngine

@Suite("Pack-neutral 3.6.0 phase knowledge: loading map and phase rules")
struct ProductionKnowledgeLoadingMapTests {
    private let w1 = "W1", intake = "story-structures-c495ceb9495d", modelProfiles = "renderability-6790d7e0229e"
    private let genreEntry = "genre-baselines-c1ea9b0b61cc", musicFilm = "genre-baselines-2e86fb41eb39"

    private func archive() throws -> ProductionKnowledgeArchiveV1 {
        try #require(try EngineProductionKnowledgeResourcesV1.loadArchive(revision: .v3_6_0))
    }

    private func brief(model: ModelPreference, other: String? = nil, tone: [ToneTag] = [],
                       toneOther: String? = nil, styles: [String] = []) throws -> Brief {
        try Brief(project: "loading-map", generated: "fixture", mission: .demo, targetPlatform: "YouTube",
            aspectRatio: .landscape16x9, projectMode: "section", modelPreference: model,
            modelPreferenceOther: other, conceptType: .narrative, visualMedium: .liveActionRealistic,
            tone: tone, toneOther: toneOther, styleReferences: styles, figures: .none, lyricsIntegration: .ignored)
    }

    private func reads(_ conditions: ProductionKnowledgeArchiveV1.LoadingConditions) throws -> [String] {
        try archive().readNewProjectPlan(conditions).reads.map(\.receipt.recordID)
    }

    @Test("without a Brief nothing is named, so W1, 23a and the model quick profiles load")
    func noBriefNamesNothing() throws {
        let conditions = ProductionKnowledgeLoadingMapV1.conditions(brief: nil, metadata: .init())
        #expect(try reads(conditions) == [w1, intake, modelProfiles])
    }

    @Test("the Brief's model, moods and style references decide the conditional reads")
    func briefDecidesConditionalReads() throws {
        let named = ProductionKnowledgeLoadingMapV1.conditions(brief: try brief(model: .veo3), metadata: .init())
        #expect(named.videoModel == "veo3")
        #expect(try reads(named) == [w1, intake])

        let perShot = ProductionKnowledgeLoadingMapV1.conditions(brief: try brief(model: .perShot), metadata: .init())
        #expect(perShot.videoModel == nil)
        #expect(try reads(perShot) == [w1, intake, modelProfiles])

        let mood = ProductionKnowledgeLoadingMapV1.conditions(brief: try brief(model: .veo3, tone: [.quiet]), metadata: .init())
        #expect(try reads(mood) == [w1, intake, "W7"])

        let onlyOther = ProductionKnowledgeLoadingMapV1.conditions(brief: try brief(model: .veo3, tone: [.other],
            toneOther: "wistful"), metadata: .init())
        #expect(onlyOther.moods == ["wistful"])
        #expect(try reads(onlyOther) == [w1, intake, "W7"])

        let style = ProductionKnowledgeLoadingMapV1.conditions(brief: try brief(model: .other, other: "Kling 4.0",
            styles: ["Roger Deakins"]), metadata: .init())
        #expect(style.videoModel == "Kling 4.0")
        #expect(try reads(style) == [w1, intake, "W7"])
    }

    @Test("Music Video names its evident genre with and without a Brief")
    func musicVideoGenreIsEvident() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("loading-map-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let initial = try MusicvideoPack.productionKnowledgeMetadata(dataRoot: root, phase: "project_init")
        #expect(initial.values.keys.sorted() == [ProductionKnowledgeLoadingMapV1.genreValueKey])
        let atInit = try reads(ProductionKnowledgeLoadingMapV1.conditions(brief: nil, metadata: initial))
        #expect(atInit.contains(genreEntry) && atInit.contains(musicFilm))
        #expect(!atInit.contains("W7"))

        try YAMLArtifactStore(dataRoot: root).save(try brief(model: .seedance2, tone: [.dark]), to: PipelineLayout.briefFile)
        let withBrief = try MusicvideoPack.productionKnowledgeMetadata(dataRoot: root, phase: "brief")
        #expect(withBrief.values["concept_type"] == "narrative")
        let loaded = try ProductionKnowledgeLoadingMapV1.brief(dataRoot: root)
        let atBrief = try reads(ProductionKnowledgeLoadingMapV1.conditions(brief: loaded, metadata: withBrief))
        #expect(atBrief.contains(musicFilm) && atBrief.contains("W7"))
        #expect(!atBrief.contains(modelProfiles))
    }

    @Test("the rendered map carries the applied records and names the waiting ones")
    func promptCarriesReadsAndWaitingSteps() throws {
        let plan = try archive().readNewProjectPlan(.init(videoModel: "veo3"))
        let prompt = ProductionKnowledgeLoadingMapV1.prompt(plan)
        let w1Text = try #require(plan.reads.first { $0.record.id == w1 }?.record.text)
        #expect(prompt.contains(w1Text))
        #expect(prompt.contains("(\(intake), sha256 "))
        #expect(prompt.contains("- When a genre is named or evident: \(genreEntry)"))
        #expect(prompt.contains("- When a director, DoP or mood is named: W7"))
        #expect(prompt.contains("- While no video model is named: \(modelProfiles)"))
        #expect(!prompt.contains("(\(modelProfiles), sha256 "))
    }

    @Test("phase rules exist only for 3.6.0 and cover the phases no other runtime text covers")
    func phaseRulesAreRevisionScoped() throws {
        let phases = ["init", "brief", "production_design", "storyboard", "bible", "shotlist", "frames", "render"]
        for phase in phases {
            #expect(ProductionKnowledgePhaseRulesV1.rules(revision: .v3_1_1, knowledgePhase: phase).isEmpty)
            #expect(ProductionKnowledgePhaseRulesV1.prompt(revision: .v3_1_1, knowledgePhase: phase) == nil)
            #expect(!ProductionKnowledgePhaseRulesV1.rules(revision: .v3_6_0, knowledgePhase: phase).isEmpty, "\(phase)")
        }
        let render = try #require(ProductionKnowledgePhaseRulesV1.prompt(revision: .v3_6_0, knowledgePhase: "render"))
        #expect(render.hasPrefix("# Production knowledge 3.6.0 rules for this phase\n- "))
        #expect(render.contains("Render Slate"))
        let shotlist = ProductionKnowledgePhaseRulesV1.rules(revision: .v3_6_0, knowledgePhase: "shotlist").joined()
        #expect(shotlist.contains("there is no fixed shot-length range"))
        #expect(ProductionKnowledgePhaseRulesV1.rules(revision: .v3_6_0, knowledgePhase: "analysis").isEmpty)
    }

    @Test("3.8.2 keeps every 3.6.0 rule and adds its own only for 3.8.2")
    func phaseRulesOf382ExtendThe360Rules() throws {
        for phase in ["init", "brief", "production_design", "storyboard", "bible", "shotlist", "frames", "render"] {
            let older = ProductionKnowledgePhaseRulesV1.rules(revision: .v3_6_0, knowledgePhase: phase)
            let newer = ProductionKnowledgePhaseRulesV1.rules(revision: .v3_8_2, knowledgePhase: phase)
            #expect(Array(newer.prefix(older.count)) == older, "\(phase)")
        }
        let frames = try #require(ProductionKnowledgePhaseRulesV1.prompt(revision: .v3_8_2, knowledgePhase: "frames"))
        #expect(frames.hasPrefix("# Production knowledge 3.8.2 rules for this phase\n- "))
        #expect(frames.contains("neighbouring shot"))
        #expect(ProductionKnowledgePhaseRulesV1.rules(revision: .v3_6_0, knowledgePhase: "review").isEmpty)
        #expect(!ProductionKnowledgePhaseRulesV1.rules(revision: .v3_8_2, knowledgePhase: "review").isEmpty)
    }
}
