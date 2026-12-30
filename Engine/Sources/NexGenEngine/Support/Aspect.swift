import Foundation

/// Aspect-ratio parsing: a Brief's semantic aspect ("16:9", "9:16", …) or its
/// freeform text to one ratio. Port of `core/aspect.py`.
public enum Aspect {
    /// Matches the leading `W:H` (or `WxH` / `W/W` / `W×H`) token in freeform
    /// text. Port of `_OTHER_ASPECT_RE`. `nonisolated(unsafe)`: NSRegularExpression
    /// matching is thread-safe (matches the codebase's shared-static idiom).
    nonisolated(unsafe) private static let otherAspectRegex = try! NSRegularExpression(
        pattern: #"(?<![\w.])(?<!\d,)(\d{1,4}(?:[.,]\d{1,3})?)\s*[:x/×]\s*(\d{1,4}(?:[.,]\d{1,3})?)\b"#
    )

    /// "3:4 (960x1280)" → "3:4". Pixel pairs (960x1280) are reduced to their
    /// semantic ratio via GCD, and "2.39:1" becomes "239:100". Nil when nothing usable. Port of `parse_aspect_freeform`.
    public static func parseFreeform(_ text: String) -> String? {
        guard let (width, height) = freeformSides(text) else { return nil }
        let w = Int((width * 1000).rounded()), h = Int((height * 1000).rounded())
        let g = gcd(w, h)
        return "\(w / g):\(h / g)"
    }

    private static func freeformSides(_ text: String) -> (width: Double, height: Double)? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = otherAspectRegex.firstMatch(in: text, range: range),
              let wRange = Range(match.range(at: 1), in: text),
              let hRange = Range(match.range(at: 2), in: text),
              let width = Double(text[wRange].replacingOccurrences(of: ",", with: ".")),
              let height = Double(text[hRange].replacingOccurrences(of: ",", with: ".")),
              width > 0, height > 0
        else { return nil }
        return (width, height)
    }

    /// Raised when a brief's aspect can't be resolved to a concrete W:H. Port of
    /// `AspectUnresolvable`.
    public struct Unresolvable: Swift.Error, Sendable, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }

    /// A brief's semantic aspect ("3:4" etc.). When `aspectRatio` is "other",
    /// `aspectRatioOther` is parsed. Throws `Unresolvable` when neither yields a
    /// concrete aspect — so the silent-16:9 fallback can never run again. Port of
    /// `resolve_brief_aspect`, taking the two fields directly (the pure engine
    /// has no live Brief object dependency here).
    public static func resolveBriefAspect(aspectRatio: String?, aspectRatioOther: String?) throws -> String {
        guard let aspectRatio else {
            throw Unresolvable("brief has no aspect_ratio field")
        }
        if !aspectRatio.isEmpty, aspectRatio != "other" {
            return aspectRatio
        }
        let freeform = aspectRatioOther ?? ""
        guard let parsed = parseFreeform(freeform) else {
            throw Unresolvable(
                "brief.aspect_ratio=other and aspect_ratio_other=\(freeform.debugDescription) "
                    + "yields no W:H. Re-set the brief with a concrete aspect (e.g. '3:4')."
            )
        }
        return parsed
    }

    /// The picture format a shot orders from its model.
    public enum Order: Sendable, Equatable {
        /// nil when the model states no formats and the shot names none.
        case ratio(String?)
        case refused(String)
    }

    /// Every shot orders the Brief's format, in its model's own spelling; `requested` may only repeat it.
    public static func order(_ requested: String?, brief format: String, offered: [String]) -> Order {
        order(requested, brief: format, typed: nil, offered: offered)
    }

    /// `typed` is what the user wrote for the format "other"; a pixel size there may be rounded like a model's.
    public static func order(_ requested: String?, brief format: String, typed: String?, offered: [String]) -> Order {
        // "auto" lets the model choose, so it is no offer of the Brief's format.
        let known = offered.filter { parseFreeform($0) != nil }
        let size = typed.flatMap(pixelRatio)
        func isFormat(_ text: String) -> Bool {
            if Self.isFormat(text, format) { return true }
            guard let size, let sides = freeformSides(text) else { return false }
            return pixels(size, match: sides.width / sides.height)
        }
        func distance(_ text: String) -> Double {
            guard let size, let sides = freeformSides(text) else { return 0 }
            return abs(log(sides.width / sides.height / size))
        }
        let match = known.first { parseFreeform($0) == parseFreeform(format) }
            ?? known.filter(isFormat).min { distance($0) < distance($1) }
        if match == nil, !known.isEmpty {
            return .refused("The Brief asks for \(format); the chosen model makes \(known.joined(separator: ", ")).")
        }
        if let requested, !isFormat(requested) {
            return .refused("The shot orders \(requested); the Brief asks for \(format).")
        }
        return .ratio(match ?? requested)
    }

    /// Ratios agree only exactly; a pixel size may be rounded.
    private static func isFormat(_ text: String, _ format: String) -> Bool {
        guard let ratio = parseFreeform(text), let wanted = parseFreeform(format) else { return false }
        if ratio == wanted { return true }
        guard let actual = pixelRatio(text), let target = ratioStringToFloat(wanted) else { return false }
        return pixels(actual, match: target)
    }

    /// The ratio of a pixel size; nil for a plain ratio.
    private static func pixelRatio(_ text: String) -> Double? {
        guard let (width, height) = freeformSides(text), min(width, height) >= smallestPixelSide else { return nil }
        return width / height
    }

    /// Smaller sides are terms of a ratio, as in `239:100`.
    private static let smallestPixelSide = 200.0

    /// Whether the ratio of a pixel size is `target` up to the rounding of its sides.
    static func pixels(_ ratio: Double, match target: Double) -> Bool {
        max(ratio / target, target / ratio) <= 1.02
    }

    /// "720:960" / "720x960" → (720, 960). Nil if unparseable. Port of
    /// `_SUPPORTED_RATIO_RE` + `_ratio_string_to_dims`.
    nonisolated(unsafe) private static let supportedRatioRegex = try! NSRegularExpression(
        pattern: #"^(\d+)\s*[:x×]\s*(\d+)$"#
    )

    static func ratioStringToDims(_ s: String) -> (Int, Int)? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let match = supportedRatioRegex.firstMatch(in: trimmed, range: range),
              let wRange = Range(match.range(at: 1), in: trimmed),
              let hRange = Range(match.range(at: 2), in: trimmed),
              let w = Int(trimmed[wRange]), let h = Int(trimmed[hRange])
        else { return nil }
        return (w, h)
    }

    static func ratioStringToFloat(_ s: String) -> Double? {
        guard let (w, h) = ratioStringToDims(s), h != 0 else { return nil }
        return Double(w) / Double(h)
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int {
        var a = abs(a), b = abs(b)
        while b != 0 { (a, b) = (b, a % b) }
        return max(a, 1)
    }
}
