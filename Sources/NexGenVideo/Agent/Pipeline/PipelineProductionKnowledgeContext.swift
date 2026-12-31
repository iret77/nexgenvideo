import Foundation
import NexGenEngine

enum PipelineProductionKnowledgeContext {
    static func append(to original: String, dataRoot: URL, phase: String, packName: String,
                       videoModel: String?) throws -> String {
        let registry = PackCatalog.registry(activePack: packName)
        let consumers = try ProductionKnowledgeConsumerRegistryV1(
            registrations: registry.productionKnowledgeConsumers
        )
        guard let registration = consumers.registration(for: packName) else {
            return original
        }
        return try append(to: original, dataRoot: dataRoot, phase: phase, packName: packName,
            videoModel: videoModel, registration: registration, consumers: consumers,
            activeProfileIDs: { registry.activeProductionProfileIDs(metadata: $0) })
    }

    /// Generic (core V2) phase knowledge.
    static func appendCore(to original: String, dataRoot: URL, phase: String, videoModel: String?) throws -> String {
        let registration = CoreProductionKnowledge.registration
        let consumers = try ProductionKnowledgeConsumerRegistryV1(registrations: [registration])
        return try append(to: original, dataRoot: dataRoot, phase: phase, packName: CoreProductionKnowledge.packID,
            videoModel: videoModel, registration: registration, consumers: consumers,
            activeProfileIDs: CoreProductionKnowledge.activeProfileIDs)
    }

