import Foundation
import NexGenEngine

struct MediaManifest: Codable, Sendable, Equatable {
    static let currentVersion = 7

    var version: Int = currentVersion
    var entries: [MediaManifestEntry] = []
    var folders: [MediaFolder] = []
    var songAnchorAssetId: String?
    var songAnchorOwnsAsset = false
    /// The song clip as the app placed it. An insert in front of it may move it; every other difference makes it the user's.
    var songAnchorClip: Clip?
    var intakeRoleByAssetID: [String: String] = [:]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        // Saving would drop what a newer app wrote.
        guard version <= Self.currentVersion else { throw ProjectWorkingCopy.PersistError.newerProject }
        entries = try c.decodeIfPresent([MediaManifestEntry].self, forKey: .entries) ?? []
        folders = try c.decodeIfPresent([MediaFolder].self, forKey: .folders) ?? []
        songAnchorAssetId = try c.decodeIfPresent(String.self, forKey: .songAnchorAssetId)
        songAnchorOwnsAsset = try c.decodeIfPresent(
            Bool.self,
            forKey: .songAnchorOwnsAsset
        ) ?? false
        songAnchorClip = try c.decodeIfPresent(Clip.self, forKey: .songAnchorClip)
        intakeRoleByAssetID = try c.decodeIfPresent(
            [String: String].self,
            forKey: .intakeRoleByAssetID
        ) ?? [:]
        if let songAnchorAssetId {
            intakeRoleByAssetID[songAnchorAssetId] = "song"
        }
    }

    init() {}

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(max(version, Self.currentVersion), forKey: .version)
        try c.encode(entries, forKey: .entries)
        try c.encode(folders, forKey: .folders)
        try c.encodeIfPresent(songAnchorAssetId, forKey: .songAnchorAssetId)
        try c.encode(songAnchorOwnsAsset, forKey: .songAnchorOwnsAsset)
        try c.encodeIfPresent(songAnchorClip, forKey: .songAnchorClip)
        try c.encode(intakeRoleByAssetID, forKey: .intakeRoleByAssetID)
    }

    private enum CodingKeys: String, CodingKey {
        case version, entries, folders, songAnchorAssetId, songAnchorOwnsAsset, songAnchorClip, intakeRoleByAssetID
    }
}

extension MediaManifest {
    /// The version a project's media list was written in, read without decoding anything else in it.
    static func savedVersion(in project: URL) -> Int? {
        struct Header: Decodable { let version: Int? }
        guard let data = try? Data(contentsOf: project.appendingPathComponent(Project.manifestFilename)) else { return nil }
        return (try? JSONDecoder().decode(Header.self, from: data))?.version
    }

    /// Whether the app may replace this song clip. Its position does not decide that: an insert in front of the song moves it.
    /// Any other difference from what the app placed makes the clip the user's.
    /// With `adoptingAt`, a clip the user placed counts too while it equals what the app would place at that frame rate.
    func ownsSongClip(_ clip: Clip, adoptingAt fps: Int? = nil) -> Bool {
        if var placed = songAnchorClip {
            placed.startFrame = clip.startFrame
            if clip == placed { return true }
        }
        guard let fps, let song = entries.first(where: { $0.id == songAnchorAssetId }) else { return false }
        let whole = Clip(id: clip.id, mediaRef: song.id, mediaType: .audio, sourceClipType: .audio,
            startFrame: 0, durationFrames: clip.durationFrames)
        // Placing and changing the frame rate may round the length by one frame.
        return clip == whole && abs(clip.durationFrames - max(1, secondsToFrame(seconds: song.duration, fps: fps))) <= 1
    }
}

struct MediaManifestEntry: Codable, Sendable, Equatable, Identifiable {
    let id: String
    var name: String
    var type: ClipType
    var source: MediaSource
    var duration: Double
    var generationInput: GenerationInput?
    var sourceWidth: Int?
    var sourceHeight: Int?
    var sourceFPS: Double?
    var hasAudio: Bool?
    var folderId: String?
    var cachedRemoteURL: String?
    var cachedRemoteURLExpiresAt: Date?
    var originalFilename: String? = nil
    var origin: MediaAssetOrigin? = nil
}

struct MediaAssetOrigin: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable {
        case extractedAudio
    }

    let kind: Kind
    let sourceAssetID: String
    let sourceFilename: String
    let audioTrackNumber: Int
    let audioTrackLabel: String
}

