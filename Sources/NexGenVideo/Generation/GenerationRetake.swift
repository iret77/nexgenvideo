import Foundation
import NexGenEngine

/// The agent's check of the previous result, carried by the request that repeats it.
struct GenerationRetake: Codable, Sendable, Equatable {
    enum Cause: String, Codable, Sendable, CaseIterable { case wording, reference, model, chance }

    static let maximumFindingLength = 300
    static let maximumChangeLength = 80
    /// The task text every "Regenerate" button gives the agent.
    static let instruction = "Check the previous result before you generate: look at it, compare it with what it should show and with the user's reason, and name one cause: wording, reference, model or chance. Pass that check as retake with the new request. "
        + "If the cause is in approved Storyboard, Shot Planning or Shot List text, do not generate: say so and offer the step back."

    let previousAssetID: String
    let previousSHA256: String
    let cause: Cause
    /// What the look at the previous result found, in one sentence.
    let finding: String
    /// What changes in this run, for the user; nil when the cause is chance.
    let change: String?
    /// The inspect_media receipt for a video the user has not reviewed; the host verified it when the request arrived.
    var observationReceiptID: String? = nil
    /// The user picked another route in the approval, so the agent's own comparison no longer describes this request.
    var routeChosenByUser: Bool? = nil

    var approvalLine: String { change ?? String(localized: "Same prompt, new attempt") }
}

/// What a generated image or video stands for in the production, read from recorded data only.
enum GenerationRetakeTarget: Sendable, Equatable {
    case moment(shotID: String, momentID: String)
    case frame(shotID: String, role: String)
    case take(shotID: String)
    case reference(kind: GenerationSheetSubject.Kind, name: String, view: String)

    /// Nil for free library media, upscales and audio.
    init?(type: ClipType, input: GenerationInput, frameRole: @autoclosure () -> String?, subject: GenerationSheetSubject?, dataRoot: URL) {
        let shotID = input.promptShotId.flatMap { ["", "none"].contains($0) ? nil : $0 }
        switch type {
        case .image:
            if let path = input.storyboardCompileReceipt {
                guard let selection = try? PipelineStoryboardSketchGeneration.recordedSelection(path: path, dataRoot: dataRoot) else { return nil }
                self = .moment(shotID: selection.shotID, momentID: selection.momentID)
            } else if let shotID {
                self = .frame(shotID: shotID, role: frameRole() ?? "start")
            } else if let subject {
                self = .reference(kind: subject.kind, name: Self.normalized(subject.name), view: Self.normalized(subject.view))
            } else { return nil }
        case .video:
            guard let shotID else { return nil }
            self = .take(shotID: shotID)
        default: return nil
        }
    }

