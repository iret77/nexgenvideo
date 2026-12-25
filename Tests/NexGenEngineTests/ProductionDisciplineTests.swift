import Testing
@testable import NexGenEngine

@Suite("Production discipline")
struct ProductionDisciplineTests {
    @Test("route discipline is derived from an effective capability profile")
    func routeDisciplineFromCapabilities() {
        let origin = ResolvedCapabilityOriginV1(
            kind: .exact,
            profileID: "fixture-video-profile"
        )
        let profile = ResolvedCapabilityProfileV1(
            requestedIdentity: nil,
            resolvedIdentity: nil,
            defensiveProfileID: nil,
            researchNeeded: false,
            fields: ResolvedCapabilityFieldsV1(
                integers: [
                    CapabilityFieldIDV1.visibleCharacters: ResolvedCapabilityValueV1(
                        value: 5,
                        semantics: .reliableCapacity,
                        origin: origin,
                        evidence: []
                    ),
                    CapabilityFieldIDV1.totalReferences: ResolvedCapabilityValueV1(
                        value: 7,
                        semantics: .hardAPILimit,
                        origin: origin,
                        evidence: []
                    ),
                ],
                decimals: [
                    CapabilityFieldIDV1.durationMaximum: ResolvedCapabilityValueV1(
                        value: 24,
                        semantics: .hardAPILimit,
                        origin: origin,
                        evidence: []
                    ),
                    CapabilityFieldIDV1.durationMinimum: ResolvedCapabilityValueV1(
                        value: 4,
                        semantics: .hardAPILimit,
                        origin: origin,
                        evidence: []
                    ),
                ]
            )
        )

        #expect(
            ProductionRouteDisciplineV1(capabilityProfile: profile)
                == ProductionRouteDisciplineV1(
                maximumVisibleCharacters: 5,
                maximumDurationSeconds: 24,
                maximumReferences: 7,
                minimumDurationSeconds: 4
            )
        )
    }
}
