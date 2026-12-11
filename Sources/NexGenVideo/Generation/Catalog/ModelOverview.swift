import Foundation
import os

/// Listing facts a provider publishes for one endpoint; every field is optional because few providers publish them.
struct ModelEndpointMetadata: Sendable, Equatable {
    var displayName: String?
    var category: String?
    var groupKey: String?
    var status: ModelEndpointStatus
    var replacement: String?
    var retiresAt: Date?
    var releaseDate: Date?
    /// Free-form provider tags; they feed search only, never a filter.
    var providerTags: [String]

    init(
        displayName: String? = nil,
        category: String? = nil,
        groupKey: String? = nil,
        status: ModelEndpointStatus = .active,
        replacement: String? = nil,
        retiresAt: Date? = nil,
        releaseDate: Date? = nil,
        providerTags: [String] = []
    ) {
        self.displayName = displayName
        self.category = category
        self.groupKey = groupKey
        self.status = status
        self.replacement = replacement
        self.retiresAt = retiresAt
        self.releaseDate = releaseDate
        self.providerTags = providerTags
    }
}

struct ModelListingInput: Sendable {
    let entry: CatalogEntry
    /// Task a provider schema declares; it wins over capability classification.
    let schemaTask: GenerationTask?
    let isWorldModel: Bool
    let metadata: ModelEndpointMetadata?
    /// Whether the provider schema takes a prompt; `nil` when no schema is known.
    let promptInput: Bool?
    let generatesAudio: Bool

    init(
        entry: CatalogEntry,
        schemaTask: GenerationTask? = nil,
        isWorldModel: Bool = false,
        metadata: ModelEndpointMetadata? = nil,
        promptInput: Bool? = nil,
        generatesAudio: Bool = false
    ) {
        self.entry = entry
        self.schemaTask = schemaTask
        self.isWorldModel = isWorldModel
        self.metadata = metadata
        self.promptInput = promptInput
        self.generatesAudio = generatesAudio
    }
}

struct ModelListing: Sendable, Equatable {
    let id: String
    let displayName: String
    let kind: CatalogEntry.Kind
    /// Primary task first; empty only for world models.
    let tasks: [GenerationTask]
    let isWorldModel: Bool
    let identity: ModelIdentity
    let metadata: ModelEndpointMetadata
    let coverage: ModelCapabilityCoverage
    let card: ModelFamilyCard?
    let isRecognizedFamily: Bool
    let promptInput: Bool?
    let capabilities: Set<ModelTags.Capability>
    let maxDurationSeconds: Double?
    let maxResolution: ModelTags.Resolution?
    /// Lowest catalog credit price per second or image; a tie-break only.
    let unitPrice: Double?

    var primaryTask: GenerationTask? { tasks.first }

    func candidate(for task: GenerationTask) -> ModelShortlistCandidate {
        ModelShortlistCandidate(
            id: id,
            identity: identity,
            task: task,
            status: metadata.status,
            coverage: coverage,
            card: card,
            releaseDate: metadata.releaseDate,
            price: unitPrice
        )
    }
}

struct ModelOverview: Sendable {
    let listings: [ModelListing]
    /// Catalog ids that are never listed and never enabled.
    let hiddenIDs: Set<String>

    static let empty = ModelOverview(listings: [], hiddenIDs: [])

    static func build(
        _ inputs: [ModelListingInput],
        store: ModelKnowledgeStore
    ) -> ModelOverview {
        var listings: [ModelListing] = []
        var hidden = Set<String>()
        for input in inputs {
            let entry = input.entry
            let metadata = input.metadata ?? ModelEndpointMetadata()
            let tasks = input.isWorldModel
                ? []
                : input.schemaTask.map { [$0] } ?? ModelTaskClassifier.tasks(for: entry)
            if !input.isWorldModel,
               tasks.isEmpty || ModelVisibility.isHidden(id: entry.id, category: metadata.category) {
                hidden.insert(entry.id)
                continue
            }
            let identity = store.identity(
                endpointID: entry.id,
                displayName: metadata.displayName ?? entry.displayName,
                groupKey: metadata.groupKey
            )
            var coverage = ModelCoverageMapper.coverage(for: entry)
            if input.generatesAudio { coverage.supportsNativeAudio = true }
            listings.append(ModelListing(
                id: entry.id,
                displayName: entry.displayName,
                kind: entry.kind,
                tasks: tasks,
                isWorldModel: input.isWorldModel,
                identity: identity,
                metadata: metadata,
                coverage: coverage,
                card: store.card(for: identity, media: Set(tasks.map(\.medium))),
                isRecognizedFamily: store.isRecognizedFamily(identity.familyKey),
                promptInput: input.promptInput,
                capabilities: ModelTagDeriver.capabilities(entry: entry, coverage: coverage),
                maxDurationSeconds: ModelTagDeriver.maxDurationSeconds(coverage: coverage),
                maxResolution: coverage.resolutions.compactMap(ModelTags.Resolution.init(token:)).max(),
                unitPrice: ModelTagDeriver.unitPrice(entry: entry)
            ))
        }
        return ModelOverview(listings: listings, hiddenIDs: hidden)
    }
}

