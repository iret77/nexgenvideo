import Foundation

enum ModelTier: String, Codable, Sendable, CaseIterable, Comparable {
    case draft
    case production
    case premium

    var rank: Int {
        switch self {
        case .draft: 0
        case .production: 1
        case .premium: 2
        }
    }

    static func < (lhs: ModelTier, rhs: ModelTier) -> Bool { lhs.rank < rhs.rank }
}

/// Numeric order of a generation label: "02" < "2.3" < "3", "2.0" == "2", "O3" orders as 3.
struct ModelGenerationKey: Comparable, Hashable, Sendable {
    let components: [Int]

    init?(_ generation: String) {
        var parts: [Int] = []
        var current = ""
        for character in generation {
            if character.isASCII, character.isNumber {
                current.append(character)
            } else if character == ".", !current.isEmpty {
                parts.append(Int(current) ?? 0)
                current = ""
            } else if !current.isEmpty || !parts.isEmpty {
                break
            }
        }
        if !current.isEmpty { parts.append(Int(current) ?? 0) }
        while parts.count > 1, parts.last == 0 { parts.removeLast() }
        guard !parts.isEmpty else { return nil }
        components = parts
    }

    static func < (lhs: ModelGenerationKey, rhs: ModelGenerationKey) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }
}

struct ModelIdentity: Codable, Sendable, Hashable {
    let familyKey: String
    let familyName: String
    /// `nil` when neither the endpoint path, display name nor group key names a version.
    let generation: String?
    let tier: ModelTier
    let variantLabel: String?

    var generationKey: ModelGenerationKey? { generation.flatMap { ModelGenerationKey($0) } }
}

struct ModelTierMarker: Codable, Sendable, Equatable {
    let token: String
    let tier: ModelTier
    let finalSegmentOnly: Bool?

    init(token: String, tier: ModelTier, finalSegmentOnly: Bool? = nil) {
        self.token = token
        self.tier = tier
        self.finalSegmentOnly = finalSegmentOnly
    }
}

struct ModelVariantLabel: Codable, Sendable, Equatable {
    let token: String
    let label: String
}

struct ModelFamilyAlias: Codable, Sendable, Equatable {
    let key: String
    let name: String
    /// Lowercase endpoint prefixes; `{version}` captures a dotted number at that position.
    let patterns: [String]
    let generationPrefix: String?
    /// Two-digit versions without a dot ("25") read as "2.5".
    let compactVersions: Bool?
    /// Words fused to the captured version ("v2.5-turbo") that name the release instead of a tier.
    let generationSuffixes: [String]?
    let tierMarkers: [ModelTierMarker]?
    let variantTokens: [String]?

    init(
        key: String,
        name: String,
        patterns: [String],
        generationPrefix: String? = nil,
        compactVersions: Bool? = nil,
        generationSuffixes: [String]? = nil,
        tierMarkers: [ModelTierMarker]? = nil,
        variantTokens: [String]? = nil
    ) {
        self.key = key
        self.name = name
        self.patterns = patterns
        self.generationPrefix = generationPrefix
        self.compactVersions = compactVersions
        self.generationSuffixes = generationSuffixes
        self.tierMarkers = tierMarkers
        self.variantTokens = variantTokens
    }
}

/// A provider id for a model that another family names, such as Google's Gemini ids for Nano Banana models.
struct ModelEndpointAlias: Codable, Sendable, Equatable {
    /// Lowercase endpoint id; it also covers its sub-routes ("…/edit").
    let endpoint: String
    let family: String
    let generation: String?
    let tier: ModelTier
    let variant: String?
}

struct ModelIdentityAliasTable: Codable, Sendable, Equatable {
    let hostingSegments: [String]
    let vendorSegments: [String]
    let tierMarkers: [ModelTierMarker]
    let variantTokens: [String]
    let labels: [ModelVariantLabel]
    let families: [ModelFamilyAlias]
    var endpointAliases: [ModelEndpointAlias]? = nil
}

/// Endpoint path first; display name and group key only fill gaps, since providers label them inconsistently.
struct ModelIdentityParser: Sendable {
    static let versionPlaceholder = "{version}"

