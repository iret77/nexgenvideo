import Foundation
import NexGenEngine
import Observation

/// What the project records about a batch: shot numbers, verified output bytes and shots that still lack a lost result.
struct GenerationBatchFacts: Equatable, Sendable {
    struct Place: Equatable, Sendable {
        let shot: Int
        /// Only where the shot has several moments.
        var moment: Int? = nil
    }

    struct Output: Equatable, Sendable {
        let path: String
        let sha256: String
    }

    struct Request: Equatable, Sendable {
        let home: URL
        let dataRoot: URL?
        let stateRevision: Int
        let snapshot: GenerationBatchStore.Snapshot
        let shotlist: ShotlistData?
        let bible: BibleData?
        /// Elements the project already has or is making elsewhere, by `subjectKey`, and packages run outside a batch.
        let covered: Set<String>
        /// Compile receipts of sketches that exist but may not be assigned yet.
        let coveredSketches: Set<String>
        let available: Set<ShotResult>
        /// Items whose result exists but could not be downloaded.
        let undelivered: Set<String>
    }

    /// By item ID.
    var places: [String: Place] = [:]
    /// By item ID: the shots that need the result this item did not deliver.
    var missing: [String: [Int]] = [:]
    /// By asset ID; an asset in `checked` without an entry has no readable receipt.
    var outputs: [String: Output] = [:]
    var checked: Set<String> = []

    static func subjectKey(_ subject: GenerationSheetSubject) -> String {
        subject.kind.rawValue + "|" + words(subject.name).joined(separator: " ")
    }

    static func load(_ request: Request) -> Self {
        var facts = Self()
        let batch = request.snapshot.batch, executions = request.snapshot.journal.executions
        for execution in executions where execution.state == .complete {
            for id in execution.outputAssetIDs {
                facts.checked.insert(id)
                guard let path = try? GenerationBatchOutput.receiptPath(
                        authorization: .init(batchID: batch.id, itemID: execution.itemID), assetID: id),
                      let receipt = try? PlanningWriterIO.read(GenerationBatchOutput.self, at: path, dataRoot: request.home),
                      receipt.asset.id == id, case .project(let media) = receipt.asset.source else { continue }
                facts.outputs[id] = .init(path: media, sha256: receipt.sha256)
            }
        }
        let lost = Set(executions.filter { $0.isLost || request.undelivered.contains($0.itemID) }.map(\.itemID))
        guard let root = request.dataRoot,
              batch.payload.items.contains(where: { $0.isShotBound || lost.contains($0.id) }) else { return facts }
        let timing = try? PlanningWriterIO.read(StoryboardTimingV1.self, at: StoryboardTimingV1.currentPath, dataRoot: root)
        let planned = request.shotlist?.shots.map(\.id) ?? []
        let order = planned.isEmpty ? timing?.shots.map(\.id) ?? [] : planned
        func compiled(_ path: String) -> PipelineStoryboardSketchGeneration.CompileSelection? {
            try? PlanningWriterIO.read(PipelineStoryboardSketchGeneration.CompileSelection.self, at: path, dataRoot: root)
        }
        var moments: [String: String] = [:]
        for item in batch.payload.items {
            if let path = item.package.payload.generationInput.storyboardCompileReceipt {
                guard let selection = compiled(path),
                      let shot = timing?.shots.firstIndex(where: { $0.id == selection.shotID }),
                      let known = timing?.shots[shot].moments,
                      let moment = known.firstIndex(where: { $0.id == selection.momentID }) else { continue }
                facts.places[item.id] = .init(shot: shot + 1, moment: known.count > 1 ? moment + 1 : nil)
                moments[item.id] = selection.momentID
            } else if let shot = order.firstIndex(of: item.package.payload.binding.shotId) {
                facts.places[item.id] = .init(shot: shot + 1)
            }
        }
        guard !lost.isEmpty else { return facts }

        let draft = (try? PlanningWriterIO.read(ShotPlanningDraftV1.self, at: ShotPlanningDraftV1.currentPath, dataRoot: root))
            .flatMap { draft in
                draft.storyboardRevision == timing?.header.revision && draft.shots.map(\.shotID) == timing?.shots.map(\.id) ? draft : nil
            }
        let lostSketches = lost.filter { moments[$0] != nil }
        let board = lostSketches.isEmpty ? nil : try? PlanningWriterIO.sketchedStoryboard(dataRoot: root)
        lazy var plan = ShotPlan(dataRoot: root)
        let sketched = Set(lostSketches.isEmpty ? [] : request.coveredSketches.compactMap { compiled($0)?.momentID })
        for item in batch.payload.items where lost.contains(item.id) && !request.covered.contains(item.package.id) {
            let payload = item.package.payload
            var shots: [Int] = []
            if let subject = item.sheetSubject {
                if !request.covered.contains(subjectKey(subject)) {
                    let record = try? StoryEvidenceStore.imageRequest(packageID: item.package.id,
                        batch: .init(batchID: batch.id, itemID: item.id), dataRoot: root)
                    shots = Self.shots(needing: subject, record: record, shotlist: request.shotlist, bible: request.bible, draft: draft)
                }
            } else if let moment = moments[item.id], let place = facts.places[item.id] {
                let recorded = board?.timing.shots.flatMap(\.moments).first { $0.id == moment }
                if let recorded, recorded.asset == nil, !sketched.contains(moment) { shots = [place.shot] }
            } else if let place = facts.places[item.id], payload.generationInput.storyboardCompileReceipt == nil,
                      let type = ClipType(rawValue: payload.modality) {
                let result = ShotResult(shotID: payload.binding.shotId, type: type, frameRole: payload.binding.frameRole,
                    planFingerprint: payload.binding.shotFingerprint)
                let isDue = batch.payload.phase == (type == .image ? "frames" : "render")
                if isDue, plan?.missing(result, available: request.available) != nil { shots = [place.shot] }
            }
            if !shots.isEmpty { facts.missing[item.id] = shots }
        }
        return facts
    }

