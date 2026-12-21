import Foundation

/// The Render Slate of ai-film-production from 3.6.0 on (SKILL rule 11, "The Render Slate — delivery wrapper
/// for every executable prompt"): the record bound to an executed prompt, with the rows `Render ID`,
/// `Intent`, `Crew choices`, `Run in`, `Settings`, `Lint`, `Inputs`, `Store in` and `Handoff`.
///
/// Rows are applicable rows only: an unknown row is omitted, never filled with a placeholder. A video
/// slate's `Lint` row is recomputed from the prompt bytes on every validation, so a stored slate cannot
/// carry a Lint row its prompt does not produce; the slate's schema names the lint rules of the
/// recount, so a stored slate keeps the rules it was built with. Settings never repeat inside a video prompt (no
/// double control); the take's duration is the one exception the techniques carry.
public struct RenderSlateV1: Codable, Sendable, Equatable {
    /// Lint row counted by the 3.6.0 rules.
    public static let schemaVersion = "render-slate/v1"
    /// Lint row counted by the 3.8.2 rules.
    public static let evidenceSchemaVersion = "render-slate/v2"

    /// The rules the Lint row of a slate with `schema` is counted by; nil for an unknown schema.
    public static func lintRules(schema: String) -> VideoPromptLintV1.RuleSet? {
        switch schema {
        case schemaVersion: return .v3_6_0
        case evidenceSchemaVersion: return .v3_8_2
        default: return nil
        }
    }

    /// What the slate's prompt drives: the Lint row belongs to video prompts; still prompts run the
    /// 24i checks instead and keep their canvas line in the prompt.
    public enum Medium: String, Codable, Sendable, Equatable {
        case video
        case still
    }

    /// Who wrote the prompt. The skill's delivery gates bind the agent's prompts; a director's own
    /// prompt is recorded with its Lint row and findings but never blocked.
    public enum Authorship: String, Codable, Sendable, Equatable {
        case agent
        case director
    }

    /// `<PROJECT>_<Shot ID>__<platform-model>__<operation>__P<nn>` (production-bible 22e).
    public struct RenderID: Codable, Sendable, Equatable, Hashable, CustomStringConvertible {
        /// Platform tokens: the prefixes of the platforms' reference keys (22e).
        public enum Platform: String, Codable, Sendable, CaseIterable {
            case higgsfield = "HF"
            case fal = "FAL"
            case runway = "RW"
            case openArt = "OA"
            case ar = "AR"
            case chatGPT = "CGPT"
            case flow = "FLOW"
            case gemini = "GEMINI"
            case geminiEnterprise = "GEAP"
            case kling = "KLING"
            case dreamina = "DREAMINA"
            case bytePlus = "BYTEPLUS"
        }

        /// Operation tokens (22e).
        public enum Operation: String, Codable, Sendable, CaseIterable {
            case textToVideo = "T2V"
            case omniReference = "OMNI"
            case videoEdit = "EDIT"
            case videoExtension = "EXT"
            case shotStill = "STILL"
            case sheet = "SHEET"
            case plate = "PLATE"
            case angle = "ANGLE"
            case upscale = "UPSCALE"
        }

        public enum GrammarError: Error, LocalizedError, Equatable, Sendable {
            case invalid(String)

            public var errorDescription: String? {
                switch self {
                case .invalid(let reason): return "Invalid Render ID: \(reason)."
                }
            }
        }

        /// The bible's title slug: ASCII capitals and digits.
        public let project: String
        /// The Shot ID from the shot board, or an asset's @tag without `@` for asset prompts.
        public let subject: String
        /// A deliberate creative alternative (`_v<letter>`), never a rerun.
        public let variant: Swift.Character?
        public let platform: Platform
        /// The run goes through Higgsfield Cinema Studio (`HF-CS4-…`).
        public let cinemaStudio: Bool
        /// The model name compressed to capitals and digits, version digits kept.
        public let model: String
        public let operation: Operation
        /// The prompt-package revision (`P01` …); a rewrite is the next revision, a rerun is not.
        public let revision: Int

