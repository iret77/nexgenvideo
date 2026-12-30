import Foundation
import NexGenEngine

/// The image model Storyboard sketches run on. Only the user chooses it; the agent can neither pick nor change it.
@MainActor
enum PipelineStoryboardSketchModel {
    enum Source: String, Codable, Sendable {
        case project
        case brief
        case thisTime = "this_time"
    }

    struct Choice: Equatable, Sendable {
        let modelID: String
        let source: Source
    }

    /// The user's This Time Only choice, the project's preferred model, then the Brief's image model; nil when the
    /// user chose none.
    static func choice(editor: EditorViewModel, sessionID: UUID?, dataRoot: URL, references: Bool,
                       catalog: ModelCatalog, isRunnable: (String) -> Bool = { _ in true }) -> Choice? {
        if let once = oneTimeChoice(service: editor.agentService, sessionID: sessionID, references: references, isRunnable: isRunnable) {
            return Choice(modelID: once.modelID, source: .thisTime)
        }
        return standing(editor: editor, dataRoot: dataRoot, references: references, catalog: catalog, isRunnable: isRunnable)
    }

    /// The chat's open This Time Only choice for a sketch, for its compilation and its reservation alike. One whose model
    /// no longer runs gives way.
    static func oneTimeChoice(service: AgentService, sessionID: UUID?, references: Bool,
                              isRunnable: (String) -> Bool) -> OneTimeModelChoice? {
        guard let sessionID else { return nil }
        let open = service.oneTimeModelChoices.filter { $0.sessionID == sessionID && $0.reservedBy == nil && isRunnable($0.modelID) }
        for task in tasks(references: references) {
            if let once = open.first(where: { $0.task == task }) { return once }
        }
        return nil
    }

    static func tasks(references: Bool) -> [GenerationTask] {
        references ? [.imageEdit, .imageConcept] : [.imageConcept, .imageEdit]
    }

    /// The models the choice dialog offers. A sketch with references still runs on a text-to-image model when no
    /// image-editing model is available; its references are then named as not sent.
    static func offeredChoices(references: Bool, state: ModelSetupState) -> (task: GenerationTask, choices: [String])? {
        (references ? [GenerationTask.imageEdit, .imageConcept] : [.imageConcept])
            .map { (task: $0, choices: ProjectModelRouting.choices(for: $0, state: state)) }
            .first { !$0.choices.isEmpty }
    }

    /// A preference whose model no longer runs gives way to the next one, so a choice made for the other task counts.
    static func standing(editor: EditorViewModel, dataRoot: URL, references: Bool, catalog: ModelCatalog,
                         isRunnable: (String) -> Bool = { _ in true }) -> Choice? {
        let tasks = tasks(references: references)
        let preferences = editor.projectModelPreferences
        if !preferences.isUnreadable, let id = tasks.compactMap({ preferences.modelID(for: $0) }).first(where: isRunnable) {
            return Choice(modelID: id, source: .project)
        }
        guard let brief = loadBrief(dataRoot: dataRoot),
              brief.frameImageModel != unansweredBriefModel || briefNamesModel(dataRoot: dataRoot),
              let id = briefModelID(brief, catalog: catalog) else { return nil }
        return Choice(modelID: id, source: .brief)
    }

    /// The model the choice dialog proposes first.
    static func proposal(dataRoot: URL, catalog: ModelCatalog) -> String? {
        loadBrief(dataRoot: dataRoot).flatMap { briefModelID($0, catalog: catalog) }
    }

    /// `write_brief` stores this value when the user named no image model, so on its own it proves no choice.
    private static let unansweredBriefModel = FrameImageModel.googleGemini3Pro

    nonisolated static let briefChoicePath = "brief/image-model-choice.v1.json"
    nonisolated private static let briefChoiceSchema = "brief-image-model-choice/v1"

    private struct BriefChoice: Codable {
        let schema: String
        let briefSHA256: String
        let frameImageModel: String
        let named: Bool
    }

