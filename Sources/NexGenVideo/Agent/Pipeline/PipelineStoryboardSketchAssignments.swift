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
        let entries = try load(projectID: base.storyboard.header.projectID, dataRoot: dataRoot)
        guard !entries.isEmpty else { return base }
        var assets: [String: StoryboardTimingV1.SketchAsset] = [:]
        var proofs: [String: StoryboardSketchProofV1] = [:]
        var problems: [String: String] = [:]
        for shot in base.timing.shots {
            for moment in shot.moments {
                guard let entry = entries.first(where: { $0.shotID == shot.id && $0.momentID == moment.id }),
                      entry.replacedProofSHA256 == moment.asset?.proof.sha256,
                      entry.actionsSHA256 == (try actionsSHA256(shot, in: base)) else { continue }
                do {
                    let proof = try JSONDecoder().decode(StoryboardSketchProofV1.self, from: Data(contentsOf:
                        ProjectLocalFile.requireHash(entry.asset.proof.sha256, at: entry.asset.proof.path, dataRoot: dataRoot)))
                    // A revised moment needs a new sketch; its former one is no longer shown.
                    guard proof.intentSHA256 == FileDigest.sha256(of: Data(moment.intent.utf8)),
                          proof.framingSHA256 == (try shot.framing.fingerprint()) else { continue }
                    guard proof.projectID == base.storyboard.header.projectID, proof.shotID == shot.id,
                          proof.momentID == moment.id, proof.image == entry.asset.image else { throw changed() }
                    try PipelineStoryboardSketchEvidence.requireCurrent(proof, dataRoot)
                    proofs[entry.asset.proof.path] = proof
                } catch {
                    problems[moment.id] = "The sketch image or its proof is missing or changed. Replace this sketch."
                }
                assets[moment.id] = entry.asset
            }
        }
        return base.replacingSketches(assets, proofs: proofs, problems: problems)
    }

    /// Refuses before any paid request when the user chose this moment's image.
    static func requireGeneratedReplacement(_ board: StoryboardBundleSnapshot, momentID: String) throws {
        guard board.sketchProblems[momentID] == nil,
              let asset = board.timing.shots.flatMap(\.moments).first(where: { $0.id == momentID })?.asset,
              let proof = board.sketchProofs[asset.proof.path] else { return }
        if case .generated = proof.source { return }
        throw GateBlocked("The user chose the image of this Storyboard moment. Keep it, or ask the user to replace it in the Storyboard.")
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
            actionsSHA256: try actionsSHA256(shot, in: base))
        let entries = try load(projectID: projectID, dataRoot: root).filter { $0.shotID != shotID || $0.momentID != momentID } + [entry]
        let record = try PlanningWriterIO.json(Record(schema: schema, projectID: projectID, entries: entries))
        var result: StoryboardBundleSnapshot?
        try access.publishSupporting(files + [(path: path, bytes: record)]) {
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
                if board.sketchProblems[moment.id] != nil { state = "sketch damaged, needs a new one" }
                else if let asset = moment.asset {
                    if case .generated = board.sketchProofs[asset.proof.path]?.source { state = "sketch assigned" }
                    else { state = "image chosen by the user, keep it" }
                } else { state = "sketch open" }
                lines.append("- Shot \(shotIndex + 1), Moment \(momentIndex + 1): shot_id=\(shot.id) moment_id=\(moment.id) — \(state)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func actionsSHA256(_ shot: StoryboardTimingV1.PlannedShot, in board: StoryboardBundleSnapshot) throws -> String {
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
