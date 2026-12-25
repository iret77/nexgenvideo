import Foundation
import NexGenEngine

enum PipelineMusicvideoPromptContextV2 {
    static func current(projection: ProductionPlanProjectionV1, dataRoot: URL) throws -> MusicvideoProductionExtensionV2? {
        guard projection.executionPlan.extensionReferences.contains(where: { $0.id == MusicvideoProductionExtensionV2.artifactID }) else { return nil }
        return try MusicvideoProductionExtensionStoreV2.requireCurrent(projection: projection, dataRoot: dataRoot)
    }

    static func visual(music: MusicvideoProductionExtensionV2, shotID: String, still: Bool) -> [String] {
        let arc = visualArcDirectives(visualArc: music.visualArc, shotID: shotID)
        guard still else { return arc + coverageDirectives(coverage: music.coverage, shotID: shotID) }
        let coverage = music.coverage.flatMap { item in
            item.evidence.filter { $0.shotIDs.contains(shotID) && !item.approvedExceptionRoleIDs.contains($0.roleID) }.map { evidence in
                var visible: [String] = []
                if evidence.showsFullBody { visible.append("the full body") }
                if evidence.showsFloorContact { visible.append("floor contact") }
                if evidence.showsHandsAndOrientation { visible.append("hands and orientation") }
                if let instrument = evidence.instrumentID { visible.append("instrument " + instrument) }
                return "Approved performance reference for role \(evidence.roleID): preserve \(visible.joined(separator: ", ")) in this boundary still. Continuous performance and musical synchronization are judged on the rendered take."
            }
        }
        return arc + coverage
    }

    static func performance(music: MusicvideoProductionExtensionV2, shotID: String, audioLabel: String?) throws -> [String] {
        guard let segment = music.performanceSegments.first(where: { $0.draft.shotIDs.contains(shotID) })?.draft else { return [] }
        guard let audioLabel, !audioLabel.isEmpty else {
            throw GateBlocked("The exact approved original-song phrase is missing from this performance shot's compiled inputs.")
        }
        // The host's own sentences carry no prohibition word: the prompt lint allows one negation, and it belongs to the agent.
        var result = ["\(audioLabel) is the exact approved original-song phrase and the only song audio of this shot. Use it for \(segment.purpose.rawValue.replacingOccurrences(of: "_", with: " "))."]
        if segment.purpose == .performedSong {
            for owner in segment.mouthOwnership {
                let start = owner.timelineStartSeconds - segment.timelineStartSeconds
                let end = owner.timelineEndSeconds - segment.timelineStartSeconds
                result.append("Within the supplied phrase, from \(seconds(start))s to \(seconds(end))s only performer \(owner.performerID) mouths voice \(owner.voiceID). These times run on the phrase's own clock, which starts with the phrase.")
            }
            let owners = Set(segment.mouthOwnership.map(\.performerID))
            let silent = segment.performerIDs.filter { !owners.contains($0) }
            if !silent.isEmpty { result.append("These visible performers keep their mouths closed during this phrase: " + silent.joined(separator: ", ") + ".") }
        }
        return result
    }

    private static func visualArcDirectives(
        visualArc: MusicVisualArcDraftV1,
        shotID: String
    ) -> [String] {
        visualArc.sections.filter { $0.shotIDs.contains(shotID) }.flatMap { section in
            [
                "Song section \(section.sectionID) has musical function \(section.musicalFunction) and visual function \(section.visualFunction).",
                "Its approved motif IDs are \(section.motifIDs.joined(separator: ", ")). \(section.changeExplanation)",
            ] + (section.constants + section.variations).map { parameter in
                "Approved song-arc \(parameter.kind.rawValue) for \(parameter.targetID): \(parameter.value). Purpose: \(parameter.rationale)"
            }
        }
    }

    private static func coverageDirectives(
        coverage: [MusicPerformanceCoverageItemV1],
        shotID: String
    ) -> [String] {
        coverage.flatMap { item in
            item.evidence.filter { $0.shotIDs.contains(shotID) }.map { evidence in
                var requirements = [
                    "hold role \(evidence.roleID) continuously for at least \(format(evidence.minimumContinuousSeconds))s",
                ]
                if item.kind == .dance, evidence.showsFullBody {
                    requirements.append("keep the full body visible")
                }
                if item.kind == .dance, evidence.showsFloorContact {
                    requirements.append("keep floor contact visible")
                }
                if let instrumentID = evidence.instrumentID {
                    requirements.append("keep instrument \(instrumentID), the player's hands, and orientation visible")
                }
                return "Approved \(item.kind.rawValue) coverage: \(requirements.joined(separator: "; "))."
            }
        }
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.3f", value)
    }

    private static func seconds(_ value: Double) -> String { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value) }
}
