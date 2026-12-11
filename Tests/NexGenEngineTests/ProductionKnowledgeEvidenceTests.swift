import Foundation
import Testing
@testable import NexGenEngine

/// R17 and the carried 3.4-§7 row: dated platform, model, legal, source and agent-model evidence is
/// retrievable with its dates, ledger keys and confidence, and is never executable.
@Suite("Production knowledge 3.6.0 dated evidence")
struct ProductionKnowledgeEvidenceTests {
    private func archive() throws -> ProductionKnowledgeArchiveV1 {
        try #require(try EngineProductionKnowledgeResourcesV1.loadArchive(revision: .v3_6_0))
    }

    @Test("every dated-evidence record belongs to a domain and none is executable")
    func everyEvidenceRecordHasADomain() throws {
        let archive = try archive()
        let all = try archive.evidence()
        let ids = Set(all.map(\.recordID))
        for record in archive.records where record.disposition == ProductionKnowledgeArchiveV1.datedEvidenceDisposition {
            #expect(ids.contains(record.id), "\(record.id) is dated evidence without a domain")
        }
        #expect(all.allSatisfy { !$0.executable })
        for evidence in all {
            let read = try archive.read(evidence.recordID)
            #expect(evidence.receipt == read.receipt)
        }
        // Guidance stays guidance: the runbooks and the technique chapters are not evidence.
        for id in ["W1", "W3", "video-prompting-2754d80e7b56"] {
            let record = try #require(archive.record(id))
            #expect(try archive.evidence(for: record) == nil)
        }
        for domain in ProductionKnowledgeEvidenceV1.Domain.allCases {
            let records = try archive.evidence(domain: domain)
            #expect(!records.isEmpty, "no \(domain.rawValue) evidence")
        }
    }

    @Test("evidence is what coverage.md disposes as evidence: dated sections are evidence, rules and prompt profiles are guidance")
    func coverageEvidenceSectionsAreEvidence() throws {
        let archive = try archive()
        let legal = try archive.readEvidence("post-audio-legal ch. 20")
        #expect(legal.read.record.title == "20. Legal, licensing & disclosure")
        #expect(legal.evidence.domain == .legal)
        #expect(legal.evidence.dateScope == .record)
        #expect(legal.evidence.dates.contains("2026-12-09"))
        #expect(legal.evidence.confidence.contains(.verified))
        #expect(legal.evidence.confidence.contains(.singleSource))
        #expect(legal.read.receipt == legal.evidence.receipt)

        let profiles = try archive.readEvidence("renderability §6")
        #expect(profiles.evidence.domain == .model)
        #expect(!profiles.evidence.executable)
        // A unit of the quick profiles is evidence of the same domain.
        let unit = try #require(archive.records.first { $0.kind == "unit" && $0.sectionID == profiles.read.record.id })
        #expect(try archive.evidence(for: unit)?.domain == .model)

        // Dated sections, also in files that are otherwise guidance, by citation or by section ID.
        let evidence: [String: ProductionKnowledgeEvidenceV1.Domain] = [
            "renderability §6": .model,
            "post-audio-legal ch. 20": .legal,
            "production-pipeline ch. 5b": .platform,
            "pixar-look §10": .platform,
            "production-pipeline-28e3e538328e": .platform, // Higgsfield perspective tools
            "platform-ui-workflows-9c41ded60ef5": .platform, // Seedance 2.5 Draft Mode and Flash
            "platform-ui-workflows-a1fd6a9c928d": .platform, // Higgsfield MCP tool inventory (CIMD)
            "platforms-models-3e97f30bf3c3": .model, // ch. 13, the historical Cinema Studio archive
        ]
        for (key, domain) in evidence {
            let section = try #require(archive.record(key) ?? archive.resolveCitation(key), "\(key) does not resolve")
            #expect(section.kind == "section")
            #expect(section.disposition == ProductionKnowledgeArchiveV1.datedEvidenceDisposition, "\(key)")
            #expect(try archive.evidence(for: section)?.domain == domain, "\(key)")
        }

        // The verification gate, the route declaration and the MCP execution gate are rules, and the
        // live ch. 13b doctrine and the ch. 21 prompt-language profiles are guidance, although their
        // files hold dated evidence.
        for id in ["platform-ui-workflows-088f56e69ea5", "platform-ui-workflows-3bb5486988c8",
                   "platform-ui-workflows-f08b43869cb6", "platforms-models-1a6e68fa0889",
                   "platforms-models-3b03db86eb91", "platforms-models-6dd36106e42f", "platforms-models-9c3456e3404f"] {
            let section = try #require(archive.record(id))
            #expect(section.disposition == "retrievable-guidance-under-current-contract", "\(id)")
            #expect(try archive.evidence(for: section) == nil, "\(id) is guidance")
        }
        // A worked example is neither evidence nor project canon.
        let example = try #require(archive.record("worked-example-dcf17273fe29"))
        #expect(example.disposition == "worked-example-not-project-canon")
        #expect(try archive.evidence(for: example) == nil)

        // Neighbouring guidance sections of the same files stay guidance.
        #expect(throws: ProductionKnowledgeErrorV1.self) { try archive.readEvidence("renderability §2") }
        #expect(throws: ProductionKnowledgeErrorV1.self) { try archive.readEvidence("post-audio-legal ch. 18") }
        #expect(throws: ProductionKnowledgeErrorV1.self) { try archive.readEvidence("W1") }
    }

