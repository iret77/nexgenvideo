import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Style recommendation by knowledge revision")
@MainActor
struct StyleRecommendationRevisionTests {
    private func text(_ result: ToolResult) throws -> String {
        guard let first = result.content.first, case .text(let value) = first else {
            throw ToolError("Expected recommendation text.")
        }
        return value
    }

    private func dataRoot(pinned revision: ProductionKnowledgeRevisionV1?) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if let revision { try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: url, revision: revision) }
        return url
    }

    @Test("a 3.6.0 project gets ASSUMED proposals from the pinned catalog, a 3.1.1 project the unchanged V1 recommendation")
    func recommendStyleFollowsThePin() throws {
        let executor = ToolExecutor(editorProvider: { nil })
        let args: [String: Any] = ["operation": "recommend_style", "named_styles": ["Fincher", "Lubezki"]]

        let current = try text(executor.getProductionKnowledge(args, dataRoot: dataRoot(pinned: .v3_6_0)))
        let proposals = try JSONDecoder().decode(ProductionStyleRecommendationV2.self, from: Data(current.utf8))
        let catalog = try EngineProductionKnowledgeResourcesV1.loadCatalog(revision: .v3_6_0)
        let pinnedAdvice = try ProductionStyleAdvisorV2.recommend(revision: .v3_6_0, namedStyles: ["Fincher", "Lubezki"],
                                                                  catalog: catalog)
        #expect(proposals == pinnedAdvice)
        #expect(proposals.schema == ProductionStyleRecommendationV2.schemaVersion)
        let tension = try #require(proposals.proposals.first)
        #expect(tension.status == .assumed)
        #expect(tension.standing == .tension)

        let legacy = try text(executor.getProductionKnowledge(args, dataRoot: dataRoot(pinned: nil)))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let expected = try ProductionStyleAdvisorV1.recommend(namedStyles: ["Fincher", "Lubezki"],
                                                              catalog: EngineProductionKnowledgeResourcesV1.loadCatalog())
        #expect(legacy == String(decoding: try encoder.encode(expected), as: UTF8.self))
    }
}