enum ModelVisibility {
    static let hiddenCategories: Set<String> = [
        "training", "llm", "vision", "speech-to-text", "audio-to-text", "video-to-text", "image-to-text",
        "text-to-text", "json", "text-to-json", "image-to-json", "image-to-3d", "text-to-3d", "3d-to-3d",
    ]
    private static let hiddenWords: Set<String> = [
        "training", "trainer", "finetune", "finetuning", "llm", "vlm", "stt", "transcribe", "transcription",
        "whisper", "wizper",
    ]
    private static let hiddenPhrases = ["fine-tune", "fine-tuning", "speech-to-text", "audio-to-text", "to-3d"]

    /// Training, LLM and text output, speech-to-text and 3D; world models are exempted by the caller.
    static func isHidden(id: String, category: String?) -> Bool {
        if let category, hiddenCategories.contains(category.lowercased()) { return true }
        let lowered = id.lowercased()
        if hiddenPhrases.contains(where: { lowered.contains($0) }) { return true }
        let words = lowered.split(whereSeparator: { "/-_.".contains($0) }).map(String.init)
        return words.contains { hiddenWords.contains($0) || isThreeDimensional($0) }
    }

    private static func isThreeDimensional(_ word: String) -> Bool {
        guard word.hasSuffix("3d") else { return false }
        return word == "3d" || word.dropLast(2).last?.isLetter == true
    }
}

enum ModelTaskClassifier {
    static func tasks(for entry: CatalogEntry) -> [GenerationTask] {
        switch entry.uiCapabilities {
        case .image(let caps): imageTasks(caps)
        case .video(let caps): videoTasks(caps)
        case .audio(let caps): audioTasks(caps, id: entry.id, displayName: entry.displayName)
        case .upscale(let caps): upscaleTasks(caps)
        }
    }

    static func imageTasks(_ caps: ImageCaps) -> [GenerationTask] {
        let acceptsReferences = caps.supportsImageReference && caps.maxReferenceImages > 0
        var tasks: [GenerationTask] = caps.requiresImageReference ? [.imageEdit] : [.imageConcept]
        if !caps.requiresImageReference, acceptsReferences { tasks.append(.imageEdit) }
        if caps.supportsMask, caps.requiresImageReference || acceptsReferences { tasks.append(.imageInpaint) }
        return tasks
    }

    static func videoTasks(_ caps: VideoCaps) -> [GenerationTask] {
        if caps.requiresSourceVideo {
            switch caps.sourceVideoOperation {
            case .extendForward?, .extendBackward?: return [.videoExtend]
            case .transform?, nil: return [.videoEdit]
            }
        }
        let legacyStartImage = isLegacyStartImage(caps)
        let startFrame = caps.supportsFirstFrame || legacyStartImage
        let firstLast = caps.supportsFirstFrame && caps.supportsLastFrame
        let references = !legacyStartImage
            && (caps.maxReferenceImages > 0 || caps.maxReferenceVideos > 0 || caps.maxReferenceAudios > 0)
        var tasks: [GenerationTask] = []
        if caps.requiresReferenceImage {
            guard startFrame else { return references ? [.videoFromReferences] : [.videoFromStartFrame] }
            tasks.append(.videoFromStartFrame)
        } else if references, !caps.supportsFirstFrame {
            return [.videoFromReferences]
        } else {
            tasks.append(.videoFromText)
            if startFrame { tasks.append(.videoFromStartFrame) }
        }
        if firstLast { tasks.append(.videoFromFirstLastFrame) }
        if references { tasks.append(.videoFromReferences) }
        return tasks
    }

    static func audioTasks(_ caps: AudioCaps, id: String, displayName: String) -> [GenerationTask] {
        switch caps.category {
        case "music": return [.music]
        case "sfx": return [.soundEffect]
        case "tts":
            let isDialogue = (id + " " + displayName).lowercased().contains("dialogue")
            return [isDialogue ? .dialogue : .speech]
        default: return []
        }
    }

    static func upscaleTasks(_ caps: UpscaleCaps) -> [GenerationTask] {
        var tasks: [GenerationTask] = []
        if caps.supportedTypes.contains("image") { tasks.append(.imageUpscale) }
        if caps.supportedTypes.contains("video") { tasks.append(.videoUpscale) }
        return tasks
    }

    /// Curated image-to-video entries carry their start image as the single required reference.
    static func isLegacyStartImage(_ caps: VideoCaps) -> Bool {
        caps.requiresReferenceImage && !caps.supportsFirstFrame && caps.maxReferenceImages == 1
            && caps.maxReferenceVideos == 0 && caps.maxReferenceAudios == 0
    }
}

