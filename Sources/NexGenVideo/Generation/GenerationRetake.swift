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
    var routeChosenByUser = false

    var approvalLine: String { change ?? String(localized: "Same prompt, new attempt") }
}

/// What a generated image or video stands for in the production, read from recorded data only.
enum GenerationRetakeTarget: Sendable, Equatable {
    case moment(shotID: String, momentID: String)
    case frame(shotID: String, role: String)
    case take(shotID: String)
    case reference(Reference)
    /// An image that fulfils no obligation: a look of Production Design, or one derived in Bible from the approved image `source`.
    /// Its name is the agent's own word and only labels it.
    case look(name: String, source: String?)

    /// One view of one subject; the approved obligation it fulfils decides, whatever the request calls the subject.
    struct Reference: Sendable, Equatable {
        let kind: String
        let name: String
        let state: String
        let view: String
        let obligation: String

        init?(_ story: StoryImageRequestV1) {
            guard let id = story.obligationID else { return nil }
            kind = story.kind ?? ""; name = Self.normalized(story.name ?? story.subject ?? ""); view = Self.view(story.view ?? "")
            state = Self.normalized(story.stateID ?? "")
            obligation = (story.referenceShotID ?? "") + ":" + id
        }

        /// "Front view" and "frontal" are one view; "three-quarter front view" is another.
        private static func view(_ text: String) -> String {
            StoryImageRequestCheck.Viewpoint.named(text)?.rawValue ?? normalized(text)
        }

        private static func normalized(_ text: String) -> String {
            text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
    }

    /// Nil for free library media, upscales and audio.
    init?(type: ClipType, input: GenerationInput, frameRole: @autoclosure () -> String?, story: @autoclosure () -> StoryImageRequestV1?,
          dataRoot: URL) {
        let shotID = input.promptShotId.flatMap { ["", "none"].contains($0) ? nil : $0 }
        switch type {
        case .image:
            if let path = input.storyboardCompileReceipt {
                guard let selection = try? PipelineStoryboardSketchGeneration.recordedSelection(path: path, dataRoot: dataRoot) else { return nil }
                self = .moment(shotID: selection.shotID, momentID: selection.momentID)
            } else if let shotID {
                self = .frame(shotID: shotID, role: frameRole() ?? "start")
            } else if let request = story() {
                if let look = request.look {
                    self = .look(name: look, source: nil)
                } else if let source = request.designReference {
                    self = .look(name: request.name ?? "", source: source)
                } else if let reference = Reference(request) {
                    self = .reference(reference)
                } else { return nil }
            } else { return nil }
        case .video:
            guard let shotID else { return nil }
            self = .take(shotID: shotID)
        default: return nil
        }
    }

    /// The result for the agent, with its identifiers.
    var label: String {
        switch self {
        case .moment(let shotID, let momentID): "the sketch of moment \(momentID) in shot \(shotID)"
        case .frame(let shotID, let role): "the \(role) frame of shot \(shotID)"
        case .take(let shotID): "the video of shot \(shotID)"
        case .reference(let value): "the \(value.kind) reference \(value.name)" + (value.view.isEmpty ? "" : ", view \(value.view)")
        case .look(let name, _): "the look image \(name)"
        }
    }

    /// The result for the user, by numbers and names.
    func selections(dataRoot: URL) -> [AgentChoiceRecord.Selection] {
        func number(_ shotID: String) -> Int? {
            (try? ProductionPlanningLineageV2.projection(dataRoot: dataRoot))?.shots.firstIndex { $0.id == shotID }.map { $0 + 1 }
        }
        switch self {
        case .moment(let shotID, let momentID):
            let shots = (try? PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false))?.timing.shots ?? []
            let shot = shots.firstIndex { $0.id == shotID }
            let sketch = shot.flatMap { shots[$0].moments.firstIndex { $0.id == momentID } }
            var result: [AgentChoiceRecord.Selection] = [.shot(shot.map { $0 + 1 })]
            if let sketch { result.append(.numbered("Sketch", [sketch + 1])) }
            return result
        case .frame(let shotID, let role):
            return [.shot(number(shotID)), .init(label: "Frame", values: [role.capitalized])]
        case .take(let shotID):
            return [.shot(number(shotID)), .init(label: "Result", values: ["Video"])]
        case .reference(let value):
            let names = (try? ProductionReferenceNames.bible(dataRoot: dataRoot)) ?? .init()
            return [.init(label: "Reference", values: [names.subject(value.name)])]
                + (value.view.isEmpty ? [] : [.init(label: "View", values: [FramingDisplay.value(value.view)])])
        case .look(let name, _):
            return [.init(label: "Look", values: [name])]
        }
    }

