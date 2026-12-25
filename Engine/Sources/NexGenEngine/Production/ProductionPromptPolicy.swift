import Foundation

public enum ProductionPromptPolicy {
    private struct MovementPattern {
        let category: String
        let expression: NSRegularExpression
    }

    private static let movementPatterns: [MovementPattern] = [
        MovementPattern(
            category: "pan",
            expression: Rx.compile(
                #"\b(?:controlled\s+pan|whip[- ]?pan|pan(?:s|ned|ning)?\s+(?:left|right|across|around|toward|towards)|(?:camera|lens|view|shot)\s+(?:slowly\s+|gently\s+|smoothly\s+)?pan(?:s|ned|ning)?(?:\s+(?:left|right|across|around|toward|towards))?)\b"#,
                caseInsensitive: true
            )
        ),
        MovementPattern(
            category: "tilt",
            expression: Rx.compile(
                #"\b(?:controlled\s+tilt|tilt(?:s|ed|ing)?\s+(?:up|down)|(?:camera|lens|view|shot)\s+(?:slowly\s+|gently\s+|smoothly\s+)?tilt(?:s|ed|ing)?(?:\s+(?:up|down))?)\b"#,
                caseInsensitive: true
            )
        ),
        MovementPattern(
            category: "dolly_in",
            expression: Rx.compile(
                #"\b(?:(?:dolly|push)[- ]?in|(?:camera|lens|view|shot)\s+(?:slowly\s+|gently\s+|smoothly\s+)?(?:(?:is|was)\s+)?(?:doll(?:y|ies|ied|ying)|push(?:es|ed|ing)?|mov(?:e|es|ed|ing)|glid(?:e|es|ed|ing)|slid(?:e|es|ing)|advanc(?:e|es|ed|ing))\s+(?:in|forward))\b"#,
                caseInsensitive: true
            )
        ),
        MovementPattern(
            category: "dolly_out",
            expression: Rx.compile(
                #"\b(?:(?:dolly|pull)[- ]?(?:out|back)|(?:camera|lens|view|shot)\s+(?:slowly\s+|gently\s+|smoothly\s+)?(?:(?:is|was)\s+)?(?:doll(?:y|ies|ied|ying)|pull(?:s|ed|ing)?|mov(?:e|es|ed|ing)|glid(?:e|es|ed|ing)|slid(?:e|es|ing)|retreat(?:s|ed|ing)?)\s+(?:out|back|backward))\b"#,
                caseInsensitive: true
            )
        ),
        MovementPattern(
            category: "tracking",
            expression: Rx.compile(
                #"\b(?:controlled\s+tracking\s+move|tracking\s+(?:camera|shot)|track(?:s|ed|ing)?\s+(?:left|right|forward|back|along|with)|camera\s+(?:tracks|follows|trucks))\b"#,
                caseInsensitive: true
            )
        ),
        MovementPattern(
            category: "handheld",
            // "a handheld microphone" is a prop, not a camera movement.
            expression: Rx.compile(
                #"\b(?:controlled\s+handheld\s+movement|handheld\s+(?:camera(?:work)?|movement|drift|sway|shot)|(?<!\ba\s)(?<!\bthe\s)(?<!\bhis\s)(?<!\bher\s)(?<!\btheir\s)(?<!'s\s)handheld(?!\s+(?:mic(?:rophone)?|phone|lamp|torch|lantern|fan|radio)s?\b)|shaky[- ]?cam)\b"#,
                caseInsensitive: true
            )
        ),
        MovementPattern(
            category: "crane",
            expression: Rx.compile(
                #"\b(?:controlled\s+crane\s+move|crane(?:s|d|ing)?\s+(?:up|down)|camera\s+(?:cranes|booms|jibs)(?:\s+(?:up|down))?)\b"#,
                caseInsensitive: true
            )
        ),
        MovementPattern(
            category: "orbit",
            expression: Rx.compile(
                #"\b(?:controlled\s+orbit|orbit(?:s|ed|ing)?\s+around|camera\s+(?:orbits|circles|rotates\s+around)|(?:camera|lens|view|shot|frame)\s+(?:slowly\s+|gently\s+|smoothly\s+)?arc(?:s|ed|ing)?)\b"#,
                caseInsensitive: true
            )
        ),
        MovementPattern(
            category: "zoom",
            expression: Rx.compile(
                #"\b(?:controlled\s+optical\s+zoom|zoom(?:s|ed|ing)?[- ]?(?:in|out)|(?:camera|lens|view|shot)\s+zoom(?:s|ed|ing)?(?:[- ]?(?:in|out))?)\b"#,
                caseInsensitive: true
            )
        ),
        MovementPattern(
            category: "pedestal",
            expression: Rx.compile(
                #"\b(?:pedestal(?:\s+(?:up|down|rise|drop))?|camera\s+(?:lowers|elevates)\s+vertically|(?:camera|lens|view|shot|frame)\s+(?:slowly\s+|gently\s+|smoothly\s+)?(?:(?:is|was)\s+)?(?:ris(?:e|es|en|ing)|rose|descend(?:s|ed|ing)?))\b"#,
                caseInsensitive: true
            )
        ),
        MovementPattern(
            category: "generic",
            expression: Rx.compile(
                #"\b(?:(?:camera|lens|view|shot|frame)\s+(?:slowly\s+|gently\s+|smoothly\s+)?(?:(?:is|was)\s+)?(?:mov(?:e|es|ed|ing)|travel(?:s|ed|ing)?|glid(?:e|es|ed|ing)|slid(?:e|es|ing)|advanc(?:e|es|ed|ing)|retreat(?:s|ed|ing)?|sweep(?:s|ing)?|swept|doll(?:y|ies|ied|ying)|drift(?:s|ed|ing)?|creep(?:s|ing)?|crept|eas(?:e|es|ed|ing)|float(?:s|ed|ing)?|crawl(?:s|ed|ing)?|swoop(?:s|ed|ing)?)|(?:moving|gliding|sliding|dollying|drifting|floating)\s+camera|controlled\s+camera\s+movement)\b"#,
                caseInsensitive: true
            )
        ),
    ]

