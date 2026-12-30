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
        let parsed = try TreatmentVariants.parse(["variants": [variant("gifts", "Gifts"), variant("prisoner", "Prisoner")]], hasSong: true)
        #expect(parsed.variants.map(\.id) == ["gifts", "prisoner"])
        #expect(parsed.variants[0].logline == "Gifts in one sentence.")
        #expect(parsed.variants[0].keyImages == ["A lit doorway", "Rain on glass"])

        var missingLogline = variant("gifts", "Gifts")
        missingLogline.removeValue(forKey: "logline")
        #expect(throws: ToolError.self) {
            try TreatmentVariants.parse(["variants": [missingLogline, variant("prisoner", "Prisoner")]], hasSong: true)
        }
        var blankApproach = variant("gifts", "Gifts")
        blankApproach["approach"] = "  "
        #expect(throws: ToolError.self) {
            try TreatmentVariants.parse(["variants": [blankApproach, variant("prisoner", "Prisoner")]], hasSong: true)
        }
        #expect(throws: ToolError.self) { try TreatmentVariants.parse(["variants": [variant("gifts", "Gifts")]], hasSong: true) }
        #expect(throws: ToolError.self) {
            try TreatmentVariants.parse(["variants": [variant("gifts", "Gifts"), variant("gifts", "Other")]], hasSong: true)
        }
        #expect(throws: ToolError.self) {
            try TreatmentVariants.parse(["variants": [variant("Gifts A", "Gifts"), variant("prisoner", "Prisoner")]], hasSong: true)
        }
    }

    @Test func onlyAMusicVideoStatesItsSongUse() throws {
        let withSong = [variant("gifts", "Gifts"), variant("prisoner", "Prisoner")]
        let withoutSong = withSong.map { $0.filter { $0.key != "song_use" } }
        #expect(try TreatmentVariants.parse(["variants": withSong], hasSong: true).variants.allSatisfy { $0.songUse != nil })
        #expect(try TreatmentVariants.parse(["variants": withoutSong], hasSong: false).variants.allSatisfy { $0.songUse == nil })
        #expect(throws: ToolError.self) { try TreatmentVariants.parse(["variants": withoutSong], hasSong: true) }
        #expect(throws: ToolError.self) { try TreatmentVariants.parse(["variants": withSong], hasSong: false) }
    }

    @Test func recordedVariantsSurviveReload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Treatment variants \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try TreatmentVariants.load(dataRoot: root) == nil)
        let parsed = try TreatmentVariants.parse(["variants": [variant("gifts", "Gifts"), variant("prisoner", "Prisoner")]], hasSong: true)
        try parsed.save(dataRoot: root)
        #expect(try TreatmentVariants.load(dataRoot: root) == parsed)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("treatment/variants.json").path))
    }

    @Test func variantChoiceIsBoundToTheVisibleCards() throws {
        let recorded = try TreatmentVariants.parse(["variants": [variant("gifts", "Gifts"), variant("prisoner", "Prisoner")]], hasSong: true)
        try recorded.validateSelectionDialog(try selection([("gifts", "Gifts"), ("prisoner", "Prisoner")]))
        let direction: [String: Any] = ["id": "direction", "label": "Paste your treatment here", "type": "text", "required": false]
        let withDirection = try selection([("gifts", "Gifts"), ("prisoner", "Prisoner")], then: [direction])
        try recorded.validateSelectionDialog(withDirection)
        #expect(withDirection.sections.last?.label == "What should change in it?", "the host words the free line")
        for change: [String: Any] in [["id": "treatment"], ["multiline": true], ["offersProposals": true]] {
            #expect(throws: ToolError.self) {
                try recorded.validateSelectionDialog(try selection([("gifts", "Gifts"), ("prisoner", "Prisoner")],
                    then: [direction.merging(change) { _, new in new }]))
            }
        }
        let options = withDirection.sections[0]
        #expect(throws: ToolError.self, "the card's own text field is no way around the direction line") {
            try recorded.validateSelectionDialog(AgentDialog(id: "field", title: "Pick", symbol: "film", intro: nil, costHint: nil,
                confirmLabel: "Continue", textField: .init(placeholder: "Your treatment", multiline: false), sections: [options],
                workflowDecision: .treatmentVariant))
        }
        #expect(throws: ToolError.self, "Review must not open over the cards") {
            try recorded.validateSelectionDialog(AgentDialog(id: "projection", title: "Pick", symbol: "film", intro: nil, costHint: nil,
                confirmLabel: "Continue", textField: nil, sections: [options], projection: .init(reviewShot: "s1"),
                workflowDecision: .treatmentVariant))
        }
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

    @Test func aRestoredVariantChoiceOpensItsCards() throws {
        let service = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeReadinessOverride: { .upstream("This test starts no agent runtime.") })
        let editor = EditorViewModel(agentService: service)
        editor.revealCockpit(.review)
        let dialog = try selection([("gifts", "Gifts"), ("prisoner", "Prisoner")])
        var session = ChatSession(title: "Story", messages: [AgentMessage(role: .user, blocks: [.text("Go on")])])
        session.decision = .init(dialog: dialog, origin: .inAppChat(sessionID: session.id), draft: AgentDialogDraft(),
            selections: [:])
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("Restored variants \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let chat = home.appendingPathComponent(ChatSessionStore.dirName)
        try FileManager.default.createDirectory(at: chat, withIntermediateDirectories: true)
        try #require(ChatSessionStore.encodeSession(session)).write(to: chat.appendingPathComponent(session.id.uuidString + ".json"))
        service.loadSessions(from: home)
        #expect(service.pendingDialog?.id == dialog.id)
        #expect(editor.cockpitTab == .treatment && editor.productionSelectedPhase == "treatment" && editor.workspaceFocus == .production)
    }

    @Test func toolSchemaRequiresLoglineAndApproach() throws {
        let tool = try #require(ToolDefinitions.all.first { $0.name == .recordStoryVariants })
        let properties = try #require(tool.inputSchema["properties"] as? [String: Any])
        let variants = try #require(properties["variants"] as? [String: Any])
        let item = try #require(variants["items"] as? [String: Any])
        #expect(Set(item["required"] as? [String] ?? []) == ["id", "title", "logline", "approach", "key_images"])
        #expect(item["additionalProperties"] as? Bool == false)
        #expect(variants["maxItems"] as? Int == TreatmentVariants.maxVariants)
    }
}
