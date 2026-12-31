import Foundation

// MARK: - Generation parameter / job types
//
// Provider-agnostic generation types, submitted through the BYO-provider-key layer
// (fal.ai / Runway / …) in Generation/Providers.

enum BackendGenerationParams: Encodable, Sendable {
    case video(VideoGenerationParams)
    case image(ImageGenerationParams)
    case audio(AudioGenerationParams)
    case upscale(UpscaleGenerationParams)

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .video(let p): try c.encode(p)
        case .image(let p): try c.encode(p)
        case .audio(let p): try c.encode(p)
        case .upscale(let p): try c.encode(p)
        }
    }
}

struct ResolvedGenerationTarget: Sendable, Hashable, Codable {
    let modelId: String
    let provider: GenerationProvider
    let endpoint: String
    let binding: ProviderBinding?

    var transport: ProviderTransport { binding?.transport ?? .api }
}

struct GenerationPricingInput: Sendable, Equatable {
    let modelId: String
    let modality: GenerationRequest.Modality
    let durationSeconds: Double?
    let outputCount: Int
    let resolution: String?
    let quality: String?
    let promptCharacterCount: Int
    let promptUTF8ByteCount: Int
    let generateAudio: Bool?
    let referenceCount: Int
    let prompt: String?

    init(
        modelId: String,
        modality: GenerationRequest.Modality,
        durationSeconds: Double?,
        outputCount: Int,
        resolution: String?,
        quality: String?,
        promptCharacterCount: Int,
        promptUTF8ByteCount: Int? = nil,
        generateAudio: Bool?,
        referenceCount: Int = 0,
        prompt: String? = nil
    ) {
        self.modelId = modelId
        self.modality = modality
        self.durationSeconds = durationSeconds
        self.outputCount = outputCount
        self.resolution = resolution
        self.quality = quality
        self.promptCharacterCount = promptCharacterCount
        self.promptUTF8ByteCount = max(promptCharacterCount, promptUTF8ByteCount ?? promptCharacterCount)
        self.generateAudio = generateAudio
        self.referenceCount = referenceCount
        self.prompt = prompt
    }
}

struct GenerationPricingFailure: Error, Codable, Sendable, Equatable, LocalizedError {
    enum Reason: String, Codable, Sendable, Hashable {
        case unsupportedCombination
        case priceQueryUnavailable
        case exchangeRateUnavailable
    }

    let reason: Reason
    let provider: GenerationProvider?
    let endpoint: String
    let detail: String

    var isRetryable: Bool { reason != .unsupportedCombination }

    var errorDescription: String? {
        switch reason {
        case .unsupportedCombination:
            return "No verified price covers this provider, model, and option combination."
        case .priceQueryUnavailable:
            return "Provider pricing is temporarily unavailable. Retry pricing."
        case .exchangeRateUnavailable:
            return "EUR conversion is temporarily unavailable. Retry pricing."
        }
    }

    static func classified(
        _ error: Error,
        provider: GenerationProvider,
        endpoint: String
    ) -> Self {
        if let failure = error as? Self {
            if failure.reason == .exchangeRateUnavailable {
                return Self(
                    reason: failure.reason,
                    provider: nil,
                    endpoint: failure.endpoint,
                    detail: failure.detail
                )
            }
            return Self(
                reason: failure.reason,
                provider: provider,
                endpoint: endpoint,
                detail: failure.detail
            )
        }
        return Self(
            reason: .priceQueryUnavailable,
            provider: provider,
            endpoint: endpoint,
            detail: error.localizedDescription
        )

    }
}

struct GenerationMoney: Codable, Sendable, Equatable {
    let nativeAmount: Double
    let nativeCurrency: String
    let eurAmount: Double
    let eurPerNativeUnit: Double
    let exchangeRateDate: String
    let pricingSource: String
    let exchangeRateSource: String
}

/// A cost the provider reported for one finished run in its own unit (credits, characters), never money.
struct GenerationProviderCost: Codable, Sendable, Equatable {
    let amount: Double
    let unit: String
    let source: String
}

struct GenerationSpendEvent: Codable, Sendable, Equatable, Identifiable {
    enum Kind: String, Codable, Sendable {
        case reserved
        case submitted
        case charged
        /// The run finished; money and provider cost are optional because many providers report neither.
        case settled
        case released
    }

    var id: String = UUID().uuidString
    let transactionId: String
    let kind: Kind
    let model: String
    let provider: GenerationProvider
    let transport: ProviderTransport
    let endpoint: String
    let providerRequestId: String?
    let providerRequestResumable: Bool?
    let money: GenerationMoney?
    let note: String?
    let createdAt: Date
    let providerCost: GenerationProviderCost?
    /// The approved request this event belongs to; a run without a package has none, and neither has a reservation made before it.
    let generationPackageID: String?

