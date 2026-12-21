import AppKit
import Foundation
import NexGenEngine

extension Notification.Name {
    /// A project's preferred models or its one-time model choices changed; their models are protected.
    static let projectModelChoicesChanged = Notification.Name("projectModelChoicesChanged")
}

/// Models open projects already route to, pin in the brief or chose; setups restrict new choices, never these.
enum ModelRouteProtection {
    @MainActor
    static func openProjectModelIDs() -> Set<String> {
        let editors = NSDocumentController.shared.documents.compactMap { ($0 as? VideoProject)?.editorViewModel }
        let roots = editors.compactMap(\.workingRoot).compactMap { DataRootResolver.dataRoot(of: $0) }
        let routed = roots.reduce(into: Set<String>()) { $0.formUnion(projectModelIDs(dataRoot: $1)) }
        return editors.reduce(into: routed) { $0.formUnion(chosenModelIDs(editor: $1)) }
    }

    /// The project's preferred models and its pending one-time choices: a project's choice counts as enabled there.
    @MainActor
    static func chosenModelIDs(editor: EditorViewModel) -> Set<String> {
        Set(editor.projectModelPreferences.entries.values)
            .union(editor.agentService.oneTimeModelChoices.map(\.modelID))
    }

    /// Current shot-planning routes, legacy per-shot route files and the brief's image model choices.
    @MainActor
    static func projectModelIDs(dataRoot: URL, models: [ImageModelConfig] = ImageModelConfig.allModels) -> Set<String> {
        var ids = Set<String>()
        if let brief = try? YAMLArtifactStore(dataRoot: dataRoot).load(Brief.self, at: PipelineLayout.briefFile) {
            let pinned = [brief.frameImageModel] + [brief.bibleImageModel, brief.compositeImageModel].compactMap { $0 }
            ids.formUnion(pinned.compactMap(BriefImageModelBinding.catalogModelID(for:)))
            if brief.frameImageModel == .other, let value = brief.frameImageModelOther,
               let model = BriefImageModelBinding.catalogMatch(value, in: models).model {
                ids.insert(model.id)
            }
        }
        var paths: [String] = []
        if let promotion = try? PlanningWriterIO.read(
            ShotPlanningPromotionV1.self, at: ShotPlanningPromotionV1.currentPath, dataRoot: dataRoot
        ) {
            paths += promotion.routes.map(\.route.path)
        }
        let legacy = dataRoot.appendingPathComponent(PipelineLayout.referencePlansDir, isDirectory: true)
        if let shotIDs = try? FileManager.default.contentsOfDirectory(atPath: legacy.path) {
            paths += shotIDs.sorted().map { PipelineLayout.productionRouteFile(shotID: $0) }
        }
        return ids.union(paths.compactMap { path in
            try? PlanningWriterIO.read(RoutedOffering.self, at: path, dataRoot: dataRoot).offering.catalogModelID
        })
    }

    private struct RoutedOffering: Decodable {
        let offering: CapabilityOfferingIdentityV1
    }
}
