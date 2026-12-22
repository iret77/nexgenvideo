import Foundation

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

    static func editingDisplay(_ raw: String, other: String? = nil) -> String {
        choice(raw, other: other) ?? ""
    }

    static func editedValue(_ display: String, original: String, other: String? = nil) -> String {
        display == editingDisplay(original, other: other) ? original : display
    }

    static func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}
