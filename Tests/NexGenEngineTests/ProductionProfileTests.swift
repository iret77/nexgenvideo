import Testing
@testable import NexGenEngine

@Suite("Production profiles")
struct ProductionProfileTests {
    @Test("engine planning contract preserves the legacy compatibility floor")
    func engineVersion() {
        #expect(NexGenEngine.version == "0.3.0")
        #expect(EngineContract.current == 13)
        #expect(EngineContract.minimumCompatible == 2)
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

    @Test("audit profile carrier preserves arbitrary metadata and exact identifiers")
    func auditProfileCarrier() throws {
        var context = AuditContext(
            shotlist: try ShotlistTests.shotlist(),
            extra: ["owner": "project"]
        )
        context.productionProfileIDs = [
            .generativeFilm,
            ProductionProfileID(rawValue: "studio,custom"),
        ]

        #expect(context.productionProfileIDs == [
            .generativeFilm,
            ProductionProfileID(rawValue: "studio,custom"),
        ])
        #expect(context.extra?["owner"] == "project")

        context.productionProfileIDs = []
        #expect(context.extra == ["owner": "project"])
    }
}
