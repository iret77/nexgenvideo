import Foundation
import Testing
@testable import NexGenEngine

/// Native Swift ports of the linter/compliance/ledger test cases from
/// engine/tests/test_prompt.py + test_ledger_prompt.py. These assert behavior
/// (codes/severities) rather than byte-exact strings — the byte-exact bar is
/// PromptGoldenTests.
@Suite("PromptLinter")
struct PromptLinterTests {
    // MARK: - builder / dispatcher (test_prompt.py)

    @Test("build_image_prompt strips slop and frames negatives positively")
    func buildImageStripsSlopFramesPositively() throws {
        let payload = PromptPayload(
            subject: "a weathered detective standing in a doorway, arrested mid-step",
            setting: "a dim office, blinds half-drawn",
            camera: "static eye-level camera",
            style: "muted noir illustration",
            light: "warm morning light from the left, long soft shadow",
            negatives: ["no text"]
        )
        let out = try PromptGenerator.buildImagePrompt(modelID: "openai:gpt-image-2", payload: payload)
        #expect(!out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(out.contains("lettering only where the scene itself carries it") && !out.contains("untyped"))
        #expect(!out.lowercased().contains("no text"))
    }

    @Test("build_video_prompt emits reference tags and total")
    func buildVideoEmitsReferenceTags() throws {
        let payload = PromptPayload(
            subject: "@Image1 waves while the camera holds",
            light: "soft overcast daylight",
            durationS: 6.0,
            aspectRatio: "16:9"
        )
        let out = PromptGenerator.buildVideoPrompt(
            modelID: "runway:seedance-2", payload: payload,
            referenceTags: [ReferenceTag(role: "character", bibleId: "hero", hint: "the hero")]
        )
        #expect(out.contains("@Image1"))
        #expect(out.contains("Total: 6s"))
    }

    // MARK: - lint_prompt (test_prompt.py)

    @Test("a short prompt passes, a prompt without a subject is blocked whatever its length")
    func lintBlocksAMissingSubjectNotAShortPrompt() {
        for prompt in ["a red fox", "Fox.", "ACTION: a lighthouse at dawn."] {
            #expect(!PromptLinter.hasBlocking(PromptLinter.lintPrompt(prompt)), "\(prompt)")
        }
        #expect(!PromptLinter.hasBlocking(PromptLinter.lintPrompt("ACTION: a fox.", subject: "a fox")))
        #expect(PromptLinter.lintPrompt("  \n").map(\.code) == ["PROMPT_WITHOUT_SUBJECT"])
        let framed = "Subject:\n\n\nUse case:\nvideo keyframe (end-position anchor frame)"
        for subject in ["", "a stunning, cinematic masterpiece", "very fast", "Please make it beautiful.", "..."] {
            let blocking = PromptLinter.lintPrompt(framed, subject: subject).filter { $0.severity == .error }
            #expect(blocking.map(\.code) == ["PROMPT_WITHOUT_SUBJECT"], "\(subject)")
            #expect(blocking.first?.message.contains("Describe who or what is seen") == true)
        }
    }

