import Foundation
import Testing
@testable import NexGenEngine

@Suite("Version-keyed production knowledge retrieval archive")
struct ProductionKnowledgeArchiveTests {
    private func archive() throws -> ProductionKnowledgeArchiveV1 {
        try #require(try EngineProductionKnowledgeResourcesV1.loadArchive(revision: .v3_6_0))
    }

    @Test("the 3.6.0 archive is complete with exact receipts and 3.1.1 has none")
    func completeInventoryAndExactReceipts() throws {
        let archive = try archive()
        #expect(archive.sourceVersion == "3.6.0")
        #expect(archive.sourceCommit == "46a02f2038df1944ff58ff435fb406010f76b3e8")
        #expect(archive.archiveSHA256 == "f962bc5b419c68a99046c04f328090d320bb82a4929914bedea0891d4abc29d4")
        for (kind, count) in [("section", 306), ("unit", 728), ("blueprint", 42),
                              ("runbook", 10), ("table", 61), ("template", 24), ("medium-row", 30)] {
            let records = archive.records.filter { $0.kind == kind }
            #expect(records.count == count)
            for record in records {
                let read = try archive.read(record.id)
                #expect(read.receipt.sha256 == FileDigest.sha256(of: Data(read.record.text.utf8)))
                #expect(read.receipt.utf8Bytes == read.record.text.utf8.count)
                #expect(read.receipt.sourceVersion == "3.6.0")
            }
        }
        let w10 = try archive.read("W10")
        #expect(w10.record.text.contains("W10 — Storyboard-first production model"))
        #expect(w10.record.text == archive.record(w10.record.sectionID)?.text)
        #expect(try EngineProductionKnowledgeResourcesV1.loadArchive(revision: .v3_1_1)?.sourceVersion == nil)
    }

    @Test("the 3.8.2 archive serves its own procedures, techniques and loading map")
    func archiveOf382() throws {
        let archive = try #require(try EngineProductionKnowledgeResourcesV1.loadArchive(revision: .v3_8_2))
        #expect(archive.sourceCommit == "d2b403dd01d8ebe5d51b25cffb836dbc404aa806")
        #expect(archive.records.count == 1414)
        #expect(try archive.read("W10").record.text.contains("Stage 3 route test, before asset orders"))
        #expect(try archive.read("W5").record.text.contains("Sequence fit for all shots"))
        for technique in ["A", "B"] {
            #expect(try !archive.readTechnique(technique).isEmpty, "\(technique)")
        }
        let medium = try #require(archive.records.first { $0.kind == "medium-row" })
        #expect(try archive.readTechnique("C", mediumID: medium.id).contains { $0.record.id == medium.id })
    }