    /// Numbers of the planned shots that show this element while the References hold no picture of it.
    static func shots(needing subject: GenerationSheetSubject, record: StoryImageRequestV1? = nil, shotlist: ShotlistData?,
                      bible: BibleData?, draft: ShotPlanningDraftV1?) -> [Int] {
        let name = words(subject.name)
        guard !name.isEmpty else { return [] }
        // The plan's own name for it, which may say more than the picture's.
        let known = [name] + (record?.subject.map { [words($0)] } ?? [])
        let entities: [any BiblePanelEntity] = switch subject.kind {
        case .character: bible?.characters ?? []
        case .ensemble: bible?.ensembles ?? []
        case .prop: bible?.props ?? []
        case .location: bible?.locations ?? []
        }
        let entity = entities.first { known.contains(words($0.name)) || known.contains(words($0.id)) }
        if let entity, !entity.sheets.isEmpty || !entity.referenceImages.isEmpty { return [] }
        if let entity, let shots = shotlist?.shots, !shots.isEmpty {
            return shots.indices.filter { index in
                shots[index].entityRefs.contains { $0.kind.rawValue == subject.kind.rawValue && $0.id == entity.id }
            }.map { $0 + 1 }
        }
        let kinds: Set<ShotPlanningDraftV1.Obligation.Kind> = switch subject.kind {
        case .character, .ensemble: [.characterIdentity, .stateVariant]
        case .prop: [.prop, .stateVariant]
        case .location: [.locationAppearance]
        }
        let shots = draft?.shots ?? []
        if let record, let id = record.obligationID {
            return shots.indices.filter { index in
                shots[index].shotID == record.referenceShotID && shots[index].obligations.contains {
                    $0.id == id && $0.required && (try? StoryImageRequestCheck.digest($0)) == record.obligationSHA256
                }
            }.map { $0 + 1 }
        }
        let names = [name] + (entity.map { [words($0.id)] } ?? [])
        return shots.indices.filter { index in
            shots[index].obligations.contains { obligation in
                obligation.required && kinds.contains(obligation.kind)
                    && names.contains(words(obligation.subject))
            }
        }.map { $0 + 1 }
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

extension GenerationBatchFacts {
    /// What all batches of a project share: read once for all of them instead of once per batch.
    struct ProjectState {
        let home: URL
        let dataRoot: URL?
        let stateRevision: Int
        let shotlist: ShotlistData?
        let bible: BibleData?
        let covered: Set<String>
        let coveredSketches: Set<String>
        let available: Set<ShotResult>
        let library: [String: MediaAsset]
        let libraryIDs: Set<String>
        /// Outputs that exist at the provider but are not downloaded.
        let downloads: [String: GenerationBatchPresentation.Download]

        @MainActor
        init?(editor: EditorViewModel) {
            guard let home = editor.workingRoot else { return nil }
            let coordinator = editor.generationBatchCoordinator
            var covered: Set<String> = [], sketches: Set<String> = []
            let assets = editor.availableMedia
            let available = Set(assets.map(\.id))
            let batched = Set(coordinator.snapshots.flatMap { $0.journal.executions.flatMap { $0.placeholders.map(\.id) + $0.outputAssetIDs } })
            for asset in assets {
                // Batches answer for their own files below: a failed request also leaves its placeholder in the library.
                guard let input = asset.generationInput, !batched.contains(asset.id) else { continue }
                if let package = input.generationPackageID { covered.insert(package) }
                if let receipt = input.storyboardCompileReceipt { sketches.insert(receipt) }
            }
            for other in coordinator.snapshots where other.batch.payload.projectKey == editor.projectId {
                let active = coordinator.activeBatchID == other.batch.id
                for item in other.batch.payload.items {
                    guard let execution = other.journal.executions.first(where: { $0.itemID == item.id }),
                          execution.outputAssetIDs.contains(where: available.contains)
                            || (active && [.queued, .submitting, .running].contains(execution.state)) else { continue }
                    if let subject = item.sheetSubject { covered.insert(GenerationBatchFacts.subjectKey(subject)) }
                    if let receipt = item.package.payload.generationInput.storyboardCompileReceipt { sketches.insert(receipt) }
                }
            }
            self.home = home
            dataRoot = DataRootResolver.dataRoot(of: home)
            stateRevision = editor.engineStateRevision
            shotlist = editor.shotlist
            bible = editor.bible
            self.covered = covered
            coveredSketches = sketches
            self.available = editor.availableShotResults()
            let library = Dictionary(editor.mediaAssets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            self.library = library
            libraryIDs = Set(library.keys)
            downloads = library.compactMapValues { $0.hasFailedDownload ? .failed : $0.isRetryingDownload ? .running : nil }
        }
    }

    /// Keeps the project's state until something it was read from changes.
    @MainActor
    @Observable
    final class ProjectStateCache {
        /// Read by every view that uses the state, so a change makes it ask again.
        private var revision = 0
        @ObservationIgnored private var state: ProjectState?
        @ObservationIgnored private var isCurrent = false
        @ObservationIgnored private(set) var reads = 0

        func state(of editor: EditorViewModel) -> ProjectState? {
            _ = revision
            if isCurrent { return state }
            isCurrent = true
            reads += 1
            state = withObservationTracking { ProjectState(editor: editor) } onChange: { [weak self] in
                // Everything it reads belongs to the main actor; the new value is in place after this call.
                MainActor.assumeIsolated { self?.expire() }
            }
            return state
        }

        private func expire() {
            isCurrent = false
            revision &+= 1
        }
    }
}

extension GenerationBatchFacts.Request {
    @MainActor
    init?(_ snapshot: GenerationBatchStore.Snapshot, editor: EditorViewModel) {
        guard let project = editor.generationBatchCoordinator.projectState.state(of: editor) else { return nil }
        self.init(home: project.home, dataRoot: project.dataRoot, stateRevision: project.stateRevision,
            snapshot: snapshot, shotlist: project.shotlist, bible: project.bible, covered: project.covered,
            coveredSketches: project.coveredSketches, available: project.available,
            undelivered: Set(snapshot.journal.executions.filter { execution in
                execution.state == .blocked && execution.placeholders.contains { project.downloads[$0.id] == .failed }
            }.map(\.itemID)))
    }
}

extension GenerationBatchJournal.Execution {
    /// The provider still knows this job, so its status can be read again.
    var hasRecordedJob: Bool { providerRequestResumable && providerRequestID != nil && transactionID != nil }
    /// Ended without a result and without a way to continue this request.
    var isLost: Bool { state == .failed || (state == .blocked && !hasRecordedJob) }
}
