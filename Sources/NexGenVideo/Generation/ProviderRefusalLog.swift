import Foundation
import NexGenEngine

/// One refused attempt as the provider answered it.
struct ProviderRefusalRecord: Codable, Sendable, Equatable {
    struct Reference: Codable, Sendable, Equatable {
        let assetID: String
        let name: String?
        let role: String?
        let sha256: String
    }

    let schema: String
    let id: String
    let refusedAt: String
    let shotID: String?
    let asset: String?
    let planRevision: String?
    let provider: GenerationProvider
    let surface: ProviderTransport
    let model: String
    let endpoint: String
    let operation: String?
    let promptRevision: String?
    let promptSHA256: String?
    let references: [Reference]?
    /// Only what the request set; an endpoint default is not evidence of a setting.
    let settings: [String: String]?
    let generationPackageID: String?
    let requestID: String?
    let stage: ProviderContentRefusal.Stage?
    let code: String
    let categories: [String]
    let message: String?
    let transactionID: String?
    let spendEventID: String?
    /// The names of the fields above that neither the request nor the answer gave.
    let unknown: [String]

    init(refusal: ProviderContentRefusal, target: ResolvedGenerationTarget, package: GenerationPackageV1?,
         input: GenerationInput?, asset: String?, requestID: String?, transactionID: String?, spendEventID: String?,
         at date: Date = Date()) {
        let payload = package?.payload
        let sent = payload?.generationInput ?? input
        schema = "provider-refusal/v1"
        id = UUID().uuidString
        refusedAt = date.formatted(.iso8601)
        shotID = payload?.binding.shotId ?? sent?.promptShotId
        self.asset = asset
        planRevision = payload?.binding.shotFingerprint ?? sent?.promptShotFingerprint
        provider = target.provider
        surface = target.transport
        model = target.modelId
        endpoint = target.endpoint
        operation = payload?.operation
        promptRevision = payload?.promptRevisionID ?? sent.flatMap { try? PipelineRenderTakeStore.promptRevision($0) }
        promptSHA256 = sent.map { FileDigest.sha256(of: Data($0.prompt.utf8)) }
        let roles = payload?.referenceRoles ?? []
        references = (payload?.references ?? sent?.referenceReceipts)?.enumerated().map { index, receipt in
            Reference(assetID: receipt.assetID, name: receipt.displayName,
                      role: roles.indices.contains(index) ? roles[index] : nil, sha256: receipt.submittedSHA256)
        }
        settings = sent.map { Self.settings($0) }
        generationPackageID = package?.id ?? sent?.generationPackageID
        self.requestID = requestID
        stage = refusal.stage
        code = refusal.code
        categories = refusal.categories
        message = refusal.message
        self.transactionID = transactionID
        self.spendEventID = spendEventID
        let missing: [(String, Bool)] = [
            ("shotID", shotID == nil), ("asset", asset == nil), ("planRevision", planRevision == nil),
            ("operation", operation == nil), ("promptRevision", promptRevision == nil), ("promptSHA256", promptSHA256 == nil),
            ("references", references == nil), ("settings", settings == nil),
            ("generationPackageID", generationPackageID == nil), ("requestID", requestID == nil), ("stage", stage == nil),
            ("message", message == nil), ("transactionID", transactionID == nil), ("spendEventID", spendEventID == nil),
        ]
        unknown = missing.filter { $0.1 }.map { $0.0 }
    }

    /// What the user and the agent are told about the refused request.
    var statement: String {
        var sent = "the reviewed prompt to \(model)"
        if let references, !references.isEmpty {
            sent += references.count == 1 ? " with 1 reference" : " with \(references.count) references"
            sent += " (" + references.map { $0.name ?? $0.assetID }.joined(separator: ", ") + ")"
        }
        if let settings, !settings.isEmpty {
            sent += "; " + settings.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        }
        let reported: String
        switch stage {
        case .request?: reported = " The provider says it declined the request, not a finished output."
        case .output?: reported = " The provider says it declined the finished output, not the request."
        case nil: reported = ""
        }
        return "\(provider.displayName) refused this request in its content check.\(reported) Sent: \(sent). "
            + "The cause is not known. Nothing was sent again and no other provider was tried. "
            + "Next: change the staging or a reference with the director's approval, or approve another route separately. "
            + "Do not send the same request again."
    }

    /// The record for the agent. The provider's request ID stays in the project file.
    var agentPayload: [String: Any] {
        let absent = "unknown"
        var payload: [String: Any] = [
            "refused_at": refusedAt, "shot_id": shotID ?? absent, "asset": asset ?? absent,
            "plan_revision": planRevision ?? absent, "provider": provider.rawValue, "surface": surface.rawValue,
            "model": model, "endpoint": endpoint, "prompt_revision": promptRevision ?? absent,
            "stage": stage?.rawValue ?? absent, "code": code, "categories": categories, "message": message ?? absent,
            "references": absent, "settings": absent,
        ]
        if let references {
            payload["references"] = references.map {
                ["asset_id": $0.assetID, "name": $0.name ?? absent, "role": $0.role ?? absent, "sha256": $0.sha256]
            }
        }
        if let settings { payload["settings"] = settings }
        return payload
    }