    /// Two shots can ask for the same subject. A view is the agent's own word, so it does not tell two references apart.
    func isSame(as other: Self) -> Bool {
        switch (self, other) {
        case (.reference(let mine), .reference(let theirs)):
            mine.obligation == theirs.obligation
                || mine.kind == theirs.kind && mine.name == theirs.name && mine.state == theirs.state
        case (.look(_, let mine), .look(_, let theirs)): mine == theirs
        default: self == other
        }
    }

    /// Whether both are the same view of one reference; a look has no view.
    func sharesView(with other: Self) -> Bool {
        guard case .reference(let mine) = self, case .reference(let theirs) = other else { return false }
        return isSame(as: other) && mine.view == theirs.view
    }

    /// Made under no shot, so no plan revision starts its count again.
    var isReference: Bool {
        switch self {
        case .reference, .look: true
        case .moment, .frame, .take: false
        }
    }
}

/// The provider runs this project started, read from their spend receipts. The media library only says which results can still
/// be looked at: a result that leaves it stays a run.
struct GenerationRunHistory: Sendable {
    struct Output: Sendable { let assetID: String; let url: URL }
    struct Run: Sendable {
        /// The batch or the single request that ordered the run; its variants are one order.
        let order: String
        let createdAt: Date
        let type: ClipType
        let input: GenerationInput
        let package: GenerationPackageV1?
        var batchItem: GenerationBatchAuthorization? = nil
        /// A result arrived in the project, whether or not the library still holds it.
        let delivered: Bool
        /// The results in the library.
        let outputs: [Output]

        func target(home: URL, dataRoot: URL) -> GenerationRetakeTarget? {
            GenerationRetakeTarget(type: type, input: input, frameRole: (package ?? input.generationPackageID.flatMap {
                try? GenerationPackageV1.load(id: $0, home: home)
            })?.payload.binding.frameRole, story: (package?.id ?? input.generationPackageID).flatMap {
                try? StoryEvidenceStore.imageRequest(packageID: $0, batch: batchItem, dataRoot: dataRoot)
            }, dataRoot: dataRoot)
        }
    }

    /// What the receipts of one started run name, before its request is read.
    private struct Receipt: Sendable {
        let order: String
        let createdAt: Date
        let batchItem: GenerationBatchAuthorization?
        let packageID: String?
        let package: GenerationPackageV1?
        let type: ClipType?
        let input: GenerationInput?
        let delivered: Bool
        let outputs: [Output]

        /// Nil when the request of a run that left the library cannot be read.
        func run(home: URL) -> Run? {
            if let type, let input {
                return Run(order: order, createdAt: createdAt, type: type, input: input, package: package, batchItem: batchItem,
                    delivered: delivered, outputs: outputs)
            }
            guard let package = package ?? packageID.flatMap({ try? GenerationPackageV1.load(id: $0, home: home) }),
                  let type = ClipType(rawValue: package.payload.modality) else { return nil }
            return Run(order: order, createdAt: createdAt, type: type, input: package.payload.generationInput, package: package,
                batchItem: batchItem, delivered: delivered, outputs: outputs)
        }
    }

    let home: URL
    let dataRoot: URL
    /// False when the request of a started run cannot be read, so nothing here proves how often something ran.
    let isComplete: Bool
    private let recorded: [Run]

    init(home: URL, dataRoot: URL, runs: [Run], isComplete: Bool = true) {
        self.home = home; self.dataRoot = dataRoot; self.isComplete = isComplete; recorded = runs
    }

