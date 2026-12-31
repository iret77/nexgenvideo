import Foundation
import NexGenEngine

struct GenerationBatch: Codable, Sendable, Equatable, Identifiable {
    struct Item: Codable, Sendable, Equatable, Identifiable {
        let id: String
        let purpose: String
        let package: GenerationPackageV1
        var sheetSubject: GenerationSheetSubject? = nil
        /// Short result name for a request without a sheet subject or shot.
        var title: String? = nil

        static let titleMaxLength = 32

        /// Made for a planned shot or one of its Storyboard moments.
        var isShotBound: Bool {
            package.payload.binding.shotId != "none" || package.payload.generationInput.storyboardCompileReceipt != nil
        }
        var needsTitle: Bool { title == nil && sheetSubject == nil && !isShotBound }

        var refusalScope: ProviderRefusalScope { package.refusalScope(sheetSubject: sheetSubject) }
    }
    struct Payload: Codable, Sendable, Equatable {
        let nonce: UUID
        let projectKey: String
        let phase: String?
        let items: [Item]
        let requestSHA256: String?

        init(nonce: UUID, projectKey: String, phase: String?, items: [Item], requestSHA256: String? = nil) {
            self.nonce = nonce; self.projectKey = projectKey; self.phase = phase; self.items = items
            self.requestSHA256 = requestSHA256
        }
    }
    let schema: String
    let id: String
    let payload: Payload

    init(payload: Payload) throws {
        guard !payload.projectKey.isEmpty, payload.projectKey != "none", !payload.items.isEmpty,
              Set(payload.items.map(\.id)).count == payload.items.count else {
            throw GenerationRequestError.gate("A generation batch needs a project and distinct items.")
        }
        for item in payload.items {
            try item.package.validate()
            guard UUID(uuidString: item.id) != nil,
                  !item.purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  item.package.payload.binding.projectKey == payload.projectKey else {
                throw GenerationRequestError.gate("Every batch item must describe a prepared request in the same project.")
            }
        }
        schema = "generation-batch/v1"
        id = FileDigest.sha256(of: try GenerationPackageV1.canonicalData(payload))
        self.payload = payload
    }

    func validate() throws {
        guard try self == Self(payload: payload) else { throw GenerationRequestError.gate("The generation batch changed after preparation.") }
    }

    var totalEUR: Double? {
        let amounts = payload.items.compactMap { $0.package.payload.estimate?.eurAmount }
        guard amounts.count == payload.items.count else { return nil }
        let total = amounts.reduce(0, +)
        return total.isFinite ? total : nil
    }

    func removing(itemIDs: Set<String>) throws -> Self {
        try validate()
        guard itemIDs.isSubset(of: Set(payload.items.map(\.id))) else {
            throw GenerationRequestError.gate("The removed item is not part of this batch.")
        }
        return try Self(payload: .init(nonce: payload.nonce, projectKey: payload.projectKey,
            phase: payload.phase, items: payload.items.filter { !itemIDs.contains($0.id) }, requestSHA256: payload.requestSHA256))
    }

    func replacingPackage(itemID: String, with package: GenerationPackageV1) throws -> Self {
        try validate()
        guard let index = payload.items.firstIndex(where: { $0.id == itemID }) else {
            throw GenerationRequestError.gate("The repriced item is not part of this batch.")
        }
        var items = payload.items
        items[index] = .init(id: items[index].id, purpose: items[index].purpose, package: package,
            sheetSubject: items[index].sheetSubject, title: items[index].title)
        return try Self(payload: .init(
            nonce: payload.nonce,
            projectKey: payload.projectKey,
            phase: payload.phase,
            items: items,
            requestSHA256: payload.requestSHA256
        ))
    }
}

/// The Production phase whose page shows a generation's results: Storyboard sketches are requested in Shot List but land on the Storyboard.
enum GenerationResultSurface {
    static func phase(requestPhase: String?, storyboardSketch: Bool) -> String? {
        storyboardSketch ? "storyboard" : requestPhase
    }
}

extension GenerationBatch {
    var resultSurfacePhase: String? {
        GenerationResultSurface.phase(requestPhase: payload.phase,
            storyboardSketch: payload.items.allSatisfy { $0.package.payload.generationInput.storyboardCompileReceipt != nil })
    }

