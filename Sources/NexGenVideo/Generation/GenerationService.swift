import AVFoundation
import Foundation
import ImageIO
import NexGenEngine

/// Used by replace-clip callbacks so only the
/// first successful asset of an N-image generation swaps the clip
@MainActor
final class FirstOnlyFlag {
    private var fired = false
    func fire() -> Bool {
        guard !fired else { return false }
        fired = true
        return true
    }
}

/// A post-submission failure that states whether the provider confirmed the run ended.
protocol ProviderRunEndReporting: Error {
    var providerRunEnded: Bool { get }
    /// The provider finished, but reading the result failed for now; the same job can be read again.
    var resultUnread: Bool { get }
    /// Set only when the provider itself typed the failure as content moderation.
    var contentRefusal: ProviderContentRefusal? { get }
}

extension ProviderRunEndReporting {
    var resultUnread: Bool { false }
    var contentRefusal: ProviderContentRefusal? { nil }
}

/// The provider confirmed this run reached a terminal state, or answered without a run continuing.
struct ProviderRunEndedError: LocalizedError, ProviderRunEndReporting {
    let message: String
    var cost: GenerationProviderCost?
    var resultUnread = false
    var contentRefusal: ProviderContentRefusal?

    var errorDescription: String? { message }
    var providerRunEnded: Bool { true }
}

@MainActor
private final class MCPSubmissionDispatchState {
    private(set) var didDispatch = false
    private(set) var receiptBooked = false

    func recordDispatch() {
        didDispatch = true
    }

    func recordReceipt() {
        receiptBooked = true
    }
}

/// Where a model's reference files have to live before the provider can read them. NGV is
/// provider-agnostic: hosting is a property of the RESOLVED provider, never a fixed dependency on
/// one vendor's storage (#244 — fal used to host references even for calls that never touched fal,
/// which made a fal key mandatory for providers that need none).
enum ReferenceHosting: Equatable {
    /// The provider reads the file itself — bytes in the request body (Google) or base64 off a local
    /// path (Marble). References stay local paths and are never hosted.
    case inline
    /// Runway hosts its own, on the user's Runway key.
    case runway
    /// The provider MCP uploads and owns its reference media.
    case mcp
    /// fal storage — for fal-hosted models.
    case fal

    /// Whether this hosting yields a URL worth writing into the project's media manifest. Local
    /// paths must never be persisted: `GenerationInput` rides in the manifest, and an absolute path
    /// would break the self-contained `.ngv` the moment the project moves machines — while also
    /// claiming a hosted URL that never existed. Hosted refs are a cache with a TTL either way; the
    /// durable record of what was referenced is `imageURLAssetIds`.
    var persistsHostedURLs: Bool { self == .runway || self == .fal }
}

@MainActor
final class GenerationService {

    enum MCPFailureHandling: Equatable {
        case failBeforeSubmission(String)
        case failJob(String)
    }

    private static let uploadCacheTTL: TimeInterval = 6 * 24 * 60 * 60
    private var generationTasks: [String: Task<Void, Never>] = [:]
    private var batchResumeTasks: [String: Task<Void, Error>] = [:]
    var reconciliation = ProviderRunReconciliation()
    /// Provider receipts whose write failed; retried before the run closes.
    private var pendingReceipts: [String: (authorization: GenerationAuthorization, requestID: String, resumable: Bool, jobIDs: [String])] = [:]
    /// Batch transactions a provider's content check refused in this session; settling their items reads them.
    var refusedTransactions: Set<String> = []
    var lastReconciliation: [URL: Date] = [:]
    var reconcilingHomes: Set<URL> = []
    private(set) var downloadingAssetIDs: Set<String> = []