    /// Nil without an open pipeline project. The results of `batchID` are variants of the same order, not earlier results.
    @MainActor
    static func load(editor: EditorViewModel, excluding batchID: String? = nil) async -> Self? {
        guard let home = editor.workingRoot, let dataRoot = DataRootResolver.dataRoot(of: home) else { return nil }
        var items: [String: (batchID: String, item: GenerationBatch.Item, isComplete: Bool)] = [:]
        for snapshot in editor.generationBatchCoordinator.snapshots {
            for execution in snapshot.journal.executions {
                guard let transaction = execution.transactionID,
                      let item = snapshot.batch.payload.items.first(where: { $0.id == execution.itemID }) else { continue }
                items[transaction] = (snapshot.batch.id, item, execution.state == .complete)
            }
        }
        let delivered = Set(editor.generationLog.entries.compactMap(\.spendTransactionId))
        let library = Dictionary(grouping: editor.mediaAssets.filter { $0.isGenerated }, by: { $0.generationInput?.spendTransactionId ?? "" })
        var receipts: [Receipt] = []
        for (transaction, events) in Dictionary(grouping: editor.generationLog.spendEvents, by: \.transactionId) {
            guard let submitted = events.first(where: { $0.kind == .submitted }) else { continue }
            let ordered = items[transaction], assets = library[transaction] ?? []
            // Provider tools and plain upscales run without a package and stand for nothing in the production.
            guard let packageID = ordered?.item.package.id ?? submitted.generationPackageID,
                  ordered == nil || ordered?.batchID != batchID else { continue }
            receipts.append(Receipt(order: ordered?.batchID ?? transaction, createdAt: events[0].createdAt,
                batchItem: ordered.map { .init(batchID: $0.batchID, itemID: $0.item.id) }, packageID: packageID, package: ordered?.item.package,
                type: assets.first?.type, input: assets.first?.generationInput,
                delivered: delivered.contains(transaction) || ordered?.isComplete == true,
                outputs: assets.filter { $0.generationStatus == .none }.map { Output(assetID: $0.id, url: $0.url) }))
        }
        let started = receipts
        return await Task.detached(priority: .utility) {
            let runs = started.compactMap { $0.run(home: home) }
            return Self(home: home, dataRoot: dataRoot, runs: runs, isComplete: runs.count == started.count)
        }.value
    }

    /// A run of the target. An open one is a look or reference that the next request repeats, whatever its name or view is.
    private struct Made {
        let run: Run
        let target: GenerationRetakeTarget
        var isOpen = false
    }

    /// Open are the looks or references since the last decided one, with the undecided ones of its batch. An image is decided once
    /// its check found a match or the user answered the image question about it.
    private func made(for target: GenerationRetakeTarget) -> [Made] {
        var made = recorded.compactMap { run -> Made? in
            switch target {
            case .frame(let shotID, _), .take(let shotID): guard run.input.promptShotId == shotID else { return nil }
            case .moment: guard run.input.storyboardCompileReceipt != nil else { return nil }
            case .reference, .look: break
            }
            guard let own = run.target(home: home, dataRoot: dataRoot), own.isSame(as: target) else { return nil }
            return Made(run: run, target: own)
        }
        guard target.isReference else { return made }
        let review = try? ImageVerdictReview.load(dataRoot: dataRoot)
        func isDecided(_ output: Output) -> Bool {
            guard let own = review?.document.verdicts.filter({ $0.mediaID == output.assetID }), !own.isEmpty,
                  let sha256 = try? FileDigest.sha256(of: output.url),
                  let verdict = try? review?.deciding(own.filter { $0.sha256 == sha256 }) else { return false }
            return verdict.matches || verdict.answered
        }
        let decided = made.map { $0.run.outputs.contains(where: isDecided) }
        let last = zip(made, decided).filter { $0.1 }.map { $0.0.run }.max { $0.createdAt < $1.createdAt }
        for index in made.indices where !decided[index] {
            let run = made[index].run
            made[index].isOpen = last.map { run.createdAt > $0.createdAt || run.order == $0.order } ?? true
        }
        return made
    }

    /// The runs that a request for this target repeats: for a look or reference the open ones and those of its own view.
    private func runs(for target: GenerationRetakeTarget) -> [Run] {
        made(for: target).filter { !target.isReference || $0.isOpen || $0.target.sharesView(with: target) }.map { $0.run }
    }

    /// What this result stands for in the production; nil for free library media.
    func target(ofAsset id: String) -> GenerationRetakeTarget? {
        recorded.first { $0.outputs.contains { $0.assetID == id } }?.target(home: home, dataRoot: dataRoot)
    }

