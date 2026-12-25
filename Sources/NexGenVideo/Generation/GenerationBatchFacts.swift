import Foundation
import NexGenEngine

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
        /// Results the project already has or is making elsewhere, by `subjectKey`, `shotKey` and package ID.
        let covered: Set<String>
        /// Compile receipts of sketches that exist but may not be assigned yet.
        let coveredSketches: Set<String>
        /// By shot ID: packages of images made outside any batch; only the package names the frame role.
        let singleImages: [String: Set<String>]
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

    /// A shot can need a start and an end frame; `role` tells them apart.
    static func shotKey(modality: String, shotID: String, role: String? = nil) -> String {
        [modality, shotID, role ?? ""].joined(separator: "|")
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
        let lost = Set(executions.filter(\.isLost).map(\.itemID))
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
        let sketched = Set(lostSketches.isEmpty ? [] : request.coveredSketches.compactMap { compiled($0)?.momentID })
        for item in batch.payload.items where lost.contains(item.id) && !request.covered.contains(item.package.id) {
            let payload = item.package.payload
            var shots: [Int] = []
            if let subject = item.sheetSubject {
                if !request.covered.contains(subjectKey(subject)) {
                    shots = Self.shots(needing: subject, shotlist: request.shotlist, bible: request.bible, draft: draft)
                }
            } else if let moment = moments[item.id], let place = facts.places[item.id] {
                let recorded = board?.timing.shots.flatMap(\.moments).first { $0.id == moment }
                if let recorded, recorded.asset == nil, !sketched.contains(moment) { shots = [place.shot] }
            } else if let place = facts.places[item.id], payload.generationInput.storyboardCompileReceipt == nil {
                let shotID = payload.binding.shotId
                let role = payload.binding.frameRole
                let needed = payload.modality == "image"
                    ? batch.payload.phase == "frames" && !hasFrame(shotID: shotID, role: role, dataRoot: root)
                        && !(request.singleImages[shotID] ?? []).contains {
                            (try? GenerationPackageV1.load(id: $0, home: request.home))?.payload.binding.frameRole == role
                        }
                    : payload.modality == "video" && batch.payload.phase == "render"
                // A result without a recorded role may be this one, so it counts.
                if needed, request.covered.isDisjoint(with: [shotKey(modality: payload.modality, shotID: shotID, role: role),
                                                             shotKey(modality: payload.modality, shotID: shotID)]) { shots = [place.shot] }
            }
            if !shots.isEmpty { facts.missing[item.id] = shots }
        }
        return facts
    }

    /// Numbers of the planned shots that show this element while the References hold no picture of it.
    static func shots(needing subject: GenerationSheetSubject, shotlist: ShotlistData?, bible: BibleData?,
                      draft: ShotPlanningDraftV1?) -> [Int] {
        let name = words(subject.name)
        guard !name.isEmpty else { return [] }
        let entities: [any BiblePanelEntity] = switch subject.kind {
        case .character: bible?.characters ?? []
        case .ensemble: bible?.ensembles ?? []
        case .prop: bible?.props ?? []
        case .location: bible?.locations ?? []
        }
        let entity = entities.first { words($0.name) == name || words($0.id) == name }
        if let entity, !entity.sheets.isEmpty || !entity.referenceImages.isEmpty { return [] }
        if let entity, let shots = shotlist?.shots, !shots.isEmpty {
            return shots.indices.filter { uses(shots[$0], kind: subject.kind, id: entity.id) }.map { $0 + 1 }
        }
        let kinds: Set<ShotPlanningDraftV1.Obligation.Kind> = switch subject.kind {
        case .character, .ensemble: [.characterIdentity, .stateVariant]
        case .prop: [.prop, .stateVariant]
        case .location: [.locationAppearance]
        }
        let names = [name] + (entity.map { [words($0.id)] } ?? [])
        let shots = draft?.shots ?? []
        return shots.indices.filter { index in
            shots[index].obligations.contains { obligation in
                obligation.required && kinds.contains(obligation.kind)
                    && names.contains { contains(words(obligation.subject), run: $0) }
            }
        }.map { $0 + 1 }
    }

    private static func uses(_ shot: ShotSummary, kind: GenerationSheetSubject.Kind, id: String) -> Bool {
        if shot.entityRefs.contains(where: { $0.kind.rawValue == kind.rawValue && $0.id == id }) { return true }
        return switch kind {
        case .character, .ensemble: shot.characterRefs.contains(id)
        case .prop: shot.propRefs.contains(id)
        case .location: shot.locationRef == id
        }
    }

    private static func hasFrame(shotID: String, role: String?, dataRoot: URL) -> Bool {
        if let role {
            return (try? loadFramesManifest(dataRoot: dataRoot))?.shot(shotID)?.frames.contains { $0.role == role } ?? false
        }
        let directory = dataRoot.appendingPathComponent(PipelineLayout.framesDir).appendingPathComponent(shotID)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.contains { FrameInventory.imageSuffixes.contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func contains(_ text: [String], run: [String]) -> Bool {
        guard !run.isEmpty, text.count >= run.count else { return false }
        return (0...(text.count - run.count)).contains { Array(text[$0..<($0 + run.count)]) == run }
    }
}

extension GenerationBatchFacts.Request {
    @MainActor
    init?(_ snapshot: GenerationBatchStore.Snapshot, editor: EditorViewModel) {
        guard let home = editor.workingRoot else { return nil }
        let coordinator = editor.generationBatchCoordinator
        var covered: Set<String> = [], sketches: Set<String> = [], singleImages: [String: Set<String>] = [:]
        let assets = editor.mediaAssets.filter { $0.generationStatus == .none }
        let available = Set(assets.map(\.id))
        let batched = Set(coordinator.snapshots.flatMap { $0.journal.executions.flatMap { $0.placeholders.map(\.id) + $0.outputAssetIDs } })
        for asset in assets {
            // Batches answer for their own files below: a failed request also leaves its placeholder in the library.
            guard let input = asset.generationInput, !batched.contains(asset.id) else { continue }
            if let package = input.generationPackageID { covered.insert(package) }
            if let receipt = input.storyboardCompileReceipt { sketches.insert(receipt) }
            guard let shot = input.promptShotId else { continue }
            if asset.type == .image, let package = input.generationPackageID {
                singleImages[shot, default: []].insert(package)
            } else {
                covered.insert(GenerationBatchFacts.shotKey(modality: asset.type.rawValue, shotID: shot))
            }
        }
        for other in coordinator.snapshots where other.batch.payload.projectKey == editor.projectId {
            let active = coordinator.activeBatchID == other.batch.id
            for item in other.batch.payload.items {
                guard let execution = other.journal.executions.first(where: { $0.itemID == item.id }),
                      execution.outputAssetIDs.contains(where: available.contains)
                        || (active && [.queued, .submitting, .running].contains(execution.state)) else { continue }
                if let subject = item.sheetSubject { covered.insert(GenerationBatchFacts.subjectKey(subject)) }
                covered.insert(GenerationBatchFacts.shotKey(modality: item.package.payload.modality,
                    shotID: item.package.payload.binding.shotId, role: item.package.payload.binding.frameRole))
                if let receipt = item.package.payload.generationInput.storyboardCompileReceipt { sketches.insert(receipt) }
            }
        }
        self.init(home: home, dataRoot: DataRootResolver.dataRoot(of: home), stateRevision: editor.engineStateRevision,
            snapshot: snapshot, shotlist: editor.shotlist, bible: editor.bible, covered: covered, coveredSketches: sketches,
            singleImages: singleImages)
    }
}

extension GenerationBatchJournal.Execution {
    /// The provider still knows this job, so its status can be read again.
    var hasRecordedJob: Bool { providerRequestResumable && providerRequestID != nil && transactionID != nil }
    /// Ended without a result and without a way to continue this request.
    var isLost: Bool { state == .failed || (state == .blocked && !hasRecordedJob) }
}