    /// Records whether `write_brief` named the image model, bound to the exact Brief it wrote.
    nonisolated static func recordBriefChoice(named: Bool, dataRoot: URL) throws {
        let bytes = try Data(contentsOf: ProjectLocalFile.resolve(PipelineLayout.briefFile, dataRoot: dataRoot))
        guard let brief = loadBrief(dataRoot: dataRoot) else { return }
        _ = try ProjectLocalFile.ensureDirectory((briefChoicePath as NSString).deletingLastPathComponent, dataRoot: dataRoot)
        try PlanningWriterIO.json(BriefChoice(schema: briefChoiceSchema, briefSHA256: FileDigest.sha256(of: bytes),
            frameImageModel: brief.frameImageModel.rawValue, named: named))
            .write(to: dataRoot.appendingPathComponent(briefChoicePath), options: .atomic)
    }

    /// Whether the user named the image model of exactly the current Brief.
    nonisolated static func briefNamesModel(dataRoot: URL) -> Bool {
        guard let record = try? PlanningWriterIO.read(BriefChoice.self, at: briefChoicePath, dataRoot: dataRoot),
              let bytes = try? Data(contentsOf: ProjectLocalFile.resolve(PipelineLayout.briefFile, dataRoot: dataRoot)) else { return false }
        return record.schema == briefChoiceSchema && record.named && record.briefSHA256 == FileDigest.sha256(of: bytes)
    }

    /// Runs a change of the Brief that leaves its image model alone; the user's choice moves on to the new Brief.
    nonisolated static func keepingBriefChoice(dataRoot: URL, _ change: () throws -> Void) throws {
        let named = briefNamesModel(dataRoot: dataRoot)
        try change()
        if named { try recordBriefChoice(named: true, dataRoot: dataRoot) }
    }

    nonisolated private static func loadBrief(dataRoot: URL) -> Brief? {
        try? YAMLArtifactStore(dataRoot: dataRoot).load(Brief.self, at: PipelineLayout.briefFile)
    }

    private static func briefModelID(_ brief: Brief, catalog: ModelCatalog) -> String? {
        guard brief.frameImageModel == .other else {
            return BriefImageModelBinding.catalogModelID(for: brief.frameImageModel)
        }
        return brief.frameImageModelOther.flatMap { BriefImageModelBinding.catalogMatch($0, in: catalog.image).model?.id }
    }

    /// The chosen model, or another endpoint of it that takes reference images (or needs none); never a disabled one.
    static func variant(of modelID: String, references: Bool, index: ModelCatalogIndex, catalog: ModelCatalog,
                        isEnabled: @MainActor (String) -> Bool) -> ImageModelConfig? {
        func serves(_ model: ImageModelConfig) -> Bool {
            references ? model.supportsImageReference && model.maxReferenceImages > 0 : !model.requiresImageReference
        }
        guard let base = catalog.image.first(where: { $0.id == modelID }) else { return nil }
        let usableBase = isEnabled(base.id) ? base : nil
        if let usableBase, serves(usableBase) { return usableBase }
        let siblings = catalog.image.filter {
            serves($0) && index.isRunnable($0.id) && isEnabled($0.id) && isSameModel($0.id, modelID, index: index)
        }
        let providers = Set(index.tags[modelID]?.providers ?? [])
        let sameProvider = siblings.filter { !providers.isDisjoint(with: index.tags[$0.id]?.providers ?? []) }
        let candidates = (sameProvider.isEmpty ? siblings : sameProvider)
            .sorted { $0.maxReferenceImages == $1.maxReferenceImages ? $0.id < $1.id : $0.maxReferenceImages > $1.maxReferenceImages }
        // Without a reference endpoint the sketch still runs; its missing references are listed.
        return candidates.first ?? usableBase.flatMap { $0.requiresImageReference ? nil : $0 }
    }

    static func isSameModel(_ first: String, _ second: String, index: ModelCatalogIndex) -> Bool {
        if first == second { return true }
        guard let left = index.listing(first)?.identity, let right = index.listing(second)?.identity else { return false }
        return left == right
    }

    static func refusal(requested: String, required: String) -> ToolError {
        ToolError("Storyboard sketches run on the image model the user chose for this project: \(ModelCatalog.deriveLogicalId(required)). "
            + "'\(requested)' is not that model. Omit model, or ask the user with propose_model to change the choice.")
    }
}