    /// What can still be looked at of the newest order that delivered a result for this target: empty when all of it is gone, nil
    /// before the first result. For a look or reference these are all open ones, and the one `checked` that a request repeats on
    /// purpose. A newer result of the same view replaces the older one, and a view without an open result is repeated itself.
    func newestResults(for target: GenerationRetakeTarget, checked: String? = nil) -> [(run: Run, output: Output)]? {
        func viewable(_ made: [Made]) -> [(run: Run, output: Output)] {
            made.flatMap { item in
                item.run.outputs.filter { FileManager.default.fileExists(atPath: $0.url.path) }.map { (run: item.run, output: $0) }
            }
        }
        func newest(_ made: [Made]) -> [Made] {
            let last = made.max { $0.run.createdAt < $1.run.createdAt }
            return made.filter { $0.run.order == last?.run.order }
        }
        let delivered = made(for: target).filter { $0.run.delivered }
        guard target.isReference else { return delivered.isEmpty ? nil : viewable(newest(delivered)) }
        let current = delivered.filter { item in
            !delivered.contains {
                $0.target.sharesView(with: item.target) && $0.run.order != item.run.order && $0.run.createdAt > item.run.createdAt
            }
        }
        let sameView = current.filter { $0.target.sharesView(with: target) }, open = current.filter { $0.isOpen }
        if !sameView.isEmpty, viewable(sameView).isEmpty || !sameView.contains(where: { $0.isOpen }) { return viewable(sameView) }
        if !open.isEmpty, viewable(newest(open)).isEmpty { return [] }
        let named = current.filter { item in item.run.outputs.contains { $0.assetID == checked } }
        let results = viewable(named + open)
        return results.isEmpty ? nil : results
    }

    /// The corrections that led to this image of a frame: an earlier result under the same plan whose audit is blocking, followed by a
    /// result with other bytes. A run without a result, an unaudited one and one after this image are none.
    func corrections(ofFrame role: String, shotID: String, file: URL, sha256: String) -> Int {
        let frames = (try? PipelineProductionFrameCandidates.showing(sha256, shotID: shotID, role: role, dataRoot: dataRoot)) ?? []
        let path = file.standardizedFileURL.resolvingSymlinksInPath().path
        let asset = frames.first {
            (try? ProjectLocalFile.resolve($0.receipt.frame.path, dataRoot: dataRoot))?.standardizedFileURL.resolvingSymlinksInPath().path == path
        }?.receipt.generation.assetID
        let delivered = runs(for: .frame(shotID: shotID, role: role)).filter(\.delivered)
        guard let own = delivered.first(where: { run in
            run.outputs.contains { $0.assetID == asset || $0.url.standardizedFileURL.resolvingSymlinksInPath().path == path }
        }) else { return 0 }
        let earlier = delivered.filter {
            $0.order != own.order && $0.createdAt < own.createdAt && $0.input.promptShotFingerprint == own.input.promptShotFingerprint
        }
        let orders = Dictionary(grouping: earlier, by: \.order).values.sorted {
            ($0.map(\.createdAt).min() ?? .distantPast) < ($1.map(\.createdAt).min() ?? .distantPast)
        }
        let rounds = orders.map { order in
            order.flatMap(\.outputs).compactMap { output in
                (try? FileDigest.sha256(of: output.url)).map { (output: output, sha256: $0) }
            }
        }.filter { !$0.isEmpty }
        let following: [Set<String>] = rounds.dropFirst().map { Set($0.map { $0.sha256 }) } + [[sha256]]
        return zip(rounds, following).filter { round, next in
            !next.isSubset(of: Set(round.map { $0.sha256 })) && round.contains { made in
                let audits = try? GenerationRetake.audits(assetID: made.output.assetID, sha256: made.sha256, file: made.output.url,
                                                          shotID: shotID, role: role, dataRoot: dataRoot)
                return audits?.contains(where: \.hasBlocking) == true
            }
        }.count
    }

    /// Provider runs started after the first result of this target, for a shot under the same plan.
    func startedRepeats(of target: GenerationRetakeTarget, plan: String?) -> Int {
        var attempts = runs(for: target)
        if !target.isReference { attempts.removeAll { $0.input.promptShotFingerprint != plan } }
        guard let first = attempts.filter(\.delivered).min(by: { $0.createdAt < $1.createdAt }) else { return 0 }
        return attempts.filter { $0.order != first.order && $0.createdAt > first.createdAt }.count
    }
}

