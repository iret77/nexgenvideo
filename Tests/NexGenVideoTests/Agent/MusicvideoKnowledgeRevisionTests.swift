import Foundation
@testable import MusicvideoPlugin
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Music Video phase documents per production knowledge revision")
struct MusicvideoKnowledgeRevisionTests {
    @Test func aSeparateReviewCallGetsTheReviewRulesOfItsRevision() throws {
        let contract = try CoreProductionPhaseContract.resolve()
        let document = try contract.instructions(for: "render_review")
        #expect(try contract.renderReviewInstructions(revision: .v3_6_0) == document)
        let current = try contract.renderReviewInstructions(revision: .v3_8_2)
        #expect(current.hasPrefix(document))
        for rule in ProductionKnowledgePhaseRulesV1.rules(revision: .v3_8_2, knowledgePhase: "review") { #expect(current.contains(rule)) }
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

    @Test("the runtime context carries the overlay and the loading map; a project without a pin gets none")
    func runtimeContextFollowsThePin() throws {
        let contract = try CurrentMusicvideoFixture.load()
        let workflow = try HostWorkflowKey.resolve(binding: CurrentMusicvideoFixture.binding, contract: contract)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("mv-knowledge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let dataRoot = try ProjectScaffold.initProject(home: home, name: "current")
        func context() throws -> String {
            try PipelineProductionRuntimeContext.instructions(dataRoot: dataRoot, workflow: workflow,
                phase: "project_init", videoModel: nil)
        }
        let current = try context()
        #expect(current.contains("# Production knowledge 3.8.2 for this phase"))
        #expect(current.contains("never ask for a genre"))
        #expect(current.contains("New-project loading map"))
        #expect(current.contains("(genre-baselines-2e86fb41eb39, sha256 "))
        try FileManager.default.removeItem(at: dataRoot.appendingPathComponent(ProductionKnowledgePinV1.filename))
        #expect(throws: (any Error).self) { try context() }
    }
}
