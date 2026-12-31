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

    private func pinnedDataRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: url)
        return url
    }

    @Test("a project gets ASSUMED proposals from its pinned catalog")
    func recommendStyleFollowsThePin() throws {
        let executor = ToolExecutor(editorProvider: { nil })
        let args: [String: Any] = ["operation": "recommend_style", "named_styles": ["Fincher", "Lubezki"]]

        let current = try text(executor.getProductionKnowledge(args, dataRoot: pinnedDataRoot()))
        let proposals = try JSONDecoder().decode(ProductionStyleRecommendationV2.self, from: Data(current.utf8))
        let catalog = try EngineProductionKnowledgeResourcesV1.loadCatalog(revision: .current)
        let pinnedAdvice = try ProductionStyleAdvisorV2.recommend(revision: .current, namedStyles: ["Fincher", "Lubezki"],
                                                                  catalog: catalog)
        #expect(proposals == pinnedAdvice)
        #expect(proposals.schema == ProductionStyleRecommendationV2.schemaVersion)
        let tension = try #require(proposals.proposals.first)
        #expect(tension.status == .assumed)
        #expect(tension.standing == .tension)
    }
}