        static let projectPattern = Rx.compile(#"^[A-Z0-9]+$"#)
        static let subjectPattern = Rx.compile(#"^[A-Za-z0-9]+(?:_[A-Za-z0-9]+)*$"#)
        static let modelPattern = Rx.compile(#"^[A-Z0-9]+$"#)
        static let variantSuffix = Rx.compile(#"^(.+)_v([A-Z])$"#)
        static let revisionPattern = Rx.compile(#"^P([0-9]{2,})$"#)

        public init(
            project: String, subject: String, variant: Swift.Character? = nil, platform: Platform,
            cinemaStudio: Bool = false, model: String, operation: Operation, revision: Int
        ) throws {
            guard Rx.search(project, Self.projectPattern) else {
                throw GrammarError.invalid("the project token must be ASCII capitals and digits")
            }
            guard Rx.search(subject, Self.subjectPattern) else {
                throw GrammarError.invalid("the Shot ID must be ASCII letters and digits joined by single underscores")
            }
            if let variant {
                guard variant.isASCII, variant.isUppercase else {
                    throw GrammarError.invalid("a variant is one ASCII capital letter")
                }
            }
            guard !cinemaStudio || platform == .higgsfield else {
                throw GrammarError.invalid("Cinema Studio runs only on Higgsfield")
            }
            guard Rx.search(model, Self.modelPattern) else {
                throw GrammarError.invalid("the model token must be ASCII capitals and digits")
            }
            guard revision >= 1 else { throw GrammarError.invalid("prompt-package revisions start at P01") }
            self.project = project
            self.subject = subject
            self.variant = variant
            self.platform = platform
            self.cinemaStudio = cinemaStudio
            self.model = model
            self.operation = operation
            self.revision = revision
        }

        public var platformModel: String {
            platform.rawValue + (cinemaStudio ? "-CS4" : "") + "-" + model
        }

        public var description: String {
            let variantToken = variant.map { "_v\($0)" } ?? ""
            let revisionToken = revision < 10 ? "0\(revision)" : "\(revision)"
            return "\(project)_\(subject)\(variantToken)__\(platformModel)__\(operation.rawValue)__P\(revisionToken)"
        }

        /// Parse a Render ID written in the 22e grammar.
        public static func parse(_ text: String) throws -> RenderID {
            let parts = text.components(separatedBy: "__")
            guard parts.count == 4, let head = parts[0].firstIndex(of: "_") else {
                throw GrammarError.invalid("expected <PROJECT>_<Shot ID>__<platform-model>__<operation>__P<nn>")
            }
            let project = String(parts[0][..<head])
            var subject = String(parts[0][parts[0].index(after: head)...])
            var variant: Swift.Character?
            if let match = variantSuffix.firstMatch(in: subject, range: Rx.fullRange(subject)),
               let base = Rx.group(match, 1, in: subject), let letter = Rx.group(match, 2, in: subject) {
                subject = base
                variant = letter.first
            }
            let platformModel = parts[1].components(separatedBy: "-")
            let cinemaStudio = platformModel.count == 3 && platformModel[1] == "CS4"
            guard platformModel.count == (cinemaStudio ? 3 : 2),
                  let platform = Platform(rawValue: platformModel[0]) else {
                throw GrammarError.invalid("unknown platform-model token \(parts[1])")
            }
            guard let operation = Operation(rawValue: parts[2]) else {
                throw GrammarError.invalid("unknown operation token \(parts[2])")
            }
            guard let match = revisionPattern.firstMatch(in: parts[3], range: Rx.fullRange(parts[3])),
                  let digits = Rx.group(match, 1, in: parts[3]), let revision = Int(digits) else {
                throw GrammarError.invalid("the revision must be P<nn>")
            }
            let parsed = try RenderID(
                project: project, subject: subject, variant: variant, platform: platform,
                cinemaStudio: cinemaStudio, model: platformModel[platformModel.count - 1],
                operation: operation, revision: revision
            )
            guard parsed.description == text else {
                throw GrammarError.invalid("\(text) is not in canonical form (\(parsed.description))")
            }
            return parsed
        }

        /// The bible's title as the PROJECT token: diacritics folded, ASCII capitals and digits only.
        /// Nil when nothing remains; then the Render ID row is held, never filled with a placeholder.
        public static func projectToken(fromTitle title: String) -> String? {
            let token = compress(title)
            return token.isEmpty ? nil : token
        }

        /// A model name compressed to capitals and digits with its version digits kept
        /// ("Seedance 2.5" → `SEEDANCE25`). Nil when nothing remains.
        public static func modelToken(fromName name: String) -> String? {
            let token = compress(name)
            return token.isEmpty ? nil : token
        }

        static func compress(_ text: String) -> String {
            let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            return String(folded.uppercased().unicodeScalars.filter { scalar in
                (65...90).contains(scalar.value) || (48...57).contains(scalar.value)
            }.map(Swift.Character.init))
        }

        public init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer().decode(String.self)
            self = try Self.parse(value)
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(description)
        }
    }

    /// The two halves of the `Crew choices` row.
    public struct CrewChoices: Codable, Sendable, Equatable {
        /// The axes this prompt deliberately does not instruct.
        public let leftToModel: [String]
        /// The craft-fillable decisions the canon did not fix, every look control included.
        public let decidedByCrew: [String]

        public init(leftToModel: [String], decidedByCrew: [String]) {
            self.leftToModel = leftToModel
            self.decidedByCrew = decidedByCrew
        }

        public var row: String {
            var halves: [String] = []
            if !leftToModel.isEmpty { halves.append("Left to the model: " + leftToModel.joined(separator: ", ") + ".") }
            if !decidedByCrew.isEmpty { halves.append("Decided by the crew: " + decidedByCrew.joined(separator: "; ") + ".") }
            return halves.joined(separator: " ")
        }
    }

    /// One executable UI value of the `Settings` row.
    public struct Setting: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable {
            case ratio
            case resolution
            /// The take's duration; the one setting a technique's form may carry in the prompt.
            case duration
            case audio
            case outputCount
            case control
        }

        public let kind: Kind
        public let value: String

        public init(kind: Kind, value: String) {
            self.kind = kind
            self.value = value
        }

        /// Settings whose literal value must never appear in a video prompt.
        /// A ratio or resolution value with digits ("16:9", "720p"); a word such as "auto" is no
        /// literal a prompt could repeat.
        var forbidsRepetitionInVideoPrompt: Bool {
            (kind == .ratio || kind == .resolution) && value.contains(where: \.isNumber)
        }
    }

    /// One line of the `Inputs` row, in slot or upload order.
    public struct Input: Codable, Sendable, Equatable {
        /// The reference handle (`@tag`) or, without a registered tag, the asset's name.
        public let handle: String
        /// What the reference is.
        public let what: String
        /// Its one job; for an anchor, whether it is a reference or a literal start or end frame.
        public let job: String

        public init(handle: String, what: String, job: String) {
            self.handle = handle
            self.what = what
            self.job = job
        }
    }

    /// The `Lint` row of a video prompt and the measures it failed.
    public struct LintRow: Codable, Sendable, Equatable {
        public let row: String
        public let fails: [String]
        /// The prompt carries a documented music-bleed escalation (12b): the restated music exclusion
        /// counts once.
        public let musicBleed: Bool
        /// Kling 4.x only (SKILL rule 6, ch. 14): the one style exclusion written beside the style
        /// statement. The script's count stays as measured; the gate admits this one sentence and the
        /// row says so. Nil, and absent from the encoded bytes, everywhere else.
        public let styleExclusion: String?

        public init(report: VideoPromptLintV1.Report) {
            self.init(report: report, styleExclusion: nil)
        }

        /// The row of `report`, admitting `styleExclusion` (a counted negation of the report).
        public init(report: VideoPromptLintV1.Report, styleExclusion: String?) {
            musicBleed = report.musicBleed
            self.styleExclusion = styleExclusion
            guard styleExclusion != nil else {
                row = report.lintRow
                fails = report.fails
                return
            }
            let measured = "negations \(report.negations)/1"
            let counted = report.negations - 1
            if let range = report.lintRow.range(of: measured) {
                row = report.lintRow.replacingCharacters(
                    in: range,
                    with: measured + " (Kling 4.x style exclusion admitted, rule 6: counted \(counted))"
                )
            } else {
                row = report.lintRow
            }
            fails = report.fails.compactMap { fail -> String? in
                guard fail == measured else { return fail }
                return counted > 1 ? measured + " (\(counted) after the admitted Kling 4.x style exclusion)" : nil
            }
        }

        /// The one counted negation written beside the prompt's style statement: a negation sentence on
        /// the line of the `STYLE:` statement, after it. Nil unless exactly one exists.
        public static func styleExclusion(in prompt: String, report: VideoPromptLintV1.Report) -> String? {
            let styleText = prompt.components(separatedBy: .newlines).compactMap { line -> String? in
                guard let range = line.range(of: "STYLE:") else { return nil }
                return String(line[range.upperBound...])
            }
            let beside = report.findings
                .filter { $0.measure == "negation" }
                .map(\.sentence)
                .filter { sentence in styleText.contains { $0.contains(sentence) } }
            return beside.count == 1 ? beside[0] : nil
        }
    }

    public enum ValidationError: Error, LocalizedError, Equatable, Sendable {
        case invalid(String)

        public var errorDescription: String? {
            switch self {
            case .invalid(let reason): return "The Render Slate is invalid: \(reason)."
            }
        }
    }

    public let schema: String
    public let medium: Medium
    public let authorship: Authorship
    public let renderID: RenderID?
    public let intent: String
    public let crewChoices: CrewChoices?
    public let runIn: String?
    public let settings: [Setting]
    public let lint: LintRow?
    public let inputs: [Input]
    public let storeIn: String?
    public let handoff: String?

    /// Build the slate of `prompt`; a video slate's Lint row is counted from the prompt bytes by
    /// `lintRules`, which the slate's schema records.
    public init(
        prompt: String,
        medium: Medium,
        authorship: Authorship,
        renderID: RenderID?,
        intent: String,
        crewChoices: CrewChoices?,
        runIn: String?,
        settings: [Setting],
        lintRules: VideoPromptLintV1.RuleSet = .v3_6_0,
        musicBleed: Bool = false,
        admitsStyleExclusion: Bool = false,
        inputs: [Input],
        storeIn: String?,
        handoff: String?
    ) throws {
        schema = lintRules == .v3_8_2 ? Self.evidenceSchemaVersion : Self.schemaVersion
        self.medium = medium
        self.authorship = authorship
        self.renderID = renderID
        self.intent = PythonText.strip(intent)
        self.crewChoices = crewChoices.flatMap { $0.leftToModel.isEmpty && $0.decidedByCrew.isEmpty ? nil : $0 }
        self.runIn = runIn.map(PythonText.strip).flatMap { $0.isEmpty ? nil : $0 }
        self.settings = settings.filter { !PythonText.strip($0.value).isEmpty }
        if medium == .video {
            let report = VideoPromptLintV1.lint(prompt, musicBleed: musicBleed, rules: lintRules)
            lint = LintRow(
                report: report,
                styleExclusion: admitsStyleExclusion ? LintRow.styleExclusion(in: prompt, report: report) : nil
            )
        } else {
            lint = nil
        }
        self.inputs = inputs
        self.storeIn = storeIn.map(PythonText.strip).flatMap { $0.isEmpty ? nil : $0 }
        self.handoff = handoff.map(PythonText.strip).flatMap { $0.isEmpty ? nil : $0 }
        try validate(prompt: prompt)
    }

    /// The setting values a video prompt repeats (double control).
    public func repeatedSettings(in prompt: String) -> [Setting] {
        guard medium == .video else { return [] }
        let lowered = prompt.lowercased()
        return settings.filter { setting in
            guard setting.forbidsRepetitionInVideoPrompt else { return false }
            let needle = Rx.escape(setting.value.lowercased())
            let pattern = Rx.compile("(?<![A-Za-z0-9])" + needle + "(?![A-Za-z0-9])")
            return Rx.search(lowered, pattern)
        }
    }

    /// Requires a well-formed slate whose Lint row is the one `prompt` produces. An agent-authored
    /// video prompt must also pass its machine-counted measures and must not repeat a setting.
    public func validate(prompt: String) throws {
        guard let rules = Self.lintRules(schema: schema) else { throw ValidationError.invalid("unknown schema \(schema)") }
        guard !intent.isEmpty else { throw ValidationError.invalid("the Intent row is empty") }
        switch medium {
        case .still:
            guard lint == nil else { throw ValidationError.invalid("a still prompt carries no video Lint row") }
        case .video:
            guard let lint else { throw ValidationError.invalid("a video prompt needs its Lint row") }
            let report = VideoPromptLintV1.lint(prompt, musicBleed: lint.musicBleed, rules: rules)
            let recount = LintRow(
                report: report,
                styleExclusion: lint.styleExclusion == nil ? nil : LintRow.styleExclusion(in: prompt, report: report)
            )
            guard recount == lint else {
                throw ValidationError.invalid("the Lint row does not match the prompt bytes (recount: \(recount.row))")
            }
            if authorship == .agent {
                guard lint.fails.isEmpty else {
                    throw ValidationError.invalid(
                        "the prompt fails its Lint row (\(lint.fails.joined(separator: "; "))); repair it, never deliver it"
                    )
                }
                let repeated = repeatedSettings(in: prompt)
                guard repeated.isEmpty else {
                    throw ValidationError.invalid(
                        "the prompt repeats the settings \(repeated.map(\.value).joined(separator: ", ")); a setting lives only in the slate"
                    )
                }
            }
        }
    }

    /// The `Settings` row text.
    public var settingsRow: String {
        settings.map { setting in
            switch setting.kind {
            case .audio: return "audio \(setting.value)"
            case .outputCount: return setting.value == "1" ? "1 output" : "\(setting.value) outputs"
            default: return setting.value
            }
        }.joined(separator: " · ")
    }

    /// The `Inputs` row text.
    public var inputsRow: String {
        inputs.enumerated().map { "\($0.offset + 1). \($0.element.handle) = \($0.element.what) — \($0.element.job)" }
            .joined(separator: " · ")
    }

    /// The applicable rows in the contract's order.
    public var rows: [(label: String, content: String)] {
        var rows: [(label: String, content: String)] = []
        if let renderID { rows.append((label: "Render ID", content: "`\(renderID)`")) }
        rows.append((label: "Intent", content: intent))
        if let crewChoices { rows.append((label: "Crew choices", content: crewChoices.row)) }
        if let runIn { rows.append((label: "Run in", content: runIn)) }
        if !settings.isEmpty { rows.append((label: "Settings", content: settingsRow)) }
        if let lint { rows.append((label: "Lint", content: lint.row)) }
        if !inputs.isEmpty { rows.append((label: "Inputs", content: inputsRow)) }
        if let storeIn { rows.append((label: "Store in", content: storeIn)) }
        if let handoff { rows.append((label: "Handoff", content: handoff)) }
        return rows
    }

    /// The slate as the Markdown table that sits directly above the prompt's code block.
    public var markdown: String {
        var lines = ["| Row | Content |", "|---|---|"]
        for row in rows {
            let content = row.content.replacingOccurrences(of: "|", with: "\\|")
                .replacingOccurrences(of: "\n", with: " ")
            lines.append("| \(row.label) | \(content) |")
        }
        return lines.joined(separator: "\n")
    }
}
