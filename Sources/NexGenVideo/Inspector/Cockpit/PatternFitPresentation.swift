import Foundation

/// The pack's axis scores as plain sentences.
enum PatternFitPresentation {
    typealias Model = PatternRecommendationsModel

    /// The strongest reason for or against a pattern, measured like the pack's index: an axis counts with its weight times its score.
    static func strongestReason(_ result: Model.Recommendation, ranked: Bool) -> String {
        if result.excluded { return result.exclusionReasons.first.map(capitalized) ?? String(localized: "Excluded from this comparison.") }
        if ranked, result.fitBand == "provisional", let warning = result.warnings.last { return warning }
        let axes = result.dimensions.flatMap(\.axes)
        func strongest(_ resolutions: Set<String>, by share: (Double) -> Double) -> String? {
            func impact(_ axis: Model.Axis) -> Double { axis.score.map { axis.globalWeight * share($0) } ?? 0 }
            let scored = axes.filter { $0.score != nil && resolutions.contains($0.resolution) }
            return scored.max { impact($0) < impact($1) }.flatMap(sentence)
        }
        let gain: (Double) -> Double = { $0 }, loss: (Double) -> Double = { 1 - $0 }
        let match = strongest(["ideal", "compatible"], by: gain)
        // A conflict also costs a penalty and caps the index, so it comes before any other loss.
        let against = strongest(["conflict"], by: loss) ?? strongest(["stretch", "unlisted"], by: loss)
        let reason = result.fitBand == "weak" ? against ?? match : match ?? strongest(["stretch"], by: gain) ?? against
        return reason ?? String(localized: "Too little is known to compare this pattern.")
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
        case "stretch": String(localized: "A stretch for the \(subject).")
        case "unlisted": String(localized: "Says nothing about the \(subject).")
        case "conflict": String(localized: "Works against the \(subject).")
        default: nil
        }
    }

    private static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    private static func title(_ axis: String) -> String {
        switch axis {
        case "affect": String(localized: "mood")
        case "perceived_bpm": String(localized: "tempo")
        case "onset_density_hz": String(localized: "onset density")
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