    private struct Pattern: Sendable {
        let family: Int
        let prefix: [Character]
        let capturesVersion: Bool
        let suffix: [Character]
    }

    private struct Resolution {
        let family: Int?
        let key: String
        let name: String
        let segments: [[String]]
        let version: String?
        let versionIsPositional: Bool
        let fusedToVersion: Bool
    }

    private let table: ModelIdentityAliasTable
    private let patterns: [Pattern]
    private let markers: [String: ModelTierMarker]
    private let familyMarkers: [[String: ModelTierMarker]]
    private let labels: [String: String]

    init(table: ModelIdentityAliasTable) {
        self.table = table
        var patterns: [Pattern] = []
        for (index, family) in table.families.enumerated() {
            for pattern in family.patterns {
                let lowered = pattern.lowercased()
                if let range = lowered.range(of: Self.versionPlaceholder) {
                    patterns.append(Pattern(
                        family: index,
                        prefix: Array(lowered[..<range.lowerBound]),
                        capturesVersion: true,
                        suffix: Array(lowered[range.upperBound...])
                    ))
                } else {
                    patterns.append(Pattern(family: index, prefix: Array(lowered), capturesVersion: false, suffix: []))
                }
            }
        }
        self.patterns = patterns
        markers = Dictionary(table.tierMarkers.map { ($0.token, $0) }, uniquingKeysWith: { first, _ in first })
        familyMarkers = table.families.map { family in
            Dictionary((family.tierMarkers ?? []).map { ($0.token, $0) }, uniquingKeysWith: { first, _ in first })
        }
        labels = Dictionary(table.labels.map { ($0.token, $0.label) }, uniquingKeysWith: { first, _ in first })
    }

    func identity(endpointID: String, displayName: String? = nil, groupKey: String? = nil) -> ModelIdentity {
        let id = endpointID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let alias = table.endpointAliases?.first(where: { id == $0.endpoint || id.hasPrefix($0.endpoint + "/") }),
           let family = table.families.first(where: { $0.key == alias.family }) {
            return ModelIdentity(
                familyKey: family.key, familyName: family.name, generation: alias.generation, tier: alias.tier,
                variantLabel: alias.variant
            )
        }
        let resolution = matchFamily(id) ?? fallback(id)
        let family = resolution.family.map { table.families[$0] }

        var segments = resolution.segments
        var generationSuffix: String?
        if resolution.versionIsPositional, resolution.fusedToVersion,
           let first = segments.first?.first,
           family?.generationSuffixes?.contains(first) == true {
            generationSuffix = first
            segments[0].removeFirst()
            segments = segments.filter { !$0.isEmpty }
        }

        var version = resolution.version.flatMap { Self.plausibleVersion($0) }
        if version == nil, !resolution.versionIsPositional {
            for word in segments.joined() {
                if let found = Self.versionWord(word) {
                    version = found
                    break
                }
            }
        }
        if let current = version, family?.compactVersions == true { version = Self.compact(current) }
        if version == nil, let displayName { version = Self.firstNumber(in: displayName, groupKeyRules: false) }
        if version == nil, let groupKey { version = Self.firstNumber(in: groupKey, groupKeyRules: true) }

        var votes = Set<ModelTier>()
        var variantWords: [String] = []
        let variantTokens = Set(table.variantTokens + (family?.variantTokens ?? []))
        for (segmentIndex, segment) in segments.enumerated() {
            for word in segment where Self.versionWord(word) == nil {
                if let tierMarker = self.marker(for: word, family: resolution.family) {
                    let isWholeFinalSegment = segmentIndex == segments.count - 1 && segment == [word]
                    if tierMarker.finalSegmentOnly == true, !isWholeFinalSegment { continue }
                    votes.insert(tierMarker.tier)
                    variantWords.append(word)
                } else if variantTokens.contains(word) || Self.isSizeWord(word) {
                    variantWords.append(word)
                }
            }
        }
        if votes.isEmpty, let displayName {
            for word in Self.displayWords(displayName) {
                guard let tierMarker = self.marker(for: word, family: resolution.family),
                      tierMarker.finalSegmentOnly != true else { continue }
                votes.insert(tierMarker.tier)
                variantWords.append(word)
            }
        }

        let tier: ModelTier
        if votes.contains(.draft), votes.contains(.premium) {
            tier = .production
        } else if votes.contains(.draft) {
            tier = .draft
        } else if votes.contains(.premium) {
            tier = .premium
        } else {
            tier = .production
        }

        var seen = Set<String>()
        var variantParts: [String] = []
        for word in variantWords {
            guard seen.insert(word).inserted else { continue }
            variantParts.append(label(for: word))
        }

        let generation = version.map { value -> String in
            var text = (family?.generationPrefix ?? "") + value
            if let generationSuffix { text += " " + Self.capitalized(generationSuffix) }
            return text
        }
        return ModelIdentity(
            familyKey: resolution.key,
            familyName: resolution.name,
            generation: generation,
            tier: tier,
            variantLabel: variantParts.isEmpty ? nil : variantParts.joined(separator: " ")
        )
    }

