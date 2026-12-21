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

    @Test("a pinned project reads the phase document followed by the pack's overlay for its revision",
          arguments: [ProductionKnowledgeRevisionV1.v3_6_0, .v3_8_2])
    func currentAppendsTheOverlay(revision: ProductionKnowledgeRevisionV1) throws {
        let contract = try CurrentMusicvideoFixture.load()
        var overlaid: Set<String> = []
        for phase in contract.order {
            let base = try contract.instructions(for: phase)
            let current = try contract.instructions(for: phase, revision: revision)
            #expect(current.hasPrefix(base), "\(phase)")
            guard current != base else { continue }
            overlaid.insert(phase)
            #expect(current.contains("# Production knowledge \(revision.rawValue) for this phase"), "\(phase)")
        }
        #expect(overlaid == ["project_init", "brief", "treatment", "storyboard", "shotlist", "render"])
        let shotlist = try contract.instructions(for: "shotlist", revision: revision)
        #expect(shotlist.contains("A shot runs as long as the musical beat it covers."))
        #expect(shotlist.contains("State performance as evidence") == (revision == .v3_8_2))
    }

    @Test("every overlay belongs to a declared phase document",
          arguments: [ProductionKnowledgeRevisionV1.v3_6_0, .v3_8_2])
    func overlaysHaveNoOrphans(revision: ProductionKnowledgeRevisionV1) throws {
        let contract = try CurrentMusicvideoFixture.load()
        let directory = contract.resourceRoot
            .appendingPathComponent(ResolvedPhaseContract.revisionOverlayDirectory)
            .appendingPathComponent(revision.rawValue)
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
                phase: "project_init")
        }
        let current = try context(pinned: true)
        #expect(current.contains("# Production knowledge 3.8.2 for this phase"))
        #expect(current.contains("never ask for a genre"))
        #expect(current.contains("New-project loading map"))
        #expect(current.contains("(genre-baselines-2e86fb41eb39, sha256 "))
        let legacy = try context(pinned: false)
        let base = try contract.instructions(for: "project_init")
        #expect(legacy.hasPrefix(base))
        #expect(!legacy.contains("Production knowledge 3."))
        #expect(!legacy.contains("New-project loading map"))
    }
}