    @discardableResult
    func generate(
        genInput: GenerationInput,
        assetType: ClipType,
        placeholderDuration: Double,
        references: [MediaAsset] = [],
        trimmedSourceOverride: TrimmedSource? = nil,
        preUploadedURLs: [String]? = nil,
        name: String? = nil,
        numImages: Int = 1,
        folderId: String? = nil,
        buildParams: @escaping ([String]) -> BackendGenerationParams,
        preparedParameters: PreparedProviderParameters? = nil,
        snapshotRefs: (@Sendable (inout GenerationInput, [String]) -> Void)? = nil,
        preprocessRef: (@Sendable (Int, MediaAsset) async throws -> URL?)? = nil,
        resolvedVideoCapabilities: ResolvedVideoOfferingCapabilitiesV1? = nil,
        fileExtension: String,
        projectURL: URL?,
        editor: EditorViewModel,
        authorization: GenerationAuthorization,
        onComplete: (@MainActor (MediaAsset) -> Void)? = nil,
        onFailure: (@MainActor () -> Void)? = nil
    ) -> String {
        let count = max(1, min(10, numImages))
        var authorizedGenInput = genInput
        authorizedGenInput.spendTransactionId = authorization.transactionId
        authorizedGenInput.takeRepairPlanID = authorization.takeRepairPlanID
        authorizedGenInput.compileRecipe = authorization.compileRecipe
        authorizedGenInput.referenceReceipts = authorization.referenceSnapshot?.receipts
        authorizedGenInput.generationPackageID = authorization.generationPackage?.id
        let baseName = name ?? String(authorizedGenInput.prompt.prefix(30))

        let resolvedFolderId = folderId.flatMap { id in
            editor.folder(id: id) != nil ? id : nil
        }
        var placeholders: [MediaAsset] = []
        let destDir = Self.destinationDirectory(for: projectURL)

        for _ in 0..<count {
            let placeholder = createPlaceholder(
                type: assetType,
                name: baseName,
                duration: placeholderDuration,
                genInput: authorizedGenInput,
                folderId: resolvedFolderId,
                destDir: destDir,
                fileExtension: fileExtension,
                editor: editor
            )
            placeholders.append(placeholder)
        }
        let primaryId = placeholders[0].id
        let refURLs = authorization.referenceSnapshot?.urls ?? references.map(\.url)

        // Resolved ONCE, here, and handed to `runJob` — never re-resolved. Reading the activation a
        // second time after the upload would let the two disagree: a key added while a reference was
        // still uploading would re-route the dispatch to a provider that cannot read what was just
        // hosted (a direct provider handed a fal URL reads it as a file path, finds nothing, and
        // silently renders without the reference).
        let target = authorization.target
        let hosting = Self.referenceHosting(for: target)
        let validatesVideoGeneration: Bool = {
            guard case .video? = editor.generationBatchCoordinator.modelCatalog.byId[genInput.model] else { return false }
            return true
        }()

        ActiveSpendTransactions.begin(authorization.transactionId)
        let task = Task { @MainActor [weak self, weak editor] in
            defer { ActiveSpendTransactions.end(authorization.transactionId) }
            guard let self, let editor else { return }
            var tempToCleanup: [URL] = []
            defer {
                Self.cleanupTempFiles(tempToCleanup)
                self.generationTasks.removeValue(forKey: primaryId)
            }
            do {
                try GenerationBatchExecutionLifetime.requireActive()
                try authorization.projectMutationScope?.requireCurrent(editor: editor)
                try authorization.referenceSnapshot?.requireIdentity(references)
                try await authorization.referenceSnapshot?.requireUnchanged()
                try authorization.projectMutationScope?.requireCurrent(editor: editor)
                if let package = authorization.generationPackage {
                    try package.payload.destination.requireCurrent(editor: editor)
                    guard let preparedParameters else { throw GenerationRequestError.gate("The reviewed generation has no prepared request parameters.") }
                    try package.requireRequest(input: authorizedGenInput, target: target, parameters: preparedParameters,
                        references: authorization.referenceSnapshot?.receipts ?? [])
                }
                if validatesVideoGeneration {
                    try Self.validateVideoTargetCapabilities(
                        resolvedVideoCapabilities,
                        target: target
                    )
                }
                if authorizedGenInput.productionRouting != nil {
                    guard preUploadedURLs?.isEmpty != false,
                          trimmedSourceOverride?.hasTrim != true,
                          preprocessRef == nil else {
                        throw PipelineProductionRoutingError.publicationInvalid(
                            "A routed submission must upload the exact proven project bytes."
                        )
                    }
                }
                if validatesVideoGeneration {
                    try PipelineProductionRouting.validateSubmission(
                        genInput: authorizedGenInput,
                        binding: authorization.generationPackage?.payload.binding,
                        target: target,
                        references: references,
                        editor: editor
                    )
                }
                let uploaded: [String]
                if target.provider == .runway, target.transport == .api,
                   target.binding?.resolvedVideoCapabilities?.inputPolicy.sourceOperation == .extendForward {
                    guard preUploadedURLs?.isEmpty != false, refURLs.count == 1,
                          references.count == 1, references.first?.type == .video else {
                        throw GenerationBackendError.transport("A native extension requires only its exact predecessor video.")
                    }
                }
                if let preUploadedURLs, !preUploadedURLs.isEmpty {
                    uploaded = authorization.referenceSnapshot?.urls.map(\.path) ?? preUploadedURLs
                } else {
                    var urlsToUpload = refURLs
                    let refTypes = references.map(\.type)
                    if authorization.referenceSnapshot == nil, let trim = trimmedSourceOverride, trim.hasTrim, !urlsToUpload.isEmpty {
                        Log.generation.notice("using trimmed source: frames \(trim.trimStartFrame)+\(trim.sourceFramesConsumed) of \(urlsToUpload[0].lastPathComponent)")
                        let extracted: URL
                        if target.provider == .runway, target.transport == .api,
                           target.binding?.resolvedVideoCapabilities?.inputPolicy.sourceOperation == .extendForward {
                            extracted = try await RunwayVideoExtensionContract.trimmedSource(trim, aspectRatio: genInput.aspectRatio)
                        } else {
                            extracted = try await VideoTrimExtractor.extract(trim)
                        }
                        urlsToUpload[0] = extracted
                        tempToCleanup.append(extracted)
                    }
                    if authorization.referenceSnapshot == nil, let preprocessRef, !references.isEmpty {
                        let snapshot = references
                        let rewrites: [(Int, URL?)] = try await withThrowingTaskGroup(of: (Int, URL?).self) { group in
                            for (i, asset) in snapshot.enumerated() {
                                group.addTask { (i, try await preprocessRef(i, asset)) }
                            }
                            var results: [(Int, URL?)] = []
                            for try await r in group { results.append(r) }
                            return results
                        }
                        for (i, rewritten) in rewrites {
                            if let rewritten {
                                urlsToUpload[i] = rewritten
                                tempToCleanup.append(rewritten)
                            }
                        }
                    }
                    // Cache against the MediaAsset only when asset bytes are pristine (not trimmed, not preprocessed)
                    let trimmedFirst = trimmedSourceOverride?.hasTrim == true
                    let cacheKeys: [MediaAsset?] = references.enumerated().map { (i, asset) in
                        if authorization.referenceSnapshot != nil { return nil }
                        if authorizedGenInput.productionRouting != nil { return nil }
                        if preprocessRef != nil { return nil }
                        if i == 0 && trimmedFirst { return nil }
                        return asset
                    }
                    switch hosting {
                    case .inline, .mcp:
                        // Hosting these on fal first would demand a fal key for a call that never
                        // touches fal — exactly the dependency the direct providers exist to remove.
                        // Local paths, purely so the direct client can read the bytes off disk.
                        uploaded = urlsToUpload.map(\.path)
                    case .runway:
                        if target.binding?.resolvedVideoCapabilities?.inputPolicy.sourceOperation == .extendForward {
                            guard let source = urlsToUpload.first, refTypes.first == .video, urlsToUpload.count == 1 else {
                                throw GenerationBackendError.transport("A native extension requires only its exact predecessor video.")
                            }
                            try await RunwayVideoExtensionContract.requireSource(source, aspectRatio: genInput.aspectRatio)
                        }
                        uploaded = try await uploadReferencesToRunway(at: urlsToUpload, types: refTypes)
                    case .fal:
                        uploaded = try await uploadReferences(
                            at: urlsToUpload,
                            types: refTypes,
                            cacheKeys: cacheKeys,
                        )
                    }
                }

                let persistedRefs = hosting.persistsHostedURLs ? uploaded : []
                var finalGenInput = authorizedGenInput
                if let snapshotRefs {
                    snapshotRefs(&finalGenInput, persistedRefs)
                } else {
                    finalGenInput.imageURLs = persistedRefs.isEmpty ? nil : persistedRefs
                }
                if finalGenInput.createdAt == nil {
                    finalGenInput.createdAt = Date()
                }
                for placeholder in placeholders {
                    placeholder.generationInput = finalGenInput
                }

                let params = try preparedParameters?.bind(uploaded) ?? buildParams(uploaded)
                try Self.validateVideoDispatchCapabilities(
                    resolvedVideoCapabilities,
                    target: target,
                    params: params
                )
                try PipelineProductionRouting.validateProviderEnvelope(
                    genInput: finalGenInput,
                    target: target,
                    params: params,
                    uploadedReferences: uploaded
                )

                let currentRepairPlan = try await TakeRepairPlan.requireForGeneration(input: finalGenInput, type: assetType,
                    frameRole: authorization.generationPackage?.payload.binding.frameRole,
                    packageID: authorization.generationPackage?.id, batch: authorization.batchItem, editor: editor)
                guard currentRepairPlan == authorization.takeRepairPlanID else {
                    throw ToolError("The iteration decision changed before submission. Review the current request again.")
                }
                try await PipelineProductionTakeGate.requireForGeneration(input: finalGenInput, home: projectURL)
                try await authorization.referenceSnapshot?.requireUnchanged()
                try authorization.referenceSnapshot?.requireIdentity(references)
                if let package = authorization.generationPackage {
                    guard let preparedParameters else {
                        throw GenerationRequestError.storage("The approved generation package has no bound request parameters. Review the request again.")
                    }
                    try package.requireRequest(input: finalGenInput, target: target, parameters: preparedParameters,
                        references: authorization.referenceSnapshot?.receipts ?? [])
                }
                try await authorization.generationPackage?.requireCurrentContext(editor: editor)
                if let package = authorization.generationPackage,
                   ["image", "video", "audio"].contains(package.payload.modality) {
                    try await GenerationPackageInputs.requireCurrentReferences(package: package, editor: editor)
                }
                try authorization.projectMutationScope?.requireCurrent(editor: editor)
                try authorization.generationPackage?.payload.destination.requireCurrent(editor: editor)
                if validatesVideoGeneration {
                    try PipelineProductionRouting.validateSubmission(genInput: finalGenInput,
                        binding: authorization.generationPackage?.payload.binding, target: target, references: references, editor: editor)
                }
                try authorization.requireCurrentSource()
                let sentInput = finalGenInput
                await PaidSend.$approval.withValue({
                    try self.requireApprovalSinceRefusal(genInput: sentInput, authorization: authorization, editor: editor)
                }) {
                    await self.runJob(
                        placeholders: placeholders,
                        params: params,
                        genInput: sentInput,
                        target: target,
                        authorization: authorization,
                        editor: editor,
                        onComplete: onComplete,
                        onFailure: onFailure
                    )
                }
            } catch is CancellationError {
                guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return }
                let message = MediaAsset.GenerationStatus.generationCanceledMessage
                for placeholder in placeholders {
                    placeholder.generationStatus = .failed(message)
                }
                try? editor.recordSpendEvent(
                    authorization: authorization,
                    kind: .released,
                    note: message
                )
                onFailure?()
            } catch {
                guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return }
                let message = error.localizedDescription
                Log.generation.error("upload failed model=\(authorizedGenInput.model) error=\(message)")
                for placeholder in placeholders {
                    placeholder.generationStatus = .failed("Upload failed: \(message)")
                }
                try? editor.recordSpendEvent(
                    authorization: authorization,
                    kind: .released,
                    note: "Preparation failed: \(message)"
                )
                onFailure?()
            }
            guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return }
            if authorization.reportsFailures, authorization.batchItem == nil, !Task.isCancelled {
                await editor.reportGenerationFailures(placeholders)
            }
            do { try await authorization.batchItem?.settle(editor: editor) }
            catch { Log.generation.error("could not settle generation batch: \(error.localizedDescription)") }
        }
        generationTasks[primaryId] = task

        return primaryId
    }

    @discardableResult
    func cancelGeneration(placeholderId: String) -> Bool {
        guard let task = generationTasks[placeholderId] else { return false }
        task.cancel()
        return true
    }

    func waitForGeneration(placeholderId: String) async {
        await generationTasks[placeholderId]?.value
    }

    func waitForBatchGeneration(placeholderId: String) async {
        guard let task = generationTasks[placeholderId] else { return }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    func resumeBatchJob(_ item: GenerationBatchAuthorization, editor: EditorViewModel) async throws {
        let identity = item.batchID + "/" + item.itemID
        if let task = batchResumeTasks[identity] {
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        }
        let task = Task { @MainActor in
            defer { self.batchResumeTasks.removeValue(forKey: identity) }
            try await self.performResumeBatchJob(item, editor: editor)
        }
        batchResumeTasks[identity] = task
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func performResumeBatchJob(_ item: GenerationBatchAuthorization, editor: EditorViewModel) async throws {
        try Task.checkCancellation()
        try GenerationBatchExecutionLifetime.requireActive()
        guard let home = editor.workingRoot else { throw GenerationRequestError.storage("The batch project is closed.") }
        let scope = try GenerationProjectMutationScope(projectHome: home, editor: editor)
        let saved = try GenerationBatchStore.load(id: item.batchID, home: home)
        guard let execution = saved.journal.executions.first(where: { $0.itemID == item.itemID }),
              let specification = saved.batch.payload.items.first(where: { $0.id == item.itemID }),
              let requestID = execution.providerRequestID, execution.providerRequestResumable,
              let primaryID = execution.placeholders.first?.id else {
            throw GenerationRequestError.gate("This interrupted request has no resumable provider receipt. It will not be submitted again.")
        }
        if generationTasks[primaryID] != nil {
            await waitForBatchGeneration(placeholderId: primaryID)
            return
        }
        let receipts = try await Task.detached(priority: .utility) {
            try execution.placeholders.compactMap {
                try GenerationBatchOutput.load(authorization: item, assetID: $0.id, home: home)
            }
        }.value
        try Task.checkCancellation()
        try GenerationBatchExecutionLifetime.requireActive()
        try scope.requireCurrent(editor: editor)
        let completedIDs = Set(receipts.map(\.asset.id))
        let target = specification.package.payload.target
        guard target.transport == .mcp || [.fal, .runway, .marble].contains(target.provider) else {
            throw GenerationRequestError.gate("This provider request cannot yet resume status retrieval.")
        }
        var placeholders: [MediaAsset] = []
        for planned in execution.placeholders {
            let receipt = receipts.first { $0.asset.id == planned.id }
            let entry = receipt?.asset ?? planned
            guard case .project(let path) = entry.source,
                  case .project(let plannedPath) = planned.source else { throw GenerationRequestError.storage("The batch output is not project-local.") }
            let url = home.appendingPathComponent(path)
            guard url.resolvingSymlinksInPath() == home.resolvingSymlinksInPath().appendingPathComponent(path) else {
                throw GenerationRequestError.storage("The batch output cannot traverse a symbolic link.")
            }
            if let existing = editor.mediaAssets.first(where: { $0.id == entry.id }) {
                guard existing.generationInput?.spendTransactionId == execution.transactionID,
                      existing.generationInput?.generationPackageID == specification.package.id,
                      existing.generationInput.map(GenerationPackageV1.normalized) == specification.package.payload.generationInput,
                      existing.type == entry.type,
                      existing.url.standardizedFileURL == url.standardizedFileURL ||
                        (receipt != nil && existing.url.standardizedFileURL == home.appendingPathComponent(plannedPath).standardizedFileURL) else {
                    throw GenerationRequestError.gate("A saved batch destination now belongs to another asset.")
                }
                if receipt != nil {
                    existing.url = url
                    existing.duration = entry.duration
                    existing.sourceWidth = entry.sourceWidth
                    existing.sourceHeight = entry.sourceHeight
                    existing.sourceFPS = entry.sourceFPS
                    existing.hasAudio = entry.hasAudio ?? false
                    existing.pendingDownloadURL = nil
                    existing.generationStatus = .none
                }
                placeholders.append(existing)
            } else {
                let asset = MediaAsset(entry: entry, resolvedURL: url)
                asset.generationStatus = receipt == nil ? .generating : .none
                editor.mediaAssets.append(asset)
                placeholders.append(asset)
            }
        }
        _ = try GenerationBatchStore.update(saved, editor: editor) { try $0.resumeRecordedJob(itemID: item.itemID) }
        let key: String
        if target.transport == .mcp {
            key = ""
        } else {
            guard let stored = reconciliation.providerKey(target.provider) else {
                throw GenerationRequestError.gate("Restore the approved provider's key before resuming its job.")
            }
            key = stored
        }
        ActiveSpendTransactions.begin(execution.transactionID)
        let task = Task { @MainActor [weak self, weak editor] in
            defer { ActiveSpendTransactions.end(execution.transactionID) }
            guard let self, let editor else { return }
            defer { self.generationTasks.removeValue(forKey: primaryID) }
            @MainActor func resumedAuthorization(_ transaction: String) -> GenerationAuthorization {
                let reserved = editor.generationLog.spendEvents.first { $0.transactionId == transaction && $0.kind == .reserved }?.money
                return GenerationAuthorization(transactionId: transaction, target: target, estimate: reserved,
                    projectMutationScope: scope, generationPackage: specification.package, batchItem: item)
            }
            var recoveredCost: GenerationProviderCost?
            var providerFinished = false
            do {
                try Task.checkCancellation()
                try GenerationBatchExecutionLifetime.requireActive()
                try scope.requireCurrent(editor: editor)
                if completedIDs.count < execution.placeholders.count {
                    let urls: [String]
                    var inlineOutput: [MCPGenerationLifecycle.OutputMedia] = []
                    if target.transport == .mcp {
                        let output = try await self.resumedMCPOutput(provider: target.provider, jobID: requestID)
                        urls = output.urls
                        if !output.inlineMedia.isEmpty { inlineOutput = output.media }
                    } else {
                        switch target.provider {
                        case .fal:
                            let data = try await FalClient(apiKey: key, session: self.reconciliation.session).result(endpoint: target.endpoint, requestId: requestID)
                            if let media = (FalModelRegistry.model(for: target.modelId)
                                ?? FalModelRegistry.model(for: target.endpoint))?.schemaDialect?.output {
                                urls = FalOutput.urls(from: data, media: media)
                            } else {
                                urls = FalOutput.urls(from: data, shape: try Self.resumedFalOutputShape(package: specification.package))
                            }
                        case .runway:
                            let result = try await RunwayClient(apiKey: key, session: self.reconciliation.session).result(taskId: requestID)
                            urls = result.urls
                            recoveredCost = result.cost
                        case .marble:
                            let operation = try await MarbleClient(apiKey: key).result(operationId: requestID)
                            urls = MarbleOutput.urls(from: operation)
                            recoveredCost = ProviderReportedCost.marble(operation: operation)
                        default: throw GenerationRequestError.gate("The saved provider route has no status adapter.")
                        }
                    }
                    try GenerationBatchExecutionLifetime.requireActive()
                    guard !urls.isEmpty || !inlineOutput.isEmpty else {
                        throw ProviderRunEndedError(message: "\(target.provider.displayName) returned no output", cost: recoveredCost)
                    }
                    providerFinished = true
                    try scope.requireCurrent(editor: editor)
                    if inlineOutput.isEmpty {
                        await self.finalizeSuccess(job: .init(_id: requestID, status: .succeeded, resultUrls: urls,
                            errorMessage: nil, costCredits: nil, completedAt: nil), placeholders: placeholders,
                            editor: editor, mutationScope: scope, batchItem: item,
                            completedAssetIDs: completedIDs, onComplete: nil, onFailure: nil)
                    } else {
                        await self.finalizeMCPMedia(inlineOutput, placeholders: placeholders, editor: editor,
                            mutationScope: scope, batchItem: item, completedAssetIDs: completedIDs,
                            onComplete: nil, onFailure: nil)
                    }
                }
                if let transaction = execution.transactionID,
                   !editor.generationLog.spendEvents.contains(where: { $0.transactionId == transaction && $0.kind == .charged }) {
                    let recoveredAuthorization = resumedAuthorization(transaction)
                    let settled = editor.generationLog.spendEvents.contains { $0.transactionId == transaction && $0.kind == .settled }
                    switch target.provider {
                    case .fal where target.transport == .api:
                        let billed = await self.currentBatchFalCharge(requestID, target.endpoint, key)
                        if billed != nil || !settled {
                            self.markFinished(authorization: recoveredAuthorization, billed: billed, editor: editor)
                        }
                    default:
                        if !settled {
                            if recoveredCost == nil, completedIDs.count >= execution.placeholders.count {
                                recoveredCost = await self.terminalCost(provider: target.provider,
                                    transport: target.transport, requestID: requestID, apiKey: key)
                            }
                            self.markFinished(authorization: recoveredAuthorization, providerCost: recoveredCost, editor: editor)
                        }
                    }
                }
            } catch {
                guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return }
                if let transaction = execution.transactionID {
                    var billed: GenerationMoney?
                    if target.provider == .fal, target.transport == .api,
                       providerFinished || Self.providerRunEnded(after: error) {
                        billed = await self.currentBatchFalCharge(requestID, target.endpoint, key)
                    }
                    let authorization = resumedAuthorization(transaction)
                    self.recordResumedRunFailure(error, providerFinished: providerFinished, cost: recoveredCost,
                        billed: billed, authorization: authorization, editor: editor)
                    self.failRun(placeholders, error.localizedDescription, after: error, requestID: requestID,
                        batchItem: providerFinished ? nil : item, authorization: authorization, delivered: completedIDs,
                        editor: editor, onFailure: nil)
                } else {
                    if !providerFinished {
                        self.endBatchItem(item, after: error, message: error.localizedDescription, editor: editor)
                    }
                    self.failJob(placeholders, error.localizedDescription, nil, delivered: completedIDs)
                }
            }
            guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return }
            do { try await item.settle(editor: editor) }
            catch { Log.generation.error("could not settle resumed batch: \(error.localizedDescription)") }
        }
        generationTasks[primaryID] = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    nonisolated static func resumedFalOutputShape(package: GenerationPackageV1) throws -> CatalogEntry.ResponseShape {
        switch (package.payload.operation, package.payload.modality) {
        case ("upscale", "image"): return .upscaledImage
        case ("upscale", "video"), ("video", "video"), ("generate_video", "video"): return .video
        case (let operation, "video") where VideoSourceOperationV1(rawValue: operation) != nil: return .video
        case ("image", "image"), ("generate_image", "image"): return .images
        case ("audio", "audio"), ("music", "audio"), ("generate_audio", "audio"): return .audio
        default: throw GenerationRequestError.gate("The saved operation has no verified Fal output format.")
        }
    }

    private static func cleanupTempFiles(_ urls: [URL]) {
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Shared

    private func createPlaceholder(
        type: ClipType,
        name: String,
        duration: Double,
        genInput: GenerationInput,
        folderId: String?,
        destDir: URL,
        fileExtension: String,
        editor: EditorViewModel
    ) -> MediaAsset {
        let id = UUID().uuidString
        let destURL = destDir.appendingPathComponent("gen-\(id.prefix(8)).\(fileExtension)")
        let placeholder = MediaAsset(
            id: id,
            url: destURL,
            type: type,
            name: name,
            duration: duration,
            generationInput: genInput
        )
        placeholder.generationStatus = .generating
        placeholder.folderId = folderId
        editor.mediaAssets.append(placeholder)
        return placeholder
    }

    /// The project's purgeable staging place for a download, named so its media can be read there.
    private static func stagingURL(ext: String, editor: EditorViewModel) -> URL {
        let folder = editor.openWorkingCopyKey.map { AppPaths.ensure(AppPaths.projectStaging(projectId: $0)) }
            ?? FileManager.default.temporaryDirectory
        return folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }

    /// Checks a staged download and returns its digest, with the digest of a file that already occupies its destination.
    nonisolated private static func inspectDownload(_ staged: URL, type: ClipType, destination: URL) async throws
        -> (sha256: String, occupied: String?) {
        do { try await GenerationOutputReceipt.requireMedia(type, at: staged) } catch {
            throw GenerationBackendError.transport("The download did not contain a readable \(type.rawValue) file.")
        }
        let occupied = try FileManager.default.fileExists(atPath: destination.path) ? FileDigest.sha256(of: destination) : nil
        return (try FileDigest.sha256(of: staged), occupied)
    }

    private static func destinationDirectory(for projectURL: URL?) -> URL {
        if let projectURL {
            let dir = projectURL.appendingPathComponent(Project.mediaDirectoryName, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
        return FileManager.default.temporaryDirectory
    }

    @discardableResult
    private func downloadAndFinalize(
        asset: MediaAsset,
        remoteURL: URL,
        editor: EditorViewModel,
        mutationScope: GenerationProjectMutationScope?,
        batchItem: GenerationBatchAuthorization? = nil
    ) async -> Bool {
        asset.generationStatus = .downloading
        downloadingAssetIDs.insert(asset.id)
        var transientURL: URL?
        defer {
            downloadingAssetIDs.remove(asset.id)
            if let transientURL {
                try? FileManager.default.removeItem(at: transientURL)
            }
        }
        do {
            let (downloadURL, response) = try await reconciliation.session.download(from: remoteURL)
            transientURL = downloadURL
            if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
                throw GenerationBackendError.transport("The provider answered the download with HTTP \(status).")
            }
            guard isAwaited(asset, editor: editor, mutationScope: mutationScope) else { return false }
            try mutationScope?.requireCurrent(editor: editor)
            var destination = asset.url
            let realExt = remoteURL.pathExtension.lowercased()
            if realExt != destination.pathExtension.lowercased(), ClipType(fileExtension: realExt) == asset.type {
                destination = destination.deletingPathExtension().appendingPathExtension(realExt)
            }
            let tempURL = Self.stagingURL(ext: destination.pathExtension, editor: editor)
            try FileManager.default.moveItem(at: downloadURL, to: tempURL)
            transientURL = tempURL
            let type = asset.type, target = destination
            let download = try await Task.detached(priority: .userInitiated) {
                try await Self.inspectDownload(tempURL, type: type, destination: target)
            }.value
            guard isAwaited(asset, editor: editor, mutationScope: mutationScope) else { return false }
            try mutationScope?.requireCurrent(editor: editor)
            if download.occupied != download.sha256 {
                if batchItem != nil, FileManager.default.fileExists(atPath: destination.path) {
                    throw GenerationRequestError.storage("An unverified batch output already occupies this destination. Preserve it for reconciliation.")
                }
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: tempURL, to: destination)
                transientURL = nil
            }
            asset.url = destination

            asset.pendingDownloadURL = nil
            asset.generationStatus = .none
            editor.importMediaAsset(asset, skipAppend: true)
            editor.appendGenerationLog(for: asset)
            await editor.finalizeImportedAsset(asset)
            try await GenerationOutputReceipt.record(asset: asset, editor: editor)
            if let batchItem { try await GenerationBatchOutput.record(asset: asset, authorization: batchItem, editor: editor) }
            GenerationPendingDownload.remove([asset.id], editor: editor)
            return true
        } catch {
            let message = error.localizedDescription
            Log.generation.error("download failed asset=\(asset.id.prefix(8)) error=\(message)")
            asset.pendingDownloadURL = remoteURL
            asset.generationStatus = .failed(message)
            return false
        }
    }

    /// Fetches existing results again, one after another, so the outputs of one job settle in order.
    func retryDownloads(_ assets: [MediaAsset], editor: EditorViewModel) {
        let failed = assets.filter(\.hasFailedDownload)
        guard !failed.isEmpty else { return }
        let mutationScope: GenerationProjectMutationScope?
        do {
            if let workingRoot = editor.workingRoot {
                mutationScope = try GenerationProjectMutationScope(
                    projectHome: workingRoot,
                    editor: editor
                )
            } else {
                mutationScope = nil
            }
        } catch {
            for asset in failed { asset.generationStatus = .failed(error.localizedDescription) }
            return
        }
        for asset in failed { asset.generationStatus = .downloading }
        Task { @MainActor in
            for asset in failed { await retryDownload(asset, editor: editor, mutationScope: mutationScope) }
        }
    }

    private func retryDownload(_ asset: MediaAsset, editor: EditorViewModel, mutationScope: GenerationProjectMutationScope?) async {
        guard let remoteURL = asset.pendingDownloadURL else { return }
        do {
            var batchItem: GenerationBatchAuthorization?
            if let home = editor.workingRoot, let transaction = asset.generationInput?.spendTransactionId,
               asset.generationInput?.generationPackageID != nil {
                let assetID = asset.id
                batchItem = try await Task.detached(priority: .utility) {
                    let candidates = try GenerationBatchStore.all(home: home).flatMap { snapshot in
                        snapshot.journal.executions.filter {
                            $0.transactionID == transaction && $0.placeholders.contains(where: { $0.id == assetID })
                        }.map { GenerationBatchAuthorization(batchID: snapshot.batch.id, itemID: $0.itemID) }
                    }
                    guard candidates.count <= 1 else { throw GenerationRequestError.storage("This output belongs to conflicting batch executions.") }
                    return candidates.first
                }.value
                try mutationScope?.requireCurrent(editor: editor)
            }
            await downloadAndFinalize(asset: asset, remoteURL: remoteURL, editor: editor,
                mutationScope: mutationScope, batchItem: batchItem)
            try await batchItem?.settle(editor: editor)
        } catch { asset.generationStatus = .failed(error.localizedDescription) }
    }

    /// #244 — host references on RUNWAY for Runway's own models, so image-to-video and Aleph restyle
    /// need no fal key. Runway's video models all require a hosted `promptImage`/`videoUri`, so
    /// routing them through fal storage made a fal key mandatory for a provider that hosts its own.
    ///
    /// Deliberately does NOT use the shared upload cache: `MediaAsset.cachedRemoteURL` holds ONE url
    /// per asset and is written by the fal path, so consulting it here would hand a fal URL to Runway
    /// (re-introducing the dependency) or cache a Runway URI where fal is expected. Runway's URIs
    /// expire after ~24h against that cache's 6-day TTL anyway. Uploads are free; re-uploading per run
    /// is the honest trade.
    private func uploadReferencesToRunway(at urls: [URL], types: [ClipType]) async throws -> [String] {
        guard !urls.isEmpty else { return [] }
        guard let apiKey = reconciliation.providerKey(.runway) else {
            throw GenerationBackendError.transport("Add a Runway API key in Settings to use references.")
        }
        let client = RunwayClient(apiKey: apiKey, session: reconciliation.session)
        let uploaded = try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for (i, url) in urls.enumerated() {
                let type = types.indices.contains(i) ? types[i] : .image
                let filename = Self.uploadFilename(for: url, fallback: type)
                group.addTask { (i, try await client.uploadReference(fileURL: url, filename: filename)) }
            }
            var results = [(Int, String)]()
            for try await r in group { results.append(r) }
            return results
        }
        return uploaded.sorted(by: { $0.0 < $1.0 }).map(\.1)
    }

    /// Runway reads the content type off the filename EXTENSION and then pins it in the upload
    /// policy, so a name without a usable extension fails the S3 check rather than defaulting. Give
    /// the file one that matches what it really is.
    static func uploadFilename(for url: URL, fallback: ClipType) -> String {
        // `.text` maps every UNKNOWN extension to application/octet-stream, so anything else means
        // the extension is one `contentType(for:)` recognizes and the real name can stand.
        if contentType(for: url, fallback: .text) != "application/octet-stream" {
            return url.lastPathComponent
        }
        let ext: String
        switch fallback {
        case .image: ext = "jpg"
        case .video: ext = "mp4"
        case .audio: ext = "mp3"
        case .text, .lottie, .subtitle: ext = "bin"
        case .document: ext = "txt"
        }
        let stem = url.deletingPathExtension().lastPathComponent
        return (stem.isEmpty ? "reference" : stem) + "." + ext
    }

    /// Uploads each reference and returns the hosted URLs.
    private func uploadReferences(
        at urls: [URL],
        types: [ClipType],
        cacheKeys: [MediaAsset?],
    ) async throws -> [String] {
        guard !urls.isEmpty else { return [] }
        guard let apiKey = reconciliation.providerKey(.fal) else {
            throw GenerationBackendError.transport("Add a fal.ai API key in Settings to use references.")
        }

        let session = reconciliation.session
        let uploaded = try await withThrowingTaskGroup(of: (Int, String, Bool).self) { group in
            for (i, url) in urls.enumerated() {
                let type = types.indices.contains(i) ? types[i] : .image
                let cacheKey = cacheKeys.indices.contains(i) ? cacheKeys[i] : nil
                if let cacheKey, let hit = cacheKey.freshRemoteURL {
                    group.addTask { (i, hit, false) }
                    continue
                }
                let contentType = Self.contentType(for: url, fallback: type)
                group.addTask {
                    let hosted = try await FalStorage.upload(fileURL: url, contentType: contentType, apiKey: apiKey, session: session)
                    return (i, hosted, true)
                }
            }
            var results = [(Int, String, Bool)]()
            for try await r in group { results.append(r) }
            return results
        }

        // Record cache for freshly-uploaded references (on the main actor).
        for (i, hosted, fresh) in uploaded where fresh {
            if let cacheKey = cacheKeys.indices.contains(i) ? cacheKeys[i] : nil {
                Self.recordUploadCache(asset: cacheKey, url: hosted)
            }
        }
        return uploaded.sorted(by: { $0.0 < $1.0 }).map(\.1)
    }

    @MainActor
    private static func recordUploadCache(asset: MediaAsset, url: String) {
        asset.cachedRemoteURL = url
        asset.cachedRemoteURLExpiresAt = Date().addingTimeInterval(uploadCacheTTL)
    }

    private static func contentType(for url: URL, fallback: ClipType) -> String {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "webp": return "image/webp"
        case "heic": return "image/heic"
        case "gif": return "image/gif"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "m4a": return "audio/mp4"
        case "aiff", "aif", "aifc": return "audio/aiff"
        case "flac": return "audio/flac"
        default:
            switch fallback {
            case .image: return "image/jpeg"
            case .video: return "video/mp4"
            case .audio: return "audio/mpeg"
            case .text: return "application/octet-stream"
            case .lottie: return "application/json"
            case .subtitle: return "text/vtt"
            case .document: return "text/plain"
            }
        }
    }

    // MARK: - Job execution

    nonisolated static func validateVideoDispatchCapabilities(
        _ submitted: ResolvedVideoOfferingCapabilitiesV1?,
        target: ResolvedGenerationTarget,
        params: BackendGenerationParams
    ) throws {
        guard case .video(let video) = params else { return }
        try validateVideoTargetCapabilities(submitted, target: target)
        guard let exact = target.binding?.resolvedVideoCapabilities else {
            throw GenerationBackendError.transport(
                "The selected provider endpoint has no versioned video capability contract."
            )
        }
        guard exact.contractViolation == nil,
              (video.sourceVideoURL != nil)
                == exact.inputPolicy.requiresSourceVideo else {
            throw GenerationBackendError.transport(
                "The video request does not match the selected provider endpoint's source-video contract."
            )
        }
        if let error = exact.validate(
            duration: video.duration,
            aspectRatio: video.aspectRatio,
            resolution: video.resolution,
            generateAudio: video.generateAudio,
            displayName: target.modelId
        ) {
            throw GenerationBackendError.transport(error)
        }
        if let error = validateVideoInputEnvelope(
            video,
            capabilities: exact,
            displayName: target.modelId
        ) {
            throw GenerationBackendError.transport(error)
        }
    }

    nonisolated static func validateVideoInputEnvelope(
        _ video: VideoGenerationParams,
        capabilities: ResolvedVideoOfferingCapabilitiesV1,
        displayName: String
    ) -> String? {
        let policy = capabilities.inputPolicy
        let frameCount = (video.startFrameURL == nil ? 0 : 1)
            + (video.endFrameURL == nil ? 0 : 1)
        if policy.requiresSourceVideo {
            guard video.sourceVideoURL != nil else {
                return "\(displayName) requires a source video"
            }
            if frameCount > 0
                || !video.referenceVideoURLs.isEmpty
                || !video.referenceAudioURLs.isEmpty {
                return "\(displayName) only accepts a source video and image references"
            }
            if capabilities.requiresReferenceImage,
               video.referenceImageURLs.isEmpty {
                return "\(displayName) requires an image reference"
            }
            if video.referenceImageURLs.count > capabilities.maxReferenceImages {
                return "\(displayName) accepts at most \(capabilities.maxReferenceImages) image reference(s)"
            }
            if let totalCap = capabilities.maxTotalReferences,
               video.referenceImageURLs.count > totalCap {
                return "\(displayName) accepts at most \(totalCap) references total"
            }
            return nil
        }

        guard video.sourceVideoURL == nil else {
            return "\(displayName) does not accept a source video"
        }
        if video.endFrameURL != nil, video.startFrameURL == nil {
            return "\(displayName) requires a start frame before an end frame"
        }
        if frameCount > 0, !capabilities.supportsFirstFrame {
            return "\(displayName) does not accept frame references"
        }
        if video.endFrameURL != nil, !capabilities.supportsLastFrame {
            return "\(displayName) does not accept a last frame"
        }
        let hasReferences = !video.referenceImageURLs.isEmpty
            || !video.referenceVideoURLs.isEmpty
            || !video.referenceAudioURLs.isEmpty
        if capabilities.requiresReferenceImage,
           frameCount == 0,
           video.referenceImageURLs.isEmpty {
            return "\(displayName) requires a start frame"
        }
        if capabilities.framesAndReferencesExclusive,
           frameCount > 0,
           hasReferences {
            return "\(displayName) uses frames OR references, not both"
        }
        let framesInImageLimit = policy.framesCountTowardImageReferenceLimit
            ? frameCount : 0
        let imageLimit = capabilities.maxReferenceImages(
            hasVideoReference: !video.referenceVideoURLs.isEmpty
        )
        if video.referenceImageURLs.count + framesInImageLimit > imageLimit {
            return "\(displayName) accepts at most \(imageLimit) image inputs"
        }
        if video.referenceVideoURLs.count > capabilities.maxReferenceVideos {
            return "\(displayName) accepts at most \(capabilities.maxReferenceVideos) video references"
        }
        if video.referenceAudioURLs.count > capabilities.maxReferenceAudios {
            return "\(displayName) accepts at most \(capabilities.maxReferenceAudios) audio references"
        }
        let framesInTotalLimit = policy.framesCountTowardTotalReferenceLimit
            ? frameCount : 0
        let totalReferences = video.referenceImageURLs.count
            + video.referenceVideoURLs.count
            + video.referenceAudioURLs.count
            + framesInTotalLimit
        if let totalCap = capabilities.maxTotalReferences,
           totalReferences > totalCap {
            return "\(displayName) accepts at most \(totalCap) references total"
        }
        return nil
    }

    nonisolated static func validateVideoTargetCapabilities(
        _ submitted: ResolvedVideoOfferingCapabilitiesV1?,
        target: ResolvedGenerationTarget
    ) throws {
        guard let exact = target.binding?.resolvedVideoCapabilities,
              exact.contractViolation == nil,
              submitted == exact,
              target.binding?.productionInputPolicy == exact.inputPolicy else {
            throw GenerationBackendError.transport(
                "The selected provider endpoint has no matching versioned video capability contract."
            )
        }
    }

    private func runJob(
        placeholders: [MediaAsset],
        params: BackendGenerationParams,
        genInput: GenerationInput,
        target: ResolvedGenerationTarget,
        authorization: GenerationAuthorization,
        editor: EditorViewModel,
        onComplete: (@MainActor (MediaAsset) -> Void)?,
        onFailure: (@MainActor () -> Void)?
    ) async {
        let runId = String(UUID().uuidString.prefix(8))
        guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return }
        do {
            try requireApprovalSinceRefusal(genInput: genInput, authorization: authorization, editor: editor)
            if let batchItem = authorization.batchItem {
                let bible = try await batchItem.confirmedBible(editor: editor)
                guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return }
                try batchItem.consume(authorization: authorization, editor: editor, bible: bible)
            }
        } catch {
            // Canceled while its references uploaded: nothing was sent, and nothing failed.
            let canceled = authorization.batchItem.flatMap { try? GenerationBatchStore.recordedState(of: $0, editor: editor) } == .canceled
            return failBeforeSubmission(placeholders,
                canceled ? MediaAsset.GenerationStatus.generationCanceledMessage : error.localizedDescription,
                authorization: authorization, editor: editor, onFailure: onFailure)
        }
        Log.generation.notice(
            "run \(runId) start model=\(genInput.model) provider=\(target.provider.rawValue) "
                + "transport=\(target.transport.rawValue) endpoint=\(target.endpoint) "
                + "placeholders=\(placeholders.count)"
        )
        defer { Log.generation.notice("run \(runId) settled") }

        // `.mcp` runs over MCP, not a keyless REST call, so `canRun` matches what executes.
        let provider = target.provider
        let endpoint = target.endpoint
        let binding = target.binding

        // A director's voice stability reaches the voice only on ElevenLabs' own text-to-speech API;
        // every other route would drop it, so the request stops before anything is sent.
        if case .audio(let audioParams) = params, audioParams.voiceStability != nil,
           !(provider == .elevenlabs && binding?.transport != .mcp
             && (ElevenLabsDirectCatalog.isTextToSpeechModel(endpoint)
                 || endpoint == "fal-ai/elevenlabs/tts/multilingual-v2")) {
            return failBeforeSubmission(
                placeholders,
                "The voice stability applies only to ElevenLabs text-to-speech on the ElevenLabs API. "
                    + "Route this line to ElevenLabs or leave the stability unset.",
                authorization: authorization, editor: editor, onFailure: onFailure)
        }

        if binding?.transport == .mcp {
            await runMCPJob(
                provider: provider, toolName: endpoint, modelParam: binding?.modelParam,
                mediaRoles: binding?.mcpMediaRoles,
                modelParameters: binding?.mcpModelParameters,
                params: params, genInput: genInput,
                placeholders: placeholders, editor: editor,
                authorization: authorization,
                onComplete: onComplete, onFailure: onFailure)
            return
        }

        switch provider {
        case .marble:
            guard case .image(let p) = params, let marbleModel = MarbleModelRegistry.model(for: endpoint) else {
                return failBeforeSubmission(
                    placeholders, "Unsupported Marble request for model: \(endpoint)",
                    authorization: authorization, editor: editor, onFailure: onFailure)
            }
            await runMarbleJob(
                model: marbleModel, prompt: p.prompt, referencePath: p.imageURLs.first,
                name: genInput.prompt, placeholders: placeholders, editor: editor,
                authorization: authorization,
                onComplete: onComplete, onFailure: onFailure)
            return
        case .runway:
            await runRunwayJob(
                endpoint: endpoint,
                params: params,
                inputPolicy: binding?.resolvedVideoCapabilities?.inputPolicy,
                placeholders: placeholders, editor: editor,
                authorization: authorization,
                onComplete: onComplete, onFailure: onFailure)
            return
        case .elevenlabs:
            // Direct to the user's ElevenLabs key (their account, no fal middleman); a non-audio
            // request falls through to fal's hosted endpoints below.
            if case .audio(let audioParams) = params {
                await runElevenLabsJob(
                    endpoint: endpoint, params: audioParams,
                    placeholders: placeholders, editor: editor,
                    authorization: authorization,
                    onComplete: onComplete, onFailure: onFailure)
                return
            }
        case .higgsfield, .openart, .ace:
            // MCP-only providers: a resolved `.mcp` binding was handled above. Reaching here means the
            // provider isn't signed in (no `.mcp` binding, no direct-API path) — its models were never
            // offered (usable-only), so this is the guidance for a stale id.
            return failBeforeSubmission(
                placeholders,
                "\(provider.displayName) runs over MCP — sign in under Settings \u{2192} Providers.",
                authorization: authorization, editor: editor, onFailure: onFailure)
        case .google:
            guard case .image(let p) = params,
                  let model = GoogleModelRegistry.model(for: endpoint) else {
                return failBeforeSubmission(
                    placeholders, "Unsupported Google AI request for model: \(endpoint)",
                    authorization: authorization, editor: editor, onFailure: onFailure)
            }
            await runGoogleImageJob(
                apiModel: endpoint, model: model, params: p,
                placeholders: placeholders, editor: editor, authorization: authorization,
                onComplete: onComplete, onFailure: onFailure)
            return
        case .fal:
            break
        }

        let falModel = FalModelRegistry.model(for: genInput.model)
            ?? FalModelRegistry.model(for: endpoint)
        let input: [String: Any]
        let shape: CatalogEntry.ResponseShape

        switch params {
        case .image(let p):
            guard let falModel else {
                return failBeforeSubmission(
                    placeholders, "Unknown image model: \(endpoint)",
                    authorization: authorization, editor: editor, onFailure: onFailure)
            }
            if let violation = falModel.schemaDialect?.imageRequestViolation(p, count: placeholders.count) {
                return failBeforeSubmission(
                    placeholders, Self.schemaViolationMessage(falModel, violation),
                    authorization: authorization, editor: editor, onFailure: onFailure)
            }
            input = FalInputBuilder.imageInput(p, model: falModel, count: placeholders.count)
            shape = .images
        case .video(let p):
            guard let falModel else {
                return failBeforeSubmission(
                    placeholders, "Unknown video model: \(endpoint)",
                    authorization: authorization, editor: editor, onFailure: onFailure)
            }
            if let violation = falModel.schemaDialect?.videoRequestViolation(p) {
                return failBeforeSubmission(
                    placeholders, Self.schemaViolationMessage(falModel, violation),
                    authorization: authorization, editor: editor, onFailure: onFailure)
            }
            let videoInput = FalInputBuilder.videoInput(p, model: falModel)
            do {
                try PipelineProductionRouting.validateFalProviderEnvelope(
                    genInput: genInput,
                    params: p,
                    input: videoInput,
                    model: falModel
                )
            } catch {
                return failBeforeSubmission(
                    placeholders,
                    "The routed fal request failed its final provider-envelope check: \(error)",
                    authorization: authorization,
                    editor: editor,
                    onFailure: onFailure
                )
            }
            input = videoInput
            shape = .video
        case .audio(let p):
            guard let falModel else {
                return failBeforeSubmission(
                    placeholders, "Unknown audio model: \(endpoint)",
                    authorization: authorization, editor: editor, onFailure: onFailure)
            }
            if let violation = falModel.schemaDialect?.audioRequestViolation(p) {
                return failBeforeSubmission(
                    placeholders, Self.schemaViolationMessage(falModel, violation),
                    authorization: authorization, editor: editor, onFailure: onFailure)
            }
            input = FalInputBuilder.audioInput(p, model: falModel)
            shape = .audio
        case .upscale(let p):
            guard let falModel else {
                return failBeforeSubmission(
                    placeholders, "Unknown upscale model: \(endpoint)",
                    authorization: authorization, editor: editor, onFailure: onFailure)
            }
            if let violation = falModel.schemaDialect?.upscaleRequestViolation(p) {
                return failBeforeSubmission(
                    placeholders, Self.schemaViolationMessage(falModel, violation),
                    authorization: authorization, editor: editor, onFailure: onFailure)
            }
            input = FalInputBuilder.upscaleInput(p, model: falModel)
            shape = falModel.entry.responseShape
        }

        await runFalJob(
            endpoint: endpoint,
            input: input,
            shape: shape,
            outputMedia: falModel?.schemaDialect?.output,
            placeholders: placeholders,
            editor: editor,
            authorization: authorization,
            onComplete: onComplete,
            onFailure: onFailure
        )
    }

    /// `delivered` results stay as they are: only the missing ones failed.
    private func failJob(_ placeholders: [MediaAsset], _ message: String, _ onFailure: (@MainActor () -> Void)?,
                         delivered: Set<String> = [], logged: String? = nil) {
        Log.generation.error("generation failed: \(logged ?? message)")
        for placeholder in placeholders where !delivered.contains(placeholder.id) {
            placeholder.generationStatus = .failed(message)
        }
        onFailure?()
    }

    /// Fails a booked run. The provider's words and request ID for a content refusal never reach the log.
    private func failRun(
        _ placeholders: [MediaAsset],
        _ message: String,
        after error: any Error,
        requestID: String?,
        batchItem: GenerationBatchAuthorization? = nil,
        authorization: GenerationAuthorization,
        delivered: Set<String> = [],
        editor: EditorViewModel,
        onFailure: (@MainActor () -> Void)?
    ) {
        var shown = message, logged: String?
        if Self.contentRefusal(in: error) != nil {
            shown = recordContentRefusal(error, requestID: requestID, placeholders: placeholders,
                authorization: authorization, editor: editor) ?? message
            logged = "the provider's content check refused the request"
        }
        if let batchItem {
            endBatchItem(batchItem, after: error, message: shown,
                refused: authorization.transactionId.map(refusedTransactions.contains) ?? false, editor: editor)
        }
        failJob(placeholders, shown, onFailure, delivered: delivered, logged: logged)
    }

    nonisolated static func contentRefusal(in error: any Error) -> ProviderContentRefusal? {
        (error as? any ProviderRunEndReporting)?.contentRefusal
    }

    private func failBeforeSubmission(
        _ placeholders: [MediaAsset],
        _ message: String,
        after error: (any Error)? = nil,
        authorization: GenerationAuthorization,
        editor: EditorViewModel,
        onFailure: (@MainActor () -> Void)?
    ) {
        guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return }
        try? editor.recordSpendEvent(
            authorization: authorization,
            kind: .released,
            note: message
        )
        guard let error else { return failJob(placeholders, message, onFailure) }
        failRun(placeholders, message, after: error, requestID: nil, authorization: authorization, editor: editor,
            onFailure: onFailure)
    }

    /// True once the receipt is durable; a failed write keeps the id for a retry, never a resubmission.
    @discardableResult
    func markSubmitted(
        authorization: GenerationAuthorization,
        providerRequestId: String,
        resumable: Bool = false,
        jobIDs: [String] = [],
        editor: EditorViewModel
    ) -> Bool {
        do {
            if let transactionID = authorization.transactionId,
               !editor.generationLog.spendEvents.contains(where: {
                   $0.transactionId == transactionID && $0.kind == .submitted
               }) {
                try editor.recordSpendEvent(
                    authorization: authorization,
                    kind: .submitted,
                    providerRequestId: providerRequestId,
                    providerRequestResumable: resumable,
                    money: authorization.estimate
                )
            }
            if let transactionID = authorization.transactionId {
                try authorization.batchItem?.recordProviderRequest(transactionID: transactionID,
                    requestID: providerRequestId, resumable: resumable, jobIDs: jobIDs, editor: editor)
                pendingReceipts.removeValue(forKey: transactionID)
            }
            return true
        } catch {
            if authorization.batchItem != nil {
                do {
                    try GenerationExecutionAuthorityStore.live().recordAcceptedRequest(authorization: authorization,
                        requestID: providerRequestId, resumable: resumable, jobIDs: jobIDs)
                    if let transactionID = authorization.transactionId { pendingReceipts.removeValue(forKey: transactionID) }
                    return true
                } catch {
                    Log.generation.error("could not retain accepted batch request: \(error.localizedDescription)")
                }
            }
            Log.generation.error(
                "could not record provider request \(providerRequestId): \(error.localizedDescription)"
            )
            if let transactionID = authorization.transactionId {
                pendingReceipts[transactionID] = (authorization, providerRequestId, resumable, jobIDs)
            }
            return false
        }
    }

    /// Re-writes this project's failed receipts so their jobs become resumable once storage works again.
    @discardableResult
    func flushPendingReceipts(editor: EditorViewModel) -> Int {
        var written = 0
        for (transactionID, pending) in pendingReceipts {
            guard editor.generationLog.spendEvents.contains(where: {
                      $0.transactionId == transactionID && $0.kind == .reserved
                  }),
                  pending.authorization.projectMutationScope.map({ (try? $0.requireCurrent(editor: editor)) != nil }) ?? true
            else { continue }
            if markSubmitted(authorization: pending.authorization, providerRequestId: pending.requestID,
                resumable: pending.resumable, jobIDs: pending.jobIDs, editor: editor) {
                written += 1
            }
        }
        return written
    }

    /// Writes a receipt that failed earlier, so a closing event or an open run keeps its provider id.
    private func retryPendingReceipt(for transactionID: String?, editor: EditorViewModel) {
        guard let transactionID, let pending = pendingReceipts[transactionID] else { return }
        markSubmitted(authorization: pending.authorization, providerRequestId: pending.requestID,
            resumable: pending.resumable, jobIDs: pending.jobIDs, editor: editor)
    }

    func failSubmittedJob(
        _ placeholders: [MediaAsset],
        _ message: String,
        after error: any Error,
        billed: GenerationMoney? = nil,
        requestID: String? = nil,
        authorization: GenerationAuthorization,
        editor: EditorViewModel,
        onFailure: (@MainActor () -> Void)?
    ) {
        guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return }
        recordSubmittedRunFailure(error, message: message, billed: billed, authorization: authorization, editor: editor)
        failRun(placeholders, message, after: error, requestID: requestID, batchItem: authorization.batchItem,
            authorization: authorization, editor: editor, onFailure: onFailure)
    }

    /// A provider-confirmed end closes the batch item, so its job is never asked again.
    private func endBatchItem(_ item: GenerationBatchAuthorization, after error: any Error, message: String,
                              refused: Bool = false, editor: EditorViewModel) {
        guard Self.providerRunEnded(after: error),
              (error as? any ProviderRunEndReporting)?.resultUnread != true else { return }
        do { try item.recordFailure(detail: message, refused: refused, editor: editor) }
        catch { Log.generation.error("could not record a failed batch job: \(error.localizedDescription)") }
    }

    /// Only a typed, provider-confirmed end settles a run; anything else keeps it in flight.
    nonisolated static func providerRunEnded(after error: any Error) -> Bool {
        (error as? any ProviderRunEndReporting)?.providerRunEnded ?? false
    }

    private func currentBatchFalCharge(_ requestID: String, _ endpoint: String, _ key: String) async -> GenerationMoney? {
        guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return nil }
        let value = await reconciliation.falCharge(requestID, endpoint, key)
        return GenerationBatchExecutionLifetime.current?.isAbandoned == true ? nil : value
    }

    /// The cost a finished task reports, read once when its outputs arrived before its cost was booked.
    func terminalCost(
        provider: GenerationProvider,
        transport: ProviderTransport,
        requestID: String,
        apiKey: String
    ) async -> GenerationProviderCost? {
        guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return nil }
        guard transport == .api else { return nil }
        let session = reconciliation.session
        let status: ProviderRunStatus?
        switch provider {
        case .runway: status = try? await RunwayClient(apiKey: apiKey, session: session).status(taskId: requestID)
        case .marble: status = try? await MarbleClient(apiKey: apiKey, session: session).status(operationId: requestID)
        default: status = nil
        }
        switch status {
        case .completed(let cost)?, .failed(_, let cost)?, .refused(_, _, let cost)?: return cost
        case .running?, nil: return nil
        }
    }

    /// The media of an interrupted MCP batch job, read through its status or result tool.
    func resumedMCPOutput(provider: GenerationProvider, jobID: String) async throws -> MCPGenerationLifecycle.Output {
        guard let client = await reconciliation.mcpClient(provider) else {
            throw GenerationRequestError.gate("\(provider.displayName) is not connected. Resume this batch once it is.")
        }
        do {
            let tools = try await client.discoverTools()
            let output = try await MCPGenerationExecutor.resumedOutput(jobID: jobID, provider: provider,
                tools: tools, client: client)
            await client.disconnect()
            return output
        } catch {
            await client.disconnect()
            throw error
        }
    }

    /// Books how a resumed run ended, at most once; a run the provider already finished counts as ended.
    func recordResumedRunFailure(
        _ error: any Error,
        providerFinished: Bool,
        cost: GenerationProviderCost?,
        billed: GenerationMoney? = nil,
        authorization: GenerationAuthorization,
        editor: EditorViewModel
    ) {
        guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return }
        guard let transaction = authorization.transactionId,
              !editor.generationLog.spendEvents.contains(where: {
                  $0.transactionId == transaction && ($0.kind == .charged || $0.kind == .settled)
              }) else { return }
        var outcome: any Error = error
        if providerFinished {
            outcome = ProviderRunEndedError(message: error.localizedDescription, cost: cost)
        }
        recordSubmittedRunFailure(outcome, message: error.localizedDescription, billed: billed, authorization: authorization, editor: editor)
    }

    /// A real Runway task id can later be queried for its status; a synthetic ledger id cannot.
    nonisolated static func runwayReceipt(
        _ error: RunwayClient.SubmissionAcknowledgedError
    ) -> (requestID: String, resumable: Bool) {
        (error.providerTaskID ?? error.ledgerRequestID, error.providerTaskID != nil)
    }

    /// Gemini image calls are synchronous: an HTTP answer or a response without an image ends the run.
    nonisolated static func googleImageOutcome(_ error: any Error) -> any Error {
        if let error = error as? GoogleImageClient.ClientError {
            return ProviderRunEndedError(message: error.localizedDescription)
        }
        // A timeout or server error does not prove the request stopped; only a rejection does.
        if let error = error as? GenerationBackendError, case .api(let status, _, _) = error, status != 408, status < 500 {
            return ProviderRunEndedError(message: error.localizedDescription)
        }
        return error
    }

    /// Settles a failed submitted run only once the provider confirmed it ended; otherwise it stays in flight.
    func recordSubmittedRunFailure(
        _ error: any Error,
        message: String,
        billed: GenerationMoney? = nil,
        authorization: GenerationAuthorization,
        editor: EditorViewModel
    ) {
        retryPendingReceipt(for: authorization.transactionId, editor: editor)
        guard Self.providerRunEnded(after: error) else {
            let reason = Self.contentRefusal(in: error) == nil ? message : "one of its jobs was refused by the provider's content check"
            Log.generation.notice("provider run outcome unconfirmed; it stays in flight: \(reason)")
            return
        }
        let cost = (error as? RunwayClient.TaskFailure)?.cost ?? (error as? ProviderRunEndedError)?.cost
        markFinished(authorization: authorization, billed: billed, providerCost: cost,
            note: "The provider job ended without a result: \(message)", editor: editor)
    }

    /// Closes a finished run: billed money becomes a charge; otherwise the run settles with whatever
    /// cost the provider reported in its own unit, or none. An estimate is never booked as spend.
    func markFinished(
        authorization: GenerationAuthorization,
        billed: GenerationMoney? = nil,
        providerCost: GenerationProviderCost? = nil,
        note: String? = nil,
        editor: EditorViewModel
    ) {
        guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return }
        retryPendingReceipt(for: authorization.transactionId, editor: editor)
        do {
            if let billed {
                try editor.recordSpendEvent(
                    authorization: authorization,
                    kind: .charged,
                    money: billed,
                    providerCost: providerCost,
                    note: note
                )
            } else {
                try editor.recordSpendEvent(
                    authorization: authorization,
                    kind: .settled,
                    providerCost: providerCost,
                    note: note ?? (providerCost == nil ? "The provider reported no cost for this run." : nil)
                )
            }
        } catch {
            Log.generation.error("could not record generation result cost: \(error.localizedDescription)")
        }
    }

    nonisolated static func schemaViolationMessage(_ model: FalModel, _ violation: String) -> String {
        "\(model.entry.displayName) cannot run this request: \(violation)"
    }

    private func runFalJob(
        endpoint: String,
        input: [String: Any],
        shape: CatalogEntry.ResponseShape,
        outputMedia: FalOutputMedia? = nil,
        placeholders: [MediaAsset],
        editor: EditorViewModel,
        authorization: GenerationAuthorization,
        onComplete: (@MainActor (MediaAsset) -> Void)?,
        onFailure: (@MainActor () -> Void)?
    ) async {
        guard let apiKey = reconciliation.providerKey(.fal) else {
            return failBeforeSubmission(
                placeholders, "Add a fal.ai API key in Settings to generate.",
                authorization: authorization, editor: editor, onFailure: onFailure)
        }

        var requestId: String?
        do {
            // fal's raw HTTP queue API takes the input fields at the top level — NOT wrapped in
            // an "input" key (that is only the JS/Python SDK convention). Wrapping made fal see no
            // recognized fields and reject every job, so no fal generation ever produced an asset.
            let inputBody = try JSONSerialization.data(withJSONObject: input)
            let client = FalClient(apiKey: apiKey, session: reconciliation.session)
            try authorization.requireCurrentSource()
            let submittedId = try await client.submit(endpoint: endpoint, inputBody: inputBody)
            requestId = submittedId
            markSubmitted(
                authorization: authorization,
                providerRequestId: submittedId,
                resumable: true,
                editor: editor
            )
            let outputData = try await client.result(endpoint: endpoint, requestId: submittedId)
            let urls = outputMedia.map { FalOutput.urls(from: outputData, media: $0) }
                ?? FalOutput.urls(from: outputData, shape: shape)
            guard !urls.isEmpty else {
                throw ProviderRunEndedError(message: "fal returned no output")
            }
            let job = BackendGenerationJob(
                _id: submittedId,
                status: .succeeded,
                resultUrls: urls,
                errorMessage: nil,
                costCredits: nil,
                completedAt: nil
            )
            await finalizeSuccess(
                job: job,
                placeholders: placeholders,
                editor: editor,
                mutationScope: authorization.projectMutationScope,
                batchItem: authorization.batchItem,
                onComplete: onComplete,
                onFailure: onFailure
            )
            let billed = await currentBatchFalCharge(submittedId, endpoint, apiKey)
            markFinished(authorization: authorization, billed: billed, editor: editor)
        } catch let error as FalClient.SubmissionOutcomeUnknownError {
            markSubmitted(
                authorization: authorization,
                providerRequestId: error.ledgerRequestID,
                editor: editor
            )
            failSubmittedJob(placeholders, error.localizedDescription, after: error, authorization: authorization, editor: editor, onFailure: onFailure)
        } catch let error as FalClient.SubmissionAcknowledgedError {
            markSubmitted(
                authorization: authorization,
                providerRequestId: error.ledgerRequestID,
                editor: editor
            )
            failSubmittedJob(placeholders, error.localizedDescription, after: error, authorization: authorization, editor: editor, onFailure: onFailure)
        } catch is CancellationError {
            if requestId == nil {
                failBeforeSubmission(
                    placeholders, MediaAsset.GenerationStatus.generationCanceledMessage,
                    authorization: authorization, editor: editor, onFailure: onFailure)
            } else {
                failSubmittedJob(placeholders, MediaAsset.GenerationStatus.generationCanceledMessage, after: CancellationError(), authorization: authorization, editor: editor, onFailure: onFailure)
            }
        } catch {
            if let requestId {
                // fal reports money only through its billing record, never in a status response.
                var billed: GenerationMoney?
                if Self.providerRunEnded(after: error) { billed = await currentBatchFalCharge(requestId, endpoint, apiKey) }
                failSubmittedJob(placeholders, error.localizedDescription, after: error, billed: billed, requestID: requestId,
                    authorization: authorization, editor: editor, onFailure: onFailure)
            } else {
                failBeforeSubmission(
                    placeholders, error.localizedDescription, after: error,
                    authorization: authorization, editor: editor, onFailure: onFailure)
            }
        }
    }

    /// Run a generation over a provider's MCP transport — NGV as MCP client, behind the gate. It
    /// discovers the provider's tools (`tools/list`), matches one to the request's modality, calls it
    /// with the gate-compiled prompt, and imports the returned media URL(s) through the same finalize
    /// path as the REST providers. Tool match + argument shape come from live discovery; a
    /// provider whose MCP exposes no matching tool fails with guidance, not a keyless REST attempt.
    private func runMCPJob(
        provider: GenerationProvider,
        toolName: String?,
        modelParam: String?,
        mediaRoles: [String]?,
        modelParameters: [MCPModelParameter]?,
        params: BackendGenerationParams,
        genInput: GenerationInput,
        placeholders: [MediaAsset],
        editor: EditorViewModel,
        authorization: GenerationAuthorization,
        onComplete: (@MainActor (MediaAsset) -> Void)?,
        onFailure: (@MainActor () -> Void)?
    ) async {
        guard let client = await reconciliation.mcpClient(provider) else {
            return failBeforeSubmission(
                placeholders, "No MCP endpoint configured for \(provider.displayName).",
                authorization: authorization, editor: editor, onFailure: onFailure)
        }
        let submissionState = MCPSubmissionDispatchState()
        let requestId = UUID().uuidString
        var discoveredTools: [MCPProviderClient.DiscoveredTool] = []
        var selectedToolName = toolName
        let requiredCandidateNames = PipelineProductionRouting.requiredMCPFieldNames(
            genInput: genInput
        )
        do {
            let tools = try await client.discoverTools()
            discoveredTools = tools
            // Prefer the exact generate tool the resolved offer named (from discovery); fall back to
            // modality matching for a bootstrap/legacy offer that carried no tool name.
            let tool = toolName.flatMap { name in tools.first { $0.name == name } }
                ?? Self.matchMCPTool(tools, for: params)
            guard let tool else {
                await client.disconnect()
                return failBeforeSubmission(
                    placeholders,
                    "\(provider.displayName)'s MCP exposes no tool for this request — check the provider's MCP or add its API key.",
                    authorization: authorization, editor: editor, onFailure: onFailure)
            }
            selectedToolName = tool.name
            _ = try MCPGenerationArguments.make(
                for: params,
                model: modelParam,
                schema: tool.inputSchema,
                mediaRoles: mediaRoles,
                modelParameters: modelParameters,
                requestID: requestId,
                requiredCandidateNames: requiredCandidateNames
            )
            guard MCPGenerationExecutor.hasProvenResultPath(
                generationTool: tool,
                tools: tools
            ) else {
                throw GenerationBackendError.transport(
                    "\(provider.displayName)'s generation tool exposes no proven direct, synchronous, or asynchronous media result path. No job was submitted."
                )
            }
            let preparedParams = try await MCPMediaUpload.prepare(
                params,
                tools: tools,
                client: client,
                referenceUploader: reconciliation.mcpReferenceUploader
            )
            let arguments = try MCPGenerationArguments.make(
                for: preparedParams,
                model: modelParam,
                schema: tool.inputSchema,
                mediaRoles: mediaRoles,
                modelParameters: modelParameters,
                requestID: requestId,
                requiredCandidateNames: requiredCandidateNames
            )
            if let package = authorization.generationPackage,
               ["image", "video", "audio"].contains(package.payload.modality) {
                try await GenerationPackageInputs.requireCurrentReferences(package: package, editor: editor)
                try authorization.projectMutationScope?.requireCurrent(editor: editor)
            }
            try authorization.requireCurrentSource()
            Log.generation.notice(
                "MCP submit provider=\(provider.rawValue) tool=\(tool.name) model=\(modelParam ?? "<implicit>") fields=\(arguments.keys.sorted().joined(separator: ","))"
            )
            let result = try await MCPGenerationExecutor.run(
                generationTool: tool,
                arguments: arguments,
                tools: tools,
                provider: provider,
                client: client,
                onSubmissionDispatched: {
                    submissionState.recordDispatch()
                },
                onJobAccepted: { jobIDs in
                    await self.markMCPSubmitted(jobIDs: jobIDs, requestID: requestId, tools: tools,
                        state: submissionState, authorization: authorization, editor: editor)
                }
            )
            await client.disconnect()
            markMCPSubmitted(jobIDs: result.jobIDs, requestID: requestId, tools: tools,
                state: submissionState, authorization: authorization, editor: editor)
            let job = BackendGenerationJob(
                _id: result.jobID ?? requestId, status: .succeeded,
                resultUrls: result.output.urls,
                errorMessage: nil, costCredits: nil, completedAt: nil)
            if result.output.inlineMedia.isEmpty {
                await finalizeSuccess(
                    job: job, placeholders: placeholders, editor: editor,
                    mutationScope: authorization.projectMutationScope,
                    batchItem: authorization.batchItem,
                    onComplete: onComplete, onFailure: onFailure)
            } else {
                await finalizeMCPMedia(
                    result.output.media,
                    placeholders: placeholders,
                    editor: editor,
                    mutationScope: authorization.projectMutationScope,
                    batchItem: authorization.batchItem,
                    onComplete: onComplete,
                    onFailure: onFailure
                )
            }
            markFinished(authorization: authorization, editor: editor)
        } catch {
            await client.disconnect()
            if let failure = error as? MCPGenerationExecutor.JobFailure, failure.contentRefusal == nil {
                Log.generation.error(
                    "MCP provider job abandoned id=\(failure.jobIDs.joined(separator: ",")) error=\(failure.message)"
                )
            }
            let tool = selectedToolName ?? "<undiscovered>"
            let model = modelParam ?? "<implicit>"
            Log.generation.error("MCP request failed provider=\(provider.rawValue) tool=\(tool) model=\(model) sent=\(submissionState.didDispatch)")
            switch Self.classifyMCPFailure(error, didDispatch: submissionState.didDispatch, providerName: provider.displayName) {
            case .failJob(let message):
                markMCPSubmitted(jobIDs: (error as? MCPGenerationExecutor.JobFailure)?.jobIDs ?? [], requestID: requestId,
                    tools: discoveredTools, state: submissionState, authorization: authorization, editor: editor)
                failSubmittedJob(placeholders, message, after: error,
                    requestID: (error as? MCPGenerationExecutor.JobFailure)?.jobID,
                    authorization: authorization, editor: editor, onFailure: onFailure)
            case .failBeforeSubmission(let message):
                failBeforeSubmission(
                    placeholders,
                    message,
                    authorization: authorization,
                    editor: editor,
                    onFailure: onFailure
                )
            }
        }
    }

    /// One real job id behind a status tool can later be reconciled; anything else stays a ledger id.
    /// A receipt reads back one job, so a request that started several is never resumed from it.
    nonisolated static func mcpReceipt(
        jobIDs: [String],
        requestID: String,
        tools: [MCPProviderClient.DiscoveredTool]
    ) -> (requestID: String, resumable: Bool) {
        let usableJobIDs = jobIDs.filter { !$0.isEmpty }
        return (
            usableJobIDs.first ?? requestID,
            usableJobIDs.count == 1 && MCPGenerationLifecycle.statusTool(in: tools) != nil
        )
    }

    private func markMCPSubmitted(
        jobIDs: [String],
        requestID: String,
        tools: [MCPProviderClient.DiscoveredTool],
        state: MCPSubmissionDispatchState,
        authorization: GenerationAuthorization,
        editor: EditorViewModel
    ) {
        guard !state.receiptBooked else { return }
        if jobIDs.count > 1 {
            Log.generation.notice(
                "MCP request \(requestID) started \(jobIDs.count) provider jobs: \(jobIDs.joined(separator: ","))"
            )
        }
        let receipt = Self.mcpReceipt(jobIDs: jobIDs, requestID: requestID, tools: tools)
        // A failed write keeps polling in memory; later calls retry it and the job is never resubmitted.
        if markSubmitted(
            authorization: authorization,
            providerRequestId: receipt.requestID,
            resumable: receipt.resumable,
            jobIDs: jobIDs.filter { !$0.isEmpty },
            editor: editor
        ) {
            state.recordReceipt()
        }
    }

    /// The message is what a filmmaker reads; tool, model and job IDs go to the log.
    nonisolated static func classifyMCPFailure(
        _ error: any Error,
        didDispatch: Bool,
        providerName: String
    ) -> MCPFailureHandling {
        // No attempt of a withheld request ran, even one that left before the check.
        if error is PaidSend.Withheld { return .failBeforeSubmission(error.localizedDescription) }
        let message: String
        if error is CancellationError {
            message = MediaAsset.GenerationStatus.generationCanceledMessage
        } else if error is MCPGenerationArguments.MappingError {
            message = "NexGenVideo cannot prepare this request for \(providerName): \(error.localizedDescription) The generation request was not sent."
        } else if error is MCPMediaUpload.UploadError, !didDispatch {
            message = "\(providerName) reference upload failed before generation: \(error.localizedDescription)"
        } else {
            let reason = (error as? MCPGenerationExecutor.JobFailure)?.message ?? error.localizedDescription
            message = "Generation with \(providerName) failed: \(reason)"
        }
        return didDispatch ? .failJob(message) : .failBeforeSubmission(message)
    }

    /// Best-effort match of a discovered MCP tool to the request modality by name/description keywords
    /// — discovery-driven, no hardcoded per-provider table. A single-tool server uses that one tool.
    private static func matchMCPTool(
        _ tools: [MCPProviderClient.DiscoveredTool], for params: BackendGenerationParams
    ) -> MCPProviderClient.DiscoveredTool? {
        let wanted: [String]
        switch params {
        case .video: wanted = ["video", "animate", "motion", "i2v", "t2v"]
        case .image: wanted = ["image", "picture", "txt2img", "img"]
        case .audio: wanted = ["audio", "music", "sound", "speech", "voice", "tts"]
        case .upscale: wanted = ["upscale", "enhance", "super"]
        }
        if let hit = tools.first(where: { t in
            let hay = (t.name + " " + (t.description ?? "")).lowercased()
            return wanted.contains { hay.contains($0) }
        }) { return hit }
        return tools.count == 1 ? tools.first : nil
    }

    private func runRunwayJob(
        endpoint: String,
        params: BackendGenerationParams,
        inputPolicy: ProviderProductionInputPolicyV1?,
        placeholders: [MediaAsset],
        editor: EditorViewModel,
        authorization: GenerationAuthorization,
        onComplete: (@MainActor (MediaAsset) -> Void)?,
        onFailure: (@MainActor () -> Void)?
    ) async {
        guard let apiKey = reconciliation.providerKey(.runway) else {
            return failBeforeSubmission(
                placeholders, "Add a Runway API key in Settings to generate.",
                authorization: authorization, editor: editor, onFailure: onFailure)
        }
        guard let model = RunwayModelRegistry.model(for: endpoint) else {
            return failBeforeSubmission(
                placeholders, "Unknown Runway model: \(endpoint)",
                authorization: authorization, editor: editor, onFailure: onFailure)
        }
        var taskId: String?
        do {
            let client = RunwayClient(apiKey: apiKey, session: reconciliation.session)
            switch params {
            case .video(let p) where inputPolicy?.sourceOperation == .extendForward:
                taskId = try await client.createVideoExtension(model: model.apiModel, params: p)
            case .video(let p) where inputPolicy?.requiresSourceVideo == true:
                // #223 — the restyle pass: re-render an existing clip. No duration (the output follows
                // the source) and no reference image; the source clip IS the input.
                guard let source = p.sourceVideoURL else {
                    return failBeforeSubmission(
                        placeholders,
                        "\(model.entry.displayName) restyles an existing clip — pass the source video.",
                        authorization: authorization, editor: editor, onFailure: onFailure)
                }
                taskId = try await client.createVideoToVideo(
                    model: model.apiModel, videoUri: source, promptText: p.prompt)
            case .video(let p):
                guard let image = p.referenceImageURLs.first ?? p.startFrameURL else {
                    return failBeforeSubmission(
                        placeholders,
                        "\(model.entry.displayName) is image-to-video — add a reference image.",
                        authorization: authorization, editor: editor, onFailure: onFailure)
                }
                guard case .seconds(let duration) = p.duration else {
                    return failBeforeSubmission(
                        placeholders, "Runway does not support automatic video duration.",
                        authorization: authorization, editor: editor, onFailure: onFailure)
                }
                guard let ratio = RunwayModelRegistry.videoRatio(for: p.aspectRatio) else {
                    return failBeforeSubmission(
                        placeholders,
                        p.aspectRatio.isEmpty
                            ? "No picture format was chosen for \(model.entry.displayName). Choose 16:9, 9:16 or 1:1."
                            : "\(model.entry.displayName) does not make \(p.aspectRatio). Choose 16:9, 9:16 or 1:1.",
                        authorization: authorization, editor: editor, onFailure: onFailure)
                }
                taskId = try await client.createImageToVideo(
                    model: model.apiModel, promptImage: image, promptText: p.prompt,
                    ratio: ratio, duration: duration)
            case .image(let p):
                taskId = try await client.createTextToImage(model: model, params: p)
            default:
                return failBeforeSubmission(
                    placeholders, "Unsupported Runway request: \(endpoint)",
                    authorization: authorization, editor: editor, onFailure: onFailure)
            }
            guard let taskId else {
                return failBeforeSubmission(
                    placeholders, "Runway returned no task id.",
                    authorization: authorization, editor: editor, onFailure: onFailure)
            }
            markSubmitted(
                authorization: authorization,
                providerRequestId: taskId,
                resumable: true,
                editor: editor
            )
            let result = try await client.result(taskId: taskId)
            let job = BackendGenerationJob(
                _id: taskId, status: .succeeded, resultUrls: result.urls,
                errorMessage: nil, costCredits: nil, completedAt: nil)
            await finalizeSuccess(
                job: job, placeholders: placeholders, editor: editor,
                mutationScope: authorization.projectMutationScope,
                batchItem: authorization.batchItem,
                onComplete: onComplete, onFailure: onFailure)
            markFinished(authorization: authorization, providerCost: result.cost, editor: editor)
        } catch let error as RunwayClient.TaskFailure {
            failSubmittedJob(placeholders, error.localizedDescription, after: error, requestID: taskId,
                authorization: authorization, editor: editor, onFailure: onFailure)
        } catch let error as RunwayClient.SubmissionOutcomeUnknownError {
            markSubmitted(
                authorization: authorization,
                providerRequestId: error.ledgerRequestID,
                editor: editor
            )
            failSubmittedJob(placeholders, error.localizedDescription, after: error, authorization: authorization, editor: editor, onFailure: onFailure)
        } catch let error as RunwayClient.SubmissionAcknowledgedError {
            let receipt = Self.runwayReceipt(error)
            markSubmitted(
                authorization: authorization,
                providerRequestId: receipt.requestID,
                resumable: receipt.resumable,
                editor: editor
            )
            failSubmittedJob(placeholders, error.localizedDescription, after: error, authorization: authorization, editor: editor, onFailure: onFailure)
        } catch is CancellationError {
            let message = MediaAsset.GenerationStatus.generationCanceledMessage
            if taskId == nil {
                failBeforeSubmission(
                    placeholders,
                    message,
                    authorization: authorization,
                    editor: editor,
                    onFailure: onFailure
                )
            } else {
                failSubmittedJob(placeholders, message, after: CancellationError(), authorization: authorization, editor: editor, onFailure: onFailure)
            }
        } catch {
            if taskId == nil {
                failBeforeSubmission(
                    placeholders, error.localizedDescription,
                    authorization: authorization, editor: editor, onFailure: onFailure)
            } else {
                failSubmittedJob(placeholders, error.localizedDescription, after: error, authorization: authorization, editor: editor, onFailure: onFailure)
            }
        }
    }

    /// Where this model's references must live. Decided from `dispatchTarget` — the SAME resolution
    /// `runJob` dispatches on — so the upload step and the dispatch cannot disagree about the
    /// provider. (`GenerationProvider.servicing` is not usable here: with no bindings it falls back to
    /// `.fal` while dispatch falls back to `nominalProvider`, so an undiscovered Runway/Google model
    /// would have its references hosted on fal and then handed to a provider that can't read them.)
    @MainActor
    static func referenceHosting(modelId: String) -> ReferenceHosting {
        referenceHosting(for: dispatchTarget(modelId: modelId))
    }

    static func referenceHosting(for target: ResolvedGenerationTarget) -> ReferenceHosting {
        if target.transport == .mcp { return .mcp }
        return referenceHosting(for: target.provider)
    }

    static func referenceHosting(for provider: GenerationProvider) -> ReferenceHosting {
        switch provider {
        // Marble takes a local path and base64s the file itself, so its reference was never hosted —
        // it only reached the fal branch because the submission hands the path in pre-uploaded, which
        // then got persisted as if it were a hosted URL.
        case .google, .marble: return .inline
        case .runway: return .runway
        default: return .fal
        }
    }

    /// LLM → NGV → Provider. The LLM's model id is a LOGICAL id; the resolver decides which provider +
    /// transport runs it (activated ∩ offers ∩ cheapest), and dispatch then uses the resolved offer's
    /// `providerRef` — the provider's OWN endpoint — so a logical id can differ from the provider
    /// endpoint (provider-neutral models). The nominal-provider fallback keeps the "add a key" errors
    /// naming the right provider when nothing is activated.
    @MainActor
    static func dispatchTarget(
        modelId: String,
        requiringSourceVideo: Bool? = nil,
        matchingVideoCapabilities: ((ResolvedVideoOfferingCapabilitiesV1) -> Bool)? = nil
    ) -> ResolvedGenerationTarget {
        let binding = ProviderResolver.resolve(
            bindings: ProviderManifest.bindings(forModelId: modelId).filter { binding in
                videoBindingIsCompatible(
                    binding,
                    requiringSourceVideo: requiringSourceVideo,
                    matchingCapabilities: matchingVideoCapabilities
                )
            },
            activation: .current(),
            effectiveCost: ProviderManifest.effectiveCost)
        return ResolvedGenerationTarget(
            modelId: modelId,
            provider: binding?.provider ?? ProviderManifest.nominalProvider(forModelId: modelId),
            endpoint: binding?.providerRef ?? modelId,
            binding: binding
        )
    }

    nonisolated static func videoBindingIsCompatible(
        _ binding: ProviderBinding,
        requiringSourceVideo: Bool?,
        matchingCapabilities: ((ResolvedVideoOfferingCapabilitiesV1) -> Bool)? = nil
    ) -> Bool {
        guard requiringSourceVideo != nil || matchingCapabilities != nil else { return true }
        guard let capabilities = binding.resolvedVideoCapabilities,
              capabilities.contractViolation == nil,
              binding.productionInputPolicy == capabilities.inputPolicy else {
            return false
        }
        if let requiringSourceVideo,
           capabilities.inputPolicy.requiresSourceVideo != requiringSourceVideo {
            return false
        }
        return matchingCapabilities?(capabilities) ?? true
    }

    static func referenceBytes(_ paths: [String]) throws -> [Data] {
        try paths.map { path in
            let url = URL(fileURLWithPath: path)
            do {
                return try Data(contentsOf: url)
            } catch {
                throw GenerationBackendError.transport(
                    "Could not read approved reference '\(url.lastPathComponent)' from project storage."
                )
            }
        }
    }

    /// Books a provider that answers in one call as submitted at the moment it is sent, not while it is still being prepared.
    private func bookingSend<Output: Sendable>(
        _ state: MCPSubmissionDispatchState, authorization: GenerationAuthorization, editor: EditorViewModel,
        _ send: @MainActor () async throws -> Output
    ) async throws -> Output {
        let approval = PaidSend.approval
        return try await PaidSend.$approval.withValue({
            try approval?()
            state.recordDispatch()
            self.markSubmitted(authorization: authorization, providerRequestId: UUID().uuidString, editor: editor)
        }) { try await send() }
    }

    /// #212 — Google AI on the user's own key: the Gemini image line, all on `:generateContent`.
    private func runGoogleImageJob(
        apiModel: String,
        model: GoogleImageModel,
        params: ImageGenerationParams,
        placeholders: [MediaAsset],
        editor: EditorViewModel,
        authorization: GenerationAuthorization,
        onComplete: (@MainActor (MediaAsset) -> Void)?,
        onFailure: (@MainActor () -> Void)?
    ) async {
        guard let apiKey = ProviderKeychain.load(.google) else {
            return failBeforeSubmission(
                placeholders, "Add a Google AI API key in Settings to generate.",
                authorization: authorization, editor: editor, onFailure: onFailure)
        }
        let client = GoogleImageClient(apiKey: apiKey)
        let prepared: GoogleImageClient.PreparedGeminiImageRequest
        do {
            let references = try Self.referenceBytes(params.imageURLs)
            prepared = try await client.prepareGeminiImageRequest(
                model: apiModel,
                prompt: params.prompt,
                aspectRatio: params.aspectRatio,
                referenceImages: references
            )
            if let package = authorization.generationPackage {
                try await GenerationPackageInputs.requireCurrentReferences(package: package, editor: editor)
                try authorization.projectMutationScope?.requireCurrent(editor: editor)
            }
        } catch {
            return failBeforeSubmission(
                placeholders, error.localizedDescription,
                authorization: authorization, editor: editor, onFailure: onFailure)
        }
        let submissionState = MCPSubmissionDispatchState()
        do {
            let images: [Data]
            do {
                images = try await bookingSend(submissionState, authorization: authorization, editor: editor) {
                    try await client.geminiImage(prepared: prepared)
                }
            } catch { throw Self.googleImageOutcome(error) }
            await finalizeBytes(
                images,
                placeholders: placeholders,
                editor: editor,
                mutationScope: authorization.projectMutationScope,
                batchItem: authorization.batchItem,
                onComplete: onComplete,
                onFailure: onFailure
            )
            markFinished(authorization: authorization, editor: editor)
        } catch {
            guard submissionState.didDispatch else {
                return failBeforeSubmission(placeholders, error.localizedDescription,
                    authorization: authorization, editor: editor, onFailure: onFailure)
            }
            failSubmittedJob(placeholders, error.localizedDescription, after: error, authorization: authorization, editor: editor, onFailure: onFailure)
        }
    }

    /// The image format a provider ACTUALLY returned, sniffed from the bytes.
    ///
    /// Not from a `mimeType` header, and never assumed: a live Gemini call returns **JPEG** even though
    /// the placeholder is created as `.png`, so trusting the extension writes JPEG bytes into a `.png`
    /// file. The URL path handles this by renaming (`downloadAndFinalize` does it from the remote
    /// URL's extension); the bytes path has no URL to read, so it reads the bytes. Magic numbers are
    /// also provider-independent — the next provider's default format needs no new plumbing.
    /// nil for anything unrecognized, which leaves the placeholder's own extension alone.
    nonisolated private static func imageExtension(sniffing data: Data) -> String? {
        let b = [UInt8](data.prefix(12))
        guard b.count >= 12 else { return nil }
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "png" }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if b.starts(with: [0x52, 0x49, 0x46, 0x46]), Array(b[8..<12]) == [0x57, 0x45, 0x42, 0x50] { return "webp" }
        if b.starts(with: [0x49, 0x49, 0x2A, 0x00])
            || b.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) {
            return "tiff"
        }
        if Array(b[4..<8]) == [0x66, 0x74, 0x79, 0x70],
           ["heic", "heix", "hevc", "hevx", "mif1", "msf1"].contains(
               String(bytes: b[8..<12], encoding: .ascii)
           ) {
            return "heic"
        }
        return nil
    }

    /// Whether the library still waits for this result. One whose placeholder was removed meanwhile arrived all the same: the
    /// project's log keeps it, so the next request for the same picture is no first run.
    private func isAwaited(_ placeholder: MediaAsset, editor: EditorViewModel, mutationScope: GenerationProjectMutationScope?) -> Bool {
        if editor.mediaAssets.contains(where: { $0.id == placeholder.id }) { return true }
        if let mutationScope, (try? mutationScope.requireCurrent(editor: editor)) != nil { editor.appendGenerationLog(for: placeholder) }
        return false
    }

    /// Finalize providers that answer with BYTES instead of a hosted URL: write each image to its
    /// placeholder's destination and run the same steps `downloadAndFinalize` performs after its move.
    /// A placeholder with no image left over (the provider returned fewer than asked) fails alone.
    private func finalizeBytes(
        _ images: [Data],
        placeholders: [MediaAsset],
        editor: EditorViewModel,
        mutationScope: GenerationProjectMutationScope?,
        batchItem: GenerationBatchAuthorization?,
        onComplete: (@MainActor (MediaAsset) -> Void)?,
        onFailure: (@MainActor () -> Void)?
    ) async {
        recordUndelivered(resultCount: images.count, placeholders: placeholders, completedAssetIDs: [],
            batchItem: batchItem, editor: editor)
        var finalized: [MediaAsset] = []
        for (i, placeholder) in placeholders.enumerated() {
            guard i < images.count else {
                markUndelivered(placeholder)
                continue
            }
            guard isAwaited(placeholder, editor: editor, mutationScope: mutationScope) else { continue }
            // Name the file after what the bytes ARE, not what we asked for — same correction
            // `downloadAndFinalize` makes from the remote URL's extension.
            if let realExt = Self.imageExtension(sniffing: images[i]),
               realExt != placeholder.url.pathExtension.lowercased() {
                placeholder.url = placeholder.url.deletingPathExtension().appendingPathExtension(realExt)
            }
            do {
                try mutationScope?.requireCurrent(editor: editor)
                if batchItem != nil, FileManager.default.fileExists(atPath: placeholder.url.path) {
                    throw GenerationRequestError.storage("An unverified batch output already occupies this destination. Preserve it for reconciliation.")
                }
                try? FileManager.default.removeItem(at: placeholder.url)
                try images[i].write(to: placeholder.url, options: .atomic)
            } catch {
                placeholder.generationStatus = .failed(error.localizedDescription)
                continue
            }
            placeholder.generationStatus = .none
            editor.importMediaAsset(placeholder, skipAppend: true)
            editor.appendGenerationLog(for: placeholder)
            await editor.finalizeImportedAsset(placeholder)
            do {
                try await GenerationOutputReceipt.record(asset: placeholder, editor: editor)
                if let batchItem { try await GenerationBatchOutput.record(asset: placeholder, authorization: batchItem, editor: editor) }
            } catch {
                placeholder.generationStatus = .failed(error.localizedDescription)
                continue
            }
            onComplete?(placeholder)
            finalized.append(placeholder)
        }
        guard let first = finalized.first else { return onFailure?() ?? () }
        AppNotifications.generationComplete(
            assetId: first.id, projectURL: editor.projectURL, assetName: first.name,
            assetType: first.type, count: finalized.count)
    }

    private func finalizeMCPMedia(
        _ outputMedia: [MCPGenerationLifecycle.OutputMedia],
        placeholders: [MediaAsset],
        editor: EditorViewModel,
        mutationScope: GenerationProjectMutationScope?,
        batchItem: GenerationBatchAuthorization?,
        completedAssetIDs: Set<String> = [],
        onComplete: (@MainActor (MediaAsset) -> Void)?,
        onFailure: (@MainActor () -> Void)?
    ) async {
        guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return }
        keepAddresses(outputMedia.map { if case .remoteURL(let value) = $0 { value } else { nil } },
            placeholders: placeholders, completedAssetIDs: completedAssetIDs, editor: editor)
        recordUndelivered(resultCount: outputMedia.count, placeholders: placeholders, completedAssetIDs: completedAssetIDs,
            batchItem: batchItem, editor: editor)
        var finalized: [MediaAsset] = []
        for (index, placeholder) in placeholders.enumerated() {
            if completedAssetIDs.contains(placeholder.id) { continue }
            guard outputMedia.indices.contains(index) else {
                markUndelivered(placeholder)
                continue
            }
            guard isAwaited(placeholder, editor: editor, mutationScope: mutationScope) else { continue }
            switch outputMedia[index] {
            case .remoteURL(let value):
                guard let remoteURL = URL(string: value) else {
                    placeholder.generationStatus = .failed("Provider returned an invalid media URL.")
                    continue
                }
                if await downloadAndFinalize(
                    asset: placeholder,
                    remoteURL: remoteURL,
                    editor: editor,
                    mutationScope: mutationScope,
                    batchItem: batchItem
                ) {
                    onComplete?(placeholder)
                    finalized.append(placeholder)
                }
                continue
            case .inline(let media):
                let expectedPrefix: String
                switch placeholder.type {
                case .image: expectedPrefix = "image/"
                case .audio: expectedPrefix = "audio/"
                default:
                    placeholder.generationStatus = .failed(
                        "The provider returned inline media for an unsupported \(placeholder.type.rawValue) request."
                    )
                    continue
                }
                guard media.mimeType.lowercased().hasPrefix(expectedPrefix) else {
                    placeholder.generationStatus = .failed(
                        "Provider returned \(media.mimeType) for a \(placeholder.type.rawValue) request."
                    )
                    continue
                }
                let expectedType = placeholder.type
                let fileExtension = await Task.detached(priority: .utility) {
                    Self.validatedFileExtension(
                        data: media.data,
                        mimeType: media.mimeType,
                        expectedType: expectedType
                    )
                }.value
                guard let fileExtension else {
                    placeholder.generationStatus = .failed(
                        "Provider media bytes do not match the declared \(media.mimeType) container."
                    )
                    continue
                }
                if fileExtension != placeholder.url.pathExtension.lowercased() {
                    placeholder.url = placeholder.url.deletingPathExtension()
                        .appendingPathExtension(fileExtension)
                }
                do {
                    try mutationScope?.requireCurrent(editor: editor)
                    if batchItem != nil, FileManager.default.fileExists(atPath: placeholder.url.path) {
                        throw GenerationRequestError.storage("An unverified batch output already occupies this destination. Preserve it for reconciliation.")
                    }
                    try? FileManager.default.removeItem(at: placeholder.url)
                    try media.data.write(to: placeholder.url, options: .atomic)
                } catch {
                    placeholder.generationStatus = .failed(error.localizedDescription)
                    continue
                }
                placeholder.generationStatus = .none
                editor.importMediaAsset(placeholder, skipAppend: true)
                editor.appendGenerationLog(for: placeholder)
                await editor.finalizeImportedAsset(placeholder)
                do {
                    try await GenerationOutputReceipt.record(asset: placeholder, editor: editor)
                    if let batchItem { try await GenerationBatchOutput.record(asset: placeholder, authorization: batchItem, editor: editor) }
                } catch {
                    placeholder.generationStatus = .failed(error.localizedDescription)
                    continue
                }
                onComplete?(placeholder)
                finalized.append(placeholder)
            }
        }
        guard let first = finalized.first else {
            onFailure?()
            return
        }
        AppNotifications.generationComplete(
            assetId: first.id,
            projectURL: editor.projectURL,
            assetName: first.name,
            assetType: first.type,
            count: finalized.count
        )
    }

    nonisolated static func validatedFileExtension(
        data: Data,
        mimeType: String,
        expectedType: ClipType
    ) -> String? {
        let base = mimeType.lowercased().split(separator: ";", maxSplits: 1)
            .first.map(String.init) ?? ""
        let allowedExtensions: Set<String>
        let actualExtension: String?
        switch expectedType {
        case .image:
            allowedExtensions = switch base {
            case "image/jpeg", "image/jpg": ["jpg"]
            case "image/png": ["png"]
            case "image/webp": ["webp"]
            case "image/heic", "image/heif": ["heic"]
            case "image/tiff", "image/x-tiff": ["tiff"]
            default: []
            }
            actualExtension = imageExtension(sniffing: data)
        case .audio:
            allowedExtensions = switch base {
            case "audio/mpeg", "audio/mp3": ["mp3"]
            case "audio/wav", "audio/x-wav", "audio/wave": ["wav"]
            case "audio/aac": ["aac"]
            case "audio/mp4", "audio/x-m4a", "audio/m4a": ["m4a"]
            case "audio/flac", "audio/x-flac": ["flac"]
            case "audio/aiff", "audio/x-aiff", "audio/aifc", "audio/x-aifc":
                ["aiff", "aifc"]
            default: []
            }
            actualExtension = audioExtension(sniffing: data)
        default:
            return nil
        }
        guard let actualExtension, allowedExtensions.contains(actualExtension) else { return nil }
        switch expectedType {
        case .image:
            guard isDecodableImage(data) else { return nil }
        case .audio:
            guard isReadableAudio(data, fileExtension: actualExtension) else { return nil }
        default:
            return nil
        }
        return actualExtension
    }

    nonisolated private static func isDecodableImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(
            data as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ), CGImageSourceGetCount(source) > 0,
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
            as? [CFString: Any],
           let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
           width > 0, height > 0,
           width <= 16_384, height <= 16_384,
           width <= 64_000_000 / height else {
            return false
        }
        return CGImageSourceCreateImageAtIndex(
            source,
            0,
            [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        ) != nil
    }

    nonisolated private static func isReadableAudio(
        _ data: Data,
        fileExtension: String
    ) -> Bool {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ngv-provider-audio-\(UUID().uuidString)")
            .appendingPathExtension(fileExtension)
        do {
            try data.write(to: url, options: .atomic)
            defer { try? FileManager.default.removeItem(at: url) }
            let file = try AVAudioFile(forReading: url)
            guard file.length > 0,
                  file.processingFormat.channelCount > 0,
                  file.processingFormat.sampleRate > 0,
                  let buffer = AVAudioPCMBuffer(
                      pcmFormat: file.processingFormat,
                      frameCapacity: AVAudioFrameCount(min(file.length, 1_024))
                  ) else {
                return false
            }
            try file.read(into: buffer)
            return buffer.frameLength > 0
        } catch {
            try? FileManager.default.removeItem(at: url)
            return false
        }
    }

    nonisolated private static func audioExtension(sniffing data: Data) -> String? {
        let bytes = [UInt8](data.prefix(16))
        guard bytes.count >= 12 else { return nil }
        if bytes.starts(with: [0x66, 0x4C, 0x61, 0x43]) { return "flac" }
        if bytes.starts(with: [0x52, 0x49, 0x46, 0x46]),
           Array(bytes[8..<12]) == [0x57, 0x41, 0x56, 0x45] {
            return "wav"
        }
        if bytes.starts(with: [0x46, 0x4F, 0x52, 0x4D]) {
            let form = String(bytes: bytes[8..<12], encoding: .ascii)
            if form == "AIFF" { return "aiff" }
            if form == "AIFC" { return "aifc" }
        }
        if bytes.starts(with: [0x49, 0x44, 0x33])
            || (bytes[0] == 0xFF
                && (bytes[1] & 0xE0) == 0xE0
                && (bytes[1] & 0x06) != 0) {
            return "mp3"
        }
        if bytes[0] == 0xFF, (bytes[1] & 0xF6) == 0xF0 { return "aac" }
        if Array(bytes[4..<8]) == [0x66, 0x74, 0x79, 0x70] { return "m4a" }
        return nil
    }

    private func runElevenLabsJob(
        endpoint: String,
        params: AudioGenerationParams,
        placeholders: [MediaAsset],
        editor: EditorViewModel,
        authorization: GenerationAuthorization,
        onComplete: (@MainActor (MediaAsset) -> Void)?,
        onFailure: (@MainActor () -> Void)?
    ) async {
        guard let apiKey = ProviderKeychain.load(.elevenlabs) else {
            return failBeforeSubmission(
                placeholders, "Add an ElevenLabs API key in Settings to generate.",
                authorization: authorization, editor: editor, onFailure: onFailure)
        }
        guard let placeholder = placeholders.first else {
            return failBeforeSubmission(
                placeholders, "No placeholder was created for the ElevenLabs request.",
                authorization: authorization, editor: editor, onFailure: onFailure)
        }
        let directTextToSpeech = ElevenLabsDirectCatalog.isTextToSpeechModel(endpoint)
        guard ElevenLabsClient.directFalEndpointIDs.contains(endpoint) || directTextToSpeech else {
            return failBeforeSubmission(
                placeholders, "Unsupported ElevenLabs model: \(endpoint)",
                authorization: authorization, editor: editor, onFailure: onFailure)
        }
        var delivered: ElevenLabsClient.Audio?
        let submissionState = MCPSubmissionDispatchState()
        do {
            let client = ElevenLabsClient(apiKey: apiKey)
            let audio = try await bookingSend(submissionState, authorization: authorization, editor: editor) { () async throws -> ElevenLabsClient.Audio in
                switch endpoint {
                case _ where directTextToSpeech:
                    return try await client.textToSpeech(
                        text: params.prompt, voiceName: params.voice ?? "Rachel", modelID: endpoint,
                        stability: params.voiceStability)
                case "fal-ai/elevenlabs/tts/multilingual-v2":
                    return try await client.textToSpeech(
                        text: params.prompt, voiceName: params.voice ?? "Rachel", stability: params.voiceStability)
                case "fal-ai/elevenlabs/sound-effects":
                    return try await client.soundEffect(
                        text: params.prompt, durationSeconds: params.durationSeconds.map(Double.init))
                case "fal-ai/elevenlabs/music":
                    return try await client.music(
                        prompt: params.prompt,
                        lengthMs: (params.durationSeconds ?? 90) * 1000,
                        forceInstrumental: params.instrumental)
                default:
                    throw ProviderRunEndedError(message: "Unsupported ElevenLabs model: \(endpoint)")
                }
            }
            delivered = audio
            try authorization.projectMutationScope?.requireCurrent(editor: editor)
            try Self.writeInlineAudioOutput(audio.data, to: placeholder.url, preservingExisting: authorization.batchItem != nil)
            placeholder.generationStatus = .none
            editor.importMediaAsset(placeholder, skipAppend: true)
            editor.appendGenerationLog(for: placeholder)
            await editor.finalizeImportedAsset(placeholder)
            try GenerationBatchExecutionLifetime.requireActive()
            try authorization.projectMutationScope?.requireCurrent(editor: editor)
            try await GenerationOutputReceipt.record(asset: placeholder, editor: editor)
            if let batchItem = authorization.batchItem {
                try await GenerationBatchOutput.record(asset: placeholder, authorization: batchItem, editor: editor)
            }
            try GenerationBatchExecutionLifetime.requireActive()
            try authorization.projectMutationScope?.requireCurrent(editor: editor)
            onComplete?(placeholder)
            AppNotifications.generationComplete(
                assetId: placeholder.id,
                projectURL: editor.projectURL,
                assetName: placeholder.name,
                assetType: placeholder.type,
                count: 1
            )
            markFinished(authorization: authorization, providerCost: audio.cost, editor: editor)
        } catch {
            guard submissionState.didDispatch else {
                return failBeforeSubmission(placeholders, error.localizedDescription,
                    authorization: authorization, editor: editor, onFailure: onFailure)
            }
            var outcome: any Error = error
            if let delivered {
                outcome = ProviderRunEndedError(message: error.localizedDescription, cost: delivered.cost)
            }
            failSubmittedJob(placeholders, error.localizedDescription, after: outcome, authorization: authorization, editor: editor, onFailure: onFailure)
        }
    }

    static func writeInlineAudioOutput(_ bytes: Data, to destination: URL, preservingExisting: Bool) throws {
        try Task.checkCancellation()
        try GenerationBatchExecutionLifetime.requireActive()
        if preservingExisting, FileManager.default.fileExists(atPath: destination.path)
            || (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) != nil {
            throw GenerationRequestError.storage("An unverified batch output already occupies this destination. Preserve it for reconciliation.")
        }
        try bytes.write(to: destination, options: preservingExisting ? .withoutOverwriting : .atomic)
    }

    private func runMarbleJob(
        model: MarbleModel,
        prompt: String,
        referencePath: String?,
        name: String,
        placeholders: [MediaAsset],
        editor: EditorViewModel,
        authorization: GenerationAuthorization,
        onComplete: (@MainActor (MediaAsset) -> Void)?,
        onFailure: (@MainActor () -> Void)?
    ) async {
        guard let apiKey = ProviderKeychain.load(.marble) else {
            return failBeforeSubmission(
                placeholders, "Add a Marble (World Labs) API key in Settings to generate.",
                authorization: authorization, editor: editor, onFailure: onFailure)
        }
        guard let referencePath, let referenceURL = Self.localFileURL(referencePath) else {
            return failBeforeSubmission(
                placeholders, "Marble requires a reference image.",
                authorization: authorization, editor: editor, onFailure: onFailure)
        }

        var operationId: String?
        do {
            let displayName = String(name.prefix(60))
            let body = try MarbleInputBuilder.body(
                prompt: prompt, displayName: displayName, model: model.model, referenceImageURL: referenceURL
            )
            let client = MarbleClient(apiKey: apiKey)
            let submittedId = try await client.submit(body: body)
            operationId = submittedId
            markSubmitted(
                authorization: authorization,
                providerRequestId: submittedId,
                resumable: true,
                editor: editor
            )
            let outputData = try await client.result(operationId: submittedId)
            let urls = MarbleOutput.urls(from: outputData)
            let reportedCost = ProviderReportedCost.marble(operation: outputData)
            guard !urls.isEmpty else {
                throw ProviderRunEndedError(message: "Marble returned no panorama", cost: reportedCost)
            }
            let job = BackendGenerationJob(
                _id: submittedId,
                status: .succeeded,
                resultUrls: urls,
                errorMessage: nil,
                costCredits: nil,
                completedAt: nil
            )
            await finalizeSuccess(
                job: job,
                placeholders: placeholders,
                editor: editor,
                mutationScope: authorization.projectMutationScope,
                batchItem: authorization.batchItem,
                onComplete: onComplete,
                onFailure: onFailure
            )
            markFinished(authorization: authorization, providerCost: reportedCost, editor: editor)
        } catch let error as MarbleClient.SubmissionOutcomeUnknownError {
            markSubmitted(authorization: authorization, providerRequestId: error.ledgerRequestID, editor: editor)
            failSubmittedJob(placeholders, error.localizedDescription, after: error, authorization: authorization, editor: editor, onFailure: onFailure)
        } catch let error as MarbleClient.SubmissionAcknowledgedError {
            markSubmitted(authorization: authorization, providerRequestId: error.ledgerRequestID, editor: editor)
            failSubmittedJob(placeholders, error.localizedDescription, after: error, authorization: authorization, editor: editor, onFailure: onFailure)
        } catch {
            if operationId == nil {
                failBeforeSubmission(
                    placeholders, error.localizedDescription,
                    authorization: authorization, editor: editor, onFailure: onFailure)
            } else {
                failSubmittedJob(placeholders, error.localizedDescription, after: error, authorization: authorization, editor: editor, onFailure: onFailure)
            }
        }
    }

    private static func localFileURL(_ path: String) -> URL? {
        if let url = URL(string: path), url.isFileURL { return url }
        return URL(fileURLWithPath: path)
    }

    /// Before the first result is saved: a job with a failed download is settled later, maybe in another session.
    private func recordUndelivered(resultCount: Int, placeholders: [MediaAsset], completedAssetIDs: Set<String>,
                                   batchItem: GenerationBatchAuthorization?, editor: EditorViewModel) {
        guard let batchItem else { return }
        let missing = placeholders.dropFirst(resultCount).map(\.id).filter { !completedAssetIDs.contains($0) }
        do { try batchItem.recordUndelivered(missing, editor: editor) } catch {
            Log.generation.error("undelivered results not recorded batch=\(batchItem.batchID): \(Log.detail(error))")
        }
    }

    private func markUndelivered(_ placeholder: MediaAsset) {
        placeholder.generationStatus = .failed(String(localized: "The provider delivered fewer results than ordered."))
    }

    /// Before the first download starts, so that no delivered result depends on this session.
    private func keepAddresses(_ addresses: [String?], placeholders: [MediaAsset], completedAssetIDs: Set<String>, editor: EditorViewModel) {
        for (placeholder, address) in zip(placeholders, addresses) where !completedAssetIDs.contains(placeholder.id) {
            guard let url = address.flatMap(URL.init(string:)), editor.mediaAssets.contains(where: { $0.id == placeholder.id }) else { continue }
            GenerationPendingDownload.keep(placeholder, at: url, editor: editor)
        }
    }

    private func finalizeSuccess(
        job: BackendGenerationJob,
        placeholders: [MediaAsset],
        editor: EditorViewModel,
        mutationScope: GenerationProjectMutationScope?,
        batchItem: GenerationBatchAuthorization?,
        completedAssetIDs: Set<String> = [],
        onComplete: (@MainActor (MediaAsset) -> Void)?,
        onFailure: (@MainActor () -> Void)?
    ) async {
        guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return }
        let urlStrings = job.resultUrls ?? []
        guard !urlStrings.isEmpty else {
            Log.generation.error("backend job succeeded with no resultUrls")
            for placeholder in placeholders where !completedAssetIDs.contains(placeholder.id) {
                placeholder.generationStatus = .failed("No URL in response")
            }
            onFailure?()
            return
        }
        if urlStrings.count < placeholders.count {
            Log.generation.notice("backend returned \(urlStrings.count) URL(s) for \(placeholders.count) placeholder(s); marking extras as failed")
        }
        keepAddresses(urlStrings, placeholders: placeholders, completedAssetIDs: completedAssetIDs, editor: editor)
        recordUndelivered(resultCount: urlStrings.count, placeholders: placeholders, completedAssetIDs: completedAssetIDs,
            batchItem: batchItem, editor: editor)

        var finalized: [MediaAsset] = []
        for (i, placeholder) in placeholders.enumerated() {
            if completedAssetIDs.contains(placeholder.id) { continue }
            guard i < urlStrings.count else {
                markUndelivered(placeholder)
                continue
            }
            guard let remote = URL(string: urlStrings[i]) else {
                placeholder.generationStatus = .failed("No URL for placeholder")
                continue
            }
            guard isAwaited(placeholder, editor: editor, mutationScope: mutationScope) else { continue }
            if await downloadAndFinalize(
                asset: placeholder,
                remoteURL: remote,
                editor: editor,
                mutationScope: mutationScope,
                batchItem: batchItem
            ) {
                onComplete?(placeholder)
                finalized.append(placeholder)
            }
        }

        if let first = finalized.first {
            AppNotifications.generationComplete(
                assetId: first.id,
                projectURL: editor.projectURL,
                assetName: first.name,
                assetType: first.type,
                count: finalized.count
            )
        } else {
            onFailure?()
        }
    }

}