    private func matchFamily(_ id: String) -> Resolution? {
        let characters = Array(id)
        var best: (pattern: Pattern, length: Int, version: String?)?
        for pattern in patterns {
            guard let found = Self.match(pattern, in: characters) else { continue }
            if let current = best, found.length <= current.length { continue }
            best = (pattern: pattern, length: found.length, version: found.version)
        }
        guard let winner = best else { return nil }
        let family = table.families[winner.pattern.family]
        let rest = String(characters[winner.length...])
        return Resolution(
            family: winner.pattern.family,
            key: family.key,
            name: family.name,
            segments: rest.split(separator: "/").map { Self.words(of: String($0)) }.filter { !$0.isEmpty },
            version: winner.version,
            versionIsPositional: winner.pattern.capturesVersion,
            fusedToVersion: rest.hasPrefix("-")
        )
    }

    private func fallback(_ id: String) -> Resolution {
        let parts = id.split(separator: "/").map(String.init)
        guard !parts.isEmpty else {
            return Resolution(
                family: nil, key: id, name: id, segments: [], version: nil,
                versionIsPositional: false, fusedToVersion: false
            )
        }
        var vendor: String?
        var index = 0
        if table.hostingSegments.contains(parts[0]), parts.count > 1 {
            index = 1
        } else if parts.count > 1, Self.versionWord(parts[1]) == nil {
            vendor = parts[0]
            index = 1
        }
        while index + 1 < parts.count, table.vendorSegments.contains(parts[index]),
              Self.versionWord(parts[index + 1]) == nil {
            vendor = parts[index]
            index += 1
        }

        let words = Self.words(of: parts[index])
        var kept: [String] = []
        var version: String?
        for word in words {
            if Self.isNumeric(word) || Self.versionWord(word) != nil {
                if version == nil { version = Self.versionWord(word) ?? Self.plausibleVersion(word) }
            } else {
                kept.append(word)
            }
        }
        var popped: [String] = []
        while kept.count > 1, let last = kept.last, Self.isSizeWord(last) || markers[last] != nil {
            popped.insert(last, at: 0)
            kept.removeLast()
        }
        if kept.isEmpty { kept = Array(words.prefix(1)) }
        let keyWords = vendor.map { kept.first == $0 ? kept : [$0] + kept } ?? kept
        let key = keyWords.isEmpty ? id : keyWords.joined(separator: "-")
        let name = keyWords.isEmpty ? id : keyWords.map { Self.capitalized($0) }.joined(separator: " ")
        let remaining = parts[(index + 1)...].map { Self.words(of: $0) }.filter { !$0.isEmpty }
        return Resolution(
            family: nil,
            key: key,
            name: name,
            segments: (popped.isEmpty ? [] : [popped]) + remaining,
            version: version,
            versionIsPositional: version != nil,
            fusedToVersion: false
        )
    }

    private func marker(for word: String, family: Int?) -> ModelTierMarker? {
        if let family, let familyMarker = familyMarkers[family][word] { return familyMarker }
        return markers[word]
    }

    private func label(for word: String) -> String {
        if let label = labels[word] { return label }
        return Self.isSizeWord(word) ? word.uppercased() : Self.capitalized(word)
    }