    public static func stillPromptViolations(_ prompt: String) -> [String] {
        detectedMovementOccurrences(in: prompt).map {
            "still prompt contains camera movement category '\($0.category)'"
        }
    }

    /// Camera policy for a video prompt. The camera is a model-owned axis: a prompt states either
    /// exactly the approved movement once (steered) or no camera movement at all. `projectsCamera` is
    /// the compiler's steering decision; a gate that does not know it passes nil and admits either form.
    public static func videoPromptViolations(
        _ prompt: String,
        expectedMovement: CameraMovement?,
        expectedMovementDetail: String?,
        projectsCamera: Bool? = nil
    ) -> [String] {
        guard projectsCamera != true else {
            return approvedMovementViolations(prompt, expectedMovement: expectedMovement,
                                              expectedMovementDetail: expectedMovementDetail)
        }
        if projectsCamera == nil, let expectedMovement {
            let approved = Rx.compile(
                Rx.escape(expectedMovement.promptProse(detail: expectedMovementDetail)),
                caseInsensitive: true
            )
            if !Rx.allGroup0(prompt, approved).isEmpty {
                return approvedMovementViolations(prompt, expectedMovement: expectedMovement,
                                                  expectedMovementDetail: expectedMovementDetail)
            }
        }
        let unsteered = detectedMovementOccurrences(in: prompt)
        guard unsteered.isEmpty else {
            let labels = unsteered.map {
                $0.count == 1 ? $0.category : "\($0.category) (\($0.count)x)"
            }
            return [
                "video prompt states camera movement without a steering reason: "
                    + labels.joined(separator: ", "),
            ]
        }
        return []
    }

    private static func approvedMovementViolations(
        _ prompt: String,
        expectedMovement: CameraMovement?,
        expectedMovementDetail: String?
    ) -> [String] {
        guard let expectedMovement else { return [] }
        let second = secondMovements(in: expectedMovementDetail ?? "", beside: expectedMovement)
        guard second.isEmpty else {
            return [
                "the planned camera detail names a second camera movement beside \(expectedMovement.rawValue): "
                    + second.joined(separator: ", ")
                    + ". A shot has one camera movement; change it in the Shot Planning",
            ]
        }
        let approvedDirective = expectedMovement.promptProse(detail: expectedMovementDetail)
        let approvedExpression = Rx.compile(
            Rx.escape(approvedDirective),
            caseInsensitive: true
        )
        let approvedCount = Rx.allGroup0(prompt, approvedExpression).count
        guard approvedCount == 1 else {
            return [
                approvedCount == 0
                    ? "video prompt is missing the exact approved camera movement"
                    : "video prompt repeats the approved camera movement \(approvedCount) times",
            ]
        }
        let remainder = Rx.sub(prompt, approvedExpression, with: "")
        let outsidePlan = detectedMovementOccurrences(in: remainder)
        guard outsidePlan.isEmpty else {
            let labels = outsidePlan.map {
                $0.count == 1 ? $0.category : "\($0.category) (\($0.count)x)"
            }
            return [
                "video prompt contains camera movement outside the approved plan: "
                    + labels.joined(separator: ", "),
            ]
        }
        return []
    }

    /// Movements a planned detail names beyond its own; a phrase that only says the camera moves names none.
    private static func secondMovements(in detail: String, beside movement: CameraMovement) -> [String] {
        let named = detectedMovementOccurrences(in: detail)
        let own: Set<String>
        switch movement {
        case .static: return named.map(\.category)
        case .other: return named.count > 1 || named.contains { $0.count > 1 } ? named.map(\.category) : []
        case .pan: own = ["pan"]
        case .tilt: own = ["tilt"]
        case .dollyIn: own = ["dolly_in"]
        case .dollyOut: own = ["dolly_out"]
        case .tracking: own = ["tracking"]
        case .handheld: own = ["handheld"]
        case .crane: own = ["crane", "pedestal"]
        case .orbit: own = ["orbit"]
        case .zoom: own = ["zoom"]
        }
        return named.filter { $0.category != "generic" && (!own.contains($0.category) || $0.count > 1) }.map(\.category)
    }

    private static func detectedMovementOccurrences(
        in prompt: String
    ) -> [(category: String, count: Int)] {
        var detected: [(category: String, count: Int)] = movementPatterns.compactMap { pattern in
            let count = Rx.allGroup0(prompt, pattern.expression).count
            return count == 0 ? nil : (category: pattern.category, count: count)
        }
        if detected.contains(where: { $0.category != "generic" }) {
            detected.removeAll { $0.category == "generic" }
        }
        return detected
    }
}
