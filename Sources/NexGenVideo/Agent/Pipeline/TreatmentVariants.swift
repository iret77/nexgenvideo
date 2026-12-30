import Foundation

/// Story variants proposed before the first Treatment. The Treatment workspace shows them as cards;
/// the treatment_variant dialog only collects which card the user picks.
struct TreatmentVariants: Codable, Equatable, Sendable {
    struct Variant: Codable, Equatable, Sendable, Identifiable {
        let id: String
        let title: String
        let logline: String
        let approach: String
        /// Only a Music Video has a song.
        let songUse: String?
        let keyImages: [String]

        enum CodingKeys: String, CodingKey {
            case id, title, logline, approach
            case songUse = "song_use"
            case keyImages = "key_images"
        }
    }

    static let schemaVersion = "treatment-variants/v1"
    static let relativePath = "treatment/variants.json"
    static let toolName = "record_story_variants"
    static let sectionID = "treatment_variant"
    /// The optional line beside the choice; the host words it.
    static let directionID = "direction"
    static let minVariants = 2
    static let maxVariants = 3
    static let maxIDLength = 32
    static let maxTitleLength = 40
    static let maxLoglineLength = 240
    static let maxApproachLength = 600
    static let maxSongUseLength = 600
    static let maxKeyImages = 4
    static let maxKeyImageLength = 160
    private static let idCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_")

    let schema: String
    let variants: [Variant]

    /// Strict parse of the tool arguments; the thrown message names the exact violation.
    static func parse(_ args: [String: Any], hasSong: Bool) throws -> TreatmentVariants {
        try allowKeys(args, ["variants"], path: toolName)
        guard let raw = args["variants"] as? [[String: Any]] else {
            throw ToolError("\(toolName).variants must be an array of variant objects.")
        }
        guard (minVariants...maxVariants).contains(raw.count) else {
            throw ToolError("\(toolName).variants needs \(minVariants)–\(maxVariants) materially different variants (got \(raw.count)).")
        }
        let variants: [Variant] = try raw.enumerated().map { index, item in
            let path = "\(toolName).variants[\(index)]"
            try allowKeys(item, ["id", "title", "logline", "approach", "song_use", "key_images"], path: path)
            let id = try text(item["id"], path: "\(path).id", maxLength: maxIDLength)
            guard id.unicodeScalars.allSatisfy({ idCharacters.contains($0) }) else {
                throw ToolError("\(path).id may contain only lowercase ASCII letters, digits and underscores.")
            }
            guard hasSong || item["song_use"] == nil else {
                throw ToolError("\(path).song_use belongs to a Music Video. This production has no song; leave it out.")
            }
            guard let images = item["key_images"] as? [Any], (1...maxKeyImages).contains(images.count) else {
                throw ToolError("\(path).key_images needs 1–\(maxKeyImages) concrete images.")
            }
            return Variant(
                id: id,
                title: try text(item["title"], path: "\(path).title", maxLength: maxTitleLength),
                logline: try text(item["logline"], path: "\(path).logline", maxLength: maxLoglineLength),
                approach: try text(item["approach"], path: "\(path).approach", maxLength: maxApproachLength),
                songUse: try hasSong ? text(item["song_use"], path: "\(path).song_use", maxLength: maxSongUseLength) : nil,
                keyImages: try images.enumerated().map { try text($1, path: "\(path).key_images[\($0)]", maxLength: maxKeyImageLength) }
            )
        }
        guard Set(variants.map(\.id)).count == variants.count,
              Set(variants.map { $0.title.lowercased() }).count == variants.count else {
            throw ToolError("\(toolName).variants needs a distinct id and title for every variant.")
        }
        return TreatmentVariants(schema: schemaVersion, variants: variants)
    }

    static func url(dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent(relativePath)
    }

    /// The recorded variants, or nil when none exist. A present but unreadable file is an error.
    static func load(dataRoot: URL) throws -> TreatmentVariants? {
        let file = Self.url(dataRoot: dataRoot)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let value = try JSONDecoder().decode(TreatmentVariants.self, from: Data(contentsOf: file))
        guard value.schema == schemaVersion,
              (minVariants...maxVariants).contains(value.variants.count) else {
            throw ToolError("The recorded story variants are unreadable. Record them again with \(toolName).")
        }
        return value
    }

    func save(dataRoot: URL) throws {
        let url = Self.url(dataRoot: dataRoot)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// A variant choice is valid only as one single-select section whose options are exactly these cards.
    func validateSelectionDialog(_ dialog: AgentDialog) throws {
        guard dialog.workflowDecision == .treatmentVariant,
              dialog.fileIntake == nil,
              dialog.textField == nil,
              dialog.sections.count == 1 || (dialog.sections.count == 2 && Self.isDirection(dialog.sections[1])),
              let section = dialog.sections.first,
              section.id == Self.sectionID,
              section.allowsCustom,
              case .choices(let options, let multiSelect) = section.kind,
              !multiSelect,
              options.map(\.id) == variants.map(\.id),
              options.map(\.label) == variants.map(\.title) else {
            throw ToolError(
                "The story variant dialog must start with one single-select treatment_variant section with Other enabled; only one optional single-line text section with id direction may follow. Its options are exactly the recorded variants, in order: "
                    + variants.map { "\($0.id) “\($0.title)”" }.joined(separator: ", ")
                    + ". Record changed variants with \(Self.toolName) first."
            )
        }
        // A projection would open another workspace over the cards.
        guard dialog.projection.isEmpty else {
            throw ToolError("The story variant dialog opens beside its cards in the Treatment workspace. Leave out projection.")
        }
    }

    /// The user picked one of these cards, or answered this choice in their own words.
    func isChosen(in answers: [PhaseDecisionLedger.Answer]) -> Bool {
        guard let answer = answers.last(where: { $0.sectionID == Self.sectionID }),
              answer.optionIDs == variants.map(\.id).sorted() else { return false }
        return answer.selectedOptionIDs.isEmpty
            ? !answer.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            : Set(answer.selectedOptionIDs).isSubset(of: variants.map(\.id))
    }

    private static func isDirection(_ section: AgentDialog.Section) -> Bool {
        guard section.id == directionID, case .text(multiline: false, offersProposals: false) = section.kind else { return false }
        return !section.required
    }

    private static func allowKeys(_ dict: [String: Any], _ allowed: Set<String>, path: String) throws {
        let unknown = Set(dict.keys).subtracting(allowed)
        guard unknown.isEmpty else {
            throw ToolError("\(path): unknown keys \(unknown.sorted()); allowed: \(allowed.sorted()).")
        }
    }

    private static func text(_ raw: Any?, path: String, maxLength: Int) throws -> String {
        guard let string = raw as? String else { throw ToolError("\(path) must be a string.") }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ToolError("\(path) must be a non-empty string.") }
        guard trimmed.count <= maxLength else { throw ToolError("\(path) exceeds \(maxLength) characters.") }
        return trimmed
    }
}
