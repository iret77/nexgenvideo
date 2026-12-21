import Foundation

public enum VideoPromptCompilationErrorV1: Error, Sendable, Equatable {
    case unsupportedIRSchema(String)
    case invalidDialect
    case invalidMode
    case invalidReferenceOrder
    case invalidReferenceRole
}

/// A 3.6.0 vendor container rule the IR violates (skill rule 4, video-prompting 12b and 12g).
public enum VideoPromptContainerErrorV1: Error, Sendable, Equatable, LocalizedError {
    /// Veo 3.1 renders one scene per clip; the cut is made in the edit between clips.
    case veoOneScenePerClip(shotCount: Int)
    /// Veo 3.1 writes its one camera line in every prompt; the approved camera is projected, never invented.
    case veoCameraLineMissing
    /// Kling 4.x admits one style exclusion beside the style statement.
    case klingStyleExclusionLimit(count: Int)
    /// A Seedance prompt writes its audio either as quoted prose or in the ByteDance symbols, never both.
    case mixedAudioNotation

    public var errorDescription: String? {
        switch self {
        case .veoOneScenePerClip(let count):
            return "Veo renders one scene per clip, but this take plans \(count) internal shots. Split it into single-scene clips and cut in the edit."
        case .veoCameraLineMissing:
            return "Veo writes its one camera line in every prompt, but this shot has no approved camera. Approve the shot's camera before compiling for Veo."
        case .klingStyleExclusionLimit(let count):
            return "Kling 4.x admits one style exclusion beside the style statement, but this prompt carries \(count)."
        case .mixedAudioNotation:
            return "Write the Seedance audio in one notation: quoted prose, or the ByteDance symbols ({ } spoken line, ( ) music, < > sound, 【 】 subtitle). Never both in one prompt."
        }
    }
}

/// The audio notation of a Seedance-family prompt (video-prompting 12b): at most one per prompt.
public enum SeedanceAudioNotationV1: String, Sendable, Equatable {
    case none
    /// Speaker and delivery, then the line in quotation marks; sounds as plain clauses.
    case quotedProse = "quoted_prose"
    /// `{ }` spoken line, `( )` music, `< >` one sound per cause, `【 】` on-screen subtitle.
    case symbols

