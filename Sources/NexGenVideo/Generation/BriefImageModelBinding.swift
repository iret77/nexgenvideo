import Foundation
import NexGenEngine

/// The image model a brief role fixes for host-run generations.
struct BriefImageModelBinding: Equatable, Sendable {
    let briefField: String
    let briefValue: String
    let roleLabel: String
    let catalogModelID: String?
    private let lookupFailure: String?

    var source: String { "\(roleLabel) in the brief" }

    /// Production Design renders its lighting anchor with the Bible-images route, which falls back to
    /// the frame route when the brief leaves it unset.
    @MainActor
    static func productionDesign(_ brief: Brief, bibleImageModelID: String? = nil,
                                 models: [ImageModelConfig] = ImageModelConfig.allModels) -> Self {
        if let bible = brief.bibleImageModel {
            return Self(model: bible, field: "bible_image_model", roleLabel: "Bible images",
                        other: bibleImageModelID, models: models)
        }
        return Self(model: brief.frameImageModel, field: "frame_image_model", roleLabel: "Frame images",
                    other: brief.frameImageModelOther, models: models)
    }

    @MainActor
    static func productionDesign(dataRoot: URL, models: [ImageModelConfig] = ImageModelConfig.allModels) throws -> Self {
        let brief: Brief, bibleImageModelID: String?
        do {
            brief = try YAMLArtifactStore(dataRoot: dataRoot).load(Brief.self, at: PipelineLayout.briefFile)
            try brief.validate()
            bibleImageModelID = try BriefBibleImageModel.read(dataRoot: dataRoot)
        } catch {
            throw ToolError(
                "Production Design images are bound to brief.bible_image_model, but brief.yaml could not be read: "
                    + "\(error.localizedDescription) Repair the brief before generating."
            )
        }
        return productionDesign(brief, bibleImageModelID: bibleImageModelID, models: models)
    }

    private init(model: FrameImageModel, field: String, roleLabel: String,
                 other: String? = nil, models: [ImageModelConfig] = []) {
        self.briefField = field
        self.roleLabel = roleLabel
        if model == .other, let value = other?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            let match = Self.catalogMatch(value, in: models)
            briefValue = value
            catalogModelID = match.model?.id
            lookupFailure = match.reason
        } else {
            briefValue = model.rawValue
            catalogModelID = Self.catalogModelID(for: model)
            lookupFailure = nil
        }
    }

    static func catalogMatch(_ raw: String, in models: [ImageModelConfig],
                             allowDisplayName: Bool = true) -> (model: ImageModelConfig?, reason: String?) {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return (nil, "The brief names no specific model.") }
        if let exact = models.first(where: { $0.id == value }) { return (exact, nil) }
        let key = value.lowercased()
        let matches = models.filter {
            $0.id.lowercased() == key || ModelCatalog.deriveLogicalId($0.id).lowercased() == key
                || (allowDisplayName && $0.displayName.lowercased() == key)
        }
        guard let match = matches.first else { return (nil, notInCatalog(value, models)) }
        guard matches.count == 1 else { return (nil, ambiguity(readableName(of: value, in: models), matches)) }
        return (match, nil)
    }

    private static func ambiguity(_ name: String, _ matches: [ImageModelConfig]) -> String {
        let providers = matches.map { match in
            Set((match.entry.offers ?? ProviderManifest.defaultOffers(forModelId: match.id)).map(\.provider.displayName))
        }
        let names = Set(providers).count > 1 ? providers.reduce(into: Set<String>()) { $0.formUnion($1) }.sorted() : []
        return "Several choices match \(name)" + (names.isEmpty ? "" : " (\(names.joined(separator: ", ")))")
            + ". Choose a model for this image."
    }

    /// The catalog's name for a stored brief value, or the one model knowledge gives it while the entry is absent.
    static func readableName(of value: String, in models: [ImageModelConfig]) -> String {
        let id = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let model = models.first(where: { $0.id == id }) { return model.displayName }
        guard !id.isEmpty, !id.contains(where: \.isWhitespace) else { return id }
        let identity = ModelKnowledgeStore.shared.identity(endpointID: id, displayName: nil, groupKey: nil)
        return [identity.familyName, identity.generation, identity.variantLabel].compactMap { $0 }.joined(separator: " ")
    }

    /// Host catalog id behind a brief value; nil for `other`, which names its model in a separate field.
    nonisolated static func catalogModelID(for model: FrameImageModel) -> String? {
        switch model {
        case .falNanoBanana, .falFluxPro11,
             .falGptImage25Flare, .falGptImage25FlareEdit,
             .falGptImage25Sunburst, .falGptImage25SunburstEdit:
            return String(model.rawValue.dropFirst("fal:".count))
        case .runwayGemini3Pro, .runwayGemini31Flash, .runwayGemini25Flash,
             .runwayGen4Image, .runwayGen4ImageTurbo:
            return "runway/" + model.rawValue.dropFirst("runway:".count)
        case .googleGemini3Pro:
            return "google/gemini-3-pro-image"
        case .googleGemini31Flash:
            return "google/gemini-3.1-flash-image"
        case .other:
            return nil
        }
    }

    func liveModel(in models: [ImageModelConfig]) -> ImageModelConfig? {
        catalogModelID.flatMap { id in models.first { $0.id == id } }
    }

    func modelName(in models: [ImageModelConfig]) -> String {
        Self.readableName(of: catalogModelID ?? briefValue, in: models)
    }

    private static func notInCatalog(_ value: String, _ models: [ImageModelConfig]) -> String {
        "\(readableName(of: value, in: models)) is not in the live model catalog."
    }

    func unmappedReason(in models: [ImageModelConfig]) -> String? {
        if let lookupFailure { return lookupFailure }
        if let catalogModelID {
            return liveModel(in: models) == nil ? Self.notInCatalog(catalogModelID, models) : nil
        }
        return "The brief names no specific model."
    }
}
