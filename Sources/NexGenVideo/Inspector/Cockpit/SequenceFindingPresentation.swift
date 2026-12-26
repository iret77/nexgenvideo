import Foundation
import NexGenEngine

/// What a film review finding shows: how much it weighs, its still and where it is in the film.
enum SequenceFindingPresentation {
    /// Only a blocking finding without a resolution keeps the film from delivery.
    static func weight(_ finding: SequenceReviewFindingV1, resolution: String?) -> RenderReviewPresentation.Row.Weight {
        guard finding.severity == .blocking else { return .note }
        let resolved = resolution?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        return resolved ? .accepted : .blocking
    }

    /// The still of the review film at the finding's first frame.
    static func still(_ finding: SequenceReviewFindingV1, reel: CanonicalArtifactReferenceV1, timebase: RationalTimebaseV1,
                      dataRoot: URL) -> ProductionPicture {
        let frameTicks = timebase.ticksPerSecond * timebase.fpsDenominator / timebase.fpsNumerator
        return .init(root: dataRoot, path: reel.path, sha256: reel.sha256,
            range: .init(timebase: timebase, startTicks: Int64(finding.startFrame) * frameTicks, durationTicks: 1))
    }

    /// The shots the finding names, in film order; without any, the only shot visible at its first frame.
    static func shotNumbers(_ finding: SequenceReviewFindingV1, shotIDs: [String], clips: [ProductionSequenceEDLV2.Clip],
                            visibleClipIDs: Set<String>, outputStart: Int) -> [Int] {
        let named = shotIDs.indices.filter { finding.shotIDs.contains(shotIDs[$0]) }.map { $0 + 1 }
        guard named.isEmpty else { return named }
        let frame = outputStart + finding.startFrame
        let shown = Set(clips.filter {
            visibleClipIDs.contains($0.clipID) && $0.startFrame <= frame && frame < $0.startFrame + $0.durationFrames
        }.compactMap(\.shotID))
        guard shown.count == 1, let index = shotIDs.firstIndex(where: shown.contains) else { return [] }
        return [index + 1]
    }

    static func place(_ finding: SequenceReviewFindingV1, shotNumbers: [Int], framesPerSecond: Double) -> String {
        ([PackSurfaceFormat.mmss(Double(finding.startFrame) / framesPerSecond)]
            + shotNumbers.prefix(1).map { String(localized: "Shot \($0)") }).joined(separator: " · ")
    }

    static func range(_ finding: SequenceReviewFindingV1, framesPerSecond: Double) -> String {
        let start = PackSurfaceFormat.position(Double(finding.startFrame) / framesPerSecond)
        let end = PackSurfaceFormat.position(Double(finding.endFrame) / framesPerSecond)
        return String(localized: "\(start)–\(end), frames \(String(finding.startFrame))–\(String(finding.endFrame))")
    }
}