struct GenerationInput: Codable, Sendable, Equatable {
    var prompt: String
    /// The original user/agent intent, kept alongside the compiled `prompt` so a rerun can recompile
    /// against the CURRENT ledger instead of replaying a stale compiled prompt. Optional and
    /// backward-compatible: manifests written before this field decode with `intent == nil`, and a
    /// rerun then falls back to the stored `prompt`. (#114)
    var intent: String? = nil
    /// Exact compile-time pipeline identity. Nil only for legacy or non-shot media.
    var promptShotId: String? = nil
    var promptProjectKey: String? = nil
    var promptShotFingerprint: String? = nil
    var model: String
    var duration: Int
    var aspectRatio: String
    var resolution: String?
    var quality: String?
    var imageURLs: [String]?
    /// Image-only
    var numImages: Int?
    /// Audio-only
    var voice: String?
    var lyrics: String?
    var styleInstructions: String?
    var instrumental: Bool?
    /// Video-only
    var generateAudio: Bool?
    var referenceImageURLs: [String]?
    var referenceVideoURLs: [String]?
    var referenceAudioURLs: [String]?

    /// Asset IDs for the references.
    var imageURLAssetIds: [String]?
    var referenceImageAssetIds: [String]?
    var referenceVideoAssetIds: [String]?
    var referenceAudioAssetIds: [String]?
    var spendTransactionId: String?
    var createdAt: Date?
    var sourceVideoAssetId: String?
    var startFrameAssetId: String?
    var endFrameAssetId: String?
    /// Video-only duration selection. Nil decodes legacy manifests as `.seconds(duration)`.
    var videoDuration: VideoDuration? = nil
    /// Exact host-owned route and ordered conditioning inputs for a pipeline generation.
    var productionRouting: ProductionGenerationRoutingProofV1? = nil
    var takeRepairPlanID: String? = nil
    var compileRecipe: GenerationCompileRecipe? = nil
    var referenceReceipts: [GenerationReferenceReceipt]? = nil
    var generationPackageID: String? = nil
    var frameReferencePlan: FrameReferencePlanV1? = nil
    var imageMaskAssetId: String? = nil
    var imageBackground: String? = nil
    var imageOutputFormat: String? = nil
    var imageOutputCompression: Int? = nil
    var imageMaskURL: String? = nil
    /// Source range an edit consumed. Nil on records written before ranges were recorded.
    var sourceRange: GenerationSourceRange? = nil
    /// The approved draft take this generation renders as its final (Draft→Final, skill 3.6.0 rule 13).
    /// Nil for every other generation, and then absent from the encoded bytes.
    var draftTakeID: String? = nil
    /// ElevenLabs text-to-speech only: the voice stability the director chose. Nil (never encoded) when the
    /// voice's stored settings applied.
    var voiceStability: Double? = nil
    /// Storyboard sketches only: the host compile receipt this request runs, checked again before it is sent.
    var storyboardCompileReceipt: String? = nil
    /// Upscale of a production frame only: the proven candidate this request was bound to.
    var frameUpscaleSource: FrameUpscaleSourceV1? = nil
    /// The check of the previous result; nil for the first run of a target and for free media.
    var retake: GenerationRetake? = nil
    /// Production frames only: the frame of the shot this image was made for.
    var frameRole: String? = nil
}

struct GenerationSourceRange: Codable, Sendable, Equatable {
    /// Nil when the whole source was used.
    let trim: GenerationSourceTrim?
}

struct GenerationSourceTrim: Codable, Sendable, Equatable {
    let trimStartFrame: Int
    let trimEndFrame: Int
    let sourceFramesConsumed: Int
    let fps: Int

    var durationSeconds: Double { Double(sourceFramesConsumed) / Double(max(1, fps)) }
}

struct GenerationCompileRecipe: Codable, Sendable, Equatable {
    let intent: String
    let setting: String
    let lighting: String
    let style: String
    let preserveComposition: Bool
    let styleFingerprint: String
    // Optional so recipes without a host medium keep their encoded bytes.
    var medium: String? = nil
    /// Steered model-owned axes with their recorded reasons (knowledge 3.6.0); nil keeps older bytes.
    var steering: [PromptSteeringV1]? = nil
}

struct ProductionGenerationRoutingBindingV1: Codable, Sendable, Equatable {
    let demandID: String
    let graphAssetID: String
    let graphAssetVersion: Int
    let mediaAssetID: String
    let path: String
    let sha256: String
    let modalityID: String
    let semanticJobID: String
    let inputSlotID: String
    let modeID: String

    private enum CodingKeys: String, CodingKey {
        case demandID = "demand_id"
        case graphAssetID = "graph_asset_id"
        case graphAssetVersion = "graph_asset_version"
        case mediaAssetID = "media_asset_id"
        case path
        case sha256
        case modalityID = "modality_id"
        case semanticJobID = "semantic_job_id"
        case inputSlotID = "input_slot_id"
        case modeID = "mode_id"
    }
}

