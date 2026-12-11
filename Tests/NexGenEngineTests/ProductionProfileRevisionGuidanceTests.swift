import Testing
@testable import NexGenEngine

@Suite("Production profile guidance per knowledge revision")
struct ProductionProfileRevisionGuidanceTests {
    private let profiles = [
        StandardProductionProfiles.generativeFilm,
        StandardProductionProfiles.narrativeStorytelling,
    ]
    private let phases = [
        "project_init", "brief", "treatment", "production_design", "storyboard", "bible",
        "shotlist", "sanity", "frames", "render", "render_review",
    ]

    @Test("a 3.1.1 project keeps the existing guidance byte for byte")
    func legacyGuidanceUnchanged() {
        for phase in phases {
            #expect(
                ProductionProfileGuidance.instructions(for: phase, profiles: profiles, revision: .v3_1_1)
                    == ProductionProfileGuidance.instructions(for: phase, profiles: profiles)
            )
        }
    }

    @Test("3.6.0 guidance keeps the plan complete and projects model-owned axes only with a recorded reason")
    func economyGuidance() {
        func guidance(_ phase: String) -> String {
            ProductionProfileGuidance.instructions(for: phase, profiles: profiles, revision: .v3_6_0)
        }
        let render = guidance("render")
        #expect(!render.contains("Keep prompts concise"))
        #expect(render.contains("compile_prompt steering with a recorded reason"))
        #expect(render.contains("a failed batch of this take"))
        #expect(render.contains("Use the planned rescue cut rather than improvising"))

        let shotlist = guidance("shotlist")
        #expect(shotlist.contains("Add a rescue cut for every yellow/red shot and record continuity locks"))
        #expect(shotlist.contains("match cuts are made in the edit"))
        #expect(shotlist.contains("approved plan truth, not prompt text"))
        #expect(shotlist.contains("narrative_beat"))

        #expect(guidance("production_design").contains("Crew choices marked ASSUMED"))
        for phase in ["treatment", "storyboard", "bible", "sanity", "frames"] {
            #expect(guidance(phase) == ProductionProfileGuidance.instructions(for: phase, profiles: profiles))
        }
    }
}
