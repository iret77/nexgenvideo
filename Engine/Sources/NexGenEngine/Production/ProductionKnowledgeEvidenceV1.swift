import Foundation

/// One dated evidence record of a knowledge revision's retrieval archive: a vendor surface, model,
/// legal or source-registry passage with the dates and confidence labels it states, and the
/// host-computed receipt of its exact bytes.
///
/// Evidence is never executable (migration decision 6, R17): a model, mode, route or price named
/// here enables nothing. Execution comes only from the live catalog (`CatalogCapabilityRuntime`)
/// and a verified route receipt; this record can at most be cited as the stored reference of a
/// receipt that was not live-checked.
public struct ProductionKnowledgeEvidenceV1: Codable, Sendable, Equatable {
    public enum Domain: String, Codable, Sendable, CaseIterable {
        /// Vendor surfaces, access routes, ledger keys (platform-ui-workflows).
        case platform
        /// Model prompt profiles and model quick profiles (platforms-models, renderability §6).
        case model
        /// Legal, licensing and disclosure status (post-audio-legal ch. 20).
        case legal
        /// The source registry and its confidence tags (sources).
        case sources
        /// Dated agent-model measurements and the cold-test protocol (agent-models).
        case agentModels = "agent-models"
    }

    /// The confidence legend of the source (SKILL Scope & version; legend in sources.md).
    public enum Confidence: String, Codable, Sendable, CaseIterable {
        /// 🟢 verified or production-proven.
        case verified
        /// 🟡 single source.
        case singleSource = "single-source"
        /// 🔴 marketing claim.
        case marketingClaim = "marketing-claim"
        /// ⚠️ the sources conflict.
        case sourceConflict = "source-conflict"
        /// [PP] first-party production evidence of the source (not an NGV measurement).
        case firstParty = "first-party"

        var markers: [String] {
            switch self {
            case .verified: return ["\u{1F7E2}"]
            case .singleSource: return ["\u{1F7E1}"]
            case .marketingClaim: return ["\u{1F534}"]
            case .sourceConflict: return ["\u{26A0}"]
            case .firstParty: return ["[PP]", "[PP ", "[PP,"]
            }
        }
    }

    /// A version-ledger key of the source (`HF-MCP@2026-12-09`): a stored platform receipt dated by
    /// the day the source checked the surface.
    public struct LedgerKey: Codable, Sendable, Equatable, Hashable, CustomStringConvertible {
        public let prefix: String
        /// The scope between prefix and date (`gpt-image-2.6` in `CGPT-IMG@gpt-image-2.6@2026-12-09`).
        public let scope: String?
        public let date: String

        public var description: String {
            [prefix, scope, date].compactMap { $0 }.joined(separator: "@")
        }
    }

    /// Where `dates` come from: the passage itself, or, for a passage that states none, its governing
    /// section (the source's "nearest version scope" rule); `undated` when neither states a day.
    public enum DateScope: String, Codable, Sendable {
        case record
        case section
        case undated
    }

    public let recordID: String
    public let sectionID: String
    public let title: String
    public let kind: String
    public let domain: Domain
    /// The ISO days stated (check days, publication days and announced deadlines alike), ascending
    /// and unique.
    public let dates: [String]
    public let dateScope: DateScope
    public let ledgerKeys: [LedgerKey]
    /// The confidence labels the record carries, in legend order; empty when unlabeled.
    public let confidence: [Confidence]
    /// Always false: evidence never enables a model, mode, route, price or spend.
    public let executable: Bool
    public let receipt: ProductionKnowledgeArchiveV1.Receipt

    static let datePattern = Rx.compile(
        #"(?<![0-9])20[0-9]{2}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12][0-9]|3[01])(?![0-9])"#
    )
    static let ledgerKeyPattern = Rx.compile(
        #"(?<![A-Za-z0-9-])([A-Z][A-Z0-9]*(?:-[A-Z0-9]+)*)@(?:([a-z][a-z0-9.-]*)@)?(20[0-9]{2}-[0-9]{2}-[0-9]{2})(?![0-9])"#
    )

    static func dates(in text: String) -> [String] {
        Array(Set(Rx.allGroup0(text, datePattern))).sorted()
    }

    static func ledgerKeys(in text: String) -> [LedgerKey] {
        var keys: [LedgerKey] = []
        for match in ledgerKeyPattern.matches(in: text, range: Rx.fullRange(text)) {
            guard let prefix = Rx.group(match, 1, in: text), let date = Rx.group(match, 3, in: text) else { continue }
            let key = LedgerKey(prefix: prefix, scope: Rx.group(match, 2, in: text), date: date)
            if !keys.contains(key) { keys.append(key) }
        }
        return keys
    }

    static func confidence(in text: String) -> [Confidence] {
        Confidence.allCases.filter { label in label.markers.contains { text.contains($0) } }
    }
}

extension ProductionKnowledgeArchiveV1 {
    /// The archive disposition of a passage that is dated evidence.
    public static let datedEvidenceDisposition = "dated-evidence-not-executable"

