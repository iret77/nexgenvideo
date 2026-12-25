import Foundation
import NexGenEngine

/// Sketches assigned after Storyboard approval. No phase lineage reads this file, so a new sketch keeps earlier
/// approvals valid.
enum PipelineStoryboardSketchAssignments {
    static let path = "storyboard/sketch-assignments.v1.json"
    private static let schema = "storyboard-sketch-assignments/v1"

    struct Entry: Codable, Sendable, Equatable {
        let shotID: String
        let momentID: String
        let asset: StoryboardTimingV1.SketchAsset
        /// Proof of the Storyboard's own image at assignment; a later native image there replaces this entry.
        let replacedProofSHA256: String?
        /// The shot's story steps at assignment; a revised action needs a new sketch.
        let actionsSHA256: String
        /// What the moment's continuity row showed at assignment; absent in entries written before it was recorded.
        var shownSHA256: String? = nil
        /// The Storyboard revision the sketch was assigned to; a later revision that gave the moment its own image ends it.
        var storyboardRevision: Int? = nil
    }

    private struct Record: Codable {
        let schema: String
        let projectID: String
        let entries: [Entry]
    }

    /// Names the open moments; its text is shown to the user and to the agent.
    struct Incomplete: LocalizedError, Equatable {
        let openMoments: [String]
        var errorDescription: String? {
            "Every Storyboard moment needs a sketch before this approval. Still open: " + openMoments.joined(separator: "; ") + "."
        }
    }

    /// The approved Storyboard with its unchanged fingerprint, showing the assigned sketches at their moments.
    static func apply(to base: StoryboardBundleSnapshot, dataRoot: URL) throws -> StoryboardBundleSnapshot {
        let entries: [Entry]
        do { entries = try load(projectID: base.storyboard.header.projectID, dataRoot: dataRoot) }
        catch {
            // The approved Storyboard stays readable; every moment asks for its sketch again.
            let problems = Dictionary(base.timing.shots.flatMap(\.moments).map { ($0.id, unreadableProblem) }, uniquingKeysWith: { first, _ in first })
            return base.replacingSketches([:], proofs: [:], problems: problems)
        }
        guard !entries.isEmpty else { return base }
        let shown = currentlyShown(base, dataRoot: dataRoot)
        var timings: [Int: StoryboardTimingV1?] = [:]
        var bible: Bible??
        var assets: [String: StoryboardTimingV1.SketchAsset] = [:]
        var proofs: [String: StoryboardSketchProofV1] = [:]
        var problems: [String: String] = [:]
        for shot in base.timing.shots {
            for moment in shot.moments {
                guard let entry = entries.first(where: { $0.shotID == shot.id && $0.momentID == moment.id }),
                      stands(entry, moment: moment, actionsSHA256: try actionsSHA256(shot, in: base), shownSHA256: shown[moment.id]),
                      keptOwnImage(entry, revision: base.timing.header.revision, dataRoot: dataRoot, timings: &timings) else { continue }
                do {
                    let proof = try JSONDecoder().decode(StoryboardSketchProofV1.self, from: Data(contentsOf:
                        ProjectLocalFile.requireHash(entry.asset.proof.sha256, at: entry.asset.proof.path, dataRoot: dataRoot)))
                    // A revised moment needs a new sketch; its former one is no longer shown.
                    guard proof.intentSHA256 == FileDigest.sha256(of: Data(moment.intent.utf8)),
                          proof.framingSHA256 == (try shot.framing.fingerprint()) else { continue }
                    guard proof.projectID == base.storyboard.header.projectID, proof.shotID == shot.id,
                          proof.momentID == moment.id, proof.image == entry.asset.image else { throw changed() }
                    try PipelineStoryboardSketchEvidence.requireCurrent(proof, dataRoot)
                    if bible == nil { bible = .some(try? loadBible(dataRoot: dataRoot)) }
                    guard try anchorsCurrent(proof, bible: bible ?? nil, dataRoot: dataRoot) else { continue }
                    proofs[entry.asset.proof.path] = proof
                } catch {
                    problems[moment.id] = "The sketch image or its proof is missing or changed. Replace this sketch."
                }
                assets[moment.id] = entry.asset
            }
        }
        return base.replacingSketches(assets, proofs: proofs, problems: problems)
    }