    @Test("every finding names the passage and what to change", arguments: [
        ("Style: noir. A fox in soft light. Style: comic.", "DOUBLE_STYLE_TAG", "\"Style:\" appears 2 times. Keep one style line"),
        ("A fast red fox in soft light.", "HARD_BLOCK_TOKEN", "\"fast\" makes the motion jitter. Describe the movement"),
        ("Please show a red fox in soft light.", "META_INSTRUCTION_SURVIVED", "\"Please\" is an instruction, not part of the picture. Remove it"),
        ("1. CAMERA: a red fox in soft light.", "NUMBERED_LABEL_SURVIVED", "\"1. CAMERA:\" can split the picture into panels. Remove it"),
        ("A cinematic fox in soft light.", "RESIDUAL_SLOP", "\"cinematic\" makes the picture generic. Name what is seen"),
        ("A fox in soft light, 35mm.", "TECH_LINGO_SURVIVED", "\"35mm\". Describe the look"),
        ("A red fox.", "MISSING_LIGHTING", "Add the light"),
        ("A grid of foxes in soft light.", "GRID_TRIGGER_WITHOUT_SINGLE_OUTPUT_DIRECTIVE", "\"grid\" can split the picture into panels. Add"),
        ("Image 1: a fox. Image 3: a hut.", "MULTIREF_WITHOUT_SINGLE_OUTPUT_DIRECTIVE", "2 reference images can end up side by side in one picture. Add"),
        ("Image 1: a fox. Image 3: a hut.", "REF_HINT_INDEX_MISMATCH", "reference images 1, 3, but the request holds 1, 2. Use"),
        ("A fox without a collar.", "PROMPT_CONTAINS_NEGATION", "Say what is there instead of using: without."),
        ("A fox beside a gun.", "BLOCKING_RISK_VIOLENCE", "\"gun\". Write for example \"tactical sidearm\" instead."),
        ("A fox beside a Lego tower.", "BLOCKING_RISK_BRAND", "\"Lego\". Write for example"),
        ("A fox.", "BLOCKING_RISK_REAL_PHOTO_REFERENCE", "refs/selfie.png contains \"selfie\". Use an illustrated"),
    ] as [(String, String, String)])
    func findingsSayWhatToChange(prompt: String, code: String, change: String) throws {
        let findings = PromptLinter.lintPrompt(prompt, multiRefHints: ["a fox", "a hut"], referencePaths: ["refs/selfie.png"])
        let finding = try #require(findings.first { $0.code == code })
        #expect(finding.message.contains(change), "\(finding.message)")
    }

    @Test("lint_prompt is clean on a well-formed prompt")
    func lintCleanOnWellFormed() {
        let good = "a weathered detective standing in a doorway. a dim office, blinds "
            + "half-drawn. static eye-level camera. warm morning light from the "
            + "left, long soft shadow. muted noir illustration."
        let findings = PromptLinter.lintPrompt(good)
        #expect(!PromptLinter.hasBlocking(findings))
    }

    // MARK: - content_block_linter (test_prompt.py)

    @Test("content-block linter flags a violence token")
    func contentBlockFlagsViolence() {
        let findings = ContentBlockLinter.lintProviderPrompt("a figure draws a gun in the alley")
        #expect(findings.contains { $0.code == "BLOCKING_RISK_VIOLENCE" })
    }

    // MARK: - compliance_linter (test_prompt.py)

    @Test("compliance linter detects a camera-height mismatch")
    func complianceCameraHeightMismatch() {
        let shot = ComplianceLinter.ShotSpec(
            framing: "ms", cameraHeight: "eye_level", blockingGazes: [], notes: ""
        )
        let findings = ComplianceLinter.lintPromptAgainstShot("aerial view of the rooftop", shot)
        #expect(findings.contains { $0.code == "CAMERA_HEIGHT_MISMATCH" })
    }

    @Test("every mismatch with the shot names the passage and what to change", arguments: [
        ("An aerial view of the roof.", "ms", "eye_level", "\"aerial view\" does not fit the planned camera height: eye level. "
            + "Remove it, or change End camera height under Edit production settings… in the Shot List."),
        ("The roof from below.", "ms", "high", "\"from below\" does not fit the planned camera height: high. Remove it"),
        ("The roof from above.", "ms", "low", "\"from above\" does not fit the planned camera height: low. Remove it"),
        ("A close-up of the roof.", "wide", "eye_level", "\"close-up\" does not fit the planned wide framing. Remove it"),
        ("A wide shot of the roof.", "cu", "eye_level", "\"wide shot\" does not fit the planned close framing. Remove it"),
        ("She is looking at rooftops.", "ms", "eye_level", "\"looking at rooftops\" may not match the planned gaze: the harbour. Describe"),
        ("The roof at dusk.", "ms", "eye_level", "\"dusk\" sets a time of day or a light. Remove it unless"),
    ] as [(String, String, String, String)])
    func mismatchesSayWhatToChange(prompt: String, framing: String, height: String, change: String) {
        let shot = ComplianceLinter.ShotSpec(framing: framing, cameraHeight: height, blockingGazes: ["the harbour"], notes: "")
        let messages = ComplianceLinter.lintPromptAgainstShot(prompt, shot).map(\.message)
        #expect(messages.count == 1 && messages[0].contains(change), "\(messages)")
    }

