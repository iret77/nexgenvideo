import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Generic production receives the phase knowledge its pin names")
struct CoreProductionKnowledgeTests {
    private let loadingMap = "# New-project loading map (production knowledge 3.8.2"
    private let selected = "Follow this selected core production knowledge"
    private let rules = "# Production knowledge 3.8.2 rules for this phase"

    private func project(brief: Brief? = nil) throws -> (home: URL, root: URL) {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("core-knowledge-\(UUID().uuidString)")
        let root = try ProjectScaffold.initProject(home: home, name: "core-knowledge")
        if let brief { try YAMLArtifactStore(dataRoot: root).save(brief, to: PipelineLayout.briefFile) }
        return (home, root)
    }

    private func brief(tone: [ToneTag] = [], concept: ConceptType = .narrative) throws -> Brief {
        try Brief(project: "core-knowledge", generated: "fixture", mission: .demo, targetPlatform: "YouTube",
            aspectRatio: .landscape16x9, projectMode: "section", conceptType: concept,
            visualMedium: .liveActionRealistic, tone: tone, figures: .none, lyricsIntegration: .ignored)
    }

    private func context(_ root: URL, _ phase: String, videoModel: String? = nil) throws -> String {
        try PipelineProductionRuntimeContext.instructions(dataRoot: root, workflow: HostWorkflowKey.core(.current), phase: phase,
            videoModel: videoModel)
    }

    @Test func theDescriptorCoversEveryCorePhaseAndValidatesInTheCatalog() throws {
        let descriptor = CoreProductionKnowledge.descriptor
        #expect(descriptor.phaseSelections.map(\.phase) == ProductionWorkflowV2.corePhases)
        #expect(descriptor.selection(for: "project_init")?.knowledgePhase == "init")
        #expect(descriptor.selection(for: "render_review")?.knowledgePhase == "review")
        let consumers = try ProductionKnowledgeConsumerRegistryV1(registrations: [CoreProductionKnowledge.registration])
        for revision in ProductionKnowledgeRevisionV1.allCases {
            try consumers.validateResources(in: EngineProductionKnowledgeResourcesV1.loadCatalog(revision: revision))
        }
        #expect(!descriptor.phaseSelections.flatMap(\.libraryIDs).contains("musicvideo-performance-planning"))
    }

    @Test func aProjectStartsFromTheLoadingMapAndOneWithoutItsPinIsRefused() throws {
        let pinned = try project()
        defer { try? FileManager.default.removeItem(at: pinned.home) }
        let current = try context(pinned.root, "project_init")
        #expect(current.contains(loadingMap))
        #expect(current.contains("(W1, sha256 "))
        #expect(current.contains("(story-structures-c495ceb9495d, sha256 "))
        #expect(current.contains("(renderability-6790d7e0229e, sha256 "))
        #expect(!current.contains("(W7, sha256 "))
        #expect(!current.contains(selected))
        #expect(current.contains(rules))

        try FileManager.default.removeItem(at: pinned.root.appendingPathComponent(ProductionKnowledgePinV1.filename))
        for phase in ["project_init", "render"] {
            #expect(throws: (any Error).self, "\(phase)") { try context(pinned.root, phase) }
        }
        for (content, state) in [(nil, "is missing"), ("{}", "cannot be read")] as [(String?, String)] {
            try content.map { try Data($0.utf8).write(to: pinned.root.appendingPathComponent(ProductionKnowledgePinV1.filename)) }
            let error = #expect(throws: ToolError.self) { try PipelineProductionKnowledgeContext.revision(dataRoot: pinned.root) }
            #expect(error?.message.contains("\(ProductionKnowledgePinV1.filename) \(state)") == true)
        }
    }

    @Test func theProjectModelAndTheBriefDecideTheConditionalReads() throws {
        let named = try project(brief: brief(tone: [.melancholic]))
        defer { try? FileManager.default.removeItem(at: named.home) }
        let briefContext = try context(named.root, "brief", videoModel: "fal-ai/veo3")
        #expect(briefContext.contains("(W7, sha256 "))
        #expect(!briefContext.contains("(renderability-6790d7e0229e, sha256 "))
        #expect(briefContext.contains("- While no video model is named: renderability-6790d7e0229e"))
        #expect(!briefContext.contains("(genre-baselines-c1ea9b0b61cc, sha256 "))
        #expect(try context(named.root, "brief").contains("(renderability-6790d7e0229e, sha256 "))

        let documentary = try project(brief: brief(concept: .documentary))
        defer { try? FileManager.default.removeItem(at: documentary.home) }
        let evident = try context(documentary.root, "brief")
        #expect(evident.contains("(genre-baselines-c1ea9b0b61cc, sha256 "))
        #expect(evident.contains("(genre-baselines-631110cd5c2f, sha256 "))
    }

