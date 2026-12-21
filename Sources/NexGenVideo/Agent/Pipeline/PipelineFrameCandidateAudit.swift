import Foundation
import NexGenEngine

/// From knowledge 3.8.2 on every recorded still is audited before the director can choose it. Its audit is
/// kept per exact image, so a corrected still never inherits one and the current frame keeps its own.
enum PipelineFrameCandidateAudit {
    static func path(imageSHA256: String) -> String { "frames/audits/" + imageSHA256 + ".audit.yaml" }

    static func load(imageSHA256: String, dataRoot: URL) throws -> FrameAudit? {
        let path = path(imageSHA256: imageSHA256)
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path) else { return nil }
        let audit = try YAMLCoding.decode(FrameAudit.self, from: ProjectLocalFile.resolve(path, dataRoot: dataRoot))
        guard audit.renderSha256 == imageSHA256 else {
            throw GateBlocked("The stored frame audit belongs to another image. Inspect and audit this image again.")
        }
        return audit
    }

    static func save(_ audit: FrameAudit, dataRoot: URL) throws {
        _ = try ProjectLocalFile.ensureDirectory("frames/audits", dataRoot: dataRoot)
        try YAMLCoding.encode(audit).write(to: dataRoot.appendingPathComponent(path(imageSHA256: audit.renderSha256)),
                                           atomically: true, encoding: .utf8)
    }

    /// Requires that the image is a recorded candidate of this frame.
    static func requireRecorded(shotID: String, role: String, imageSHA256: String, image: URL, dataRoot: URL) throws {
        let project = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot).header.projectID
        let index = try PipelineProductionFrameCandidates.load(shotID: shotID, role: role, project: project, dataRoot: dataRoot)
        let recorded = try index.candidates.contains { reference in
            let candidate = try PipelineProductionFrameCandidates.candidate(reference, index: index, dataRoot: dataRoot)
            return try candidate.usage.outputSHA256 == imageSHA256
                && ProjectLocalFile.resolve(candidate.receipt.frame.path, dataRoot: dataRoot).resolvingSymlinksInPath().path == image.path
        }
        guard recorded else {
            throw GateBlocked("Audit the recorded still: call record_render for this image first, then pass its returned output as path.")
        }
    }

    /// The complete audit of exactly this candidate, as the file the Frames gate reads.
    static func selected(_ candidate: PipelineProductionFrameCandidates.Candidate, dataRoot: URL) throws -> (path: String, bytes: Data) {
        let shotID = candidate.receipt.shotID, role = candidate.receipt.role
        do {
            guard let audit = try load(imageSHA256: candidate.usage.outputSHA256, dataRoot: dataRoot),
                  audit.shotId == shotID, audit.role == role,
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
}
