import Foundation
import Testing
@testable import NexGenVideo

@Suite("Generated image question identity")
@MainActor
struct GeneratedImageQuestionTests {
    private func question() -> GeneratedImageQuestion {
        let home = URL(fileURLWithPath: "/fixture/project")
        return .init(batchID: "batch", projectKey: "project", phase: "bible", outputs: (1...3).map { index in
            .init(image: .init(id: "image-\(index)", home: home, root: home, path: "media/\(index).png",
                title: "Location · view \(index)", group: "Location", sha256: String(repeating: String(index), count: 64)),
                subject: .init(kind: .location, name: "Location", view: "view \(index)"))
        })
    }

    @Test func imageBatchProvidesStructureAndRejectsMixedControls() throws {
        let batchID = String(repeating: "a", count: 64)
        let dialog = try AgentDialog.parse(["title": "Review sheets", "imageBatchID": batchID])
        #expect(dialog.imageBatchID == batchID)
        #expect(dialog.sections.isEmpty)
        #expect(dialog.permitsSubmission(hasFiles: false, direction: "", isSubmitting: false))
        #expect(throws: (any Error).self) {
            try AgentDialog.parse(["title": "Review sheets", "imageBatchID": batchID,
                "sections": [["id": "note", "label": "Any notes?", "type": "text", "multiline": true]]])
        }
        #expect(throws: (any Error).self) {
            try AgentDialog.parse(["title": "Review sheets", "imageBatchID": batchID,
                "sections": [["id": "keep", "label": "Keep", "type": "toggle"]]])
        }
    }

    @Test func workspaceChangeClearsImageRoutingBeforeHostsDetach() {
        let editor = EditorViewModel()
        editor.setWorkspaceFocus(.media)
        let image = question().outputs[0].image
        editor.productionImagePresentation = .init(home: image.home, generation: nil, phase: nil,
            backLabel: "Media", images: [image], selectedID: image.id)
        editor.focusedImageThumbnail = UUID()
        editor.requestedImageThumbnailFocus = UUID()
        editor.setWorkspaceFocus(.edit)
        #expect(editor.productionImagePresentation == nil)
        #expect(editor.focusedImageThumbnail == nil)
        #expect(editor.requestedImageThumbnailFocus == nil)
    }

    @Test func subjectRejectsUnknownKindsAndUnexpectedFields() throws {
        #expect(try GenerationSheetSubject.parse(["kind": "location", "name": "Main street", "view": "wide"])?.kind == .location)
        #expect(throws: (any Error).self) { try GenerationSheetSubject.parse(["kind": "place", "name": "Main street", "view": "wide"]) }
        #expect(throws: (any Error).self) { try GenerationSheetSubject.parse(["kind": "location", "name": " ", "view": "wide"]) }
        #expect(throws: (any Error).self) { try GenerationSheetSubject.parse(["kind": "location", "name": "Main street", "view": "wide", "path": "outside"]) }
    }

    @Test func exactRegenerationSelectionKeepsUnselectedOutputs() throws {
        let question = question()
        var dialog = AgentDialog(id: "dialog", title: "Review sheets", symbol: "photo", intro: nil, costHint: nil,
            confirmLabel: "Continue", textField: nil, sections: [], imageBatchID: question.batchID)
        dialog.generatedImageQuestion = question
        let result = AgentDialogResult(selectedLabels: [:], toggles: [:], direction: "",
            selectedOptionIDs: [GeneratedImageQuestion.selectionKey: ["image-2"]])
        let response = AgentService.dialogResponse(from: dialog, result: result)
        let record = try #require(response.presentation.choiceRecord)
        #expect(record.generatedImageDecision == .init(batchID: "batch", kept: ["image-1", "image-3"], regenerate: ["image-2"]))
        #expect(record.selections.first?.values == ["Regenerate: Location · view 2"])
        #expect(question.answerContext(selected: ["image-2"]).contains("asset=image-2, sha256=" + String(repeating: "2", count: 64) + ", action=regenerate"))
        #expect(question.answerContext(selected: ["image-2"]).contains("asset=image-1, sha256=" + String(repeating: "1", count: 64) + ", action=keep"))
    }

    @Test func restoredQuestionRebindsOnlyItsProjectRootAndKeepsOutputIdentity() throws {
        let old = question()
        let restored = old.rebased(to: URL(fileURLWithPath: "/fixture/reopened"))
        #expect(restored.outputs.map(\.id) == ["image-1", "image-2", "image-3"])
        #expect(restored.outputs.map { $0.image.path } == ["media/1.png", "media/2.png", "media/3.png"])
        #expect(restored.outputs.map { $0.image.sha256 } == old.outputs.map { $0.image.sha256 })
        #expect(restored.outputs.allSatisfy { $0.image.root.path == "/fixture/reopened" && $0.image.home.path == "/fixture/reopened" })
        let legacy = Data(#"{"selections":[],"attachmentNames":[],"confirmed":true}"#.utf8)
        #expect(try JSONDecoder().decode(AgentChoiceRecord.self, from: legacy).generatedImageDecision == nil)
    }

    private func judgedQuestion() -> GeneratedImageQuestion {
        let plain = question()
        let verdicts: [GeneratedImageQuestion.Verdict] = [.match, .mismatch(line: "The scar is on the wrong side.", answered: false),
                                                          .mismatch(line: "The door is missing.", answered: true)]
        return .init(batchID: plain.batchID, projectKey: plain.projectKey, phase: plain.phase, outputs: zip(plain.outputs, verdicts).map {
            .init(image: $0.image, subject: $0.subject, verdict: $1)
        })
    }

    @Test func onlyAnUnansweredMismatchStartsSelectedAndAKeptOneIsNoReference() {
        let question = judgedQuestion()
        #expect(question.preselected == ["image-2"])
        #expect(question.rebased(to: URL(fileURLWithPath: "/fixture/reopened")).preselected == ["image-2"])
        let kept = question.answerContext(selected: []).components(separatedBy: "\n").map { $0.contains("does not become a reference") }
        #expect(kept == [false, false, true, true])
        #expect(!question.answerContext(selected: ["image-2"]).contains("asset=image-2, sha256=" + String(repeating: "2", count: 64)
            + ", action=regenerate, stays"))
    }

    @Test func theUsersChangeToThePreselectionSurvivesReopening() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let chat = home.appendingPathComponent(ChatSessionStore.dirName)
        try FileManager.default.createDirectory(at: chat, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let service = AgentService(refreshBackendStatusOnInit: false)
        service.loadSessions(from: nil)
        let id = try #require(service.currentSessionId)
        var dialog = AgentDialog(id: "dialog", title: "Review sheets", symbol: "photo", intro: nil, costHint: nil,
            confirmLabel: "Continue", textField: nil, sections: [])
        dialog.generatedImageQuestion = judgedQuestion()
        try service.presentDialog(dialog, origin: .inAppChat(sessionID: id))
        #expect(service.dialogChoiceSelections == [GeneratedImageQuestion.selectionKey: ["image-2"]])
        service.dialogChoiceSelections = [GeneratedImageQuestion.selectionKey: ["image-1"]]
        let saved = try #require(service.sessions.first { $0.id == id })
        try #require(ChatSessionStore.encodeSession(saved)).write(to: chat.appendingPathComponent("\(id.uuidString).json"))
        let restored = AgentService(refreshBackendStatusOnInit: false)
        restored.loadSessions(from: home)
        #expect(restored.pendingDialog?.generatedImageQuestion?.outputs.map(\.verdict) == judgedQuestion().outputs.map(\.verdict))
        #expect(restored.dialogChoiceSelections == [GeneratedImageQuestion.selectionKey: ["image-1"]])
    }

    @Test func aQuestionSavedBeforeVerdictsStillOpens() throws {
        let saved = try JSONEncoder().encode(question())
        #expect(!String(decoding: saved, as: UTF8.self).contains("verdict"))
        let decoded = try JSONDecoder().decode(GeneratedImageQuestion.self, from: saved)
        #expect(decoded.outputs.allSatisfy { $0.verdict == nil } && decoded.preselected.isEmpty)
    }
}