    private static let symbolPattern = try! NSRegularExpression(pattern: #"\{[^{}]+\}|【[^】]+】|<[^<>]+>"#)
    private static let quotedPattern = try! NSRegularExpression(pattern: #""[^"]+"|“[^”]+”"#)

    /// The notation the IR's own text uses. Throws when it mixes both forms.
    public static func detect(in ir: VideoPromptIRV1) throws -> SeedanceAudioNotationV1 {
        let texts = [ir.subject, ir.startState, ir.endState, ir.setting, ir.temporalStructure]
            + ir.blocking + ir.timedActionBeats.map(\.action) + ir.continuityLocks + ir.directives
        let text = texts.joined(separator: "\n")
        let range = NSRange(text.startIndex..., in: text)
        let symbols = symbolPattern.firstMatch(in: text, range: range) != nil
        let quoted = quotedPattern.firstMatch(in: text, range: range) != nil
        switch (symbols, quoted) {
        case (true, true): throw VideoPromptContainerErrorV1.mixedAudioNotation
        case (true, false): return .symbols
        case (false, true): return .quotedProse
        case (false, false): return .none
        }
    }
}

public enum VideoPromptCanonicalCodecV1 {
    public static func encode(_ value: VideoPromptIRV1) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

public enum VideoPromptDialectCompilerV1 {
    public static func compile(
        _ ir: VideoPromptIRV1,
        dialect: VideoPromptDialectV1
    ) throws -> String {
        try compile(ir, dialect: dialect, projection: .legacy)
    }

    /// Compile for a knowledge revision. The legacy projection yields exactly the bytes of
    /// `compile(_:dialect:)`. From 3.6.0 on the prose carries no `OUTPUT:` settings line (the Render
    /// Slate records it), the project's technique sets the layout (A Caption Spine, B labelled blocks,
    /// C Master Style Block + story; no technique compiles as B), and the vendor containers apply:
    /// Kling 4.x and Gemini Omni with their single-take clause, Veo one scene per clip, Seedance audio
    /// in one notation, one Kling 4.x style exclusion. Which plan directives the IR carries is decided
    /// by the composer.
    public static func compile(
        _ ir: VideoPromptIRV1,
        dialect: VideoPromptDialectV1,
        projection: VideoPromptProjectionV1
    ) throws -> String {
        try validate(ir, dialect: dialect)
        guard projection.appliesEconomy else { return compileLegacy(ir, dialect: dialect) }
        return try compileEconomy(ir, dialect: dialect, projection: projection)
    }

    private static func compileLegacy(_ ir: VideoPromptIRV1, dialect: VideoPromptDialectV1) -> String {
        switch dialect.family {
        case .seedance:
            return compileBlocks(ir, syntax: .seedance, order: [.references, .optics, .start, .action, .blocking, .setting, .light, .style, .ending, .locks, .exclusions, .output], economy: false)
        case .h3:
            return compileH3(ir, economy: false)
        case .cameraFirst, .kling4:
            return compileBlocks(ir, syntax: .descriptive, order: [.references, .optics, .start, .action, .blocking, .setting, .light, .style, .ending, .locks, .exclusions, .output], economy: false)
        case .styleFirst:
            return compileBlocks(ir, syntax: .descriptive, order: [.style, .references, .optics, .start, .action, .blocking, .setting, .light, .ending, .locks, .exclusions, .output], economy: false)
        case .generic, .geminiOmni:
            return compileBlocks(ir, syntax: .descriptive, order: [.references, .start, .action, .blocking, .setting, .optics, .light, .style, .ending, .locks, .exclusions, .output], economy: false)
        }
    }

    private static func compileH3(_ ir: VideoPromptIRV1, economy: Bool) -> String {
        if ir.references.contains(where: {
            ![VideoPromptReferenceRoleV1.startFrame, .endFrame].contains($0.role)
        }) {
            let definitions = referenceLines(ir.references, syntax: .h3, economy: economy).joined(separator: " ")
            let retention = ir.references.map { reference in
                let marker: String
                switch reference.role {
                case .style, .lighting: marker = "attribute_transfer"
                case .motion, .audioTiming, .voice: marker = "reference"
                default: marker = "fully_preserved"
                }
                return "\(referenceLabel(reference, syntax: .h3)) \(marker)"
            }.joined(separator: "; ")
            let detail = compileBlocks(
                ir,
                syntax: .h3,
                order: [.style, .optics, .start, .action, .blocking, .setting, .light, .ending, .locks, .exclusions],
                economy: economy
            )
            return [
                "subject_definitions: \(definitions)",
                "summary: [reference generation] \(clean(ir.subject))",
                "retention_analysis: \(retention)",
                "detailed_description: \(detail)",
                "overall_soundscape: N/A",
                "non_diegetic_music: N/A",
            ].joined(separator: "\n")
        }
        let detail = compileBlocks(
            ir,
            syntax: .h3,
            order: [.references, .style, .optics, .start, .action, .blocking, .setting, .light, .ending, .locks, .exclusions],
            economy: economy
        )
        return [
            "integrated_multimodal_description: [Shot 1] \(detail)",
            "overall_soundscape: N/A",
            "non_diegetic_music: N/A",
        ].joined(separator: "\n\n")
    }

    // MARK: - Knowledge 3.6.0: technique layout and vendor containers

    /// Kling 4.x cuts by default (Smart Storyboard is always on); a one-shot take says so once, in
    /// Kling's own words (video-prompting 12g).
    private static let klingSingleTake = "One continuous shot with no cuts, angle changes, or scene changes"
    /// Gemini Omni renders several shots by default; a one-shot take carries Google's clause (12g).
    private static let omniSingleTake = "In a single continuous shot, no scene cuts"
    /// The two negatives Kling documents as necessary; 4.0 has no negative field, so they go in the body.
    private static let klingAudioBans = ["no subtitles", "no background music"]

    private static func compileEconomy(
        _ ir: VideoPromptIRV1,
        dialect: VideoPromptDialectV1,
        projection: VideoPromptProjectionV1
    ) throws -> String {
        let technique = projection.technique
        let notation: SeedanceAudioNotationV1 = try dialect.family == .seedance
            ? SeedanceAudioNotationV1.detect(in: ir) : .none
        if VideoPromptCameraDutyV1.requiresCameraLine(dialect: dialect) {
            guard ir.shotCount <= 1 else {
                throw VideoPromptContainerErrorV1.veoOneScenePerClip(shotCount: ir.shotCount)
            }
            guard !verbatim(ir.camera).isEmpty else { throw VideoPromptContainerErrorV1.veoCameraLineMissing }
        }
        if dialect.family == .kling4, ir.exclusions.count > 1 {
            throw VideoPromptContainerErrorV1.klingStyleExclusionLimit(count: ir.exclusions.count)
        }
        let layout = EconomyLayout(
            ir: ir,
            family: dialect.family,
            syntax: dialect.family == .seedance ? .seedance : .descriptive,
            bracketsIdentity: notation != .symbols,
            listsMusicExclusion: projection.revision.appliesEvidenceDoctrine
        )
        switch dialect.family {
        case .h3:
            // H3's official field schema is the container in every technique.
            return compileH3(ir, economy: true)
        case .kling4:
            switch technique {
            case .blockStructure?, nil: return layout.klingLongForm()
            case .captionSpine?, .masterStyleBlock?: return layout.klingTemplate(technique: technique)
            }
        case .seedance, .cameraFirst, .styleFirst, .generic, .geminiOmni:
            switch technique {
            case .blockStructure?, nil: return layout.blocks()
            case .captionSpine?: return layout.captionSpine()
            case .masterStyleBlock?: return layout.masterStyleBlock()
            }
        }
    }

    /// One part per line, each closed as a sentence. A 3.6.0 prompt is multi-line so that the
    /// ACTIVE REFERENCES block ends at its own line: the lint (video-prompting 12h) reads a labelled
    /// line as one block and counts the negations of every other line.
    private static func lines(_ parts: [String]) -> String {
        parts.map { BuilderSupport.joinClean([$0]) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// One IR laid out for a 3.6.0 technique and container. Every layout states each IR value once
    /// and keeps its prohibitions in one place (SKILL rule 4: one prohibition sentence).
    private struct EconomyLayout {
        let ir: VideoPromptIRV1
        let family: VideoPromptDialectFamilyV1
        let syntax: ReferenceSyntax
        let bracketsIdentity: Bool
        let listsMusicExclusion: Bool

        /// The single-take clause when the take is meant as one shot on a model that cuts by default.
        var singleTake: String? {
            guard ir.shotCount <= 1 else { return nil }
            switch family {
            case .kling4: return klingSingleTake
            case .geminiOmni: return omniSingleTake
            case .seedance, .h3, .cameraFirst, .styleFirst, .generic: return nil
            }
        }

        /// The positive half of the single-take clause, for the technique-C story whose bans live in
        /// the one terminal list.
        var singleTakePositive: String? {
            guard ir.shotCount <= 1 else { return nil }
            switch family {
            case .kling4: return "One continuous shot"
            case .geminiOmni: return "In a single continuous shot"
            case .seedance, .h3, .cameraFirst, .styleFirst, .generic: return nil
            }
        }

        var singleTakeBans: [String] {
            guard ir.shotCount <= 1 else { return [] }
            switch family {
            case .kling4: return ["cuts, angle changes or scene changes"]
            case .geminiOmni: return ["scene cuts"]
            case .seedance, .h3, .cameraFirst, .styleFirst, .generic: return []
            }
        }

        /// Gemini Omni, Kling 3.x and Veo open on the camera (12g); Kling 4.x places it mid-prompt.
        var cameraFirst: Bool { family == .cameraFirst || family == .geminiOmni }

        func labeledBlock(_ value: Block) -> String? {
            block(ir, value, syntax: syntax, economy: true, bracketsIdentity: bracketsIdentity)
        }

        /// The content of a block without its label.
        func value(_ value: Block) -> String? {
            guard let text = labeledBlock(value), let range = text.range(of: ": ") else { return nil }
            return String(text[range.upperBound...])
        }

        var references: [String] {
            referenceLines(ir.references, syntax: syntax, economy: true, bracketsIdentity: bracketsIdentity)
        }

        var exclusions: [String] { ir.exclusions.map(clean).filter { !$0.isEmpty } }

        /// Technique C's one terminal list. From 3.8.2 on it also carries the music exclusion, once
        /// (SKILL rule 10); no music sentence follows it.
        func terminalList(_ bans: [String]) -> String? {
            let namesMusic = bans.contains { VideoPromptLintV1.mentionsMusic($0, rules: .v3_8_2) }
            let entries = listsMusicExclusion && !namesMusic ? bans + ["music"] : bans
            return entries.isEmpty ? nil : "MUST NOT APPEAR: " + entries.joined(separator: "; ")
        }

        /// The one style exclusion Kling 4.x admits, written beside the style statement (rule 6).
        var styleExclusion: String? {
            guard family == .kling4, let exclusion = exclusions.first else { return nil }
            return "Not \(exclusion)"
        }

        var cameraLine: String? {
            let values = [ir.composition, ir.camera].map(verbatim).filter { !$0.isEmpty }
            return values.isEmpty ? nil : "Camera: " + values.joined(separator: ", ")
        }

        var endLine: String? { value(.ending).map { "End with \($0)" } }

        var locksLine: String? {
            let locks = ir.continuityLocks.map(clean).filter { !$0.isEmpty }
            return locks.isEmpty ? nil : "Maintain " + locks.joined(separator: "; ") + " throughout"
        }

        /// The look of a prose technique: the style tokens, then the light.
        var styleAndLight: String {
            [clean(ir.style), clean(ir.light)].filter { !$0.isEmpty }.joined(separator: "; ")
        }

        var beats: [String] {
            [value(.start), value(.action), value(.blocking)].compactMap { $0 }
        }

        /// One prohibition sentence: the single-take clause opens it, the bans follow.
        func prohibitionSentence(bans: [String]) -> String? {
            var clauses = [singleTake].compactMap { $0 }
            clauses += bans.map { $0.hasPrefix("no ") ? $0 : "no " + $0 }
            guard let first = clauses.first else { return nil }
            let sentence = clauses.joined(separator: ", ")
            return first == singleTake ? sentence : sentence.prefix(1).uppercased() + sentence.dropFirst()
        }

        /// Technique B: the labelled blocks, one per line, camera placed per model; Gemini Omni adds
        /// its single-take clause as the closing line.
        func blocks() -> String {
            let order: [Block]
            switch family {
            case .seedance, .cameraFirst, .kling4, .h3:
                order = [.references, .optics, .start, .action, .blocking, .setting, .light, .style, .ending, .locks, .exclusions]
            case .styleFirst:
                order = [.style, .references, .optics, .start, .action, .blocking, .setting, .light, .ending, .locks, .exclusions]
            case .generic:
                order = [.references, .start, .action, .blocking, .setting, .optics, .light, .style, .ending, .locks, .exclusions]
            case .geminiOmni:
                order = [.optics, .style, .light, .setting, .references, .start, .action, .blocking, .ending, .locks, .exclusions]
            }
            var parts: [String] = order.compactMap(labeledBlock)
            parts += ir.directives
            if let singleTake { parts.append(singleTake) }
            return lines(parts)
        }

        /// Technique A: the Caption Spine (video-prompting 12h): STYLE line, character lines, location
        /// line, the camera line (opening the prompt on Veo, Kling 3.x and Gemini Omni), the beats,
        /// "End with …", then the one prohibition sentence and its "Maintain … throughout".
        func captionSpine() -> String {
            var parts: [String] = []
            if cameraFirst, let cameraLine { parts.append(cameraLine) }
            if let style = labeled("STYLE", styleAndLight) { parts.append(style) }
            parts += references
            if let setting = value(.setting) { parts.append(setting) }
            if !cameraFirst, let cameraLine { parts.append(cameraLine) }
            parts += beats
            if let endLine { parts.append(endLine) }
            parts += ir.directives
            if let closing = prohibitionSentence(bans: exclusions) { parts.append(closing) }
            if let locksLine { parts.append(locksLine) }
            return lines(parts)
        }

        /// Technique C: the Master Style Block, then the story in prose, then its one terminal list,
        /// which also carries the bans of the single-take clause.
        func masterStyleBlock() -> String {
            var parts: [String] = []
            if let styleBlock = labeled("MASTER STYLE BLOCK", styleAndLight) { parts.append(styleBlock) }
            if cameraFirst, let cameraLine { parts.append(cameraLine) }
            parts += references
            if !cameraFirst, let cameraLine { parts.append(cameraLine) }
            if let setting = value(.setting) { parts.append(setting) }
            parts += beats
            if let endLine { parts.append(endLine) }
            parts += ir.directives
            if let singleTakePositive { parts.append(singleTakePositive) }
            if let locksLine { parts.append(locksLine) }
            if let terminal = terminalList(singleTakeBans + exclusions) { parts.append(terminal) }
            return lines(parts)
        }

        /// Kling 4.x long form: the ch. 12 block names, the camera mid-prompt (Kling 4.0 guide, 12g).
        /// The single-take clause and Kling's two necessary negatives share one block.
        func klingLongForm() -> String {
            var parts: [String] = [labeledBlock(.references)].compactMap { $0 }
            let bans = prohibitionSentence(bans: klingAudioBans)
            if singleTake != nil, let bans { parts.append("FORMAT MODE: \(bans)") }
            parts += [Block.start, .action, .blocking, .optics, .setting, .light].compactMap(labeledBlock)
            if let style = styleWithExclusion(label: "STYLE") { parts.append(style) }
            if singleTake == nil, let bans { parts.append("AUDIO: \(bans)") }
            parts += [Block.ending, .locks].compactMap(labeledBlock)
            parts += ir.directives
            return lines(parts)
        }

        /// Kling 4.x short template: [Asset Roles] → [Overall Settings] → [Sequence of Events], then
        /// the closing sentence (12h per-model placement). The IR carries no sound, so no [Audio] line
        /// is invented.
        func klingTemplate(technique: ProductionTechniqueV1?) -> String {
            var result: [String] = []
            if !references.isEmpty {
                result.append("[Asset Roles] " + BuilderSupport.joinClean(references))
            }
            var settings: [String] = []
            if technique == .masterStyleBlock {
                if let style = labeled("MASTER STYLE BLOCK", styleAndLight) { settings.append(style) }
            } else {
                if let style = styleWithExclusion(label: "STYLE") { settings.append(style) }
                if let light = value(.light) { settings.append(light) }
            }
            settings += [value(.setting), cameraLine].compactMap { $0 }
            if !settings.isEmpty {
                result.append("[Overall Settings] " + BuilderSupport.joinClean(settings))
            }
            let events = beats + [endLine].compactMap { $0 } + ir.directives
            if !events.isEmpty {
                result.append("[Sequence of Events] " + BuilderSupport.joinClean(events))
            }
            if technique == .masterStyleBlock {
                var closing = [singleTakePositive, locksLine].compactMap { $0 }
                let terminal = singleTakeBans + klingAudioBans.map { String($0.dropFirst(3)) } + exclusions
                closing.append("MUST NOT APPEAR: " + terminal.joined(separator: "; "))
                result.append(BuilderSupport.joinClean(closing))
            } else {
                let closing = [prohibitionSentence(bans: klingAudioBans), locksLine].compactMap { $0 }
                result.append(BuilderSupport.joinClean(closing))
            }
            return result.joined(separator: "\n")
        }

        func styleWithExclusion(label: String) -> String? {
            let parts = [labeled(label, ir.style), styleExclusion].compactMap { $0 }
            return parts.isEmpty ? nil : BuilderSupport.joinClean(parts)
        }
    }

    private enum Block {
        case references, start, action, blocking, setting, optics, light, style
        case ending, locks, exclusions, output
    }

    private enum ReferenceSyntax {
        case seedance, h3, descriptive
    }

    private static func compileBlocks(
        _ ir: VideoPromptIRV1,
        syntax: ReferenceSyntax,
        order: [Block],
        economy: Bool
    ) -> String {
        let blocks = order.compactMap { block(ir, $0, syntax: syntax, economy: economy) }
        return BuilderSupport.joinClean(blocks + ir.directives)
    }

    private static func block(
        _ ir: VideoPromptIRV1,
        _ block: Block,
        syntax: ReferenceSyntax,
        economy: Bool,
        bracketsIdentity: Bool = true
    ) -> String? {
        switch block {
        case .references:
            let lines = referenceLines(ir.references, syntax: syntax, economy: economy, bracketsIdentity: bracketsIdentity)
            return lines.isEmpty ? nil : "ACTIVE REFERENCES: " + lines.joined(separator: " ")
        case .start:
            return labeled("FIRST FRAME", ir.startState)
        case .action:
            var values: [String] = []
            if !clean(ir.subject).isEmpty { values.append(clean(ir.subject)) }
            values.append(contentsOf: ir.timedActionBeats.map {
                "t=\(formatSeconds($0.timeSeconds)): \(clean($0.action))"
            })
            if !clean(ir.temporalStructure).isEmpty {
                values.append(clean(ir.temporalStructure))
            }
            return values.isEmpty ? nil : "ACTION: " + values.joined(separator: " ")
        case .blocking:
            return ir.blocking.isEmpty ? nil : "BLOCKING / PERFORMANCE: "
                + ir.blocking.map(clean).filter { !$0.isEmpty }.joined(separator: " ")
        case .setting:
            return labeled("SETTING", ir.setting)
        case .optics:
            // 3.6.0 states only an approved or steered camera, and keeps its reasoned technical
            // values (lens, stop) word for word (SKILL rule 7); the legacy path still strips them.
            let values = [ir.composition, ir.camera].map(economy ? verbatim : clean).filter { !$0.isEmpty }
            return values.isEmpty ? nil : "OPTICS / CAMERA: " + values.joined(separator: " ")
        case .light:
            return labeled("LIGHTING / COLOR", ir.light)
        case .style:
            return labeled("STYLE", ir.style)
        case .ending:
            var values = [clean(ir.endState)].filter { !$0.isEmpty }
            if let transition = ir.transitionIntent, !clean(transition).isEmpty {
                values.append("Transition: \(clean(transition))")
            }
            return values.isEmpty ? nil : "ENDING STATE: " + values.joined(separator: " ")
        case .locks:
            return ir.continuityLocks.isEmpty ? nil : "POSITIVE LOCKS: "
                + ir.continuityLocks.map(clean).filter { !$0.isEmpty }.joined(separator: "; ") + "."
        case .exclusions:
            return ir.exclusions.isEmpty ? nil : "EXCLUSIONS: "
                + ir.exclusions.map(clean).filter { !$0.isEmpty }.joined(separator: "; ") + "."
        case .output:
            let duration = ir.durationSeconds.map {
                String(format: "%.3g", $0) + "s"
            } ?? "automatic duration"
            let aspect = clean(ir.aspectRatio).isEmpty ? "provider aspect" : clean(ir.aspectRatio)
            return "OUTPUT: \(duration), \(aspect), mode \(clean(ir.modeID))."
        }
    }

    /// One line per reference. From knowledge 3.6.0 on (`economy`) a scoped reference states its scope
    /// positively ("only"), without a second prohibition: SKILL rule 4 allows one prohibition sentence,
    /// and a reference line outside an ACTIVE REFERENCES block counts in the lint.
    private static func referenceLines(
        _ references: [VideoPromptReferenceV1],
        syntax: ReferenceSyntax,
        economy: Bool,
        bracketsIdentity: Bool = true
    ) -> [String] {
        var lines = references.map { reference in
            let label = referenceLabel(reference, syntax: syntax)
            // With the ByteDance sound symbols in use a subject name never sits in angle brackets.
            let identity = bracketsIdentity ? "<\(reference.identityLabel)>" : reference.identityLabel
            if reference.preservationScopeIDs.contains(PlanningSpatialAssetV1.geometryScopeID) {
                return "\(label) defines geometry, pose, camera and blocking only. Ignore its neutral materials and shading; use the approved appearance, identity and style references for the final look."
            }
            switch reference.role {
            case .character:
                return "\(label) defines \(identity) identity, wardrobe state, and visible design."
            case .location:
                return "\(label) defines \(identity) layout, materials, and spatial continuity."
            case .prop:
                return "\(label) defines \(identity) appearance, scale, and ownership."
            case .style:
                return "\(label) defines the approved visual treatment only."
            case .lighting:
                return "\(label) defines lighting direction, color, and material response."
            case .motion:
                return economy ? "\(label) defines motion and pacing only." : "\(label) defines motion and pacing only, not identity."
            case .audioTiming:
                return "\(label) defines timing and rhythm only; preserve the project track."
            case .voice:
                return economy ? "\(label) defines \(identity) voice timbre and delivery only."
                    : "\(label) defines \(identity) voice timbre and delivery only; do not reuse its words."
            case .startFrame:
                return "\(label) is the exact first frame at t=0."
            case .endFrame:
                return "\(label) is the exact final frame at the requested duration."
            case .sourceVideo:
                return "\(label) is the exact source video for this operation."
            case .other:
                return "\(label) performs the approved job \(identity) only."
            }
        }
        if references.filter({ $0.role == .character }).count > 1 {
            lines.append(economy ? "Keep every named character bound to its own reference."
                : "Keep every named character bound to its own reference; do not interchange appearances.")
        }
        return lines
    }

    private static func referenceLabel(
        _ reference: VideoPromptReferenceV1,
        syntax: ReferenceSyntax
    ) -> String {
        switch syntax {
        case .seedance:
            return reference.providerLabel
        case .h3:
            switch reference.modality {
            case .image: return "<Picture \(reference.modalityIndex)>"
            case .video: return "<Video \(reference.modalityIndex)>"
            case .audio: return "<Audio \(reference.modalityIndex)>"
            case .geometry: return "<Clay Render \(reference.modalityIndex)>"
            }
        case .descriptive:
            switch reference.modality {
            case .image: return "Reference image \(reference.modalityIndex)"
            case .video: return "Reference video \(reference.modalityIndex)"
            case .audio: return "Reference audio \(reference.modalityIndex)"
            case .geometry: return "Reference geometry \(reference.modalityIndex)"
            }
        }
    }

    private static func validate(
        _ ir: VideoPromptIRV1,
        dialect: VideoPromptDialectV1
    ) throws {
        guard ir.schema == videoPromptIRV1Schema else {
            throw VideoPromptCompilationErrorV1.unsupportedIRSchema(ir.schema)
        }
        guard dialect.version > 0,
              !clean(dialect.id).isEmpty,
              !clean(dialect.evidence).isEmpty else {
            throw VideoPromptCompilationErrorV1.invalidDialect
        }
        guard !clean(ir.modeID).isEmpty else {
            throw VideoPromptCompilationErrorV1.invalidMode
        }
        guard ir.references.map(\.planIndex) == Array(ir.references.indices) else {
            throw VideoPromptCompilationErrorV1.invalidReferenceOrder
        }
        for modality in VideoPromptReferenceModalityV1.allCasesForValidation {
            let actual = ir.references.filter { $0.modality == modality }.map(\.modalityIndex)
            let expected = actual.isEmpty ? [] : Array(1...actual.count)
            guard actual == expected else {
                throw VideoPromptCompilationErrorV1.invalidReferenceOrder
            }
        }
        for reference in ir.references {
            switch reference.role {
            case .startFrame, .endFrame:
                guard reference.modality == .image else {
                    throw VideoPromptCompilationErrorV1.invalidReferenceRole
                }
            case .sourceVideo, .motion:
                guard reference.modality == .video else {
                    throw VideoPromptCompilationErrorV1.invalidReferenceRole
                }
            case .audioTiming, .voice:
                guard reference.modality == .audio || reference.modality == .video else {
                    throw VideoPromptCompilationErrorV1.invalidReferenceRole
                }
            default:
                break
            }
        }
    }

    private static func labeled(_ label: String, _ value: String) -> String? {
        let value = clean(value)
        return value.isEmpty ? nil : "\(label): \(value)"
    }

    private static func clean(_ value: String) -> String {
        SlopStripper.strip(value).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A 3.6.0 camera value as approved or steered: whitespace collapsed and surrounding separators
    /// trimmed, nothing replaced or removed.
    private static func verbatim(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:"))
    }

    private static func formatSeconds(_ seconds: Double) -> String {
        String(format: "%.3f", seconds)
            .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
    }
}

private extension VideoPromptReferenceModalityV1 {
    static let allCasesForValidation: [Self] = [.image, .video, .audio, .geometry]
}