    private static func settings(_ input: GenerationInput) -> [String: String] {
        let duration = input.videoDuration?.displayLabel ?? (input.duration > 0 ? "\(input.duration)s" : "")
        let values: [String: String] = [
            "aspect ratio": input.aspectRatio, "duration": duration, "resolution": input.resolution ?? "",
            "quality": input.quality ?? "", "audio": input.generateAudio.map { $0 ? "on" : "off" } ?? "",
            "outputs": input.numImages.map { "\($0)" } ?? "",
        ]
        return values.filter { !$0.value.isEmpty }
    }
}

/// The project's append-only record of refused attempts, one JSON line each, in the engine data root.
enum ProviderRefusalLog {
    static let filename = "provider-refusals.jsonl"
    private static let newline = UInt8(ascii: "\n")

    struct Contents: Sendable, Equatable {
        var records: [ProviderRefusalRecord] = []
        var unreadableRows = 0
    }

    static func load(dataRoot: URL) throws -> Contents {
        decode(try storedBytes(dataRoot: dataRoot))
    }

    /// False when this attempt is on record already: reading an interrupted job again is not another attempt.
    static func append(_ record: ProviderRefusalRecord, dataRoot: URL) throws -> Bool {
        var stored = try storedBytes(dataRoot: dataRoot)
        if let transaction = record.transactionID,
           decode(stored).records.contains(where: { $0.transactionID == transaction }) { return false }
        if let last = stored.last, last != newline { stored.append(newline) }
        stored.append(try GenerationPackageV1.canonicalData(record))
        stored.append(newline)
        try stored.write(to: dataRoot.appendingPathComponent(filename), options: .atomic)
        return true
    }

    /// The refusals of one shot, or of the project, for the agent. Empty before 3.8.2 and when nothing was refused.
    static func report(shotID: String? = nil, dataRoot: URL) throws -> [String: Any] {
        guard try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot).appliesEvidenceDoctrine else { return [:] }
        let contents: Contents
        do { contents = try load(dataRoot: dataRoot) }
        catch { return ["provider_refusals_error": "The project's refusal record cannot be read: \(error.localizedDescription)"] }
        var report: [String: Any] = [:]
        let records = contents.records.filter { shotID == nil || $0.shotID == shotID }
        if !records.isEmpty { report["provider_refusals"] = records.map(\.agentPayload) }
        if contents.unreadableRows > 0 { report["provider_refusals_unreadable_rows"] = contents.unreadableRows }
        return report
    }

    private static func storedBytes(dataRoot: URL) throws -> Data {
        do { return try Data(contentsOf: ProjectLocalFile.resolve(filename, dataRoot: dataRoot)) }
        catch ProjectLocalFileError.missingOrNonRegularFile(_) { return Data() }
    }

    private static func decode(_ bytes: Data) -> Contents {
        var contents = Contents()
        for line in bytes.split(separator: newline) {
            if let record = try? JSONDecoder().decode(ProviderRefusalRecord.self, from: Data(line)) {
                contents.records.append(record)
            } else {
                contents.unreadableRows += 1
            }
        }
        return contents
    }
}

extension GenerationService {
    /// Records a typed refusal once per attempt; returns its 3.8.2 wording, or nil to keep the provider's text.
    @discardableResult
    func recordContentRefusal(
        _ error: any Error,
        requestID: String?,
        placeholders: [MediaAsset],
        authorization: GenerationAuthorization,
        editor: EditorViewModel
    ) -> String? {
        guard let refusal = Self.contentRefusal(in: error),
              authorization.projectMutationScope.map({ (try? $0.requireCurrent(editor: editor)) != nil }) ?? true,
              let home = editor.workingRoot, let dataRoot = DataRootResolver.dataRoot(of: home) else { return nil }
        let input = placeholders.first?.generationInput
        let package = authorization.generationPackage
            ?? input?.generationPackageID.flatMap { try? GenerationPackageV1.load(id: $0, home: home) }
        let batch = authorization.batchItem.flatMap { item in
            editor.generationBatchCoordinator.snapshots.first(where: { $0.batch.id == item.batchID })?.batch
        }
        let purpose = batch?.payload.items.first(where: { $0.id == authorization.batchItem?.itemID })?.purpose
        let record = ProviderRefusalRecord(refusal: refusal, target: authorization.target, package: package, input: input,
            asset: purpose ?? placeholders.first?.name, requestID: requestID, transactionID: authorization.transactionId,
            spendEventID: editor.generationLog.spendEvents.last(where: { $0.transactionId == authorization.transactionId })?.id)
        do {
            guard let key = editor.openWorkingCopyKey else { throw CocoaError(.fileWriteUnknown) }
            try ProjectWorkingCopy.markDirty(key: key)
            if try ProviderRefusalLog.append(record, dataRoot: dataRoot) { editor.onPipelineChanged?() }
        } catch {
            Log.generation.error("could not record a provider refusal: \(error.localizedDescription)")
        }
        guard (try? ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot))?.appliesEvidenceDoctrine == true else { return nil }
        if authorization.batchItem != nil, let transaction = authorization.transactionId {
            refusedTransactions.insert(transaction)
        }
        return record.statement
    }
}
