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
}
