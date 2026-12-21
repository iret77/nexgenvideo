import Foundation
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Treatment story variants")
struct TreatmentVariantsTests {
    private func variant(_ id: String, _ title: String) -> [String: Any] {
        ["id": id, "title": title, "logline": "\(title) in one sentence.",
         "approach": "Performance-led approach for \(title).",
         "song_use": "Verse and chorus sections carry the lyric turn.",
         "key_images": ["A lit doorway", "Rain on glass"]]
    }

    private func selection(_ options: [(String, String)], decision: String = "treatment_variant",
                           section: String = TreatmentVariants.sectionID, then extra: [[String: Any]] = []) throws -> AgentDialog {
        try AgentDialog.parse([
            "title": "Choose a story variant", "workflowDecision": decision,
            "sections": [["id": section, "label": "Which variant?", "type": "choices", "allowsCustom": true,
                "options": options.map { ["id": $0.0, "label": $0.1] }]] + extra,
        ])
    }

    @Test func everyCardNeedsItsReadableContent() throws {
        let parsed = try TreatmentVariants.parse(["variants": [variant("gifts", "Gifts"), variant("prisoner", "Prisoner")]])
        #expect(parsed.variants.map(\.id) == ["gifts", "prisoner"])
        #expect(parsed.variants[0].logline == "Gifts in one sentence.")
        #expect(parsed.variants[0].keyImages == ["A lit doorway", "Rain on glass"])

        var missingLogline = variant("gifts", "Gifts")
        missingLogline.removeValue(forKey: "logline")
        #expect(throws: ToolError.self) {
            try TreatmentVariants.parse(["variants": [missingLogline, variant("prisoner", "Prisoner")]])
        }
        var blankApproach = variant("gifts", "Gifts")
        blankApproach["approach"] = "  "
        #expect(throws: ToolError.self) {
            try TreatmentVariants.parse(["variants": [blankApproach, variant("prisoner", "Prisoner")]])
        }
        #expect(throws: ToolError.self) { try TreatmentVariants.parse(["variants": [variant("gifts", "Gifts")]]) }
        #expect(throws: ToolError.self) {
            try TreatmentVariants.parse(["variants": [variant("gifts", "Gifts"), variant("gifts", "Other")]])
        }
        #expect(throws: ToolError.self) {
            try TreatmentVariants.parse(["variants": [variant("Gifts A", "Gifts"), variant("prisoner", "Prisoner")]])
        }
    }

    @Test func recordedVariantsSurviveReload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Treatment variants \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try TreatmentVariants.load(dataRoot: root) == nil)
        let parsed = try TreatmentVariants.parse(["variants": [variant("gifts", "Gifts"), variant("prisoner", "Prisoner")]])
        try parsed.save(dataRoot: root)
        #expect(try TreatmentVariants.load(dataRoot: root) == parsed)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("treatment/variants.json").path))
    }

    @Test func variantChoiceIsBoundToTheVisibleCards() throws {
        let recorded = try TreatmentVariants.parse(["variants": [variant("gifts", "Gifts"), variant("prisoner", "Prisoner")]])
        try recorded.validateSelectionDialog(try selection([("gifts", "Gifts"), ("prisoner", "Prisoner")]))
        let direction: [String: Any] = ["id": "direction", "label": "What should change?", "type": "text", "required": false]
        try recorded.validateSelectionDialog(try selection([("gifts", "Gifts"), ("prisoner", "Prisoner")], then: [direction]))
        #expect(throws: ToolError.self) {
            try recorded.validateSelectionDialog(try selection([("gifts", "Gifts"), ("prisoner", "Prisoner")],
                then: [direction.merging(["required": true]) { _, new in new }]))
        }
        #expect(throws: ToolError.self) {
            try recorded.validateSelectionDialog(try selection([("a", "A · Gifts"), ("b", "B · Prisoner")]))
        }
        #expect(throws: ToolError.self) {
            try recorded.validateSelectionDialog(try selection([("gifts", "Gifts")]))
        }
        #expect(throws: ToolError.self) {
            try recorded.validateSelectionDialog(try selection([("gifts", "Gifts"), ("prisoner", "Prisoner")], section: "variant"))
        }
    }

    @Test func toolSchemaRequiresLoglineAndApproach() throws {
        let tool = try #require(ToolDefinitions.all.first { $0.name == .recordStoryVariants })
        let properties = try #require(tool.inputSchema["properties"] as? [String: Any])
        let variants = try #require(properties["variants"] as? [String: Any])
        let item = try #require(variants["items"] as? [String: Any])
        #expect(Set(item["required"] as? [String] ?? []) == ["id", "title", "logline", "approach", "song_use", "key_images"])
        #expect(item["additionalProperties"] as? Bool == false)
        #expect(variants["maxItems"] as? Int == TreatmentVariants.maxVariants)
    }
}
