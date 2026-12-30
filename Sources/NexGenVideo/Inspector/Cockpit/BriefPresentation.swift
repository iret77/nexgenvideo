import Foundation
import NexGenEngine

enum BriefPresentation {
    static func choice(_ value: String) -> String {
        switch value {
        case "single_release": String(localized: "Single release")
        case "social_post": String(localized: "Social post")
        case "art_piece": String(localized: "Art piece")
        case "live_action_realistic": String(localized: "Realistic live action")
        case "live_action_stylized": String(localized: "Stylized live action")
        case "3d_cg": String(localized: "3D CG")
        case "2d_animation": String(localized: "2D animation")
        case "with_overlap": String(localized: "Before and after every shot")
        case "back_to_back": String(localized: "Only at fades")
        case "section": String(localized: "Per song section")
        case "generic": String(localized: "Standard")
        case "multicam": String(localized: "Multicamera")
        case "other": String(localized: "Other…")
        default: value.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func choice(_ value: String?, other: String?, display: (String) -> String = choice) -> String? {
        guard let value = nonempty(value) else { return nil }
        if value == "other" { return nonempty(other) ?? String(localized: "Not specified") }
        return display(value)
    }

    static func choices(_ values: [String], other: String?) -> String {
        values.compactMap { choice($0, other: other) }.joined(separator: ", ")
    }

    /// What the Mission field holds: a listed mission by its stored value, or the user's own words, even when they
    /// spell a stored value.
    enum MissionDraft: Equatable, Sendable {
        case listed(String)
        case own(String)
    }

    static func missionDraft(_ mission: String, other: String?) -> MissionDraft {
        mission == Mission.other.rawValue ? .own(other ?? "") : .listed(mission)
    }

    static func missionDisplay(_ draft: MissionDraft) -> String {
        switch draft {
        case .listed(let value): choice(value)
        case .own(let text): text
        }
    }

    /// The draft for typed text: the shown draft unchanged, a listed mission by its shown name, else the user's own words.
    static func editedMission(_ text: String, current: MissionDraft) -> MissionDraft {
        if text == missionDisplay(current) { return current }
        return listedMissions.first { choice($0) == text }.map(MissionDraft.listed) ?? .own(text)
    }

    /// The changed Brief fields of a Mission edit: a listed mission, the detail alone, or both when the mission becomes the user's own.
    static func missionEdits(_ draft: MissionDraft, mission: String, other: String?) -> [(field: String, value: String)] {
        let recorded = missionDraft(mission, other: other)
        if missionDisplay(draft) == missionDisplay(recorded) { return [] }
        switch draft {
        case .listed(let value): return [("mission", value)]
        case .own(""): return [("mission", "")]
        case .own(let text) where mission == Mission.other.rawValue: return [("mission_other", text)]
        case .own(let text): return [("mission", Mission.other.rawValue), ("mission_other", text)]
        }
    }

    private static let listedMissions = Mission.allCases.filter { $0 != .other }.map(\.rawValue)

    static func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}