    private static let unreadableProblem = "The assigned sketches could not be read. Choose or generate this sketch again."

    /// Whether an assignment still belongs to its moment: the same Storyboard image beneath it, story steps and
    /// continuity row.
    static func stands(_ entry: Entry, moment: StoryboardTimingV1.Moment, actionsSHA256: String, shownSHA256: String?) -> Bool {
        entry.replacedProofSHA256 == moment.asset?.proof.sha256 && entry.actionsSHA256 == actionsSHA256
            && (entry.shownSHA256 == nil || entry.shownSHA256 == shownSHA256)
    }

    /// Identifies what a moment's continuity row shows, as `PipelineContinuityStore.requirements` records it.
    static func shownSHA256(_ row: ContinuityRowV1) throws -> String {
        FileDigest.sha256(of: try PlanningWriterIO.json(row.appearances(role: nil)))
    }

    /// What the moment's continuity row shows now; nil while the Storyboard has no rows.
    static func shownSHA256(momentID: String, board: StoryboardBundleSnapshot, dataRoot: URL) -> String? {
        currentlyShown(board, dataRoot: dataRoot)[momentID]
    }

    private static func currentlyShown(_ board: StoryboardBundleSnapshot, dataRoot: URL) -> [String: String] {
        guard let rows = (try? PipelineContinuityStore.context(board: board, dataRoot: dataRoot, canon: .init(bible: nil)))?.moments else { return [:] }
        var result: [String: String] = [:]
        for row in rows where result[row.targetID] == nil { result[row.targetID] = try? shownSHA256(row) }
        return result
    }

    /// False once a later Storyboard revision gave the moment another image, even if that image was removed again.
    private static func keptOwnImage(_ entry: Entry, revision: Int, dataRoot: URL, timings: inout [Int: StoryboardTimingV1?]) -> Bool {
        guard let assigned = entry.storyboardRevision, assigned < revision else { return true }
        for later in (assigned + 1)...revision {
            if timings[later] == nil {
                timings[later] = .some(try? PlanningWriterIO.read(StoryboardTimingV1.self, at: StoryboardTimingV1.versionPath(later), dataRoot: dataRoot))
            }
            guard let timing = timings[later] ?? nil,
                  let moment = timing.shots.flatMap(\.moments).first(where: { $0.id == entry.momentID }),
                  moment.asset?.proof.sha256 == entry.replacedProofSHA256 else { return false }
        }
        return true
    }

    /// A generated sketch reopens once an approved Bible image it referenced is no longer that entity's sheet or changed.
    private static func anchorsCurrent(_ proof: StoryboardSketchProofV1, bible: Bible?, dataRoot: URL) throws -> Bool {
        guard case .generated(_, _, _, let event, let receiptRef, _) = proof.source else { return true }
        // Only the images the request carried; those a model limit left out shaped nothing.
        let completed = try GenerationOutputReceipt.load(assetID: event, home: FrameInventory.projectHome(of: dataRoot))
        if let sent = completed.input.frameReferencePlan?.bindings { return anchorsCurrent(sent, bible: bible, dataRoot: dataRoot) }
        let receipt = try PlanningWriterIO.read(PipelineStoryboardSketchGeneration.GenerationReceipt.self, at: receiptRef.path, dataRoot: dataRoot)
        let selection = try PlanningWriterIO.read(PipelineStoryboardSketchGeneration.CompileSelection.self, at: receipt.selection.path, dataRoot: dataRoot)
        return anchorsCurrent(selection.references ?? [], bible: bible, dataRoot: dataRoot)
    }