    @Test func laterPhasesGetTheSelectedLibrariesOfThePinnedRevisionAndItsRules() throws {
        let pinned = try project(brief: brief())
        defer { try? FileManager.default.removeItem(at: pinned.home) }
        let render = try context(pinned.root, "render")
        #expect(render.contains(selected))
        #expect(render.contains("film-production-video-prompting/"))
        #expect(render.contains(rules))
        #expect(render.contains("belong to the Render Slate, never inside the prompt"))
        #expect(!render.contains(loadingMap))
        let neighbour = "Never attach the full frame of a neighbouring shot"
        #expect(try context(pinned.root, "frames").contains(neighbour))

        try ProductionPlanningAcceptanceFixture.pin(.v3_6_0, dataRoot: pinned.root)
        #expect(try !context(pinned.root, "frames").contains(neighbour))
    }

    @Test func theContextNamesOnlyTheChaptersOfTheRecordedTechnique() throws {
        let pinned = try project(brief: brief()), other = try project(brief: brief())
        defer { for made in [pinned, other] { try? FileManager.default.removeItem(at: made.home) } }
        let blocks = "video-prompting-45cad1eb4005", spine = "video-prompting-2754d80e7b56", medium = "style-control-229b9a58a150"
        let undecided = try context(pinned.root, "render")
        for id in [blocks, spine, medium] { #expect(undecided.contains(id), "\(id)") }

        try ProductionTechniqueStoreV1.record(technique: .masterStyleBlock, status: .assumed, recommended: .masterStyleBlock,
            reason: "The look is a physical medium.", phase: "treatment", answer: nil, dataRoot: pinned.root)
        for phase in ["shot_planning", "render", "render_review"] {
            let text = try context(pinned.root, phase)
            #expect(!text.contains(blocks), "\(phase)")
            #expect(!text.contains(spine), "\(phase)")
        }
        #expect(try context(pinned.root, "render").contains(medium))

        try ProductionTechniqueStoreV1.record(technique: .blockStructure, status: .assumed, recommended: .blockStructure,
            reason: "Several explicit controls.", phase: "treatment", answer: nil, dataRoot: other.root)
        let render = try context(other.root, "render")
        #expect(render.contains(blocks))
        // Technique B also reads single shared units of the Caption Spine chapter, never the chapter itself.
        #expect(render.contains("\(spine)-u16374 ("))
        #expect(render.range(of: "\(spine)(?!-u[0-9])", options: .regularExpression) == nil)
        #expect(!render.contains(medium))
        #expect(try context(other.root, "frames").contains(medium))
    }

    @Test(arguments: [ProductionKnowledgeRevisionV1.v3_6_0, .v3_8_2])
    func noSelectedChapterLinksTheChapterOfAnotherTechnique(revision: ProductionKnowledgeRevisionV1) throws {
        // The render context of technique A carries a chapter that links the medium chapter of technique C.
        let made = try project(brief: brief())
        defer { try? FileManager.default.removeItem(at: made.home) }
        try ProductionPlanningAcceptanceFixture.pin(revision, dataRoot: made.root)
        #expect(try context(made.root, "render").contains("style-control-229b9a58a150"))
        try ProductionTechniqueStoreV1.record(technique: .captionSpine, status: .assumed, recommended: .captionSpine,
            reason: "One clear action.", phase: "treatment", answer: nil, dataRoot: made.root)
        let render = try context(made.root, "render")
        #expect(render.contains("## Production library: film-production-video-prompting/video-prompting-c6e17974822b"))
        #expect(!render.contains("style-control-229b9a58a150"))

        // The same for every technique and every chapter, whatever the budget of a phase lets through.
        let catalog = try EngineProductionKnowledgeResourcesV1.loadCatalog(revision: revision)
        let assembler = ProductionKnowledgeContextAssemblerV1(catalog: catalog, predicates: try ProductionMachinePredicateRegistryV1.standard())
        let query = ProductionKnowledgeAssemblyQueryV1(packID: "fixture-film", phase: "render",
            intentTags: ["video-prompting", "production-pipeline", "workflows", "skill"], activeProfileIDs: ["generative_film"],
            activeLibraryIDs: ["film-production-video-prompting", "film-production-production-pipeline", "film-production-workflows", "film-production-skill"],
            budget: .init(maximumUTF8Bytes: 4_000_000, maximumEstimatedTokens: 1_000_000))
        let techniques = try EngineProductionKnowledgeResourcesV1.loadArchive(revision: revision).techniques
        for technique in techniques {
            let others = Set(techniques.filter { $0.id != technique.id }.flatMap(\.techniqueEntryIDs))
            let prompt = try assembler.assemble(query, preferredLibraryOrder: [], excludingEntryIDs: others).prompt
            #expect(!others.contains(where: { prompt.contains($0) }), "\(technique.id)")
            #expect(technique.techniqueEntryIDs.allSatisfy({ prompt.contains($0) }), "\(technique.id)")
        }
    }
}