enum ModelCoverageMapper {
    static func coverage(for entry: CatalogEntry) -> ModelCapabilityCoverage {
        switch entry.uiCapabilities {
        case .video(let caps):
            let legacyStartImage = ModelTaskClassifier.isLegacyStartImage(caps)
            let range = caps.duration.range.flatMap { range -> ClosedRange<Double>? in
                range.min <= range.max ? Double(range.min)...Double(range.max) : nil
            }
            let nativeAudio = (entry.offers ?? []).contains { $0.resolvedVideoCapabilities?.supportsNativeAudio == true }
            return ModelCapabilityCoverage(
                supportsStartFrame: caps.supportsFirstFrame || legacyStartImage,
                supportsEndFrame: caps.supportsLastFrame,
                maxReferenceImages: legacyStartImage ? 0 : caps.maxReferenceImages,
                maxReferenceVideos: caps.maxReferenceVideos,
                maxReferenceAudios: caps.maxReferenceAudios,
                maxTotalReferences: legacyStartImage ? nil : caps.maxTotalReferences,
                durationValues: caps.duration.discrete.map(Double.init),
                durationRange: range,
                aspectRatios: caps.aspectRatios,
                resolutions: caps.resolutions ?? [],
                supportsNativeAudio: nativeAudio
            )
        case .image(let caps):
            return ModelCapabilityCoverage(
                maxReferenceImages: caps.maxReferenceImages,
                aspectRatios: caps.aspectRatios,
                resolutions: caps.resolutions ?? []
            )
        case .audio(let caps):
            var range: ClosedRange<Double>?
            if let minimum = caps.minSeconds, let maximum = caps.maxSeconds, minimum <= maximum {
                range = Double(minimum)...Double(maximum)
            }
            return ModelCapabilityCoverage(
                durationValues: (caps.durations ?? []).map(Double.init),
                durationRange: range
            )
        case .upscale:
            return ModelCapabilityCoverage()
        }
    }
}

extension GenerationTask {
    init(_ task: FalSchemaTask) {
        switch task {
        case .imageConcept: self = .imageConcept
        case .imageEdit: self = .imageEdit
        case .imageInpaint: self = .imageInpaint
        case .imageUpscale: self = .imageUpscale
        case .videoFromText: self = .videoFromText
        case .videoFromStartFrame: self = .videoFromStartFrame
        case .videoFromFirstLastFrame: self = .videoFromFirstLastFrame
        case .videoFromReferences: self = .videoFromReferences
        case .videoExtend: self = .videoExtend
        case .videoLipSync: self = .videoLipSync
        case .videoEdit: self = .videoEdit
        case .videoCameraControl: self = .videoCameraControl
        case .videoUpscale: self = .videoUpscale
        case .speech: self = .speech
        case .dialogue: self = .dialogue
        case .music: self = .music
        case .soundEffect: self = .soundEffect
        case .voiceChange: self = .voiceChange
        case .stemSeparation: self = .stemSeparation
        }
    }
}

/// Bundled model knowledge plus an identity cache; the seed is immutable for the app's lifetime.
final class ModelKnowledgeStore: Sendable {
    static let shared = ModelKnowledgeStore(knowledge: loadBundled())

    let knowledge: ModelKnowledge
    private let familyKeys: Set<String>
    private let identities = OSAllocatedUnfairLock(initialState: [String: ModelIdentity]())

    init(knowledge: ModelKnowledge) {
        self.knowledge = knowledge
        familyKeys = Set(knowledge.seed.identity.families.map(\.key))
    }

    func identity(endpointID: String, displayName: String?, groupKey: String?) -> ModelIdentity {
        let key = [endpointID, displayName ?? "", groupKey ?? ""].joined(separator: "\u{1F}")
        if let cached = identities.withLock({ $0[key] }) { return cached }
        let parsed = knowledge.identity(endpointID: endpointID, displayName: displayName, groupKey: groupKey)
        identities.withLock { $0[key] = parsed }
        return parsed
    }

    func card(for identity: ModelIdentity, media: Set<GenerationTask.Medium>) -> ModelFamilyCard? {
        knowledge.card(for: identity, media: media)
    }

    func isRecognizedFamily(_ familyKey: String) -> Bool {
        familyKeys.contains(familyKey)
    }

    private static func loadBundled() -> ModelKnowledge {
        do {
            return try ModelKnowledge.bundled()
        } catch {
            Log.generation.error("Bundled model knowledge could not be loaded: \(error)")
            return ModelKnowledge(seed: ModelKnowledgeSeed(
                schema: ModelKnowledgeSeed.schemaVersion,
                observedAt: "1970-01-01",
                identity: ModelIdentityAliasTable(
                    hostingSegments: [], vendorSegments: [], tierMarkers: [], variantTokens: [], labels: [], families: []
                ),
                tagVocabulary: [],
                cards: [],
                unlistedEndpointIDs: []
            ))
        }
    }
}