/// The one case in which a rejected image is sent: a repeat for the same reference edits it to correct what its check found.
enum GenerationEdit: Sendable {
    /// compile_prompt knows only the obligation, and none for a look; the request it is compiled for passes the full check.
    case compiled(obligation: String?, history: GenerationRunHistory)
    case requested(GenerationRetake, target: GenerationRetakeTarget, history: GenerationRunHistory)

    /// Whether this generated image is the newest result of what the request makes again, and so its source.
    func corrects(mediaID: String, sha256: String) -> Bool {
        switch self {
        case .compiled(let obligation, let history):
            guard let made = history.target(ofAsset: mediaID) else { return false }
            switch made {
            case .reference(let reference): guard reference.obligation == obligation else { return false }
            case .look: guard obligation == nil else { return false }
            case .moment, .frame, .take: return false
            }
            return history.newestResults(for: made, checked: mediaID)?.contains { $0.output.assetID == mediaID } == true
        case .requested(let retake, let target, let history):
            guard target.isReference, retake.previousSHA256 == sha256 else { return false }
            return history.newestResults(for: target, checked: retake.previousAssetID)?.contains { $0.output.assetID == retake.previousAssetID } == true
        }
    }
}

/// The check before a repeated run. `TakeRepairPlan.requireForGeneration` is its only caller before a request is sent.
extension GenerationRetake {
    /// `decisionID`: the user's recorded repair decision the request already passed. It measures the prompt against the take it was
    /// made about; a take that already ran under it is newer, so the prompt is measured against that one too.
    static func requireChecked(target: GenerationRetakeTarget, input: GenerationInput, history: GenerationRunHistory,
                               decisionID: String? = nil) throws {
        let newest = history.newestResults(for: target, checked: input.retake?.previousAssetID)
        guard let previous = newest, !previous.isEmpty else {
            guard input.retake == nil else {
                throw refused(newest == nil ? "There is no earlier result of \(target.label), so this is not a repeat. Leave retake out."
                    : "The newest result of \(target.label) is no longer in the media library, so there is nothing to check. "
                        + "Leave retake out; the user decides about this request.")
            }
            return
        }
        if case .take(let shotID) = target,
           try rendersApprovedDraft(input, shotID: shotID, previous: previous.map { $0.output.assetID }, dataRoot: history.dataRoot) { return }
        let results = previous.map { "\($0.output.assetID) (\(FrameInventory.relativePath(of: $0.output.url, to: history.home)))" }.joined(separator: ", ")
        guard let retake = input.retake else {
            let repeated = switch target {
            case .look: "No look was accepted since media \(results), so the next look image counts as its repeat, whatever its name is. "
            case .reference: "This request for \(target.label) counts as a repeat of media \(results): after an image that was rejected or never "
                + "checked, the next request for the same subject repeats it, whatever its view is; an accepted view is repeated when it is ordered again. "
            case .moment, .frame, .take: "This repeats \(target.label). Its newest result is media \(results). "
            }
            throw refused(repeated + instruction + " " + lookInstruction(target))
        }
        guard let checked = previous.first(where: { $0.output.assetID == retake.previousAssetID }) else {
            throw refused("The check is about media \(retake.previousAssetID), but the newest result of \(target.label) is media \(results). "
                + "Check that one. " + lookInstruction(target))
        }
        guard try FileDigest.sha256(of: checked.output.url) == retake.previousSHA256 else {
            throw refused("Media \(retake.previousAssetID) changed after it was checked. Look at it again. " + lookInstruction(target))
        }
        try requireLook(retake, file: checked.output.url, target: target, dataRoot: history.dataRoot)
        if case .take = target, decisionID == nil || checked.run.input.takeRepairPlanID == decisionID,
           checked.run.input.promptShotFingerprint == input.promptShotFingerprint {
            let revision = try ProductionKnowledgePinStoreV1.revision(dataRoot: history.dataRoot)
            if revision.appliesEvidenceDoctrine, let violation = ProductionTakePolicyV1.videoRepairWordBudgetViolation(revision: revision,
                    failedPrompt: checked.run.input.prompt, repairedPrompt: input.prompt, recordedNeed: nil) {
                throw refused(violation)
            }
        }
        guard !retake.routeChosenByUser else { return }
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
    /// Two repeats of a frame, look or reference whose checked result has an open finding may start on their own; a sketch is never
    /// repeated without the user, and nothing is whose previous result can no longer be looked at.
    @MainActor
    static func needUserDecision(_ requests: [(package: GenerationPackageV1, batch: GenerationBatchAuthorization?)], editor: EditorViewModel) async -> Bool {
        guard let history = await GenerationRunHistory.load(editor: editor) else { return false }
        return await Task.detached(priority: .utility) {
            let planned = requests.compactMap { request -> (target: GenerationRetakeTarget, plan: String?, retake: GenerationRetake?)? in
                let payload = request.package.payload, input = payload.generationInput
                guard let type = ClipType(rawValue: payload.modality),
                      let target = GenerationRetakeTarget(type: type, input: input, frameRole: payload.binding.frameRole,
                        story: try? StoryEvidenceStore.imageRequest(packageID: request.package.id, batch: request.batch, dataRoot: history.dataRoot),
                        dataRoot: history.dataRoot) else { return nil }
                return (target, input.promptShotFingerprint, input.retake)
            }
            return needUserDecision(planned, history: history)
        }.value
    }

    static func needUserDecision(_ requests: [(target: GenerationRetakeTarget, plan: String?, retake: GenerationRetake?)], history: GenerationRunHistory) -> Bool {
        var planned: [GenerationRetakeTarget] = []
        for request in requests {
            guard history.isComplete else { return true }
            guard let previous = history.newestResults(for: request.target, checked: request.retake?.previousAssetID) else { continue }
            guard !previous.isEmpty else { return true }
            if case .take = request.target { continue }
            let repeats = history.startedRepeats(of: request.target, plan: request.plan) + planned.filter { $0.isSame(as: request.target) }.count
            guard repeats < maxAutoRerenderAttempts, let retake = request.retake,
                  let checked = previous.first(where: { $0.output.assetID == retake.previousAssetID }),
                  (try? hasOpenFinding(retake, file: checked.output.url, target: request.target, dataRoot: history.dataRoot)) == true
            else { return true }
            planned.append(request.target)
        }
        return false
    }

    /// Whether the checked result has a finding that the agent may repair without asking.
    private static func hasOpenFinding(_ retake: GenerationRetake, file: URL, target: GenerationRetakeTarget, dataRoot: URL) throws -> Bool {
        switch target {
        case .moment, .take: return false
        case .frame(let shotID, let role):
            let looks = try audits(of: retake, file: file, shotID: shotID, role: role, dataRoot: dataRoot)
            return !looks.isEmpty && looks.allSatisfy(\.hasBlocking) && !isAccepted(shotID: shotID, role: role, dataRoot: dataRoot)
        case .reference, .look:
            let review = try ImageVerdictReview.load(dataRoot: dataRoot)
            let own = review.document.verdicts.filter { $0.mediaID == retake.previousAssetID && $0.sha256 == retake.previousSHA256 }
            return try review.deciding(own)?.matches == false
        }
    }

    /// The audits of the checked result: of its own file and of every frame recorded from it.
    private static func audits(of retake: GenerationRetake, file: URL, shotID: String, role: String, dataRoot: URL) throws -> [FrameAudit] {
        try audits(assetID: retake.previousAssetID, sha256: retake.previousSHA256, file: file, shotID: shotID, role: role, dataRoot: dataRoot)
    }

    fileprivate static func audits(assetID: String, sha256: String, file: URL, shotID: String, role: String, dataRoot: URL) throws -> [FrameAudit] {
        let recorded = (try? PipelineProductionFrameCandidates.showing(sha256, shotID: shotID, role: role, dataRoot: dataRoot)) ?? []
        let frames = try recorded.filter { $0.receipt.generation.assetID == assetID }
            .map { try ProjectLocalFile.resolve($0.receipt.frame.path, dataRoot: dataRoot) }
        return try ([file] + frames).compactMap {
            try loadFrameAudit(dataRoot: dataRoot, shotId: shotID, role: role, image: $0, sha256: sha256)
        }
    }

    /// The user accepted the findings of the image this frame shows, or chose its active candidate.
    /// Auditing that image again reopens its approval, not the question whether it may be repeated unasked.
    private static func isAccepted(shotID: String, role: String, dataRoot: URL) -> Bool {
        if let frame = (try? loadFramesManifest(dataRoot: dataRoot))?.shot(shotID)?.frames.first(where: { $0.role == role }),
           let image = try? ProjectLocalFile.resolve(frame.path, dataRoot: dataRoot), let sha256 = try? FileDigest.sha256(of: image),
           FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(FrameAuditFile.acceptance.path(
               shotId: shotID, role: role, image: image, sha256: sha256, dataRoot: dataRoot)).path) { return true }
        guard let project = try? ProductionPlanningLineageV2.projection(dataRoot: dataRoot).header.projectID else { return false }
        guard let index = try? PipelineProductionFrameCandidates.load(shotID: shotID, role: role, project: project, dataRoot: dataRoot) else { return true }
        return index.active != nil && index.decisions.last?.candidateID == index.active
    }

