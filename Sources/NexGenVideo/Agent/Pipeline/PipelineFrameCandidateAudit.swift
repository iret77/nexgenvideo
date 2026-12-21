import Foundation
import NexGenEngine

/// From knowledge 3.8.2 on every recorded still is audited before the director can choose it. Each candidate
/// keeps its own audit, so neither a corrected still nor identical bytes in another frame inherit one.
enum PipelineFrameCandidateAudit {
    typealias Candidate = PipelineProductionFrameCandidates.Candidate

    static func path(_ candidate: Candidate) throws -> String {
        let id = try candidate.id
        return "frames/audits/\(candidate.receipt.shotID)/\(candidate.receipt.role)/\(id).audit.yaml"
    }

    static func isRecorded(_ candidate: Candidate, dataRoot: URL) throws -> Bool {
        try FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path(candidate)).path)
    }

    static func load(_ candidate: Candidate, dataRoot: URL) throws -> FrameAudit? {
        guard try isRecorded(candidate, dataRoot: dataRoot) else { return nil }
        let audit = try YAMLCoding.decode(FrameAudit.self, from: ProjectLocalFile.resolve(path(candidate), dataRoot: dataRoot))
        guard belongs(audit, to: candidate) else {
            throw GateBlocked("The stored frame audit belongs to another image. Inspect and audit this image again.")
        }
        return audit
    }

    static func save(_ audit: FrameAudit, for candidate: Candidate, dataRoot: URL) throws {
        guard belongs(audit, to: candidate) else {
            throw GateBlocked("This frame audit belongs to another image. Inspect and audit this image again.")
        }
        let path = try path(candidate)
        _ = try ProjectLocalFile.ensureDirectory((path as NSString).deletingLastPathComponent, dataRoot: dataRoot)
        try YAMLCoding.encode(audit).write(to: dataRoot.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }

    /// The recorded candidates of a frame, oldest first.
    static func history(shotID: String, role: String, dataRoot: URL) throws -> [Candidate] {
        let project = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot).header.projectID
        let index = try PipelineProductionFrameCandidates.load(shotID: shotID, role: role, project: project, dataRoot: dataRoot)
        return try index.candidates.map { try PipelineProductionFrameCandidates.candidate($0, index: index, dataRoot: dataRoot) }
    }

    /// The candidate whose recorded file is exactly `image`.
    static func recorded(at image: URL, in history: [Candidate], dataRoot: URL) throws -> Candidate {
        guard let candidate = history.last(where: { isFile(of: $0, image, dataRoot: dataRoot) }) else {
            throw GateBlocked("Audit the recorded still: call record_render for this image first, then pass its returned output as path.")
        }
        return candidate
    }

    static func isFile(of candidate: Candidate, _ image: URL, dataRoot: URL) -> Bool {
        dataRoot.appendingPathComponent(candidate.receipt.frame.path).standardizedFileURL.resolvingSymlinksInPath().path
            == image.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Automatic corrections already spent on this frame: the earlier, different images whose audit was
    /// blocking, whichever candidate is selected.
    static func correctionAttempts(before candidate: Candidate, in history: [Candidate], dataRoot: URL) throws -> Int {
        let id = try candidate.id
        var rejected = Set<String>()
        for earlier in history {
            if try earlier.id == id { break }
            if try load(earlier, dataRoot: dataRoot)?.hasBlocking == true { rejected.insert(earlier.usage.outputSHA256) }
        }
        return rejected.subtracting([candidate.usage.outputSHA256]).count
    }

    /// The complete audit of exactly this candidate, as the file the Frames gate reads. Call it on the staged
    /// project inside the selecting transaction, so no audit saved in between is replaced by an older one.
    static func selected(_ candidate: Candidate, dataRoot: URL) throws -> (path: String, bytes: Data) {
        let shotID = candidate.receipt.shotID, role = candidate.receipt.role
        do {
            guard let audit = try load(candidate, dataRoot: dataRoot),
                  try ProjectLocalFile.resolve(audit.renderPath, dataRoot: dataRoot)
                    == ProjectLocalFile.resolve(candidate.receipt.frame.path, dataRoot: dataRoot) else {
                throw GateBlocked("No audit of this candidate is recorded.")
            }
            try FrameAuditExpectations.requireCurrent(audit, dataRoot: dataRoot)
            return ("frames/\(shotID)-\(role).audit.yaml", Data(try YAMLCoding.encode(audit).utf8))
        } catch {
            throw GateBlocked(String(localized: "This frame has not been checked against the current plan. Ask the agent to check it, then use it."))
        }
    }

    private static func belongs(_ audit: FrameAudit, to candidate: Candidate) -> Bool {
        audit.shotId == candidate.receipt.shotID && audit.role == candidate.receipt.role
            && audit.renderSha256 == candidate.usage.outputSHA256
    }
}
