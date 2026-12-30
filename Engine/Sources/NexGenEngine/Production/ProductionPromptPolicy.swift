import Foundation

public enum ProductionPromptPolicy {
    private struct MovementPattern {
        let category: String
        let expression: NSRegularExpression
        /// Words a person or an object can do as well; the sentence decides who moves.
        var shared: NSRegularExpression?
    }

    private static let movementPatterns: [MovementPattern] = [
        MovementPattern(
            category: "pan",
            expression: Rx.compile(
                #"\b(?:controlled\s+pan|whip[- ]?pan|pan(?:s|ned|ning)\s+(?:left|right|across|around|toward|towards)|(?:camera|lens|view|shot)\s+(?:slowly\s+|gently\s+|smoothly\s+)?pan(?:s|ned|ning)?(?:\s+(?:left|right|across|around|toward|towards))?)\b"#,
                caseInsensitive: true
            ),
            shared: Rx.compile(#"\bpan\s+(?:left|right|across|around|towards?)\b"#, caseInsensitive: true)
        ),
        MovementPattern(
            category: "tilt",
            expression: Rx.compile(
                #"\b(?:controlled\s+tilt|(?:camera|lens|view|shot)\s+(?:slowly\s+|gently\s+|smoothly\s+)?tilt(?:s|ed|ing)?(?:\s+(?:up|down))?)\b"#,
                caseInsensitive: true
            ),
            shared: Rx.compile(#"\btilt(?:s|ed|ing)?\s+(?:up|down)\b"#, caseInsensitive: true)
        ),
        MovementPattern(
            category: "dolly_in",
            expression: Rx.compile(
                #"\b(?:dolly[- ]?in|push-?in|(?:camera|lens|view|shot)\s+(?:slowly\s+|gently\s+|smoothly\s+)?(?:(?:is|was)\s+)?(?:doll(?:y|ies|ied|ying)|push(?:es|ed|ing)?|mov(?:e|es|ed|ing)|glid(?:e|es|ed|ing)|slid(?:e|es|ing)|advanc(?:e|es|ed|ing))\s+(?:in|forward))\b"#,
                caseInsensitive: true
            ),
            shared: Rx.compile(#"\bpush(?:es|ed|ing)?\s+in\b"#, caseInsensitive: true)
        ),
        MovementPattern(
            category: "dolly_out",
            expression: Rx.compile(
                #"\b(?:dolly[- ]?(?:out|back)|pull-?(?:out|back)|(?:camera|lens|view|shot)\s+(?:slowly\s+|gently\s+|smoothly\s+)?(?:(?:is|was)\s+)?(?:doll(?:y|ies|ied|ying)|pull(?:s|ed|ing)?|mov(?:e|es|ed|ing)|glid(?:e|es|ed|ing)|slid(?:e|es|ing)|retreat(?:s|ed|ing)?)\s+(?:out|back|backward))\b"#,
                caseInsensitive: true
            ),
            shared: Rx.compile(#"\bpull(?:s|ed|ing)?\s+(?:out|back)\b"#, caseInsensitive: true)
        ),
        MovementPattern(
            category: "tracking",
            expression: Rx.compile(
                #"\b(?:controlled\s+tracking\s+move|tracking\s+(?:camera|shot)|camera\s+(?:tracks|follows|trucks))\b"#,
                caseInsensitive: true
            ),
            shared: Rx.compile(#"\btrack(?:s|ed|ing)?\s+(?:left|right|forward|back|along|with)\b"#, caseInsensitive: true)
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
                #"\b(?:controlled\s+crane\s+move|camera\s+(?:cranes|booms|jibs)(?:\s+(?:up|down))?)\b"#,
                caseInsensitive: true
            ),
            shared: Rx.compile(#"\bcran(?:e|es|ed|ing)\s+(?:up|down)\b"#, caseInsensitive: true)
        ),
        MovementPattern(
            category: "orbit",
            expression: Rx.compile(
                #"\b(?:controlled\s+orbit|camera\s+(?:orbits|circles|rotates\s+around))\b"#,
                caseInsensitive: true
            ),
            shared: Rx.compile(#"\borbit(?:s|ed|ing)?\s+around\b"#, caseInsensitive: true)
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
                #"\b(?:pedestal\s+(?:move(?:ment)?|shot)|camera\s+(?:rises|lowers|elevates|descends)\s+vertically)\b"#,
                caseInsensitive: true
            ),
            shared: Rx.compile(#"\bpedestal(?:s|ed|ing)?\s+(?:up|down|rise|drop)\b"#, caseInsensitive: true)
        ),
        MovementPattern(
            category: "generic",
            expression: Rx.compile(
                #"\b(?:(?:camera|lens|view|shot|frame)\s+(?:slowly\s+|gently\s+|smoothly\s+)?(?:(?:is|was)\s+)?(?:mov(?:e|es|ed|ing)|travel(?:s|ed|ing)?|glid(?:e|es|ed|ing)|slid(?:e|es|ing)|advanc(?:e|es|ed|ing)|retreat(?:s|ed|ing)?|sweep(?:s|ing)?|swept|arc(?:s|ed|ing)?|doll(?:y|ies|ied|ying)|drift(?:s|ed|ing)?|creep(?:s|ing)?|crept|eas(?:e|es|ed|ing)|float(?:s|ed|ing)?|crawl(?:s|ed|ing)?|swoop(?:s|ed|ing)?|ris(?:e|es|en|ing)|rose|descend(?:s|ed|ing)?)|(?:moving|gliding|sliding|dollying|drifting|floating)\s+camera|controlled\s+camera\s+movement)\b"#,
                caseInsensitive: true
            )
        ),
    ]

    private static let clauseBreak = Rx.compile(#"[,()]|\s[-–—]\s|\b(?:while|as|when|whereas)\b"#, caseInsensitive: true)
    private static let sentenceBreak = Rx.compile(#"[.;:!?\n]"#)
    private static let towardCamera = Rx.compile(
        #"\b(?:in|into|at|to|towards?|for|from|past|facing|near|off|behind)\s+(?:(?:the|a|an|this)\s+)?(?:[\w-]+\s+)?(?:camera|lens|view|shot|frame)\b"#,
        caseInsensitive: true)
    private static let shotContent = Rx.compile(#"\b(?:shot|view)\s+of\b"#, caseInsensitive: true)
    private static let cameraSubject = Rx.compile(#"\b(?:camera|lens|view|shot|frame|we)\b"#, caseInsensitive: true)
    private static let directiveWords = Rx.compile(
        #"^\s*(?:(?:a|an|one|with|slow|gentle|smooth|single|controlled|steady|subtle|quick|fast|soft|slight|long|short|brief|continuous|vertical|horizontal|dramatic|cinematic|the|\w+ly|then|and|now|to|start|begin|finish|end|next|first|before|after)\b[\s-]*)*$"#,
        caseInsensitive: true)
    private static let namesMove = Rx.compile(#"\b(?:a|an|one|with|slow|gentle|smooth|single|controlled|steady|subtle|quick|fast|soft|slight|long|short|brief|continuous|vertical|horizontal|dramatic|cinematic)\s+$"#, caseInsensitive: true)
    private static let ownBody = Rx.compile(#"^\s+(?:of\s+)?(?:her|his|their)\b"#, caseInsensitive: true)
    private static let inflected = Rx.compile(#"^\w+(?:s|ed|ing)\b"#, caseInsensitive: true)
    private static let participle = Rx.compile(#"^\w+ing\b"#, caseInsensitive: true)

    /// Whether the words around a shared movement make the camera move: it is the subject, or nobody is.
    private static func movesCamera(_ match: NSRange, in prompt: String) -> Bool {
        let text = prompt as NSString
        let movement = text.substring(with: match)
        let sentence = pieces(text.substring(to: match.location), sentenceBreak).last ?? ""
        let hasOwner = Rx.search(text.substring(from: match.location + match.length), ownBody)
        let clauses = pieces(sentence, clauseBreak).map { clause in
            let subject = Rx.sub(clause, towardCamera, with: " ")
            return hasOwner ? Rx.sub(subject, shotContent, with: " ") : subject
        }
        let clause = clauses.last ?? ""
        if Rx.search(clause, cameraSubject) { return true }
        let isDirective = Rx.search(clause, directiveWords)
        // "tilts up her chin" is hers; "Tilt up her body" is an order to the camera.
        if hasOwner, !clauses.contains(where: { Rx.search($0, cameraSubject) }) {
            let isOrder = clause.allSatisfy(\.isWhitespace) && !Rx.search(movement, inflected)
            if !isOrder, clauses.contains(where: { !$0.allSatisfy(\.isWhitespace) }) { return false }
        }
        guard isDirective else { return !Rx.search(movement, inflected) && Rx.search(clause, namesMove) }
        guard Rx.search(movement, inflected), !Rx.search(movement, participle),
              let subject = clauses.dropLast().last(where: { !Rx.search($0, directiveWords) }) else { return true }
        return Rx.search(subject, cameraSubject)
    }

    private static func pieces(_ text: String, _ separator: NSRegularExpression) -> [String] {
        let source = text as NSString
        var result: [String] = [], start = 0
        for match in separator.matches(in: text, range: Rx.fullRange(text)) {
            result.append(source.substring(with: NSRange(location: start, length: match.range.location - start)))
            start = match.range.location + match.range.length
        }
        return result + [source.substring(from: start)]
    }

    private static func sharedMovements(_ pattern: MovementPattern, in prompt: String) -> [NSRange] {
        guard let shared = pattern.shared else { return [] }
        let certain = pattern.expression.matches(in: prompt, range: Rx.fullRange(prompt)).map(\.range)
        return shared.matches(in: prompt, range: Rx.fullRange(prompt)).map(\.range).filter { match in
            !certain.contains { NSIntersectionRange($0, match).length > 0 }
        }
    }

    /// Movements the policy lets pass because someone or something else seems to move. Whoever reads the finished prompt decides.
    public static func movementsToRead(in prompt: String) -> [String] {
        let text = prompt as NSString
        return movementPatterns.flatMap { pattern in
            sharedMovements(pattern, in: prompt).filter { !movesCamera($0, in: prompt) }.map { match in
                let before = pieces(text.substring(to: match.location), sentenceBreak).last ?? ""
                return (before + text.substring(with: match)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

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

    private static func detectedMovementOccurrences(
        in prompt: String
    ) -> [(category: String, count: Int)] {
        var detected: [(category: String, count: Int)] = movementPatterns.compactMap { pattern in
            let count = Rx.allGroup0(prompt, pattern.expression).count
                + sharedMovements(pattern, in: prompt).filter { movesCamera($0, in: prompt) }.count
            return count == 0 ? nil : (category: pattern.category, count: count)
        }
        if detected.contains(where: { $0.category != "generic" }) {
            detected.removeAll { $0.category == "generic" }
        }
        return detected
    }
}