    private static func requireLook(_ retake: GenerationRetake, file: URL, target: GenerationRetakeTarget, dataRoot: URL) throws {
        let unseen = "The look at media \(retake.previousAssetID) is not recorded. " + lookInstruction(target)
        switch target {
        case .moment, .reference, .look:
            guard try ImageVerdictDocument.load(dataRoot: dataRoot).verdicts.contains(where: {
                $0.mediaID == retake.previousAssetID && $0.sha256 == retake.previousSHA256
            }) else {
                throw refused(unseen)
            }
        case .frame(let shotID, let role):
            guard try !audits(of: retake, file: file, shotID: shotID, role: role, dataRoot: dataRoot).isEmpty else {
                throw refused(unseen)
            }
        case .take(let shotID):
            let take = try TakeRepairPlan.recordedTakes(shotID: shotID, dataRoot: dataRoot).first {
                $0.generationEventID == retake.previousAssetID && $0.output.sha256 == retake.previousSHA256
            }
            guard let review = try take.flatMap({ try TakeReview.load(take: $0, dataRoot: dataRoot) }), review.state != .open else {
                guard retake.observationReceiptID != nil else { throw refused(unseen) }
                return
            }
            let missing = (review.requirements ?? []).filter { $0.verdict == .missing }.map(\.observation)
            let rejected = (review.findings.filter { $0.verdict == .rejected }.map(\.observation) + missing).map {
                String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maximumFindingLength))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard rejected.isEmpty || rejected.contains(where: { retake.finding.localizedCaseInsensitiveContains($0) }) else {
                throw refused("The user reviewed media \(retake.previousAssetID) and rejected it: \(rejected.joined(separator: "; ")). "
                    + "Quote that finding word for word in retake.finding.")
            }
        }
    }

    private static func lookInstruction(_ target: GenerationRetakeTarget) -> String {
        switch target {
        case .moment, .reference, .look: "Look at it with inspect_media and record the result with record_image_verdict."
        case .frame: "Look at it with inspect_media and record the result with save_frame_audit, with path set to this file."
        case .take: "Look at it with inspect_media and pass its observationReceipt; if the user reviewed the take, quote the rejected finding from get_render_manifest. "
            + "One or two failures of a video are chance: then keep prompt, references and model unchanged."
        }
    }

    /// The final render of the draft the user approved is the next step, not a repeat: the locked prompt at another resolution.
    private static func rendersApprovedDraft(_ input: GenerationInput, shotID: String, previous: [String], dataRoot: URL) throws -> Bool {
        let project = try YAMLArtifactStore(dataRoot: dataRoot).load(ProjectMeta.self, at: PipelineLayout.projectFile).project
        guard let id = try PipelineRenderTakeStore.load(dataRoot: dataRoot, project: project, phase: "preview").selected[shotID] else { return false }
        let draft = try PipelineRenderTakeStore.take(id: id, dataRoot: dataRoot, phase: "preview")
        let changes = TakeRepairPlan.changes(from: draft.generationInput, to: input)
        return try previous.contains(draft.generationEventID) && TakeReview.load(take: draft, dataRoot: dataRoot)?.accepted == true
            && input.resolution != draft.generationInput.resolution && !changes.wording && changes.references == 0 && !changes.model
    }

    private static func refused(_ message: String) -> GenerationRequestError { .retake(message) }
}