    // MARK: - ledger → prompt (test_ledger_prompt.py)

    /// Port of `test_ledger_prompt.py::_ledger()`.
    private static func makeLedger() -> Ledger {
        var led = Ledger()
        led.objects = [
            "film": ["palette": Attribute(tag: "Muted teal-and-rust palette")],
            "look": ["grain": Attribute(tag: "Heavy 16mm grain", locked: true)],
            "character:mara": [
                "wardrobe": Attribute(
                    tag: "Red jacket",
                    directive: "Mara wears her faded red canvas jacket",
                    locked: true
                )
            ],
            "shot:s001": ["pace": Attribute(tag: "Slow, deliberate movement")],
            "prop:dagger": ["state": Attribute(tag: "The dagger stays sheathed")],
        ]
        return led
    }

    /// Port of `_shot()`.
    private static func makeShotRefs(
        id: String = "s001", characterRefs: [String] = ["mara"],
        locationRef: String? = nil, propRefs: [String] = ["dagger"]
    ) -> LedgerDirectives.ShotRefs {
        LedgerDirectives.ShotRefs(
            id: id, characterRefs: characterRefs, locationRef: locationRef, propRefs: propRefs
        )
    }

    @Test("directives collect broad→specific and mark the locked subset")
    func collectsBroadToSpecificAndMarksLocked() {
        let result = LedgerDirectives.directivesForShot(ledger: Self.makeLedger(), shot: Self.makeShotRefs())
        #expect(result.directives == [
            "Muted teal-and-rust palette",
            "Heavy 16mm grain",
            "Mara wears her faded red canvas jacket",
            "The dagger stays sheathed",
            "Slow, deliberate movement",
        ])
        #expect(result.locked == [
            "Heavy 16mm grain",
            "Mara wears her faded red canvas jacket",
        ])
    }

    @Test("unknown refs contribute nothing")
    func unknownRefsContributeNothing() {
        let result = LedgerDirectives.directivesForShot(
            ledger: Self.makeLedger(),
            shot: Self.makeShotRefs(id: "s999", characterRefs: ["ghost"], propRefs: [])
        )
        #expect(result.directives == ["Muted teal-and-rust palette", "Heavy 16mm grain"])
    }

    @Test("builders carry directives and the locked-directive lint passes")
    func buildersCarryDirectivesLintPasses() throws {
        let result = LedgerDirectives.directivesForShot(ledger: Self.makeLedger(), shot: Self.makeShotRefs())
        let payload = PromptPayload(subject: "Mara stands at the rooftop edge", directives: result.directives)
        let prompt = try ImageBuilders.nanoBanana(payload)
        #expect(prompt.contains("faded red canvas jacket"))
        #expect(prompt.contains("16mm grain"))
        #expect(ComplianceLinter.lintLockedDirectives(prompt, lockedDirectives: result.locked).isEmpty)
    }

    @Test("lint flags a missing locked directive as error")
    func lintFlagsMissingLockedDirective() throws {
        let prompt = try ImageBuilders.nanoBanana(PromptPayload(subject: "Mara stands at the rooftop edge"))
        let findings = ComplianceLinter.lintLockedDirectives(
            prompt, lockedDirectives: ["Mara wears her faded red canvas jacket"]
        )
        #expect(findings.count == 1)
        #expect(findings[0].severity == "error")
        #expect(findings[0].code == "LOCKED_DIRECTIVE_MISSING")
        #expect(findings[0].message == "The locked detail \"Mara wears her faded red canvas jacket\" is missing. Add it to the prompt word for word.")
    }
}