    /// Each Bible image a sketch request referenced is still that entity's sheet, with the same bytes.
    static func anchorsCurrent(_ references: [FrameReferenceBindingV1], bible: Bible?, dataRoot: URL) -> Bool {
        let anchors = references.filter { !$0.path.isEmpty && $0.role != StoryboardSketchReferences.previousSketchRole }
        guard !anchors.isEmpty else { return true }
        guard let bible else { return false }
        let sheets = Dictionary(StoryboardSketchContext.entities(bible).map { ($0.id, Set($0.sheets.map(\.path))) },
            uniquingKeysWith: { first, second in first.union(second) })
        for anchor in anchors {
            guard sheets[anchor.entityID]?.contains(anchor.path) == true,
                  let url = try? ProjectLocalFile.resolve(anchor.path, dataRoot: dataRoot),
                  (try? FileDigest.sha256(of: url)) == anchor.sha256 else { return false }
        }
        return true
    }

    /// Refuses before any paid request when the user chose this moment's image, also when that image is damaged.
    static func requireGeneratedReplacement(_ board: StoryboardBundleSnapshot, momentID: String, dataRoot: URL) throws {
        guard let asset = board.timing.shots.flatMap(\.moments).first(where: { $0.id == momentID })?.asset else { return }
        let damaged = board.sketchProblems[momentID] != nil
        guard let proof = damaged ? readableProof(asset.proof, dataRoot: dataRoot) : board.sketchProofs[asset.proof.path],
              isChosenByUser(proof) else { return }
        throw GateBlocked(damaged
            ? "The image the user chose for this Storyboard moment is missing or changed. Ask the user to choose it again in the Storyboard; do not generate a replacement."
            : "The user chose the image of this Storyboard moment. Keep it, or ask the user to replace it in the Storyboard.")
    }

    /// Whether the user chose these exact bytes as the image of a Storyboard moment.
    static func userChose(sha256: String, dataRoot: URL) -> Bool {
        guard let board = try? PlanningWriterIO.sketchedStoryboard(dataRoot: dataRoot) else { return false }
        return board.timing.shots.flatMap(\.moments).compactMap(\.asset).contains { asset in
            asset.image.sha256 == sha256 && board.sketchProofs[asset.proof.path].map(isChosenByUser) == true
        }
    }

    private static func isChosenByUser(_ proof: StoryboardSketchProofV1) -> Bool {
        if case .generated = proof.source { return false }
        return true
    }

    /// The proof as written, without its hash check, to tell whose image a damaged moment showed.
    private static func readableProof(_ reference: CanonicalArtifactReferenceV1, dataRoot: URL) -> StoryboardSketchProofV1? {
        guard let url = try? ProjectLocalFile.resolve(reference.path, dataRoot: dataRoot), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(StoryboardSketchProofV1.self, from: data)
    }

    static func requireComplete(dataRoot: URL) throws {
        let board = try PlanningWriterIO.sketchedStoryboard(dataRoot: dataRoot)
        let open = board.timing.shots.enumerated().flatMap { shotIndex, shot in
            shot.moments.enumerated().compactMap { momentIndex, moment in
                moment.asset != nil && board.sketchProblems[moment.id] == nil
                    ? nil : "Shot \(shotIndex + 1), Moment \(momentIndex + 1)"
            }
        }
        guard open.isEmpty else { throw Incomplete(openMoments: open) }
    }