    @Test("technique reads use the 3.6.0 shared lint units, never the 3.4 ones")
    func blockPlanReadsSharedChecksWithoutCaptionSpineForm() throws {
        let archive = try archive()
        let reads = try archive.readTechnique("B")
        let ids = reads.map(\.receipt.recordID)
        #expect(ids == ["video-prompting-711dce0e97b1", "video-prompting-45cad1eb4005",
                        "video-prompting-4acb7d6c303e", "video-prompting-ed9efcd3ec50",
                        "video-prompting-2754d80e7b56-u14442", "video-prompting-2754d80e7b56-u5340"])
        #expect(!reads.map(\.record.text).joined().contains("Form — eight elements"))
        #expect(archive.record("video-prompting-2754d80e7b56-u11921") == nil)
        #expect(archive.record("video-prompting-2754d80e7b56-u4880") == nil)
        let lint = try #require(reads.first { $0.receipt.recordID == "video-prompting-2754d80e7b56-u14442" })
        #expect(lint.record.text.contains("seven measures"))
        #expect(lint.record.text.contains("lint_prompt"))
        // A reads its whole section once; the shared units are already inside it.
        let caption = try archive.readTechnique("A")
        #expect(caption.map(\.receipt.recordID) == ["video-prompting-2754d80e7b56"])
        #expect(caption[0].record.text.contains("Form — eight elements"))
    }

    @Test("technique C reads one medium, its own example only, and the complete Master Style form")
    func masterStylePlanCarriesOneMediumAndCompleteForm() throws {
        let archive = try archive()
        let media = archive.mediumRows
        let sumi = try #require(media.first { $0.title == "Sumi-e ink wash" })
        let reads = try archive.readTechnique("C", mediumID: sumi.id)
        #expect(reads.filter { $0.record.kind == "medium-row" }.map(\.record.id) == [sumi.id])
        let text = reads.map(\.record.text).joined(separator: "\n")
        #expect(text.contains("MUST NOT APPEAR"))
        #expect(text.contains("Filled example — technique C on the Sumi-e ink wash row"))
        #expect(!reads.map(\.record.id).contains("style-control-229b9a58a150"))
        #expect(!reads.map(\.record.id).contains("style-control-229b9a58a150-u900"))
        #expect(reads.suffix(2).map(\.record.id) == ["video-prompting-2754d80e7b56-u14442",
                                                     "video-prompting-2754d80e7b56-u5340"])
        for other in media where other.id != sumi.id {
            #expect(!text.contains(other.text))
        }
        let claymation = try #require(media.first { $0.title == "Claymation" })
        let clay = try archive.readTechnique("C", mediumID: claymation.id)
        #expect(clay.filter { $0.record.kind == "medium-row" }.map(\.record.id) == [claymation.id])
        #expect(clay.map(\.record.text).joined().contains("MUST NOT APPEAR"))
        #expect(!clay.map(\.record.text).joined().contains("Filled example"))
        #expect(throws: ProductionKnowledgeErrorV1.self) { try archive.readTechnique("C") }
        #expect(throws: ProductionKnowledgeErrorV1.self) { try archive.readTechnique("C", mediumID: "W1") }
        #expect(throws: ProductionKnowledgeErrorV1.self) { try archive.readTechnique("A", mediumID: sumi.id) }
        #expect(throws: ProductionKnowledgeErrorV1.self) { try archive.readTechnique("D") }
    }

    @Test("units and medium rows are exact Unicode scalar ranges of their sections")
    func unitsUseUnicodeScalars() throws {
        let archive = try archive()
        let sections = Dictionary(uniqueKeysWithValues: archive.records.filter { $0.kind == "section" }.map { ($0.id, $0) })
        for record in archive.records where record.kind == "unit" || record.kind == "medium-row" {
            let section = try #require(sections[record.sectionID])
            let start = try #require(record.startCharacter)
            let end = try #require(record.endCharacter)
            let scalars = Array(section.text.unicodeScalars)
            #expect(record.text == String(String.UnicodeScalarView(scalars[start..<end])))
        }
    }

    @Test("the new-project loading map reads only what the director has named")
    func newProjectLoadingMap() throws {
        let archive = try archive()
        func ids(_ conditions: ProductionKnowledgeArchiveV1.LoadingConditions) throws -> [String] {
            try archive.readNewProjectPlan(conditions).reads.map(\.receipt.recordID)
        }
        let w1 = "W1", intake = "story-structures-c495ceb9495d", profiles = "renderability-6790d7e0229e"
        let genreEntry = "genre-baselines-c1ea9b0b61cc", genreUse = "genre-baselines-d1706e309e1f"

        #expect(try ids(.init()) == [w1, intake, profiles])
        #expect(try ids(.init(videoModel: "Seedance 2.5")) == [w1, intake])
        #expect(try ids(.init(namedStyles: ["Wes Anderson"], videoModel: "Veo 3.1")) == [w1, intake, "W7"])
        #expect(try ids(.init(moods: ["melancholic"], videoModel: "Kling 4.0")) == [w1, intake, "W7"])
        #expect(try ids(.init(namedStyles: ["  "], moods: [], videoModel: "Kling 4.0")) == [w1, intake])
        #expect(try ids(.init(genre: "spy thriller", videoModel: "Kling 4.0")) == [
            w1, intake, genreEntry, genreUse, "genre-baselines-5d2aca0e4d2a", "genre-baselines-16e2ed4970e6",
        ])
        // Word matching: "sad" must not select the "Ad" baseline.
        #expect(try ids(.init(genre: "sad drama", videoModel: "Kling 4.0")) == [
            w1, intake, genreEntry, genreUse, "genre-baselines-bedce636bafd",
        ])
        #expect(try ids(.init(genre: "Commercial / Ad", videoModel: "Kling 4.0")).last == "genre-baselines-69e8e2add9cd")
        #expect(try ids(.init(genre: "cosmic", videoModel: "Kling 4.0")) == [w1, intake, genreEntry, genreUse])

        let plan = try archive.readNewProjectPlan(.init(genre: "horror"))
        #expect(plan.sourceSectionID == "skill-4a44d9499c8d")
        #expect(plan.steps.map(\.condition) == [.always, .genreNamed, .styleNamed, .noVideoModel])
        #expect(plan.steps.map(\.applied) == [true, true, false, true])
        #expect(plan.reads.first?.record.text.contains("W1 — New project") == true)
        #expect(plan.reads.contains { $0.receipt.recordID == "genre-baselines-fc0a41b8eecb" })
        #expect(try archive.read(plan.sourceSectionID).record.text.contains("only when no video model is named"))
    }

    @Test("source citations resolve by the SKILL citation convention")
    func citations() throws {
        let archive = try archive()
        func id(_ citation: String) -> String? { archive.resolveCitation(citation)?.id }
        #expect(id("ch. 23a") == "story-structures-c495ceb9495d")
        #expect(id("story-structures ch. 23a") == "story-structures-c495ceb9495d")
        #expect(id("renderability §6") == "renderability-6790d7e0229e")
        #expect(id("references/renderability.md § 6") == "renderability-6790d7e0229e")
        #expect(id("Chapter 14b") == "video-prompting-0102beeec7ea")
        // A bare chapter up to 11 is production-pipeline, never the file being read.
        #expect(id("ch. 8") == "production-pipeline-12e434d8e915")
        #expect(id("production-pipeline ch.8") == "production-pipeline-12e434d8e915")
        #expect(id("W7") == "W7")
        #expect(id("platform-ui-workflows §0") == "platform-ui-workflows-c5979d8ca667")
        // § is file-local: without its file it is ambiguous, and files do not share numbers.
        #expect(id("§6") == nil)
        #expect(id("film-craft §6") == "film-craft-1941e7dbc0a7")
        #expect(id("pixar-look §6") == "pixar-look-dbab5966991e")
        #expect(id("renderability §9") == nil)
    }

    @Test("the lint reference is the conserved script, readable and never a rule source")
    func lintReference() throws {
        let archive = try archive()
        let read = try archive.read(archive.lintReference.recordID)
        #expect(read.record.kind == "lint-reference")
        #expect(read.receipt.sha256 == "4bd1699348891b0d5247f6c77d199bc8f44f2667bcc123f4a587d232b01fb265")
        #expect(read.record.disposition == "reference-algorithm-never-executed")
        #expect(archive.lintReference.governingUnitIDs == ["video-prompting-2754d80e7b56-u14442"])
    }

    @Test("a changed archive byte or record fails closed instead of loading")
    func tamperedArchiveIsRejected() throws {
        let original = try EngineProductionKnowledgeResourcesV1.rootURL()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archives = root.appendingPathComponent("archives", isDirectory: true)
        try FileManager.default.copyItem(at: original.appendingPathComponent("archives", isDirectory: true), to: archives)
        let loader = ProductionKnowledgeLoaderV1(rootURL: root)
        #expect(try loader.loadArchive(revision: .v3_6_0)?.records.count == 1206)

        let archiveURL = archives.appendingPathComponent("ai-film-production-3.6.0.json")
        let manifestURL = archives.appendingPathComponent("manifest.json")
        let pristine = try Data(contentsOf: archiveURL)
        let text = String(decoding: pristine, as: UTF8.self)
        let marker = "W1 — New project"
        #expect(text.contains(marker))
        let tampered = Data(text.replacingOccurrences(of: marker, with: "W1 — Old project").utf8)
        try tampered.write(to: archiveURL)
        #expect(throws: ProductionKnowledgeErrorV1.self) { try loader.loadArchive(revision: .v3_6_0) }

        // Even with a matching manifest digest the record receipts reject the changed bytes.
        var manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        var entries = try #require(manifest["archives"] as? [[String: Any]])
        entries[0]["sha256"] = FileDigest.sha256(of: tampered)
        manifest["archives"] = entries
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
        #expect(throws: ProductionKnowledgeErrorV1.self) { try loader.loadArchive(revision: .v3_6_0) }
    }
}
