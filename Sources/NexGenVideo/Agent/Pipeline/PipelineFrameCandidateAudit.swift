import Foundation
import NexGenEngine

/// From knowledge 3.8.2 on every recorded still is audited before the director can choose it. The audit belongs
/// to the image file, so neither a corrected still nor identical bytes in another frame inherit one.
enum PipelineFrameCandidateAudit {
    typealias Candidate = PipelineProductionFrameCandidates.Candidate

    static func isRecorded(_ candidate: Candidate, dataRoot: URL) -> Bool {
        let path = FrameAuditFile.audit.path(shotId: candidate.receipt.shotID, role: candidate.receipt.role,
            image: file(of: candidate, dataRoot: dataRoot), sha256: candidate.usage.outputSHA256, dataRoot: dataRoot)
        return FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path)
    }

    static func load(_ candidate: Candidate, dataRoot: URL) throws -> FrameAudit? {
        guard let audit = try loadFrameAudit(dataRoot: dataRoot, shotId: candidate.receipt.shotID, role: candidate.receipt.role,
            image: file(of: candidate, dataRoot: dataRoot), sha256: candidate.usage.outputSHA256) else { return nil }
        guard audit.shotId == candidate.receipt.shotID, audit.role == candidate.receipt.role,
              audit.renderSha256 == candidate.usage.outputSHA256 else {
            throw GateBlocked("The stored frame audit belongs to another image. Inspect and audit this image again.")
        }
        return audit
    }

    /// Requires that `image` is a recorded candidate of the frame.
    static func requireRecorded(_ image: URL, shotID: String, role: String, dataRoot: URL) throws {
        let project = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot).header.projectID
        let index = try PipelineProductionFrameCandidates.load(shotID: shotID, role: role, project: project, dataRoot: dataRoot)
        guard try index.candidates.contains(where: {
            isFile(of: try PipelineProductionFrameCandidates.candidate($0, index: index, dataRoot: dataRoot), image, dataRoot: dataRoot)
        }) else {
            throw GateBlocked("Audit the recorded still: call record_render for this image first, then pass its returned output as path.")
        }
    }

    static func isFile(of candidate: Candidate, _ image: URL, dataRoot: URL) -> Bool {
        file(of: candidate, dataRoot: dataRoot).path == image.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func file(of candidate: Candidate, dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent(candidate.receipt.frame.path).standardizedFileURL.resolvingSymlinksInPath()
    }

    /// Requires the complete, current audit of exactly this candidate.
    static func requireComplete(_ candidate: Candidate, dataRoot: URL) throws {
        do {
            guard let audit = try load(candidate, dataRoot: dataRoot),
                  try ProjectLocalFile.resolve(audit.renderPath, dataRoot: dataRoot)
                    == ProjectLocalFile.resolve(candidate.receipt.frame.path, dataRoot: dataRoot) else {
                throw GateBlocked("No audit of this candidate is recorded.")
            }
            try FrameAuditExpectations.requireCurrent(audit, dataRoot: dataRoot)
        } catch {
            throw GateBlocked(String(localized: "This frame has not been checked against the current plan. Ask the agent to check it, then use it."))
        }
    }
}