    /// The refused item that keeps `itemID` from being sent; unrelated items continue.
    func refusedItem(holding itemID: String, journal: GenerationBatchJournal) -> Item? {
        guard let item = payload.items.first(where: { $0.id == itemID }) else { return nil }
        let refused = Set(journal.executions.filter { $0.refusal == .refused }.map(\.itemID))
        return payload.items.first { refused.contains($0.id) && $0.refusalScope.shares(with: item.refusalScope) }
    }
}

enum GenerationBatchApproval: Sendable, Equatable {
    case verifiedPrices
    case acceptUnknownPrices
}

struct GenerationBatchJournal: Codable, Sendable, Equatable {
    enum State: String, Codable, Sendable {
        case queued, submitting, running, complete, failed, canceled, blocked
    }
    /// `refused`: the provider's content check declined the item; it stays blocked while other jobs of the request may still run. `held`: never sent because of such a refusal.
    enum Refusal: String, Codable, Sendable { case refused, held }
    struct Execution: Codable, Sendable, Equatable {
        let itemID: String
        var state: State
        var transactionID: String?
        var providerRequestID: String?
        var providerRequestResumable: Bool
        var placeholders: [MediaManifestEntry]
        var outputAssetIDs: [String]
        var detail: String?
        /// Ordered results the provider did not deliver with its finished job. Missing in older journals.
        var undeliveredAssetIDs: [String]? = nil

        /// Results a finished job was ordered for and did not deliver.
        var undeliveredCount: Int { state == .complete ? placeholders.count - outputAssetIDs.count : 0 }
        /// Written only in 3.8.2 projects; absent from the bytes otherwise.
        var refusal: Refusal? = nil
        /// When a `refused` item was closed. Missing in older journals.
        var refusedAt: Date? = nil
        /// Every job of a request that started several; `providerRequestID` names the first. Missing otherwise and in older journals.
        var providerJobIDs: [String]? = nil
    }
    let batchID: String
    let authorityID: String?
    let approvedAt: Date
    /// True when a phase approval released this batch without its own card. Missing otherwise and in older journals.
    let startedAutomatically: Bool?
    let pricingOverrideItemIDs: [String]?
    private(set) var revision: Int
    private(set) var executions: [Execution]