    var label: String {
        switch self {
        case .moment(let shotID, let momentID): "the sketch of moment \(momentID) in shot \(shotID)"
        case .frame(let shotID, let role): "the \(role) frame of shot \(shotID)"
        case .take(let shotID): "the video of shot \(shotID)"
        case .reference(let kind, let name, let view): "the \(kind.rawValue) reference \(name), view \(view)"
        }
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// The recorded generation runs of the open project.
struct GenerationRunHistory: Sendable {
    struct Output: Sendable { let assetID: String; let url: URL }
    struct Run: Sendable {
        /// The batch or the single request that ordered the run; its variants are one order.
        let order: String
        let createdAt: Date
        let type: ClipType
        let input: GenerationInput
        let package: GenerationPackageV1?
        let subject: GenerationSheetSubject?
        /// The request reached the provider, whatever became of it.
        let started: Bool
        let outputs: [Output]

        func target(home: URL, dataRoot: URL) -> GenerationRetakeTarget? {
            GenerationRetakeTarget(type: type, input: input, frameRole: (package ?? input.generationPackageID.flatMap {
                try? GenerationPackageV1.load(id: $0, home: home)
            })?.payload.binding.frameRole, subject: subject, dataRoot: dataRoot)
        }
    }

    let home: URL
    let dataRoot: URL
    private let runs: [Run]

    init(home: URL, dataRoot: URL, runs: [Run]) { self.home = home; self.dataRoot = dataRoot; self.runs = runs }

    /// Nil without an open pipeline project. The results of `batchID` are variants of the same order, not earlier results.
    @MainActor
    init?(editor: EditorViewModel, excluding batchID: String? = nil) {
        guard let home = editor.workingRoot, let dataRoot = DataRootResolver.dataRoot(of: home) else { return nil }
        var items: [String: (batchID: String, item: GenerationBatch.Item, approvedAt: Date)] = [:]
        for snapshot in editor.generationBatchCoordinator.snapshots {
            for execution in snapshot.journal.executions {
                guard let transaction = execution.transactionID,
                      let item = snapshot.batch.payload.items.first(where: { $0.id == execution.itemID }) else { continue }
                items[transaction] = (snapshot.batch.id, item, snapshot.journal.approvedAt)
            }
        }
        let submitted = Set(editor.generationLog.spendEvents.filter { [.submitted, .charged, .settled].contains($0.kind) }.map { $0.transactionId })
        var runs: [Run] = []
        var seen: Set<String> = []
        for (transaction, assets) in Dictionary(grouping: editor.mediaAssets.filter { $0.isGenerated },
                                                by: { $0.generationInput?.spendTransactionId ?? $0.id }) {
            seen.insert(transaction)
            let ordered = items[transaction]
            guard let first = assets.first, let input = first.generationInput, ordered == nil || ordered?.batchID != batchID else { continue }
            let outputs = assets.filter { $0.generationStatus == .none }.map { Output(assetID: $0.id, url: $0.url) }
            runs.append(Run(order: ordered?.batchID ?? transaction, createdAt: input.createdAt ?? ordered?.approvedAt ?? .distantPast,
                type: first.type, input: input, package: ordered?.item.package, subject: ordered?.item.sheetSubject,
                started: !outputs.isEmpty || submitted.contains(transaction), outputs: outputs))
        }
        // A run whose files the library no longer holds still happened.
        for (transaction, ordered) in items where !seen.contains(transaction) && ordered.batchID != batchID && submitted.contains(transaction) {
            guard let type = ClipType(rawValue: ordered.item.package.payload.modality) else { continue }
            runs.append(Run(order: ordered.batchID, createdAt: ordered.approvedAt, type: type,
                input: ordered.item.package.payload.generationInput, package: ordered.item.package, subject: ordered.item.sheetSubject,
                started: true, outputs: []))
        }
        self.init(home: home, dataRoot: dataRoot, runs: runs)
    }

    private func runs(for target: GenerationRetakeTarget) -> [Run] {
        runs.filter { run in
            switch target {
            case .frame(let shotID, _), .take(let shotID): guard run.input.promptShotId == shotID else { return false }
            case .moment: guard run.input.storyboardCompileReceipt != nil else { return false }
            case .reference: break
            }
            return run.target(home: home, dataRoot: dataRoot) == target
        }
    }

    /// What this result stands for in the production; nil for free library media.
    func target(ofAsset id: String) -> GenerationRetakeTarget? {
        runs.first { $0.outputs.contains { $0.assetID == id } }?.target(home: home, dataRoot: dataRoot)
    }

    /// Every usable output of the newest order for this target; empty before the first result.
    func newestResults(for target: GenerationRetakeTarget) -> [(run: Run, output: Output)] {
        let finished = runs(for: target).flatMap { run in
            run.outputs.filter { FileManager.default.fileExists(atPath: $0.url.path) }.map { (run: run, output: $0) }
        }
        guard let newest = finished.max(by: { $0.run.createdAt < $1.run.createdAt }) else { return [] }
        return finished.filter { $0.run.order == newest.run.order }
    }

    /// The repeats under the plan the result with these bytes was made for.
    func startedRepeats(of target: GenerationRetakeTarget, sha256: String) -> Int {
        let made = runs(for: target).first { run in run.outputs.contains { (try? FileDigest.sha256(of: $0.url)) == sha256 } }
        return made.map { startedRepeats(of: target, plan: $0.input.promptShotFingerprint) } ?? 0
    }

    /// Provider runs started after the first result of this target under the same shot plan.
    func startedRepeats(of target: GenerationRetakeTarget, plan: String?) -> Int {
        let runs = runs(for: target).filter { $0.input.promptShotFingerprint == plan }
        guard let first = runs.filter({ !$0.outputs.isEmpty }).min(by: { $0.createdAt < $1.createdAt }) else { return 0 }
        return runs.filter { $0.started && $0.order != first.order && $0.createdAt > first.createdAt }.count
    }
}

/// The check before a repeated run. `TakeRepairPlan.requireForGeneration` is its only caller before a request is sent.
extension GenerationRetake {
    static func requireChecked(target: GenerationRetakeTarget, input: GenerationInput, history: GenerationRunHistory) throws {
        let previous = history.newestResults(for: target)
        guard !previous.isEmpty else {
            guard input.retake == nil else {
                throw refused("There is no earlier result of \(target.label), so this is not a repeat. Leave retake out.")
            }
            return
        }
        if case .take(let shotID) = target,
           try rendersApprovedDraft(input, shotID: shotID, previous: previous.map { $0.output.assetID }, dataRoot: history.dataRoot) { return }
        let results = previous.map { "\($0.output.assetID) (\(FrameInventory.relativePath(of: $0.output.url, to: history.home)))" }.joined(separator: ", ")
        guard let retake = input.retake else {
            throw refused("This repeats \(target.label). Its newest result is media \(results). " + instruction + " " + lookInstruction(target)
                + " One or two failures are chance: then keep prompt, references and model unchanged.")
        }
        guard let checked = previous.first(where: { $0.output.assetID == retake.previousAssetID }) else {
            throw refused("The check is about media \(retake.previousAssetID), but the newest result of \(target.label) is media \(results). "
                + "Check that one. " + lookInstruction(target))
        }
        guard try FileDigest.sha256(of: checked.output.url) == retake.previousSHA256 else {
            throw refused("Media \(retake.previousAssetID) changed after it was checked. Look at it again. " + lookInstruction(target))
        }
        try requireLook(retake, target: target, dataRoot: history.dataRoot)
        guard retake.routeChosenByUser != true else { return }
        let changes = TakeRepairPlan.changes(from: checked.run.input, to: input)
        let actual = [(changes.wording, "wording"), (changes.references != 0, "references"), (changes.model, "model")].filter { $0.0 }.map { $0.1 }
        let isTrue = switch retake.cause {
        case .chance: actual.isEmpty
        case .wording: changes.wording
        case .reference: changes.references != 0
        case .model: changes.model
        }
        guard isTrue else {
            let found = actual.isEmpty ? "Nothing changed" : "This request changes its " + actual.joined(separator: " and ")
            throw refused("The named cause is \(retake.cause.rawValue), but compared with media \(retake.previousAssetID) this does not fit. \(found). "
                + "Change what caused the problem, or name chance and send the same prompt, references and model again.")
        }
    }

    /// Whether an approval that covers a whole phase or an amount is not enough: the user decides about each of these requests.
    /// Two repeats of a frame with an open finding may start on their own.
    @MainActor
    static func needUserDecision(_ packages: [GenerationPackageV1], editor: EditorViewModel) async -> Bool {
        guard let history = GenerationRunHistory(editor: editor) else { return false }
        return await Task.detached(priority: .utility) { needUserDecision(packages, history: history) }.value
    }

    static func needUserDecision(_ packages: [GenerationPackageV1], history: GenerationRunHistory) -> Bool {
        var planned: [GenerationRetakeTarget] = []
        for package in packages {
            guard let type = ClipType(rawValue: package.payload.modality),
                  let target = GenerationRetakeTarget(type: type, input: package.payload.generationInput,
                    frameRole: package.payload.binding.frameRole, subject: nil, dataRoot: history.dataRoot),
                  case .frame(let shotID, let role) = target, !history.newestResults(for: target).isEmpty else { continue }
            guard var audit = try? loadFrameAudit(dataRoot: history.dataRoot, shotId: shotID, role: role) else { return true }
            audit.autoRerenderAttempt = history.startedRepeats(of: target, plan: package.payload.generationInput.promptShotFingerprint)
                + planned.filter { $0 == target }.count
            guard audit.needsRerender, !isAccepted(shotID: shotID, role: role, dataRoot: history.dataRoot) else { return true }
            planned.append(target)
        }
        return false
    }

    /// The user chose the active candidate of this frame.
    private static func isAccepted(shotID: String, role: String, dataRoot: URL) -> Bool {
        guard let project = try? ProductionPlanningLineageV2.projection(dataRoot: dataRoot).header.projectID else { return false }
        guard let index = try? PipelineProductionFrameCandidates.load(shotID: shotID, role: role, project: project, dataRoot: dataRoot) else { return true }
        return index.active != nil && index.decisions.last?.candidateID == index.active
    }

    private static func requireLook(_ retake: GenerationRetake, target: GenerationRetakeTarget, dataRoot: URL) throws {
        let unseen = "The look at media \(retake.previousAssetID) is not recorded. " + lookInstruction(target)
        switch target {
        case .moment, .reference:
            guard try ImageVerdictDocument.load(dataRoot: dataRoot).verdicts.contains(where: { $0.sha256 == retake.previousSHA256 }) else {
                throw refused(unseen)
            }
        case .frame(let shotID, let role):
            guard try loadFrameAudit(dataRoot: dataRoot, shotId: shotID, role: role)?.renderSha256 == retake.previousSHA256 else {
                throw refused(unseen)
            }
        case .take(let shotID):
            let take = try takes(shotID: shotID, dataRoot: dataRoot).first {
                $0.generationEventID == retake.previousAssetID && $0.output.sha256 == retake.previousSHA256
            }
            guard let review = try take.flatMap({ try TakeReview.load(take: $0, dataRoot: dataRoot) }) else {
                guard retake.observationReceiptID != nil else { throw refused(unseen) }
                return
            }
            let rejected = review.findings.filter { $0.verdict == .rejected }.map(\.observation)
            guard rejected.isEmpty || rejected.contains(where: { retake.finding.localizedCaseInsensitiveContains($0) }) else {
                throw refused("The user reviewed media \(retake.previousAssetID) and rejected it: \(rejected.joined(separator: "; ")). "
                    + "Quote that finding word for word in retake.finding.")
            }
        }
    }

    private static func lookInstruction(_ target: GenerationRetakeTarget) -> String {
        switch target {
        case .moment, .reference: "Look at it with inspect_media and record the result with record_image_verdict."
        case .frame: "Look at it with inspect_media and record the result with save_frame_audit, with path set to this file."
        case .take: "Look at it with inspect_media and pass its observationReceipt; if the user reviewed the take, quote the rejected finding from get_render_manifest."
        }
    }

    private static func takes(shotID: String, dataRoot: URL) throws -> [PipelineRenderTakeV1] {
        let project = try YAMLArtifactStore(dataRoot: dataRoot).load(ProjectMeta.self, at: PipelineLayout.projectFile).project
        return try ["preview", "final"].flatMap { phase in
            try PipelineRenderTakeStore.load(dataRoot: dataRoot, project: project, phase: phase).takeIDs.map {
                try PipelineRenderTakeStore.take(id: $0, dataRoot: dataRoot, phase: phase)
            }
        }.filter { $0.shotID == shotID }
    }

    /// The final render of the draft the user approved is the next step, not a repeat.
    private static func rendersApprovedDraft(_ input: GenerationInput, shotID: String, previous: [String], dataRoot: URL) throws -> Bool {
        let project = try YAMLArtifactStore(dataRoot: dataRoot).load(ProjectMeta.self, at: PipelineLayout.projectFile).project
        guard let id = try PipelineRenderTakeStore.load(dataRoot: dataRoot, project: project, phase: "preview").selected[shotID] else { return false }
        let draft = try PipelineRenderTakeStore.take(id: id, dataRoot: dataRoot, phase: "preview")
        return try previous.contains(draft.generationEventID) && TakeReview.load(take: draft, dataRoot: dataRoot)?.accepted == true
            && (input.draftTakeID == id || input.resolution != draft.generationInput.resolution)
    }

    private static func refused(_ message: String) -> GenerationRequestError { .retake(message) }
}