    @discardableResult
    static func publish(shotID: String, momentID: String, asset: StoryboardTimingV1.SketchAsset,
                        files: [(path: String, bytes: Data)], expectedFingerprint: String,
                        access: PipelinePlanningWriteAccess) throws -> StoryboardBundleSnapshot {
        guard access.phase == "shotlist", !access.workflow.isSupersededMusicvideo else {
            throw GateBlocked("Sketches are assigned during Shot List, after the Bible is approved.")
        }
        let root = access.dataRoot
        let base = try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false)
        guard base.fingerprint == expectedFingerprint,
              let shot = base.timing.shots.first(where: { $0.id == shotID }),
              let moment = shot.moments.first(where: { $0.id == momentID }) else { throw changed() }
        for file in files {
            guard !FileManager.default.fileExists(atPath: root.appendingPathComponent(file.path).path) else {
                throw GateBlocked("Sketch evidence files are immutable.")
            }
        }
        let projectID = base.storyboard.header.projectID
        let entry = Entry(shotID: shotID, momentID: momentID, asset: asset, replacedProofSHA256: moment.asset?.proof.sha256,
            actionsSHA256: try actionsSHA256(shot, in: base), shownSHA256: shownSHA256(momentID: momentID, board: base, dataRoot: root),
            storyboardRevision: base.timing.header.revision)
        var preserved: [(path: String, bytes: Data)] = []
        let existing: [Entry]
        do { existing = try load(projectID: projectID, dataRoot: root) }
        catch {
            // An unreadable record is kept beside the new one; the user chooses its sketches again.
            if let damaged = try? Data(contentsOf: ProjectLocalFile.resolve(path, dataRoot: root)) {
                let copy = "storyboard/sketch-assignments.unreadable-\(FileDigest.sha256(of: damaged)).json"
                if !FileManager.default.fileExists(atPath: root.appendingPathComponent(copy).path) { preserved = [(copy, damaged)] }
            }
            existing = []
        }
        let entries = existing.filter { $0.shotID != shotID || $0.momentID != momentID } + [entry]
        let record = try PlanningWriterIO.json(Record(schema: schema, projectID: projectID, entries: entries))
        var result: StoryboardBundleSnapshot?
        try access.publishSupporting(files + preserved + [(path: path, bytes: record)]) {
            let board = try PlanningWriterIO.sketchedStoryboard(dataRoot: root)
            guard board.fingerprint == expectedFingerprint, board.sketchProblems[momentID] == nil,
                  board.sketchProofs[asset.proof.path] != nil else { throw changed() }
            result = board
        }
        guard let result else { throw changed() }
        return result
    }

    /// What a fresh Shot List turn needs to continue the sketch pass.
    static func agentContext(dataRoot: URL) throws -> String {
        let board = try PlanningWriterIO.sketchedStoryboard(dataRoot: dataRoot)
        var lines = ["## Current Storyboard moments", "expected_fingerprint: " + board.fingerprint]
        for (shotIndex, shot) in board.timing.shots.enumerated() {
            for (momentIndex, moment) in shot.moments.enumerated() {
                let state: String
                if board.sketchProblems[moment.id] != nil {
                    let userImage = moment.asset.flatMap { readableProof($0.proof, dataRoot: dataRoot) }.map(isChosenByUser) ?? false
                    state = userImage ? "image chosen by the user is damaged, ask the user to choose it again" : "sketch damaged, needs a new one"
                }
                else if let asset = moment.asset {
                    if case .generated = board.sketchProofs[asset.proof.path]?.source { state = "sketch assigned" }
                    else { state = "image chosen by the user, keep it" }
                } else { state = "sketch open" }
                lines.append("- Shot \(shotIndex + 1), Moment \(momentIndex + 1): shot_id=\(shot.id) moment_id=\(moment.id) — \(state)")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func actionsSHA256(_ shot: StoryboardTimingV1.PlannedShot, in board: StoryboardBundleSnapshot) throws -> String {
        let actions = shot.stepIDs.map { id in board.storyboard.steps.first { $0.id == id }?.action ?? "" }
        return FileDigest.sha256(of: try PlanningWriterIO.json(actions))
    }

    private static func load(projectID: String, dataRoot: URL) throws -> [Entry] {
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path) else { return [] }
        let record = try PlanningWriterIO.read(Record.self, at: path, dataRoot: dataRoot)
        guard record.schema == schema, record.projectID == projectID else {
            throw GateBlocked("The assigned Storyboard sketches belong to another project or workflow.")
        }
        return record.entries
    }

    private static func changed() -> GateBlocked {
        GateBlocked("The Storyboard moment or its sketch changed. Reload the Storyboard, then assign the sketch again.")
    }
}