    private static let refusalMarker = Data(#""refusal":"refused""#.utf8)

    private struct RefusalScan: Decodable {
        struct Item: Decodable { let itemID: String; let refusal: Refusal? }
        let executions: [Item]
    }
    private struct RecordScan: Decodable { let journal: RefusalScan }

    /// Whether canonical bytes can hold a refused item; nil when damaged bytes cannot tell.
    static func mentionsRefusal(_ bytes: Data, inRecord: Bool = false) -> Bool? {
        if bytes.range(of: refusalMarker) != nil { return true }
        let decoder = JSONDecoder()
        let scan = inRecord ? (try? decoder.decode(RecordScan.self, from: bytes))?.journal : try? decoder.decode(RefusalScan.self, from: bytes)
        return scan.map { $0.executions.contains { $0.refusal == .refused } }
    }

    init(approving batch: GenerationBatch, authorityID: String,
         approval: GenerationBatchApproval = .verifiedPrices, at date: Date = Date(), automatically: Bool = false) throws {
        try batch.validate()
        let unpriced = batch.payload.items.filter { $0.package.payload.estimate == nil }.map(\.id).sorted()
        guard !authorityID.isEmpty,
              batch.totalEUR != nil || (approval == .acceptUnknownPrices && !unpriced.isEmpty) else {
            throw GenerationRequestError.gate("Review the estimates or explicitly approve the exact batch without an estimate.")
        }
        batchID = batch.id
        self.authorityID = authorityID
        approvedAt = date
        startedAutomatically = automatically ? true : nil
        pricingOverrideItemIDs = approval == .acceptUnknownPrices && !unpriced.isEmpty ? unpriced : nil
        revision = 0
        executions = batch.payload.items.map {
            Execution(itemID: $0.id, state: .queued, transactionID: nil, providerRequestID: nil,
                providerRequestResumable: false, placeholders: [], outputAssetIDs: [], detail: nil)
        }
    }

    func validate(batch: GenerationBatch) throws {
        try batch.validate()
        let unpriced = batch.payload.items.filter { $0.package.payload.estimate == nil }.map(\.id).sorted()
        guard (pricingOverrideItemIDs == nil && batch.totalEUR != nil)
                || (!unpriced.isEmpty && pricingOverrideItemIDs == unpriced) else {
            throw GenerationRequestError.gate("Unknown prices require explicit approval for these exact batch items.")
        }
        guard batchID == batch.id, authorityID?.isEmpty != true, revision >= 0,
              approvedAt.timeIntervalSince1970.isFinite,
              executions.map(\.itemID) == batch.payload.items.map(\.id),
              Set(executions.compactMap(\.transactionID)).count == executions.compactMap(\.transactionID).count else {
            throw GenerationRequestError.gate("The batch execution journal does not match its approved manifest.")
        }
        for execution in executions {
            let item = batch.payload.items.first { $0.id == execution.itemID }!
            if let transaction = execution.transactionID, transaction.isEmpty { throw invalidState() }
            if let request = execution.providerRequestID, request.isEmpty { throw invalidState() }
            guard !execution.providerRequestResumable || execution.providerRequestID != nil else { throw invalidState() }
            if let transaction = execution.transactionID {
                guard execution.placeholders.count == item.package.payload.outputCount,
                      Set(execution.placeholders.map(\.id)).count == execution.placeholders.count else { throw invalidState() }
                for placeholder in execution.placeholders {
                    guard placeholder.generationInput?.spendTransactionId == transaction,
                          placeholder.generationInput?.generationPackageID == item.package.id,
                          placeholder.generationInput.map(GenerationPackageV1.normalized) == item.package.payload.generationInput,
                          placeholder.type.rawValue == item.package.payload.modality,
                          placeholder.duration.isFinite, placeholder.duration > 0,
                          case .project(let path) = placeholder.source,
                          path.hasPrefix(Project.mediaDirectoryName + "/"),
                          path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
                        throw invalidState()
                    }
                }
            } else if !execution.placeholders.isEmpty { throw invalidState() }
            guard Set(execution.outputAssetIDs).count == execution.outputAssetIDs.count,
                  execution.outputAssetIDs.allSatisfy({ !$0.isEmpty }),
                  Set(execution.undeliveredAssetIDs ?? []).isSubset(of: execution.placeholders.map(\.id)) else { throw invalidState() }
            switch execution.refusal {
            case .refused?: guard [.failed, .blocked].contains(execution.state), execution.transactionID != nil else { throw invalidState() }
            case .held?: guard execution.state == .blocked, execution.transactionID == nil else { throw invalidState() }
            case nil: break
            }
            if let jobs = execution.providerJobIDs {
                guard jobs.count > 1, Set(jobs).count == jobs.count, !jobs.contains(""),
                      let request = execution.providerRequestID, jobs.contains(request) else { throw invalidState() }
            }
            if let refusedAt = execution.refusedAt {
                guard execution.refusal == .refused, refusedAt.timeIntervalSince1970.isFinite else { throw invalidState() }
            }
            switch execution.state {
            case .queued, .canceled:
                guard execution.transactionID == nil, execution.providerRequestID == nil,
                      execution.outputAssetIDs.isEmpty else { throw invalidState() }
            case .submitting:
                guard execution.transactionID != nil, execution.providerRequestID == nil,
                      execution.outputAssetIDs.isEmpty else { throw invalidState() }
            case .running:
                guard execution.transactionID != nil, execution.providerRequestID != nil,
                      execution.outputAssetIDs.isEmpty else { throw invalidState() }
            case .complete:
                guard execution.transactionID != nil, execution.providerRequestID != nil,
                      !execution.outputAssetIDs.isEmpty,
                      Set(execution.outputAssetIDs).isSubset(of: execution.placeholders.map(\.id)),
                      execution.undeliveredCount == 0 || execution.detail?.isEmpty == false else { throw invalidState() }
            case .failed, .blocked:
                guard execution.detail?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                      execution.providerRequestID == nil || execution.transactionID != nil,
                      execution.outputAssetIDs.isEmpty else { throw invalidState() }
            }
        }
    }

