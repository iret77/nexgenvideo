import Foundation

/// The pack's axis scores as plain sentences.
enum PatternFitPresentation {
    typealias Model = PatternRecommendationsModel

    /// The strongest reason for or against a pattern: the axis that weighs most for its verdict.
    static func strongestReason(_ result: Model.Recommendation, ranked: Bool) -> String {
        if result.excluded { return result.exclusionReasons.first.map(capitalized) ?? result.why }
        if ranked, result.fitBand == "provisional", let warning = result.warnings.last { return warning }
        let axes = result.dimensions.flatMap(\.axes)
        let order = result.fitBand == "weak" ? ["conflict", "ideal", "compatible"] : ["ideal", "compatible", "conflict"]
        for resolution in order {
            let candidates = axes.filter { $0.resolution == resolution }
            guard let weight = candidates.map(\.globalWeight).max(),
                  let axis = candidates.first(where: { $0.globalWeight == weight }), let text = sentence(axis) else { continue }
            return text
        }
        return result.why
    }

    /// A strength or warning of the pack as a sentence; text that names none of the result's axes stays as it is.
    static func readable(_ text: String, in result: Model.Recommendation?) -> String {
        let axes = result?.dimensions.flatMap(\.axes) ?? []
        return axes.first { "\($0.axis): \($0.explanation)" == text }.flatMap(sentence) ?? capitalized(text)
    }

    private static func sentence(_ axis: Model.Axis) -> String? {
        let name = title(axis.axis)
        let subject = projectValue(axis).map { "\(name) (\($0))" } ?? name
        return switch axis.resolution {
        case "ideal": String(localized: "Fits the \(subject).")
        case "compatible": String(localized: "Can work with the \(subject).")
        case "conflict": String(localized: "Works against the \(subject).")
        default: nil
        }
    }

    private static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    private static func title(_ axis: String) -> String {
        switch axis {
        case "affect": String(localized: "mood")
        case "perceived_bpm": String(localized: "tempo")
        case "onset_density_hz": String(localized: "note density")
        case "vfx_complexity": String(localized: "VFX complexity")
        case "budget_tier": String(localized: "budget")
        default: axis.replacingOccurrences(of: "_", with: " ")
        }
    }

    /// The project's value the pack names before the arrow; a bare number says nothing without its scale.
    private static func projectValue(_ axis: Model.Axis) -> String? {
        let parts = axis.explanation.components(separatedBy: " → ")
        guard parts.count == 2, var value = parts.first else { return nil }
        if value.hasPrefix("dominant ") { value.removeFirst("dominant ".count) }
        guard !value.isEmpty, Double(value) == nil else { return nil }
        return value.replacingOccurrences(of: "_", with: " ")
    }
}