    static func revision(dataRoot: URL) throws -> ProductionKnowledgeRevisionV1 {
        do {
            return try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot)
        } catch {
            Log.agent.error("production knowledge pin unavailable error=\(error.localizedDescription)")
            let file = ProductionKnowledgePinV1.filename
            let exists = FileManager.default.fileExists(atPath: ProductionKnowledgePinStoreV1.url(dataRoot: dataRoot).path)
            throw ToolError("This project's file \(file) \(exists ? "cannot be read" : "is missing"). Restore the project from a backup.")
        }
    }

    private static func append(
        to original: String,
        dataRoot: URL,
        phase: String,
        packName: String,
        videoModel: String?,
        registration: ProductionKnowledgeConsumerRegistrationV1,
        consumers: ProductionKnowledgeConsumerRegistryV1,
        activeProfileIDs: ([String: String]) -> Set<ProductionProfileID>
    ) throws -> String {
        var prompt = original
        let revision = try revision(dataRoot: dataRoot)
        let productionKnowledgeCatalog: ProductionKnowledgeCatalogV1
        do {
            productionKnowledgeCatalog = try EngineProductionKnowledgeResourcesV1.loadCatalog(revision: revision)
            try consumers.validateResources(in: productionKnowledgeCatalog)
        } catch {
            Log.agent.error(
                "production knowledge unavailable error=\(error.localizedDescription)"
            )
            throw ToolError(
                "NexGenVideo's production knowledge is damaged. Reinstall the app."
            )
        }
        let descriptor = registration.descriptor
        let metadata: ProductionKnowledgeActivationMetadataV1
        do {
            metadata = try registration.metadataProvider(dataRoot, phase)
        } catch let blocked as GateBlocked {
            throw ToolError(blocked.message)
        } catch {
            throw ToolError(
                "The \(packName) production-knowledge activation metadata is unavailable: "
                    + error.localizedDescription
            )
        }
        let activeProfiles = Set(
            activeProfileIDs(metadata.values).map {
                ProductionProfileDescriptorIDV1(rawValue: $0.rawValue)
            }
        )
        let undeclaredProfiles = activeProfiles.subtracting(descriptor.profileResourceIDs)
        guard undeclaredProfiles.isEmpty else {
            throw ToolError(
                "The \(packName) production-knowledge descriptor does not declare active profiles: "
                    + undeclaredProfiles.map(\.rawValue).sorted().joined(separator: ", ")
            )
        }
        let selection = descriptor.selection(for: phase)
        let knowledgePhase = selection?.knowledgePhase ?? phase
        let declaredLibraries = Set(selection?.libraryIDs ?? [])
        var activeLibraries: Set<CreativeKnowledgeLibraryIDV1>
        if let requested = metadata.activeLibraryIDs {
            let undeclaredLibraries = requested.subtracting(declaredLibraries)
            guard undeclaredLibraries.isEmpty else {
                throw ToolError(
                    "The \(packName) activation metadata requested undeclared production libraries: "
                        + undeclaredLibraries.map(\.rawValue).sorted().joined(separator: ", ")
                )
            }
            activeLibraries = requested
        } else {
            activeLibraries = declaredLibraries
        }
        let loadingMap = try loadingMap(revision: revision, knowledgePhase: knowledgePhase,
            dataRoot: dataRoot, videoModel: videoModel, metadata: metadata)
        if loadingMap != nil { activeLibraries = [] }
        let preferredLibraryOrder = (selection?.libraryIDs ?? []).filter {
            activeLibraries.contains($0)
        }
        let assembly = try ProductionKnowledgeContextAssemblerV1(
            catalog: productionKnowledgeCatalog,
            predicates: ProductionMachinePredicateRegistryV1.standard()
        ).assemble(
            ProductionKnowledgeAssemblyQueryV1(
                packID: packName,
                phase: knowledgePhase,
                intentTags: metadata.intentTags.union(selection?.intentTags ?? []),
                activeProfileIDs: activeProfiles,
                activeLibraryIDs: activeLibraries,
                budget: descriptor.budget
            ),
            preferredLibraryOrder: preferredLibraryOrder,
            excludingEntryIDs: otherTechniqueChapters(revision: revision, knowledgePhase: knowledgePhase, dataRoot: dataRoot)
        )
        if !assembly.prompt.isEmpty {
            prompt += "\n\nFollow this selected core production knowledge:\n\n\(assembly.prompt)"
        }
        if !assembly.omittedLibraryEntryIDs.isEmpty {
            prompt += "\n\nAdditional selected guidance is available through get_production_knowledge(operation: read, entryID: ...). Retrieve complete applicable entries before using them: "
                + assembly.omittedLibraryEntryIDs.joined(separator: ", ")
            Log.agent.warning(
                "production knowledge budget omitted="
                    + assembly.omittedLibraryEntryIDs.joined(separator: ",")
                    + " bytes=\(assembly.utf8Bytes) tokens=\(assembly.estimatedTokens)"
            )
        }
        if let loadingMap { prompt += "\n\n" + loadingMap }
        if let rules = ProductionKnowledgePhaseRulesV1.prompt(revision: revision, knowledgePhase: knowledgePhase) {
            prompt += "\n\n" + rules
        }
        return prompt
    }

    /// The chapters of the techniques this project does not use. The medium chapter also guides
    /// stills, so it stays outside the phases that write or judge video prompts.
    private static func otherTechniqueChapters(
        revision: ProductionKnowledgeRevisionV1, knowledgePhase: String, dataRoot: URL
    ) throws -> Set<String> {
        guard let chosen = try ProductionTechniqueStoreV1.load(dataRoot: dataRoot)?.current?.technique else { return [] }
        let videoPhase = ["shotlist", "render", "review"].contains(knowledgePhase)
        return Set(try archive(revision: revision).techniques
            .filter { $0.id != chosen.rawValue && (videoPhase || $0.mediumSelection == nil) }
            .flatMap(\.techniqueEntryIDs))
    }

    private static func archive(revision: ProductionKnowledgeRevisionV1) throws -> ProductionKnowledgeArchiveV1 {
        do {
            return try EngineProductionKnowledgeResourcesV1.loadArchive(revision: revision)
        } catch {
            Log.agent.error("production knowledge archive unavailable error=\(error.localizedDescription)")
            throw ToolError("NexGenVideo's production knowledge is damaged. Reinstall the app.")
        }
    }

    /// The loading map's reads for `knowledgePhase`, or nil where the phase is not one of its
    /// knowledge phases.
    private static func loadingMap(
        revision: ProductionKnowledgeRevisionV1,
        knowledgePhase: String,
        dataRoot: URL,
        videoModel: String?,
        metadata: ProductionKnowledgeActivationMetadataV1
    ) throws -> String? {
        guard ProductionKnowledgeLoadingMapV1.knowledgePhases.contains(knowledgePhase) else { return nil }
        let archive = try archive(revision: revision)
        let brief: Brief?
        do {
            brief = try ProductionKnowledgeLoadingMapV1.brief(dataRoot: dataRoot)
        } catch {
            throw ToolError("The Brief is unreadable. Repair or restore it before continuing: " + error.localizedDescription)
        }
        let plan = try archive.readNewProjectPlan(
            ProductionKnowledgeLoadingMapV1.conditions(brief: brief, videoModel: videoModel, metadata: metadata)
        )
        return ProductionKnowledgeLoadingMapV1.prompt(plan)
    }
}
