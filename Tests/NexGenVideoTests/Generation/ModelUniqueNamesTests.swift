import Foundation
import Testing

@testable import NexGenVideo

@Suite("Names of models that share a display name")
struct ModelUniqueNamesTests {
    private static func listing(_ id: String, variant: String? = nil, tasks: [GenerationTask] = [.videoFromText]) -> ModelListing {
        ModelListing(
            id: id, displayName: "Kling", kind: .video, tasks: tasks, isWorldModel: false,
            identity: ModelIdentity(familyKey: "kling", familyName: "Kling", generation: "3", tier: .production, variantLabel: variant),
            metadata: ModelEndpointMetadata(status: .active), coverage: ModelCapabilityCoverage(), card: nil,
            isRecognizedFamily: true, promptInput: true, capabilities: [], maxDurationSeconds: nil, maxResolution: nil, unitPrice: nil)
    }

    private static func names(_ listings: [ModelListing], providers: [String: [GenerationProvider]] = [:]) -> [String?] {
        let index = ModelCatalogIndex(overview: ModelOverview(listings: listings, hiddenIDs: []),
            runnableIDs: Set(listings.map(\.id)), providers: providers, now: Date())
        return listings.map { index.uniqueName($0.id) }
    }

    @Test("the smallest detail that differs is added, and nothing else")
    func smallestDetail() {
        #expect(Self.names([Self.listing("a/kling", variant: "Pro"), Self.listing("b/kling", variant: "Turbo")],
                           providers: ["a/kling": [.fal], "b/kling": [.fal]]) == ["Kling · Pro", "Kling · Turbo"])
        #expect(Self.names([Self.listing("a/kling", variant: "Pro"), Self.listing("b/kling", variant: "Pro")],
                           providers: ["a/kling": [.fal], "b/kling": [.runway]])
            == ["Kling · \(GenerationProvider.fal.displayName)", "Kling · \(GenerationProvider.runway.displayName)"])
        #expect(Self.names([Self.listing("kling/fast-mode/video"), Self.listing("kling/slow-mode/video")])
            == ["Kling · fast mode", "Kling · slow mode"])
    }

    @Test("a number is added only where the route reads the same, too")
    func ordinalForRemainingCollisions() {
        #expect(Self.names([Self.listing("kling/fast-mode"), Self.listing("kling/fast mode"), Self.listing("kling/slow")])
            == ["Kling · kling · fast mode (2)", "Kling · kling · fast mode (1)", "Kling · slow"])
    }

    @Test("models that are never offered together keep the plain name")
    func separateTasks() {
        #expect(Self.names([Self.listing("a/kling"), Self.listing("b/kling", tasks: [.videoExtend])]) == ["Kling", "Kling"])
    }
}
