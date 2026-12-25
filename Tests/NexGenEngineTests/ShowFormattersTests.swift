import Foundation
import Testing
@testable import NexGenEngine

@Suite("ShowArtifact dispatch + formatters")
struct ShowFormattersTests {

    private func tempHome() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("show-\(UUID().uuidString)")
        return url
    }

    @Test("unknown gate returns the no-display-artifact note")
    func unknownGate() throws {
        let home = tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let dataRoot = try ProjectScaffold.initProject(home: home, name: "demo")

        #expect(ShowArtifact.gate("nope", dataRoot: dataRoot) == "_Gate `nope` has no display artifact._")
    }

    @Test("gates with no artifact on an empty project return their placeholder")
    func missingArtifactPlaceholders() throws {
        let home = tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let dataRoot = try ProjectScaffold.initProject(home: home, name: "demo")

        for gate in ["brief", "treatment", "script", "storyboard", "shot_planning", "shotlist", "render"] {
            #expect(ShowArtifact.gate(gate, dataRoot: dataRoot) == "_Nothing for gate `\(gate)` yet._")
        }
        #expect(ShowArtifact.gate("bible", dataRoot: dataRoot) == "_No bible.yaml exists._")
        #expect(ShowArtifact.gate("analysis", dataRoot: dataRoot) == "_No analysis/ directory exists — analysis has not run._")
        #expect(ShowArtifact.gate("production_design", dataRoot: dataRoot) == "_No production_design.yaml exists — Production Design has not run._")
    }

    @Test("brief gate renders the artifact once written")
    func briefSmoke() throws {
        let home = tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let dataRoot = try ProjectScaffold.initProject(home: home, name: "demo")

        let brief = try Brief(
            project: "demo",
            generated: "2026-01-01",
            mission: .singleRelease,
            targetPlatform: "YouTube",
            aspectRatio: .landscape16x9,
            projectMode: "beat",
            conceptType: .narrative,
            visualMedium: .liveActionRealistic,
            figures: .artistOnly,
            lyricsIntegration: .literal
        )
        try YAMLArtifactStore(dataRoot: dataRoot).save(brief, to: PipelineLayout.briefFile)

        let out = ShowArtifact.gate("brief", dataRoot: dataRoot)
        #expect(out.hasPrefix("## Brief · demo"))
        #expect(out.contains("| Mission | `single_release` → YouTube |"))
        #expect(out.contains("| Budget | 50.00 € |"))
    }
}
