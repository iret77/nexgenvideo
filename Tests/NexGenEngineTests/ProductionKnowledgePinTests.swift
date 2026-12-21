import Foundation
import Testing
@testable import FixtureFictionPlugin
@testable import MusicvideoPlugin
@testable import NexGenEngine

@Suite("Production knowledge pin and revisions")
struct ProductionKnowledgePinTests {
    private func temporaryDataRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("a project without a pin runs on the legacy 3.1.1 catalog")
    func unpinnedProjectIsLegacy() throws {
        let dataRoot = try temporaryDataRoot()

        #expect(try ProductionKnowledgePinStoreV1.load(dataRoot: dataRoot) == nil)
        #expect(try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot) == .v3_1_1)
        #expect(!ProductionKnowledgeRevisionV1.v3_1_1.appliesEconomyDoctrine)
        let catalog = try EngineProductionKnowledgeResourcesV1.loadCatalog(dataRoot: dataRoot)
        let legacy = try EngineProductionKnowledgeResourcesV1.loadCatalog()
        #expect(catalog.libraries.map(\.id.rawValue) == legacy.libraries.map(\.id.rawValue))
        #expect(catalog.libraries.map(\.version.rawValue) == legacy.libraries.map(\.version.rawValue))
        #expect(!FileManager.default.fileExists(
            atPath: ProductionKnowledgePinStoreV1.url(dataRoot: dataRoot).path
        ))
    }

    @Test("a new project pins 3.8.2 and an existing pin is never overwritten")
    func pinNewProject() throws {
        let fresh = try temporaryDataRoot()
        let pin = try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: fresh)
        #expect(pin.revision == .v3_8_2)
        #expect(pin.sourceCommit == "d2b403dd01d8ebe5d51b25cffb836dbc404aa806")
        #expect(try ProductionKnowledgePinStoreV1.revision(dataRoot: fresh) == .v3_8_2)
        #expect(ProductionKnowledgeRevisionV1.v3_6_0.appliesEconomyDoctrine)
        #expect(ProductionKnowledgeRevisionV1.v3_8_2.appliesEconomyDoctrine)
        #expect(ProductionKnowledgeRevisionV1.allCases.filter(\.appliesEvidenceDoctrine) == [.v3_8_2])
        let stored = try JSONSerialization.jsonObject(
            with: Data(contentsOf: ProductionKnowledgePinStoreV1.url(dataRoot: fresh))
        ) as? [String: Any]
        #expect(stored?["schema"] as? String == "production-knowledge-pin/v1")
        #expect(stored?["revision"] as? String == "3.8.2")

        let older = try temporaryDataRoot()
        try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: older, revision: .v3_1_1)
        let before = try Data(contentsOf: ProductionKnowledgePinStoreV1.url(dataRoot: older))
        let kept = try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: older)
        #expect(kept.revision == .v3_1_1)
        #expect(try Data(contentsOf: ProductionKnowledgePinStoreV1.url(dataRoot: older)) == before)
    }

    @Test("an unknown revision or a pin that disagrees with the bundled knowledge is rejected")
    func invalidPins() throws {
        let unknown = try temporaryDataRoot()
        try Data(#"{"revision":"9.9.9","schema":"production-knowledge-pin/v1","sourceCommit":"0000000000000000000000000000000000000000"}"#.utf8)
            .write(to: ProductionKnowledgePinStoreV1.url(dataRoot: unknown))
        #expect(throws: ProductionKnowledgeErrorV1.self) {
            _ = try ProductionKnowledgePinStoreV1.revision(dataRoot: unknown)
        }
        #expect(throws: ProductionKnowledgeErrorV1.self) {
            _ = try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: unknown)
        }

        let mismatched = try temporaryDataRoot()
        try Data(#"{"revision":"3.6.0","schema":"production-knowledge-pin/v1","sourceCommit":"0333751214c7af17977dd33f0ba88ba9c352421e"}"#.utf8)
            .write(to: ProductionKnowledgePinStoreV1.url(dataRoot: mismatched))
        #expect(throws: ProductionKnowledgeErrorV1.self) {
            _ = try EngineProductionKnowledgeResourcesV1.loadCatalog(dataRoot: mismatched)
        }
    }

    @Test("the 3.6.0 catalog replaces every source library and keeps profiles and NGV libraries")
    func revisionCatalog() throws {
        let legacy = try EngineProductionKnowledgeResourcesV1.loadCatalog()
        let catalog = try EngineProductionKnowledgeResourcesV1.loadCatalog(revision: .v3_6_0)
        let prefix = EngineProductionKnowledgeResourcesV1.sourceLibraryPrefix

        #expect(catalog.profiles.map(\.id.rawValue) == legacy.profiles.map(\.id.rawValue))
        #expect(
            catalog.libraries.filter { !$0.id.rawValue.hasPrefix(prefix) }.map(\.id.rawValue)
                == legacy.libraries.filter { !$0.id.rawValue.hasPrefix(prefix) }.map(\.id.rawValue)
        )
        let source = catalog.libraries.filter { $0.id.rawValue.hasPrefix(prefix) }
        #expect(source.count == 21)
        #expect(source.allSatisfy {
            $0.version.rawValue == "3.6.0"
                && $0.provenance.sourceCommit == "46a02f2038df1944ff58ff435fb406010f76b3e8"
        })
        #expect(source.flatMap(\.entries).count == 348)
        #expect(catalog.library(id: "film-production-blueprints")?.entries.count == 42)
        #expect(catalog.library(id: "film-production-agent-models") != nil)
        #expect(catalog.library(id: "film-production-readme") == nil)
        #expect(legacy.library(id: "film-production-agent-models") == nil)
    }

    @Test("the 3.8.2 catalog adds the direction examples and cites its own commit")
    func catalogOf382() throws {
        let catalog = try EngineProductionKnowledgeResourcesV1.loadCatalog(revision: .v3_8_2)
        let source = catalog.libraries.filter {
            $0.id.rawValue.hasPrefix(EngineProductionKnowledgeResourcesV1.sourceLibraryPrefix)
        }
        #expect(source.count == 22)
        #expect(source.flatMap(\.entries).count == 367)
        #expect(source.allSatisfy { $0.provenance.sourceCommit == "d2b403dd01d8ebe5d51b25cffb836dbc404aa806" })
        #expect(catalog.library(id: "film-production-direction-examples") != nil)
    }

    @Test("every registered consumer validates against the pinned catalogs",
          arguments: [ProductionKnowledgeRevisionV1.v3_6_0, .v3_8_2])
    func consumersValidate(revision: ProductionKnowledgeRevisionV1) throws {
        let catalog = try EngineProductionKnowledgeResourcesV1.loadCatalog(revision: revision)

        let musicvideo = PackRegistry()
        musicvideo.load(MusicvideoPack())
        try ProductionKnowledgeConsumerRegistryV1(
            registrations: musicvideo.engine.productionKnowledgeConsumers
        ).validateResources(in: catalog)

        let fixture = PackRegistry()
        fixture.load(FixtureFictionPack())
        try ProductionKnowledgeConsumerRegistryV1(
            registrations: fixture.engine.productionKnowledgeConsumers
        ).validateResources(in: catalog)
    }

    @Test("every 3.6.0 recipe resolves with criteria that match its Verify clauses")
    func revisionStyles() throws {
        let catalog = try EngineProductionKnowledgeResourcesV1.loadCatalog(revision: .v3_6_0)
        let library = try #require(catalog.library(id: "film-production-blueprints"))
        let prefix = "Blueprint verification: "
        var directors = 0
        for entry in library.entries {
            let criteria = try entry.guidance.filter { $0.hasPrefix(prefix) }.map {
                try JSONDecoder().decode(ProductionStyleCriterionV1.self, from: Data($0.dropFirst(prefix.count).utf8))
            }
            #expect(!criteria.isEmpty)
            #expect(criteria.map(\.sourceClause).joined(separator: " ") == entry.verifyCriteria.first)
            #expect(!entry.guidance.contains { $0.hasPrefix("Blueprint dimension Verify: ") && $0.contains("[edit]") })
            if entry.id.rawValue.hasPrefix("director-") {
                directors += 1
                let resolved = try ResolvedProductionStyleV1.resolve(.init(directorID: entry.id.rawValue), catalog: catalog)
                #expect(resolved.criteria.map(\.source) == criteria)
                try resolved.validate(catalog: catalog)
            }
        }
        #expect(directors > 0)
    }
}