    init(
        id: String = UUID().uuidString,
        transactionId: String,
        kind: Kind,
        model: String,
        provider: GenerationProvider,
        transport: ProviderTransport,
        endpoint: String,
        providerRequestId: String? = nil,
        providerRequestResumable: Bool? = nil,
        money: GenerationMoney? = nil,
        note: String? = nil,
        createdAt: Date = Date(),
        providerCost: GenerationProviderCost? = nil,
        generationPackageID: String? = nil
    ) {
        self.id = id
        self.transactionId = transactionId
        self.kind = kind
        self.model = model
        self.provider = provider
        self.transport = transport
        self.endpoint = endpoint
        self.providerRequestId = providerRequestId
        self.providerRequestResumable = providerRequestResumable
        self.money = money
        self.note = note
        self.createdAt = createdAt
        self.providerCost = providerCost
        self.generationPackageID = generationPackageID
    }
}

struct GenerationProjectMutationScope: Equatable, Sendable {
    let projectHome: URL
    let declaredPack: String?
    let declaredBinding: ProjectPackBinding?
    let declaredProductionContract: HostProductionContractBinding?

    @MainActor
    init(projectHome: URL, editor: EditorViewModel) throws {
        self.projectHome = projectHome.standardizedFileURL.resolvingSymlinksInPath()
        declaredPack = editor.declaredPluginName
        declaredBinding = editor.declaredPluginBinding
        declaredProductionContract = editor.declaredProductionContract
        try requireCurrent(editor: editor)
    }

    @MainActor
    func requireCurrent(editor: EditorViewModel) throws {
        try GenerationBatchExecutionLifetime.requireActive()
        guard let workingRoot = editor.workingRoot,
              workingRoot.standardizedFileURL.resolvingSymlinksInPath() == projectHome else {
            throw GenerationBackendError.transport(
                "The project changed while generation was running. The provider result was not imported."
            )
        }
        guard editor.declaredPluginName == declaredPack,
              editor.declaredPluginBinding == declaredBinding,
              editor.declaredProductionContract == declaredProductionContract else {
            throw GenerationBackendError.transport(
                "The project format changed while generation was running. The provider result was not imported."
            )
        }
        do {
            _ = try ProjectPackGate.requireLiveMutation(
                projectURL: projectHome,
                declaredPack: declaredPack,
                declaredBinding: declaredBinding,
                declaredProductionContract: declaredProductionContract
            )
        } catch {
            throw GenerationBackendError.transport(
                "The project format changed while generation was running. "
                    + "The provider result was not imported: \(error.localizedDescription)"
            )
        }
    }
}

struct GenerationAuthorization: Sendable {
    let transactionId: String?
    let target: ResolvedGenerationTarget
    let estimate: GenerationMoney?
    let projectMutationScope: GenerationProjectMutationScope?
    let takeRepairPlanID: String?
    let compileRecipe: GenerationCompileRecipe?
    let referenceSnapshot: GenerationReferenceSnapshot?
    let generationPackage: GenerationPackageV1?
    let batchItem: GenerationBatchAuthorization?
    /// A library request the user made: its failed outputs are named in the failure banner.
    var reportsFailures = false
    /// When the user released this request. Nil without a decision of the user, so every earlier refusal binds it.
    var approvedAt: Date?
    /// True when a phase approval released this request without its own card.
    var startedAutomatically = false
    /// Why the uploaded source no longer shows the cut.
    var staleSource: (@MainActor @Sendable () -> String?)?

    @MainActor
    func requireCurrentSource() throws {
        if let reason = staleSource?() { throw GenerationRequestError.outdated(reason) }
    }

    init(
        transactionId: String?,
        target: ResolvedGenerationTarget,
        estimate: GenerationMoney?,
        projectMutationScope: GenerationProjectMutationScope? = nil,
        takeRepairPlanID: String? = nil,
        compileRecipe: GenerationCompileRecipe? = nil,
        referenceSnapshot: GenerationReferenceSnapshot? = nil,
        generationPackage: GenerationPackageV1? = nil,
        batchItem: GenerationBatchAuthorization? = nil
    ) {
        self.transactionId = transactionId
        self.target = target
        self.estimate = estimate
        self.projectMutationScope = projectMutationScope
        self.takeRepairPlanID = takeRepairPlanID
        self.compileRecipe = compileRecipe
        self.referenceSnapshot = referenceSnapshot
        self.generationPackage = generationPackage
        self.batchItem = batchItem
    }
}

enum BackendGenerationStatus: String, Decodable, Sendable {
    case queued, running, succeeded, failed
}

struct BackendGenerationJob: Decodable, Sendable {
    let _id: String
    let status: BackendGenerationStatus
    let resultUrls: [String]?
    let errorMessage: String?
    let costCredits: Int?
    let completedAt: Double?

    init(
        _id: String,
        status: BackendGenerationStatus,
        resultUrls: [String]?,
        errorMessage: String?,
        costCredits: Int?,
        completedAt: Double?
    ) {
        self._id = _id
        self.status = status
        self.resultUrls = resultUrls
        self.errorMessage = errorMessage
        self.costCredits = costCredits
        self.completedAt = completedAt
    }
}

enum GenerationBackendError: LocalizedError {
    case notConfigured
    case transport(String)
    case api(status: Int, code: String, message: String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Generation isn't available yet."
        case .transport(let s): return s
        case .api(_, _, let message): return message
        }
    }
}
