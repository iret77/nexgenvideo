import Foundation
import NexGenEngine

/// What a refusal binds: its planned shot, its ordered sheet and the identical provider request.
struct ProviderRefusalScope: Sendable, Equatable {
    let shotID: String?
    let sheetSubject: GenerationSheetSubject?
    let requestSHA256: String?

    /// Nothing says what was refused, so no later request can be told apart from it.
    var isUnattributed: Bool { (shotID == nil || shotID == "none") && sheetSubject == nil && requestSHA256 == nil }

    func shares(with other: Self) -> Bool {
        if let shotID, shotID != "none", shotID == other.shotID { return true }
        if let requestSHA256, requestSHA256 == other.requestSHA256 { return true }
        guard let sheetSubject, let subject = other.sheetSubject else { return false }
        return sheetSubject.kind == subject.kind && sheetSubject.name == subject.name
    }
}

extension GenerationPackageV1 {
    /// The provider request alone; a new price or destination keeps it, unlike the package ID.
    var requestSHA256: String {
        let target = payload.target
        return FileDigest.sha256(of: Data([target.provider.rawValue, target.transport.rawValue, target.endpoint, target.modelId,
            payload.operation, payload.requestParametersJSON].joined(separator: "\n").utf8))
    }

    func refusalScope(sheetSubject: GenerationSheetSubject? = nil) -> ProviderRefusalScope {
        ProviderRefusalScope(shotID: payload.binding.shotId, sheetSubject: sheetSubject, requestSHA256: requestSHA256)
    }
}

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
    let refusedAt: Date
    let shotID: String?
    let asset: String?
    /// Set only for a sheet ordered in a batch.
    let sheetSubject: GenerationSheetSubject?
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
    let requestSHA256: String?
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
         input: GenerationInput?, asset: String?, sheetSubject: GenerationSheetSubject? = nil, requestID: String?, transactionID: String?, spendEventID: String?,
         at date: Date = Date()) {
        let payload = package?.payload
        let sent = payload?.generationInput ?? input
        schema = "provider-refusal/v1"
        id = UUID().uuidString
        refusedAt = date
        shotID = payload?.binding.shotId ?? sent?.promptShotId
        self.asset = asset
        self.sheetSubject = sheetSubject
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
        requestSHA256 = package?.requestSHA256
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
            ("generationPackageID", generationPackageID == nil), ("requestSHA256", requestSHA256 == nil),
            ("requestID", requestID == nil), ("stage", stage == nil),
            ("message", message == nil), ("transactionID", transactionID == nil), ("spendEventID", spendEventID == nil),
        ]
        unknown = missing.filter { $0.1 }.map { $0.0 }
    }

    var scope: ProviderRefusalScope {
        ProviderRefusalScope(shotID: shotID, sheetSubject: sheetSubject, requestSHA256: requestSHA256)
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
            "refused_at": refusedAt.formatted(.iso8601), "shot_id": shotID ?? absent, "asset": asset ?? absent,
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

    /// A refusal that binds later requests, from the project's record or from the journal of the batch it ended.
    struct Binding: Sendable, Equatable {
        let scope: ProviderRefusalScope
        let refusedAt: Date
        let asset: String?
        let transactionID: String?

        fileprivate func holds(_ scope: ProviderRefusalScope, approvedAt: Date?) -> Bool {
            guard let approvedAt else { return self.scope.isUnattributed || self.scope.shares(with: scope) }
            return refusedAt >= approvedAt && self.scope.shares(with: scope)
        }

        fileprivate func holdsAutomaticStart(of scope: ProviderRefusalScope, approvedAt: Date?) -> Bool {
            holds(scope, approvedAt: approvedAt)
                || ((self.scope.isUnattributed || scope.isUnattributed) && approvedAt.map { refusedAt >= $0 } ?? true)
        }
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

    /// The refusal an approval does not cover yet, since only a later approval decides about it; nil before 3.8.2.
    static func refusal(binding scope: ProviderRefusalScope, approvedAt: Date?, home: URL) throws -> Binding? {
        try bindingRefusals(home: home)?.refusals.last { $0.holds(scope, approvedAt: approvedAt) }
    }

    /// Whether requests may start without a card. An unreadable record or row asks the user.
    static func permitsAutomaticStart(of scopes: [ProviderRefusalScope], approvedAt: Date?, home: URL?) -> Bool {
        guard let home else { return true }
        do {
            guard let binding = try bindingRefusals(home: home) else { return true }
            return binding.unreadableRows == 0 && scopes.allSatisfy { scope in
                !binding.refusals.contains { $0.holdsAutomaticStart(of: scope, approvedAt: approvedAt) }
            }
        } catch { return false }
    }

    /// Why a released request stays unsent. One that started without a card stops for every refusal that would have asked the user.
    static func holdReason(for scope: ProviderRefusalScope, approvedAt: Date?, isAutomatic: Bool, home: URL) throws -> String? {
        guard let binding = try bindingRefusals(home: home) else { return nil }
        if let refusal = binding.refusals.last(where: { $0.holds(scope, approvedAt: approvedAt) && !$0.scope.isUnattributed }) {
            return holdReason(refusal.asset)
        }
        guard isAutomatic || approvedAt == nil,
              binding.unreadableRows > 0 || binding.refusals.contains(where: { $0.holdsAutomaticStart(of: scope, approvedAt: approvedAt) })
        else { return nil }
        return "Not sent. The provider's content check refused a request in this project that cannot be matched to a shot or asset. "
            + "Prepare this request again, so the director can review and approve it."
    }

    /// A batch journal also counts, since a refusal is told to the user even when this record could not be written.
    private static func bindingRefusals(home: URL) throws -> (refusals: [Binding], unreadableRows: Int)? {
        guard let dataRoot = DataRootResolver.dataRoot(of: home),
              try ProductionKnowledgePinStoreV1.load(dataRoot: dataRoot)?.revision.appliesEvidenceDoctrine == true else { return nil }
        let contents = try load(dataRoot: dataRoot)
        let recorded = Set(contents.records.compactMap(\.transactionID))
        let journals = try GenerationBatchStore.refusals(home: home)
        let unrecorded = journals.refusals.filter { refusal in
            refusal.transactionID.map { !recorded.contains($0) } ?? true
        }
        return (unrecorded + contents.records.map {
            Binding(scope: $0.scope, refusedAt: $0.refusedAt, asset: $0.asset, transactionID: $0.transactionID)
        }, contents.unreadableRows + journals.unreadable)
    }

    static func holdReason(_ asset: String?) -> String {
        "Not sent. The provider's content check refused “\(asset ?? "an earlier request")”, which belongs to the same shot or asset. "
            + "Decide with the director how the staging or a reference changes, or approve another route, then prepare this request again."
    }

    /// The refusals of one shot, or of the project, for the agent. Empty before 3.8.2 and when nothing was refused.
    static func report(shotID: String? = nil, dataRoot: URL) throws -> [String: Any] {
        guard try ProductionKnowledgePinStoreV1.load(dataRoot: dataRoot)?.revision.appliesEvidenceDoctrine == true else { return [:] }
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
        // Without its placeholder, only the spend history still names the request.
        let packageID = input?.generationPackageID ?? editor.generationLog.spendEvents.last(where: {
            $0.transactionId == authorization.transactionId && $0.generationPackageID != nil
        })?.generationPackageID
        let package = authorization.generationPackage
            ?? packageID.flatMap { try? GenerationPackageV1.load(id: $0, home: home) }
        let batch = authorization.batchItem.flatMap { item in
            editor.generationBatchCoordinator.snapshots.first(where: { $0.batch.id == item.batchID })?.batch
        }
        let item = batch?.payload.items.first(where: { $0.id == authorization.batchItem?.itemID })
        let record = ProviderRefusalRecord(refusal: refusal, target: authorization.target, package: package, input: input,
            asset: item?.purpose ?? placeholders.first?.name, sheetSubject: item?.sheetSubject,
            requestID: requestID, transactionID: authorization.transactionId,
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

    /// Runs when a job starts and, through `PaidSend`, right before every send. A batch item counts from its batch's approval.
    func requireApprovalSinceRefusal(
        genInput: GenerationInput?, authorization: GenerationAuthorization, editor: EditorViewModel
    ) throws {
        guard let home = editor.workingRoot else { return }
        if let item = authorization.batchItem {
            guard let projectKey = editor.projectId else { throw GenerationRequestError.storage("The batch project is closed.") }
            let record = try GenerationExecutionAuthorityStore.live().state(projectKey: projectKey, batchID: item.batchID)
            if let reason = try GenerationBatchStore.Snapshot(record: record).refusalHold(itemID: item.itemID, home: home) {
                throw GenerationRequestError.gate(reason)
            }
            return
        }
        let scope = authorization.generationPackage?.refusalScope()
            ?? ProviderRefusalScope(shotID: genInput?.promptShotId, sheetSubject: nil, requestSHA256: nil)
        if let reason = try ProviderRefusalLog.holdReason(for: scope, approvedAt: authorization.approvedAt,
            isAutomatic: authorization.startedAutomatically, home: home) {
            throw GenerationRequestError.gate(reason)
        }
    }
}