    private static func match(_ pattern: Pattern, in characters: [Character]) -> (length: Int, version: String?)? {
        guard characters.starts(with: pattern.prefix) else { return nil }
        var index = pattern.prefix.count
        var version: String?
        if pattern.capturesVersion {
            guard index < characters.count, isDigit(characters[index]) else { return nil }
            let start = index
            index = endOfNumber(in: characters, from: index)
            version = String(characters[start..<index])
            guard characters[index...].starts(with: pattern.suffix) else { return nil }
            index += pattern.suffix.count
        }
        if index < characters.count, !isSeparator(characters[index]) { return nil }
        return (index, version)
    }

    private static func endOfNumber(in characters: [Character], from start: Int) -> Int {
        var index = start
        while index < characters.count, isDigit(characters[index]) { index += 1 }
        while index + 1 < characters.count, characters[index] == ".", isDigit(characters[index + 1]) {
            index += 1
            while index < characters.count, isDigit(characters[index]) { index += 1 }
        }
        return index
    }

    /// `v2`, `v2.5` or a dotted `1.5`; a bare integer is not a version inside a path.
    static func versionWord(_ word: String) -> String? {
        let prefixed = word.hasPrefix("v")
        let body = prefixed ? String(word.dropFirst()) : word
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty,
              parts.allSatisfy({ part in !part.isEmpty && part.allSatisfy { isDigit($0) } }),
              prefixed || parts.count > 1 else { return nil }
        return plausibleVersion(body)
    }

    /// Rejects date stamps such as "2512" that providers append instead of versions.
    static func plausibleVersion(_ text: String) -> String? {
        guard let head = text.split(separator: ".", omittingEmptySubsequences: false).first,
              (1...3).contains(head.count),
              text.allSatisfy({ isDigit($0) || $0 == "." }) else { return nil }
        return text
    }

    static func firstNumber(in text: String, groupKeyRules: Bool) -> String? {
        let units: Set<Character> = ["b", "k", "p", "x", "B", "K", "P", "X"]
        let characters = Array(text)
        var index = 0
        while index < characters.count {
            guard isDigit(characters[index]) else {
                index += 1
                continue
            }
            let start = index
            index = endOfNumber(in: characters, from: index)
            let run = String(characters[start..<index])
            let next: Character? = index < characters.count ? characters[index] : nil
            if groupKeyRules {
                let endsWord = index + 1 >= characters.count
                    || !(characters[index + 1].isLetter || characters[index + 1].isNumber)
                let unitSuffix = next.map { units.contains($0) } == true && endsWord
                if !unitSuffix, let version = plausibleVersion(run) {
                    return run.contains(".") ? version : compact(version)
                }
            } else if next.map({ !($0.isLetter || $0.isNumber) }) ?? true, let version = plausibleVersion(run) {
                return version
            }
        }
        return nil
    }

    static func compact(_ version: String) -> String {
        guard version.count == 2, version.allSatisfy({ isDigit($0) }), let first = version.first,
              first != "0", let last = version.last else { return version }
        return "\(first).\(last)"
    }

    static func isSizeWord(_ word: String) -> Bool {
        var body = Substring(word)
        if body.hasPrefix("a") { body = body.dropFirst() }
        guard body.count >= 2, body.hasSuffix("b") else { return false }
        return body.dropLast().split(separator: ".", omittingEmptySubsequences: false)
            .allSatisfy { part in !part.isEmpty && part.allSatisfy { isDigit($0) } }
    }

    private static func isNumeric(_ word: String) -> Bool {
        !word.isEmpty && word.allSatisfy { isDigit($0) }
    }

    private static func isDigit(_ character: Character) -> Bool {
        character >= "0" && character <= "9"
    }

    private static func isSeparator(_ character: Character) -> Bool {
        character == "/" || character == "-" || character == "_"
    }

    private static func words(of text: String) -> [String] {
        text.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { String($0) }
    }

    private static func displayWords(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map { String($0) }
    }

    private static func capitalized(_ word: String) -> String {
        word.prefix(1).uppercased() + String(word.dropFirst())
    }
}
