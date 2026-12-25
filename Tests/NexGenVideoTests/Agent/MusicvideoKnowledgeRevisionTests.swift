import Foundation
@testable import MusicvideoPlugin
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Music Video phase documents per production knowledge revision")
struct MusicvideoKnowledgeRevisionTests {
    @Test("a legacy project reads the unchanged phase documents")
    func legacyReadsTheBaseDocuments() throws {
        let contract = try CurrentMusicvideoFixture.load()
        for phase in contract.order {
            let legacy = try contract.instructions(for: phase, revision: .v3_1_1)
            let base = try contract.instructions(for: phase)
            #expect(legacy == base, "\(phase)")
        }
    }

    @Test("a 3.6.0 project reads the phase document followed by the pack's overlay")
    func currentAppendsTheOverlay() throws {
        let contract = try CurrentMusicvideoFixture.load()
        var overlaid: Set<String> = []
        for phase in contract.order {
            let base = try contract.instructions(for: phase)
            let current = try contract.instructions(for: phase, revision: .v3_6_0)
            #expect(current.hasPrefix(base), "\(phase)")
            guard current != base else { continue }
            overlaid.insert(phase)
            #expect(current.contains("# Production knowledge 3.6.0 for this phase"), "\(phase)")
        }
        #expect(overlaid == ["project_init", "brief", "treatment", "storyboard", "shotlist", "render"])
        let shotlist = try contract.instructions(for: "shotlist", revision: .v3_6_0)
        #expect(shotlist.contains("A shot runs as long as the musical beat it covers."))
    }

    @Test("the agent reads the common phase text and the pack's own text, and no paragraph twice")
    func everyPhaseCarriesTheCommonAndThePackText() throws {
        let contract = try CurrentMusicvideoFixture.load()
        let core = try CoreProductionPhaseContract.resolve()
        let workflow = try HostWorkflowKey.resolve(binding: CurrentMusicvideoFixture.binding, contract: contract)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("mv-phase-text-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let dataRoot = try ProjectScaffold.initProject(home: home, name: "phase-text")
        try YAMLArtifactStore(dataRoot: dataRoot).save(try Brief(project: "phase-text", generated: "fixture", mission: .demo,
            targetPlatform: "YouTube", aspectRatio: .landscape16x9, projectMode: "section", conceptType: .narrative,
            visualMedium: .liveActionRealistic, figures: .none, lyricsIntegration: .ignored), to: PipelineLayout.briefFile)
        for phase in contract.order {
            let text = try PipelineProductionRuntimeContext.instructions(dataRoot: dataRoot, workflow: workflow, phase: phase)
            let declaration = try #require(contract.phase(phase)?.declaration)
            let own = try String(contentsOf: contract.resourceRoot.appendingPathComponent(declaration.instructions), encoding: .utf8)
            guard phase != "analysis" else {
                #expect(text.hasPrefix(own), "analysis exists only in the pack")
                continue
            }
            let common = try core.instructions(for: phase)
            #expect(text.hasPrefix(common + "\n\n" + own), "\(phase): common text, then pack text")
            func paragraphs(_ text: String) -> Set<String> {
                Set(text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            }
            #expect(paragraphs(common).isDisjoint(with: paragraphs(own)), "\(phase): repeated paragraph")
        }
    }

    @Test("every overlay belongs to a declared phase document")
    func overlaysHaveNoOrphans() throws {
        let contract = try CurrentMusicvideoFixture.load()
        let directory = contract.resourceRoot
            .appendingPathComponent(ResolvedPhaseContract.revisionOverlayDirectory)
            .appendingPathComponent(ProductionKnowledgeRevisionV1.v3_6_0.rawValue)
        let files = try FileManager.default.subpathsOfDirectory(atPath: directory.path).filter { path in
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(path).path, isDirectory: &isDirectory)
            return !isDirectory.boolValue
        }
        let declared = Set(contract.phases.map(\.declaration.instructions))
        #expect(files.count == 6)
        #expect(Set(files).isSubset(of: declared), "\(Set(files).subtracting(declared).sorted())")
    }

    @Test("the runtime context carries the overlay and the loading map only for a pinned project")
    func runtimeContextFollowsThePin() throws {
        let contract = try CurrentMusicvideoFixture.load()
        let workflow = try HostWorkflowKey.resolve(binding: CurrentMusicvideoFixture.binding, contract: contract)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("mv-knowledge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        func context(pinned: Bool) throws -> String {
            let name = pinned ? "current" : "legacy"
            let dataRoot = try ProjectScaffold.initProject(home: home.appendingPathComponent(name), name: name)
            if pinned { try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: dataRoot) }
            return try PipelineProductionRuntimeContext.instructions(dataRoot: dataRoot, workflow: workflow,
                phase: "project_init", videoModel: nil)
        }
        let current = try context(pinned: true)
        #expect(current.contains("# Production knowledge 3.6.0 for this phase"))
        #expect(current.contains("never ask for a genre"))
        #expect(current.contains("New-project loading map"))
        #expect(current.contains("(genre-baselines-2e86fb41eb39, sha256 "))
        let legacy = try context(pinned: false)
        let base = try contract.instructions(for: "project_init")
        #expect(legacy.hasPrefix(base))
        #expect(!legacy.contains("Production knowledge 3.6.0"))
        #expect(!legacy.contains("New-project loading map"))
    }
}