    @Test("the version ledger yields the newest stored receipt per prefix, never a scoped or missing one")
    func newestLedgerKeys() throws {
        let archive = try archive()
        // platform-ui-workflows §0: the MCP tool calls of 2026-12-10 are the newest Higgsfield MCP receipt.
        #expect(try archive.newestLedgerKey(prefix: "HF-MCP")?.description == "HF-MCP@2026-12-10")
        #expect(try archive.newestLedgerKey(prefix: "HF-API")?.description == "HF-API@2026-12-09")
        #expect(try archive.newestLedgerKey(prefix: "FAL-MCP")?.description == "FAL-MCP@2026-09-04")
        #expect(try archive.newestLedgerKey(prefix: "GEMINI-API")?.description == "GEMINI-API@2026-12-09")
        // No stored receipt: NGV's direct fal API route has no ledger prefix in the source.
        #expect(try archive.newestLedgerKey(prefix: "FAL-API") == nil)
        // ChatGPT keys carry a model scope and never answer the bare prefix.
        #expect(try archive.newestLedgerKey(prefix: "CGPT-IMG") == nil)
        // HF-BRIDGE-MCP is its own prefix, not a Higgsfield MCP receipt.
        #expect(try archive.newestLedgerKey(prefix: "HF-BRIDGE-MCP")?.description == "HF-BRIDGE-MCP@2026-09-04")
    }

    @Test("dates, ledger keys and confidence labels are read from the exact text")
    func extraction() {
        let text = "🟡 Draft Mode (`HF-WEB@2026-12-09`; launch `HF-API@2026-09-18`), DCR off on 2027-01-01 "
            + "[PP 2026-12-10]; `CGPT-IMG@gpt-image-2.6@2026-12-09`; `HF-BRIDGE-MCP@2026-09-04`; "
            + "not a date: 2026-13-01, 12026-01-01."
        #expect(ProductionKnowledgeEvidenceV1.dates(in: text)
                == ["2026-09-04", "2026-09-18", "2026-12-09", "2026-12-10", "2027-01-01"])
        #expect(ProductionKnowledgeEvidenceV1.ledgerKeys(in: text).map(\.description)
                == ["HF-WEB@2026-12-09", "HF-API@2026-09-18", "CGPT-IMG@gpt-image-2.6@2026-12-09",
                    "HF-BRIDGE-MCP@2026-09-04"])
        #expect(ProductionKnowledgeEvidenceV1.ledgerKeys(in: text).first { $0.prefix == "CGPT-IMG" }?.scope
                == "gpt-image-2.6")
        #expect(ProductionKnowledgeEvidenceV1.confidence(in: text) == [.singleSource, .firstParty])
        #expect(ProductionKnowledgeEvidenceV1.confidence(in: "house doctrine, unlabeled").isEmpty)
    }

    @Test("a unit without its own date inherits its section's dates")
    func undatedUnitsInheritTheirSection() throws {
        let archive = try archive()
        let all = try archive.evidence(kinds: ["unit"])
        let inherited = try #require(all.first { $0.dateScope == .section })
        let section = try #require(archive.record(inherited.sectionID))
        let unit = try #require(archive.record(inherited.recordID))
        #expect(ProductionKnowledgeEvidenceV1.dates(in: unit.text).isEmpty)
        #expect(inherited.dates == ProductionKnowledgeEvidenceV1.dates(in: section.text))
        #expect(!inherited.dates.isEmpty)
    }
}
