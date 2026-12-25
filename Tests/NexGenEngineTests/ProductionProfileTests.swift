import Testing
@testable import NexGenEngine

@Suite("Production profiles")
struct ProductionProfileTests {
    @Test("engine contract refuses packs built before the sanity registry was removed")
    func engineVersion() {
        #expect(NexGenEngine.version == "0.3.0")
        #expect(EngineContract.current == 14)
        #expect(EngineContract.minimumCompatible == 14)
    }

    @Test("profile activation is driven by generic project metadata")
    func profileActivation() {
        let registry = EngineRegistry()
        registry.registerProductionProfiles([
            StandardProductionProfiles.generativeFilm,
            StandardProductionProfiles.narrativeStorytelling,
        ])

        #expect(registry.activeProductionProfileIDs(metadata: [:]) == [.generativeFilm])
        #expect(
            registry.activeProductionProfileIDs(metadata: ["concept_type": "narrative"])
                == [.generativeFilm, .narrativeStorytelling]
        )
        #expect(
            registry.activeProductionProfileIDs(metadata: ["concept_type": " Hybrid "])
                == [.generativeFilm, .narrativeStorytelling]
        )
        #expect(
            registry.activeProductionProfileIDs(metadata: ["concept_type": "performance"])
                == [.generativeFilm]
        )
    }
}
