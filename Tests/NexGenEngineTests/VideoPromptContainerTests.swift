import Foundation
import Testing
@testable import NexGenEngine

/// Knowledge 3.6.0 technique layouts and vendor containers (SKILL rules 4, 6 and 10; video-prompting
/// 12b, 12g, 12h): Kling 4.x and Gemini Omni single-take clauses, Veo one scene per clip with its
/// camera line, Seedance audio in one notation, one Kling 4.x style exclusion, and the multi-line
/// layout the lint needs.
@Suite("Video prompt containers and technique layouts (knowledge 3.6.0)")
struct VideoPromptContainerTests {
    // MARK: - Kling 4.x

    @Test("Kling 4.x long form: single-take clause and the two Kling negatives in FORMAT MODE, camera mid-prompt")
    func klingLongForm() throws {
        let prompt = try compile(ir(), family: .kling4)
        #expect(prompt == [
            "FORMAT MODE: One continuous shot with no cuts, angle changes, or scene changes, no subtitles, no background music.",
            "FIRST FRAME: Ari faces away from Bea.",
            "ACTION: Ari turns toward Bea.",
            "OPTICS / CAMERA: medium two-shot static camera.",
            "LIGHTING / COLOR: soft window light.",
            "STYLE: restrained live action.",
            "ENDING STATE: Ari faces Bea.",
            "POSITIVE LOCKS: Wardrobe remains unchanged.",
        ].joined(separator: "\n"))
        let report = VideoPromptLintV1.lint(prompt)
        #expect(report.technique == .b)
        #expect(report.negations == 1, "\(report.findings)")

        let multiShot = try compile(ir(shotCount: 2), family: .kling4)
        #expect(!multiShot.contains("FORMAT MODE:"))
        #expect(multiShot.contains("STYLE: restrained live action.\nAUDIO: No subtitles, no background music.\n"))
    }

    @Test("Kling 4.x short template for Caption Spine and Master Style Block")
    func klingTemplate() throws {
        let spine = try compile(ir(), family: .kling4, technique: .captionSpine)
        #expect(spine == [
            "[Overall Settings] STYLE: restrained live action. soft window light. Camera: medium two-shot, static camera.",
            "[Sequence of Events] Ari faces away from Bea. Ari turns toward Bea. End with Ari faces Bea.",
            "One continuous shot with no cuts, angle changes, or scene changes, no subtitles, no background music. "
                + "Maintain Wardrobe remains unchanged throughout.",
        ].joined(separator: "\n"))
        #expect(VideoPromptLintV1.lint(spine).negations == 1)

        let master = try compile(ir(negatives: ["photoreal skin"]), family: .kling4, technique: .masterStyleBlock)
        let lines = master.components(separatedBy: "\n")
        #expect(lines.first == "[Overall Settings] MASTER STYLE BLOCK: restrained live action; soft window light. Camera: medium two-shot, static camera.")
        #expect(lines.last == "One continuous shot. Maintain Wardrobe remains unchanged throughout. "
            + "MUST NOT APPEAR: cuts, angle changes or scene changes; subtitles; background music; photoreal skin.")
    }

    @Test("Kling 4.x admits one style exclusion, beside the style statement")
    func klingStyleExclusion() throws {
        let one = try compile(ir(negatives: ["photoreal skin"]), family: .kling4)
        #expect(one.contains("\nSTYLE: restrained live action. Not photoreal skin.\n"))
        #expect(!one.contains("EXCLUSIONS:"))
        #expect(throws: VideoPromptContainerErrorV1.klingStyleExclusionLimit(count: 2)) {
            _ = try compile(ir(negatives: ["photoreal skin", "lens flare"]), family: .kling4)
        }
        // Kling 3.x (camera-first) keeps the plain EXCLUSIONS block.
        #expect(try compile(ir(negatives: ["photoreal skin", "lens flare"]), family: .cameraFirst)
            .contains("EXCLUSIONS: photoreal skin; lens flare."))
    }

    /// The script counts the admitted exclusion as a negation (its measure stays conform); the
    /// agent's Render Slate admits that one sentence and says so in its Lint row, so the package
    /// passes. Any further negation turns it red again.
    @Test("an agent's Kling 4.x prompt with one style exclusion passes its slate; one more negation fails it")
    func klingStyleExclusionGate() throws {
        let one = try compile(ir(negatives: ["photoreal skin"]), family: .kling4)
        let measured = VideoPromptLintV1.lint(one)
        #expect(measured.negations == 2, "\(measured.findings)")
        #expect(measured.fails == ["negations 2/1"])

        let slate = try klingAgentSlate(one, admitsStyleExclusion: true)
        #expect(slate.lint?.fails == [])
        #expect(slate.lint?.styleExclusion == "Not photoreal skin.")
        #expect(slate.lint?.row.contains("negations 2/1 (Kling 4.x style exclusion admitted, rule 6: counted 1)") == true)
        try slate.validate(prompt: one)
        let encoded = try JSONEncoder().encode(slate)
        #expect(try JSONDecoder().decode(RenderSlateV1.self, from: encoded) == slate)

        // Without the admission (any other model) the same prompt stays red.
        #expect(throws: RenderSlateV1.ValidationError.self) {
            _ = try klingAgentSlate(one, admitsStyleExclusion: false)
        }

        // One more negation: counted 2 after the admission, still red.
        let more = try compile(ir(start: "Ari does not move.", negatives: ["photoreal skin"]), family: .kling4)
        #expect(VideoPromptLintV1.lint(more).negations == 3)
        #expect(throws: RenderSlateV1.ValidationError.self) {
            _ = try klingAgentSlate(more, admitsStyleExclusion: true)
        }

        // A prompt without an exclusion beside its style statement admits nothing; its row stays the script's.
        let plain = try compile(ir(), family: .kling4)
        let plainSlate = try klingAgentSlate(plain, admitsStyleExclusion: true)
        #expect(plainSlate.lint?.styleExclusion == nil)
        #expect(plainSlate.lint?.row == VideoPromptLintV1.lint(plain).lintRow)
        let unadmitted = try JSONEncoder().encode(plainSlate.lint)
        #expect(String(decoding: unadmitted, as: UTF8.self).contains("styleExclusion") == false)
    }

    /// SKILL rule 7 admits a reasoned technical value: a steered camera keeps its lens and stop word
    /// for word under 3.6.0, in every layout that states the camera. The legacy path keeps its strip.
    @Test("a steered camera keeps its technical values verbatim under 3.6.0; the legacy path is unchanged")
    func steeredCameraValuesVerbatim() throws {
        let camera = "35mm, f/2, locked-off camera"
        let steering = [PromptSteeringV1(axis: .camera, reason: .deliberateLook, basis: "The look is a locked-off 35mm frame.")]
        let shot = ir(camera: camera)
        let layouts: [(VideoPromptDialectFamilyV1, ProductionTechniqueV1)] = [
            (.seedance, .blockStructure), (.seedance, .captionSpine), (.seedance, .masterStyleBlock),
            (.cameraFirst, .blockStructure), (.kling4, .blockStructure), (.kling4, .captionSpine), (.h3, .blockStructure),
        ]
        for (family, technique) in layouts {
            let prompt = try VideoPromptDialectCompilerV1.compile(
                shot, dialect: dialect(family),
                projection: VideoPromptProjectionV1(revision: .v3_6_0, steering: steering, technique: technique)
            )
            #expect(prompt.contains(camera), "\(family) \(technique): \(prompt)")
            #expect(!prompt.contains("normal lens feel"), "\(family) \(technique)")
            #expect(!prompt.contains("shallow depth of field"), "\(family) \(technique)")
        }

        // Legacy: the same IR compiles exactly as before, through the slop strip.
        let legacy = try VideoPromptDialectCompilerV1.compile(shot, dialect: dialect(.cameraFirst), projection: .legacy)
        #expect(legacy.contains("OPTICS / CAMERA: medium two-shot normal lens feel, shallow depth of field, locked-off camera."))
        #expect(!legacy.contains("35mm"))
    }

    // MARK: - Gemini Omni

    @Test("Gemini Omni opens on framing and closes a one-shot take with its single-take clause")
    func omniSingleTake() throws {
        let blocks = try compile(ir(), family: .geminiOmni)
        #expect(blocks == [
            "OPTICS / CAMERA: medium two-shot static camera.",
            "STYLE: restrained live action.",
            "LIGHTING / COLOR: soft window light.",
            "FIRST FRAME: Ari faces away from Bea.",
            "ACTION: Ari turns toward Bea.",
            "ENDING STATE: Ari faces Bea.",
            "POSITIVE LOCKS: Wardrobe remains unchanged.",
            "In a single continuous shot, no scene cuts.",
        ].joined(separator: "\n"))
        let multiShot = try compile(ir(shotCount: 3), family: .geminiOmni)
        #expect(!multiShot.contains("single continuous shot"))

        let spine = try compile(ir(negatives: ["text overlays"]), family: .geminiOmni, technique: .captionSpine)
        #expect(spine == [
            "Camera: medium two-shot, static camera.",
            "STYLE: restrained live action; soft window light.",
            "Ari faces away from Bea.",
            "Ari turns toward Bea.",
            "End with Ari faces Bea.",
            "In a single continuous shot, no scene cuts, no text overlays.",
            "Maintain Wardrobe remains unchanged throughout.",
        ].joined(separator: "\n"))
        #expect(VideoPromptLintV1.lint(spine).negations == 1)

        let master = try compile(ir(), family: .geminiOmni, technique: .masterStyleBlock)
        #expect(master.hasSuffix("In a single continuous shot.\nMaintain Wardrobe remains unchanged throughout.\nMUST NOT APPEAR: scene cuts."))
        #expect(VideoPromptLintV1.lint(master).negations == 1)
    }

    // MARK: - Technique layouts on the other dialects

    @Test("technique A and C layouts on Seedance and the generic dialect")
    func techniqueLayouts() throws {
        let spine = try compile(ir(negatives: ["text overlays", "watermarks"]), family: .seedance, technique: .captionSpine)
        #expect(spine == [
            "STYLE: restrained live action; soft window light.",
            "Camera: medium two-shot, static camera.",
            "Ari faces away from Bea.",
            "Ari turns toward Bea.",
            "End with Ari faces Bea.",
            "No text overlays, no watermarks.",
            "Maintain Wardrobe remains unchanged throughout.",
        ].joined(separator: "\n"))
        let spineReport = VideoPromptLintV1.lint(spine)
        #expect(spineReport.technique == .a)
        #expect(spineReport.passes, "\(spineReport.lintRow)")

        let master = try compile(ir(negatives: ["text overlays", "watermarks"]), family: .generic, technique: .masterStyleBlock)
        #expect(master == [
            "MASTER STYLE BLOCK: restrained live action; soft window light.",
            "Camera: medium two-shot, static camera.",
            "Ari faces away from Bea.",
            "Ari turns toward Bea.",
            "End with Ari faces Bea.",
            "Maintain Wardrobe remains unchanged throughout.",
            "MUST NOT APPEAR: text overlays; watermarks.",
        ].joined(separator: "\n"))
        let masterReport = VideoPromptLintV1.lint(master)
        #expect(masterReport.technique == .c)
        #expect(masterReport.passes, "\(masterReport.lintRow)")

        // Veo and Kling 3.x open a Caption Spine on the camera line.
        let cameraFirst = try compile(ir(), family: .cameraFirst, technique: .captionSpine)
        #expect(cameraFirst.hasPrefix("Camera: medium two-shot, static camera.\nSTYLE: "))
        // H3 keeps its schema in every technique.
        #expect(try compile(ir(), family: .h3, technique: .captionSpine) == compile(ir(), family: .h3))
    }

    @Test("from 3.8.2 on technique C's list carries the music exclusion once; 3.6.0 keeps its bytes")
    func masterStyleBlockMusicExclusion() throws {
        func master(_ revision: ProductionKnowledgeRevisionV1, _ family: VideoPromptDialectFamilyV1,
                    negatives: [String] = []) throws -> String {
            try VideoPromptDialectCompilerV1.compile(
                ir(negatives: negatives), dialect: dialect(family),
                projection: VideoPromptProjectionV1(revision: revision, technique: .masterStyleBlock)
            )
        }
        let earlier = try master(.v3_6_0, .seedance, negatives: ["text overlays"])
        let current = try master(.v3_8_2, .seedance, negatives: ["text overlays"])
        #expect(earlier.hasSuffix("\nMUST NOT APPEAR: text overlays."))
        #expect(current == earlier.replacingOccurrences(of: "text overlays.", with: "text overlays; music."))

        #expect(try !master(.v3_6_0, .generic).contains("MUST NOT APPEAR"))
        let listOnly = try master(.v3_8_2, .generic)
        #expect(listOnly.hasSuffix("\nMUST NOT APPEAR: music."))
        let report = VideoPromptLintV1.lint(listOnly, rules: .v3_8_2)
        #expect(report.musicStatements == 1)
        #expect(report.negations == 1)
        #expect(report.passes, "\(report.lintRow)")

        // A plan that already excludes music, and Kling's own list, state it once.
        #expect(try master(.v3_8_2, .seedance, negatives: ["background music"]).hasSuffix("\nMUST NOT APPEAR: background music."))
        #expect(try master(.v3_8_2, .kling4) == master(.v3_6_0, .kling4))
        // The other techniques keep their closing sentence.
        for technique in [ProductionTechniqueV1.captionSpine, .blockStructure] {
            #expect(try VideoPromptDialectCompilerV1.compile(
                ir(), dialect: dialect(.seedance), projection: VideoPromptProjectionV1(revision: .v3_8_2, technique: technique)
            ) == compile(ir(), family: .seedance, technique: technique))
        }
    }

    @Test("legacy projects compile Kling 4.x and Gemini Omni ids in the legacy camera-first and generic bytes")
    func legacyBytesForNewFamilies() throws {
        let kling = try VideoPromptDialectCompilerV1.compile(ir(), dialect: dialect(.kling4))
        let cameraFirst = try VideoPromptDialectCompilerV1.compile(ir(), dialect: dialect(.cameraFirst))
        #expect(kling == cameraFirst)
        let omni = try VideoPromptDialectCompilerV1.compile(ir(), dialect: dialect(.geminiOmni))
        let generic = try VideoPromptDialectCompilerV1.compile(ir(), dialect: dialect(.generic))
        #expect(omni == generic)
        #expect(!kling.contains("\n"))
        #expect(kling.hasSuffix("OUTPUT: 5s, 16:9, mode reference-to-video."))
    }

    // MARK: - Veo 3.1

    @Test("a Veo 3.6.0 prompt without its camera line is red; one scene per clip")
    func veoCameraDutyAndOneScene() throws {
        let veo = VideoPromptDialectV1(id: "veo", version: 1, family: .cameraFirst, evidence: "fixture")
        let projection = VideoPromptProjectionV1.unsteered(.v3_6_0, cameraDuty: true)
        let withCamera = try VideoPromptDialectCompilerV1.compile(ir(), dialect: veo, projection: projection)
        #expect(withCamera.hasPrefix("OPTICS / CAMERA: medium two-shot static camera.\n"))

        #expect(throws: VideoPromptContainerErrorV1.veoCameraLineMissing) {
            _ = try VideoPromptDialectCompilerV1.compile(ir(composition: "", camera: ""), dialect: veo, projection: projection)
        }
        // The composition alone is no approved camera: nothing is invented.
        #expect(throws: VideoPromptContainerErrorV1.veoCameraLineMissing) {
            _ = try VideoPromptDialectCompilerV1.compile(ir(camera: ""), dialect: veo, projection: projection)
        }
        #expect(throws: VideoPromptContainerErrorV1.veoOneScenePerClip(shotCount: 2)) {
            _ = try VideoPromptDialectCompilerV1.compile(ir(shotCount: 2), dialect: veo, projection: projection)
        }
        // Legacy projects keep their Veo bytes.
        #expect(try VideoPromptDialectCompilerV1.compile(ir(camera: ""), dialect: veo).contains("OUTPUT:"))
        // Kling 3.x shares the camera-first family without the duty.
        #expect(try VideoPromptDialectCompilerV1.compile(
            ir(camera: ""), dialect: dialect(.cameraFirst), projection: .unsteered(.v3_6_0)
        ).contains("OPTICS / CAMERA: medium two-shot."))
    }

    @Test("the Veo camera duty projects the camera axis only under knowledge 3.6.0")
    func cameraDutyProjection() throws {
        let duty = try VideoPromptProjectionV1(revision: .v3_6_0, cameraDuty: true)
        #expect(duty.projects(.camera))
        #expect(!duty.projects(.continuityLocks))
        let unsteered = try VideoPromptProjectionV1(revision: .v3_6_0)
        #expect(!unsteered.projects(.camera))
        let legacy = try VideoPromptProjectionV1(revision: .v3_1_1, cameraDuty: true)
        #expect(legacy == VideoPromptProjectionV1.legacy)
        #expect(VideoPromptProjectionV1.unsteered(.v3_1_1, cameraDuty: true) == VideoPromptProjectionV1.unsteered(.v3_1_1))

        #expect(throws: PromptEconomyErrorV1.candidateWithoutTechnique) {
            _ = try VideoPromptProjectionV1(revision: .v3_6_0, techniqueCandidate: true)
        }
        let candidate = try VideoPromptProjectionV1(revision: .v3_6_0, technique: .captionSpine, techniqueCandidate: true)
        #expect(candidate.techniqueCandidate)
    }

    // MARK: - Seedance audio notation

    @Test("Seedance audio: one notation per prompt; with the ByteDance symbols no subject name sits in angle brackets")
    func seedanceNotation() throws {
        let ari = VideoPromptReferenceV1(planIndex: 0, modalityIndex: 1, modality: .image, role: .character,
                                         semanticJobID: "identity", assetID: "ari-sheet", entityID: "ari")
        let symbols = ir(subject: "Ari answers {We leave at dawn} as (a low cello) rises and <the door creaks>",
                         references: [ari])
        #expect(try SeedanceAudioNotationV1.detect(in: symbols) == .symbols)
        let symbolPrompt = try compile(symbols, family: .seedance)
        #expect(symbolPrompt.contains("defines ari identity"))
        #expect(!symbolPrompt.contains("<ari>"))

        let quoted = ir(subject: "Ari answers quietly: \"We leave at dawn.\"", references: [ari])
        #expect(try SeedanceAudioNotationV1.detect(in: quoted) == .quotedProse)
        #expect(try compile(quoted, family: .seedance).contains("defines <ari> identity"))

        let mixed = ir(subject: "Ari answers {We leave at dawn}", references: [ari],
                       directives: ["Bea replies: \"Not yet.\""])
        #expect(throws: VideoPromptContainerErrorV1.mixedAudioNotation) {
            _ = try compile(mixed, family: .seedance)
        }
        // Only the Seedance family reads the symbols; legacy bytes never change.
        #expect(try VideoPromptDialectCompilerV1.compile(mixed, dialect: dialect(.seedance)).contains("<ari>"))
    }

    // MARK: - Lint and the multi-line layout

    @Test("two negations outside the reference block are caught by the lint")
    func negationsOutsideTheReferenceBlock() throws {
        let ari = VideoPromptReferenceV1(planIndex: 0, modalityIndex: 1, modality: .image, role: .character,
                                         semanticJobID: "identity", assetID: "ari-sheet", entityID: "ari")
        let twoBans = ir(subject: "Ari never looks back.", start: "Ari does not move.", references: [ari])
        for family in [VideoPromptDialectFamilyV1.seedance, .cameraFirst, .generic, .kling4] {
            let prompt = try compile(twoBans, family: family)
            #expect(prompt.hasPrefix("ACTIVE REFERENCES: "), "\(family)")
            #expect(!prompt.components(separatedBy: "\n")[0].contains("FIRST FRAME"), "\(family)")
            let report = VideoPromptLintV1.lint(prompt)
            #expect(report.negations >= 2, "\(family): \(report.lintRow)")
            #expect(!report.passes, "\(family)")
            #expect(report.findings.contains { $0.sentence.contains("Ari does not move") }, "\(family)")
            // The same prompt on one line: the reference block swallows the whole line.
            let oneLine = VideoPromptLintV1.lint(prompt.replacingOccurrences(of: "\n", with: " "))
            #expect(oneLine.negations == 0, "\(family): \(oneLine.lintRow)")
        }
    }

    // MARK: - Fixtures

    private func compile(
        _ ir: VideoPromptIRV1,
        family: VideoPromptDialectFamilyV1,
        technique: ProductionTechniqueV1? = nil
    ) throws -> String {
        try VideoPromptDialectCompilerV1.compile(
            ir,
            dialect: dialect(family),
            projection: VideoPromptProjectionV1(revision: .v3_6_0, technique: technique)
        )
    }

    private func klingAgentSlate(_ prompt: String, admitsStyleExclusion: Bool) throws -> RenderSlateV1 {
        try RenderSlateV1(
            prompt: prompt, medium: .video, authorship: .agent, renderID: nil,
            intent: "Ari turns toward Bea", crewChoices: nil, runIn: nil,
            settings: [.init(kind: .ratio, value: "16:9"), .init(kind: .resolution, value: "720p"),
                       .init(kind: .duration, value: "5 s"), .init(kind: .audio, value: "on")],
            admitsStyleExclusion: admitsStyleExclusion,
            inputs: [], storeIn: nil, handoff: nil
        )
    }

    private func dialect(_ family: VideoPromptDialectFamilyV1) -> VideoPromptDialectV1 {
        VideoPromptDialectV1(id: "fixture-\(family.rawValue)", version: 1, family: family, evidence: "fixture")
    }

    private func ir(
        subject: String = "Ari turns toward Bea.",
        start: String = "Ari faces away from Bea.",
        composition: String = "medium two-shot",
        camera: String = "static camera",
        negatives: [String] = [],
        shotCount: Int = 1,
        references: [VideoPromptReferenceV1] = [],
        directives: [String] = []
    ) -> VideoPromptIRV1 {
        VideoPromptIRV1(
            payload: PromptPayload(
                subject: subject,
                composition: composition,
                camera: camera,
                style: "restrained live action",
                light: "soft window light",
                negatives: negatives,
                durationS: 5,
                aspectRatio: "16:9",
                nShots: shotCount,
                directives: directives
            ),
            modeID: "reference-to-video",
            references: references,
            startState: start,
            endState: "Ari faces Bea.",
            continuityLocks: ["Wardrobe remains unchanged"]
        )
    }
}