    mutating func beginSubmission(itemID: String, packageID: String, transactionID: String,
                                  placeholders: [MediaManifestEntry], batch: GenerationBatch) throws {
        try validate(batch: batch)
        let index = try index(of: itemID)
        guard executions[index].state == .queued,
              batch.payload.items[index].package.id == packageID, !transactionID.isEmpty,
              !executions.contains(where: { $0.transactionID == transactionID }),
              placeholders.count == batch.payload.items[index].package.payload.outputCount else {
            throw GenerationRequestError.gate("This batch item cannot consume another provider submission.")
        }
        var updated = self
        updated.executions[index].state = .submitting
        updated.executions[index].transactionID = transactionID
        updated.executions[index].placeholders = placeholders
        updated.revision += 1
        try updated.validate(batch: batch)
        self = updated
    }

    mutating func recordProviderRequest(itemID: String, transactionID: String, requestID: String, resumable: Bool = false,
                                        jobIDs: [String] = []) throws {
        let index = try index(of: itemID)
        let existing = executions[index]
        guard existing.transactionID == transactionID, !requestID.isEmpty else { throw invalidState() }
        if existing.providerRequestID == requestID, existing.providerRequestResumable == resumable { return }
        guard existing.state == .submitting, existing.providerRequestID == nil else { throw invalidState() }
        executions[index].providerRequestID = requestID
        executions[index].providerRequestResumable = resumable
        executions[index].providerJobIDs = jobIDs.count > 1 ? jobIDs : nil
        executions[index].state = .running
        revision += 1
    }

    mutating func recordUndelivered(itemID: String, assetIDs: [String]) throws {
        let index = try index(of: itemID)
        guard (executions[index].undeliveredAssetIDs ?? []) != assetIDs else { return }
        guard [.submitting, .running, .blocked].contains(executions[index].state),
              Set(assetIDs).isSubset(of: executions[index].placeholders.map(\.id)) else { throw invalidState() }
        executions[index].undeliveredAssetIDs = assetIDs.isEmpty ? nil : assetIDs
        revision += 1
    }

    /// Closes the job with the results it delivered; fewer than ordered are named in its detail.
    mutating func finish(itemID: String, outputAssetIDs: [String], batch: GenerationBatch) throws {
        try validate(batch: batch)
        let index = try index(of: itemID)
        if executions[index].state == .complete, executions[index].outputAssetIDs == outputAssetIDs { return }
        guard [.running, .blocked].contains(executions[index].state),
              executions[index].transactionID != nil, executions[index].providerRequestID != nil,
              !outputAssetIDs.isEmpty, Set(outputAssetIDs).count == outputAssetIDs.count,
              Set(outputAssetIDs).isSubset(of: executions[index].placeholders.map(\.id)) else { throw invalidState() }
        executions[index].state = .complete
        executions[index].outputAssetIDs = outputAssetIDs
        let ordered = executions[index].placeholders.count
        executions[index].detail = outputAssetIDs.count == ordered ? nil
            : "The provider delivered \(outputAssetIDs.count) of \(ordered) results. The others failed."
        revision += 1
    }

    mutating func resumeRecordedJob(itemID: String) throws {
        let index = try index(of: itemID)
        guard executions[index].providerRequestResumable, executions[index].providerRequestID != nil,
              executions[index].transactionID != nil, [.running, .blocked].contains(executions[index].state) else {
            throw invalidState()
        }
        guard executions[index].state != .running else { return }
        executions[index].state = .running
        executions[index].detail = nil
        revision += 1
    }

    mutating func stop(itemID: String, state: State, detail: String, refusal: Refusal? = nil, at date: Date = Date()) throws {
        let index = try index(of: itemID)
        guard state == .failed || state == .blocked,
              [.queued, .submitting, .running].contains(executions[index].state),
              !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw invalidState() }
        executions[index].state = state
        executions[index].detail = detail
        executions[index].refusal = refusal
        executions[index].refusedAt = refusal == .refused ? date : nil
        revision += 1
    }

    mutating func cancelRemaining() {
        for index in executions.indices where executions[index].state == .queued {
            executions[index].state = .canceled
            revision += 1
        }
    }

    private func index(of itemID: String) throws -> Int {
        guard let index = executions.firstIndex(where: { $0.itemID == itemID }) else { throw invalidState() }
        return index
    }

    private func invalidState() -> GenerationRequestError {
        .gate("The generation batch has an invalid execution transition. Restore or reconcile the recorded job before proceeding.")
    }
}
