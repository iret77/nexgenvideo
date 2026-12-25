import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Generic production receives 3.6.0 phase knowledge only when pinned")
struct CoreProductionKnowledgeTests {
    private let loadingMap = "# New-project loading map (production knowledge 3.6.0"
    private let selected = "Follow this selected core production knowledge"
    private let rules = "# Production knowledge 3.6.0 rules for this phase"

    private func project(pinned: Bool, brief: Brief? = nil) throws -> (home: URL, root: URL) {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("core-knowledge-\(UUID().uuidString)")
        let root = try ProjectScaffold.initProject(home: home, name: "core-knowledge")
        if pinned { try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: root) }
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

    @Test func theDescriptorCoversEveryCorePhaseAndValidatesInBothCatalogs() throws {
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

    @Test func aPinnedProjectStartsFromTheLoadingMapAndAnUnpinnedOneKeepsItsContext() throws {
        let pinned = try project(pinned: true)
        let legacy = try project(pinned: false)
        defer {
            try? FileManager.default.removeItem(at: pinned.home)
            try? FileManager.default.removeItem(at: legacy.home)
        }
        let current = try context(pinned.root, "project_init")
        #expect(current.contains(loadingMap))
        #expect(current.contains("(W1, sha256 "))
        #expect(current.contains("(story-structures-c495ceb9495d, sha256 "))
        #expect(current.contains("(renderability-6790d7e0229e, sha256 "))
        #expect(!current.contains("(W7, sha256 "))
        #expect(!current.contains(selected))
        #expect(current.contains(rules))

        let unchanged = try context(legacy.root, "project_init")
        let document = try PhaseContractRuntime.contract(workflow: HostWorkflowKey.core(.current)).instructions(for: "project_init")
        #expect(unchanged.hasPrefix(document))
        for marker in [loadingMap, selected, rules, "Production knowledge 3.6.0"] {
            #expect(!unchanged.contains(marker))
        }
    }

    @Test func theProjectModelAndTheBriefDecideTheConditionalReads() throws {
        let named = try project(pinned: true, brief: brief(tone: [.melancholic]))
        defer { try? FileManager.default.removeItem(at: named.home) }
        let briefContext = try context(named.root, "brief", videoModel: "fal-ai/veo3")
        #expect(briefContext.contains("(W7, sha256 "))
        #expect(!briefContext.contains("(renderability-6790d7e0229e, sha256 "))
        #expect(briefContext.contains("- While no video model is named: renderability-6790d7e0229e"))
        #expect(!briefContext.contains("(genre-baselines-c1ea9b0b61cc, sha256 "))
        #expect(try context(named.root, "brief").contains("(renderability-6790d7e0229e, sha256 "))

        let documentary = try project(pinned: true, brief: brief(concept: .documentary))
        defer { try? FileManager.default.removeItem(at: documentary.home) }
        let evident = try context(documentary.root, "brief")
        #expect(evident.contains("(genre-baselines-c1ea9b0b61cc, sha256 "))
        #expect(evident.contains("(genre-baselines-631110cd5c2f, sha256 "))
    }

    @Test func laterPhasesGetTheSelectedLibrariesOfThePinnedRevisionAndItsRules() throws {
        let pinned = try project(pinned: true, brief: brief())
        let legacy = try project(pinned: false, brief: brief())
        defer {
            try? FileManager.default.removeItem(at: pinned.home)
            try? FileManager.default.removeItem(at: legacy.home)
        }
        let render = try context(pinned.root, "render")
        #expect(render.contains(selected))
        #expect(render.contains("film-production-video-prompting/"))
        #expect(render.contains(rules))
        #expect(render.contains("belong to the Render Slate, never inside the prompt"))
        #expect(!render.contains(loadingMap))

        let legacyRender = try context(legacy.root, "render")
        #expect(!legacyRender.contains(selected))
        #expect(!legacyRender.contains(rules))
    }
}