    /// Sections whose coverage disposition (`coverage.md`) is dated evidence while their records carry
    /// the contract's guidance disposition: the model quick profiles, the legal status chapter and the
    /// version-volatile Higgsfield object model, perspective tools and vendor case study. Keyed by
    /// citation, or by section ID where the section has no citation of its own.
    public static let evidenceCitations: [String: ProductionKnowledgeEvidenceV1.Domain] = [
        "renderability §6": .model,
        "post-audio-legal ch. 20": .legal,
        "production-pipeline ch. 5b": .platform,
        "pixar-look §10": .platform,
        // "Higgsfield perspective tools", a subsection of production-pipeline ch. 9.
        "production-pipeline-28e3e538328e": .platform,
    ]

    static let evidenceFiles: [String: ProductionKnowledgeEvidenceV1.Domain] = [
        "references/platform-ui-workflows.md": .platform,
        "references/platforms-models.md": .model,
        "references/sources.md": .sources,
        "references/agent-models.md": .agentModels,
    ]

    /// The governing section IDs of `evidenceCitations` in this archive.
    func evidenceSectionDomains() -> [String: ProductionKnowledgeEvidenceV1.Domain] {
        var domains: [String: ProductionKnowledgeEvidenceV1.Domain] = [:]
        for (citation, domain) in Self.evidenceCitations {
            if let section = record(citation) ?? resolveCitation(citation) { domains[section.sectionID] = domain }
        }
        return domains
    }

    /// The evidence domain of a record, nil when the record is guidance rather than evidence.
    public func evidenceDomain(of record: Record) -> ProductionKnowledgeEvidenceV1.Domain? {
        evidenceDomain(of: record, sections: evidenceSectionDomains())
    }

    func evidenceDomain(
        of record: Record,
        sections: [String: ProductionKnowledgeEvidenceV1.Domain]
    ) -> ProductionKnowledgeEvidenceV1.Domain? {
        if let domain = sections[record.sectionID] { return domain }
        guard record.disposition == Self.datedEvidenceDisposition else { return nil }
        return Self.evidenceFiles[record.source.path]
    }

    /// The evidence view of one record with its receipt; nil when the record is not evidence.
    public func evidence(for record: Record) throws -> ProductionKnowledgeEvidenceV1? {
        try evidence(for: record, sections: evidenceSectionDomains())
    }

    func evidence(
        for record: Record,
        sections: [String: ProductionKnowledgeEvidenceV1.Domain]
    ) throws -> ProductionKnowledgeEvidenceV1? {
        guard let domain = evidenceDomain(of: record, sections: sections) else { return nil }
        let receipt = try self.read(record.id).receipt
        var dates = ProductionKnowledgeEvidenceV1.dates(in: record.text)
        var scope = ProductionKnowledgeEvidenceV1.DateScope.record
        if dates.isEmpty {
            if record.kind != "section", let section = self.record(record.sectionID) {
                dates = ProductionKnowledgeEvidenceV1.dates(in: section.text)
            }
            scope = dates.isEmpty ? .undated : .section
        }
        return ProductionKnowledgeEvidenceV1(
            recordID: record.id, sectionID: record.sectionID, title: record.title, kind: record.kind,
            domain: domain, dates: dates, dateScope: scope,
            ledgerKeys: ProductionKnowledgeEvidenceV1.ledgerKeys(in: record.text),
            confidence: ProductionKnowledgeEvidenceV1.confidence(in: record.text),
            executable: false, receipt: receipt
        )
    }

    /// Every evidence record of `domain` (all domains when nil) of the given kinds, in archive order.
    public func evidence(
        domain: ProductionKnowledgeEvidenceV1.Domain? = nil,
        kinds: Set<String>? = nil
    ) throws -> [ProductionKnowledgeEvidenceV1] {
        let sections = evidenceSectionDomains()
        return try records.compactMap { record in
            if let kinds, !kinds.contains(record.kind) { return nil }
            guard let evidence = try self.evidence(for: record, sections: sections) else { return nil }
            return domain == nil || evidence.domain == domain ? evidence : nil
        }
    }

    /// One evidence record by record ID or source citation, with its complete bytes and receipt.
    /// Guidance records are refused: they are read with `read`, not as evidence.
    public func readEvidence(_ idOrCitation: String) throws -> (read: Read, evidence: ProductionKnowledgeEvidenceV1) {
        guard let record = self.record(idOrCitation) ?? resolveCitation(idOrCitation) else {
            throw ProductionKnowledgeErrorV1.missingResource("archives/\(sourceVersion)/\(idOrCitation)")
        }
        guard let evidence = try self.evidence(for: record) else {
            throw ProductionKnowledgeErrorV1.invalidValue(
                path: record.id, reason: "this record is guidance, not dated evidence; read it with read"
            )
        }
        return (read: try self.read(record.id), evidence: evidence)
    }

    /// The newest stored platform receipt for a ledger prefix (`HF-MCP`), as the source's version
    /// ledger and platform passages state it; nil when the source stores none for that prefix. Only
    /// keys without a scope segment count, so `CGPT-IMG@gpt-image-2.6@…` never answers `CGPT-IMG`.
    /// The key is a dated reference for a `from reference` receipt state, never a live check.
    public func newestLedgerKey(prefix: String) throws -> ProductionKnowledgeEvidenceV1.LedgerKey? {
        try evidence(domain: .platform)
            .flatMap(\.ledgerKeys)
            .filter { $0.prefix == prefix && $0.scope == nil }
            .max { $0.date < $1.date }
    }
}
