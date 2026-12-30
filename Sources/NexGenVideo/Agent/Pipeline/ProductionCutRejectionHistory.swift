import Foundation
import NexGenEngine

/// Rejected cuts as blocking findings of the immutable film review, so a rejection outlives its cut check file.
enum ProductionCutRejectionHistory {
    private static let prefix = "rejected-cut-"

    static func isRejection(_ finding: SequenceReviewFindingV1) -> Bool { finding.id.hasPrefix(prefix) }

    /// The observations a review still holds against its cuts, by cut frame.
    static func open(in review: ProductionSequenceReviewV2) -> [Int: String] {
        let resolved = Set(review.findingResolutions.map(\.findingID))
        return Dictionary(review.findings.filter { isRejection($0) && !resolved.contains($0.id) }
            .map { ($0.startFrame, $0.evidence) }, uniquingKeysWith: { $1 })
    }

    /// The rejections of the previous review and of these rows. A changed decision resolves the old one with its new observation.
    static func record(rows: [ProductionCutChecksV1.Cut], previous: ProductionSequenceReviewV2?)
        -> (findings: [SequenceReviewFindingV1], resolutions: [ProductionSequenceReviewV2.FindingResolution]) {
        var findings = (previous?.findings ?? []).filter(isRejection)
        for row in rows where row.verdict == .reject {
            let finding = finding(row)
            if !findings.contains(where: { $0.id == finding.id }) { findings.append(finding) }
        }
        let earlier = Dictionary((previous?.findingResolutions ?? []).map { ($0.findingID, $0) }, uniquingKeysWith: { $1 })
        let resolutions = findings.compactMap { finding -> ProductionSequenceReviewV2.FindingResolution? in
            guard let row = rows.first(where: { $0.cut.cutFrame == finding.startFrame }) else { return earlier[finding.id] }
            if row.verdict == .reject, row.observation == finding.evidence { return nil }
            return earlier[finding.id] ?? .init(findingID: finding.id, reason: row.observation)
        }
        return (findings, resolutions)
    }

    private static func finding(_ row: ProductionCutChecksV1.Cut) -> SequenceReviewFindingV1 {
        let shots = [row.cut.outgoingShotID, row.cut.incomingShotID].compactMap { $0 }
        return .init(id: prefix + "\(row.cut.cutFrame)-" + String(FileDigest.sha256(of: Data(row.observation.utf8)).prefix(16)),
            scope: .wholePlayback, category: .actionAndTransition, severity: .blocking,
            shotIDs: row.cut.isInsideShot ? Array(shots.prefix(1)) : shots,
            startFrame: row.cut.cutFrame, endFrame: row.cut.cutFrame + 1, evidence: row.observation,
            recommendedAction: .localRepair, provenance: .init(kind: .nativeUser, reviewerID: "native-sequence-review"))
    }
}

extension ProductionSequenceReviewV2 {
    /// The findings the reviewer wrote; rejected cuts are shown and decided at their cut.
    var writtenFindings: [SequenceReviewFindingV1] { findings.filter { !ProductionCutRejectionHistory.isRejection($0) } }
}