struct ProductionGenerationRoutingProofV1: Codable, Sendable, Equatable {
    static let schemaVersion = "production-generation-routing/v1"

    let schema: String
    let projectID: String
    let shotID: String
    let modelID: String
    let providerID: String
    let transportID: String
    let endpointID: String
    let modelParam: String?
    let offeringID: String
    let requirement: ProductionRequirementV1
    let route: ProductionRouteV1
    let referencePlan: ReferencePlanV2
    let routeArtifactSHA256: String
    let requirementSHA256: String
    let capabilitiesSHA256: String
    let routeSHA256: String
    let referencePlanSHA256: String
    let orderedBindingsSHA256: String
    let orderedBindings: [ProductionGenerationRoutingBindingV1]
    let historicalAssetGraph: AssetGraphV1?
    let historicalDemandSet: ReferenceDemandSetV1?
    let offeringCapabilities: ResolvedVideoOfferingCapabilitiesV1
    let offeringCapabilitiesSHA256: String
    let productionMaterialization: CanonicalArtifactReferenceV1?

    private enum CodingKeys: String, CodingKey {
        case schema
        case projectID = "project_id"
        case shotID = "shot_id"
        case modelID = "model_id"
        case providerID = "provider_id"
        case transportID = "transport_id"
        case endpointID = "endpoint_id"
        case modelParam = "model_param"
        case offeringID = "offering_id"
        case requirement
        case route
        case referencePlan = "reference_plan"
        case routeArtifactSHA256 = "route_artifact_sha256"
        case requirementSHA256 = "requirement_sha256"
        case capabilitiesSHA256 = "capabilities_sha256"
        case routeSHA256 = "route_sha256"
        case referencePlanSHA256 = "reference_plan_sha256"
        case orderedBindingsSHA256 = "ordered_bindings_sha256"
        case orderedBindings = "ordered_bindings"
        case historicalAssetGraph = "historical_asset_graph"
        case historicalDemandSet = "historical_demand_set"
        case offeringCapabilities = "offering_capabilities"
        case offeringCapabilitiesSHA256 = "offering_capabilities_sha256"
        case productionMaterialization = "production_materialization"
    }

    init(
        projectID: String,
        shotID: String,
        modelID: String,
        providerID: String,
        transportID: String,
        endpointID: String,
        modelParam: String?,
        offeringID: String,
        requirement: ProductionRequirementV1,
        route: ProductionRouteV1,
        referencePlan: ReferencePlanV2,
        routeArtifactSHA256: String,
        requirementSHA256: String,
        capabilitiesSHA256: String,
        routeSHA256: String,
        referencePlanSHA256: String,
        orderedBindingsSHA256: String,
        orderedBindings: [ProductionGenerationRoutingBindingV1],
        offeringCapabilities: ResolvedVideoOfferingCapabilitiesV1,
        offeringCapabilitiesSHA256: String,
        historicalAssetGraph: AssetGraphV1? = nil,
        historicalDemandSet: ReferenceDemandSetV1? = nil,
        productionMaterialization: CanonicalArtifactReferenceV1? = nil
    ) {
        schema = Self.schemaVersion
        self.projectID = projectID
        self.shotID = shotID
        self.modelID = modelID
        self.providerID = providerID
        self.transportID = transportID
        self.endpointID = endpointID
        self.modelParam = modelParam
        self.offeringID = offeringID
        self.requirement = requirement
        self.route = route
        self.referencePlan = referencePlan
        self.routeArtifactSHA256 = routeArtifactSHA256
        self.requirementSHA256 = requirementSHA256
        self.capabilitiesSHA256 = capabilitiesSHA256
        self.routeSHA256 = routeSHA256
        self.referencePlanSHA256 = referencePlanSHA256
        self.orderedBindingsSHA256 = orderedBindingsSHA256
        self.orderedBindings = orderedBindings
        self.historicalAssetGraph = historicalAssetGraph
        self.historicalDemandSet = historicalDemandSet
        self.offeringCapabilities = offeringCapabilities
        self.offeringCapabilitiesSHA256 = offeringCapabilitiesSHA256
        self.productionMaterialization = productionMaterialization
    }

    func matches(_ target: ResolvedGenerationTarget) -> Bool {
        modelID == target.modelId
            && providerID == target.provider.rawValue
            && transportID == target.transport.rawValue
            && endpointID == target.endpoint
            && modelParam == target.binding?.modelParam
            && offeringCapabilities == target.binding?.resolvedVideoCapabilities
    }
}

enum MediaSource: Codable, Sendable, Equatable {
    case external(absolutePath: String)
    case project(relativePath: String)
}
