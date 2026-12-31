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
        let companions: [(field: String, value: Any)] = [
            ("sections", [["id": "note", "label": "Any notes?", "type": "text", "multiline": true]] as [[String: Any]]),
            ("sections", [["id": "keep", "label": "Keep", "type": "toggle"]] as [[String: Any]]),
            ("fileIntake", ["accept": ["image"]] as [String: Any]),
            ("workflowDecision", "treatment_path"),
            ("projection", ["timelineRanges": [["startFrame": 10, "endFrame": 20]]] as [String: Any])]
        for companion in companions {
            let error = #expect(throws: ToolError.self, "\(companion.field)") {
                try AgentDialog.parse(["title": "Review sheets", "imageBatchID": batchID, companion.field: companion.value])
            }
            #expect(error?.message.contains("do not combine it with") == true, "\(companion.field)")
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

    @Test func imagesSentBackDoNotWaitForReferenceAssignment() {
        var question = question()
        #expect(question.pendingStates(question.outputs).map(\.state) == ["Waiting for your decision"])
        question.regenerating = ["image-2"]
        let states = question.pendingStates(question.outputs)
        #expect(states.map(\.state) == ["Waiting for reference assignment", "Waiting to be regenerated"])
        #expect(states.map { $0.outputs.map(\.id) } == [["image-1", "image-3"], ["image-2"]])
        question.regenerating = []
        #expect(question.pendingStates(question.outputs).map(\.state) == ["Waiting for reference assignment"])
        #expect(question.rebased(to: URL(fileURLWithPath: "/fixture/reopened")).regenerating == [])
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

    private func pending(_ question: GeneratedImageQuestion, in section: BiblePanelView.Section) -> [GeneratedImageQuestion.Output] {
        question.referenceOutputs.filter(section.holds)
    }

    @Test func imagesOfAnotherStepNeverAppearInReferences() {
        let made = question()
        let earlier = GeneratedImageQuestion(batchID: made.batchID, projectKey: made.projectKey, phase: "production_design", outputs: made.outputs)
        #expect(BiblePanelView.Section.allCases.allSatisfy { pending(earlier, in: $0).isEmpty })
        #expect(pending(made, in: .locations).map(\.id) == ["image-1", "image-2", "image-3"])
        #expect(BiblePanelView.Section.allCases.filter { !pending(made, in: $0).isEmpty } == [.locations])
    }

    @Test func equalBytesInAnotherPlaceDoNotCountAsAssigned() throws {
        let home = URL(fileURLWithPath: "/fixture/project"), bytes = String(repeating: "a", count: 64)
        let made: [(id: String, name: String, view: String)] = [("wide", "Harbour", "wide"), ("reverse", "Harbour", "reverse"), ("office", "Office", "wide")]
        let question = GeneratedImageQuestion(batchID: "batch", projectKey: "project", phase: "bible", outputs: made.map {
            .init(image: .init(id: $0.id, home: home, root: home, path: "media/\($0.id).png", title: $0.id, group: $0.name, sha256: bytes),
                subject: .init(kind: .location, name: $0.name, view: $0.view))
        })
        func pending(_ locations: String, sha256: String) throws -> [String] {
            let bible = try JSONDecoder().decode(BibleData.self, from: Data(#"{"locations":\#(locations)}"#.utf8))
            return question.pendingReferenceOutputs(assigned: GeneratedImageQuestion.AssignedSheet.all(in: bible) { _ in sha256 }).map(\.id)
        }
        let harbour = #"[{"id":"harbour","name":"Harbour","sheets":{"wide":"bible/wide.png"}}]"#
        #expect(try pending("[]", sha256: bytes) == ["wide", "reverse", "office"])
        #expect(try pending(harbour, sha256: bytes) == ["reverse", "office"])
        #expect(try pending(harbour, sha256: String(repeating: "b", count: 64)) == ["wide", "reverse", "office"])
    }

    @Test func anImageIsAssignedOnlyByItsExactViewAndConfirmedElement() {
        let home = URL(fileURLWithPath: "/fixture/project"), bytes = String(repeating: "a", count: 64)
        func output(_ id: String, view: String?, entityID: String? = nil) -> GeneratedImageQuestion.Output {
            .init(image: .init(id: id, home: home, root: home, path: "media/\(id).png", title: id, group: "Mara", sha256: bytes),
                subject: view.map { .init(kind: .character, name: "Mara", view: $0) }, entityID: entityID)
        }
        let question = GeneratedImageQuestion(batchID: "batch", projectKey: "project", phase: "bible", outputs: [
            output("left", view: "yaw+45"), output("right", view: "yaw-45"), output("look", view: nil),
            output("same", view: "yaw+45", entityID: "mara"), output("other", view: "yaw+45", entityID: "mara-young"),
        ])
        let sheet = GeneratedImageQuestion.AssignedSheet(kind: .character, entityID: "mara", name: "Mara", view: "yaw+45", sha256: bytes)
        #expect(question.pendingReferenceOutputs(assigned: [sheet]).map(\.id) == ["right", "look", "other"])
        #expect(question.rebased(to: home).pendingReferenceOutputs(assigned: [sheet]).map(\.id) == ["right", "look", "other"])
    }

    @Test func aLookImageKeepsItsShortTitleAndNeverItsDescription() throws {
        let home = URL(fileURLWithPath: "/fixture/project")
        let description = "A quiet harbour at dusk with wet cobblestones and warm window light."
        let image = ProductionImage(id: "look", home: home, root: home, path: "media/look.png", title: "look.png",
            group: description, sha256: nil)
        let titled = GeneratedImageQuestion(batchID: "batch", projectKey: "project", phase: "bible",
            outputs: [.init(image: image, subject: nil, title: "Harbour dusk")])
        #expect(BiblePanelView.Section.allCases.filter { !pending(titled, in: $0).isEmpty } == [.look])
        let stored = try JSONDecoder().decode(GeneratedImageQuestion.self, from: JSONEncoder().encode(titled))
        #expect(stored.rebased(to: home).outputs.map(\.elementName) == ["Harbour dusk"])
        #expect(GeneratedImageQuestion.Output(image: image, subject: nil).elementName == "Look")
    }

    @Test func aLookImageIsListedUnderTheNameItWasRequestedWith() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("look-title-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try StoryEvidenceStore.save(.init(expected: "A quiet harbour at dusk.", name: "Harbour dusk"), id: "reference", dataRoot: root)
        try StoryEvidenceStore.save(.init(expected: "A wet street under lamps.", look: "Night street light"), id: "design", dataRoot: root)
        let titles = ["reference", "design", "unnamed"].map { item in
            GeneratedImageQuestion.lookTitle(.init(batchID: "batch", itemID: item), packageID: "package", dataRoot: root)
        }
        #expect(titles == ["Harbour dusk", "Night street light", nil])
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

    /// Twelve images of three places: three recommended for another run, one mismatching.
    private func advisedQuestion(answered: Bool = false) -> GeneratedImageQuestion {
        let home = URL(fileURLWithPath: "/fixture/project"), names = ["Harbour", "Office", "Pier"]
        return .init(batchID: "batch", projectKey: "project", phase: "bible", outputs: (1...12).map { index in
            let name = names[(index - 1) / 4]
            return .init(image: .init(id: "image-\(index)", home: home, root: home, path: "media/\(index).png", title: "\(name) · view \(index)",
                    group: name, sha256: String(repeating: "a", count: 64)),
                subject: .init(kind: .location, name: name, view: "view \(index)"),
                verdict: index == 7 ? .mismatch(line: "The door is missing.", answered: answered) : .match,
                recommendation: [2, 6, 8].contains(index) ? .init(reason: "Horizon tilts.", answered: answered) : nil)
        })
    }

    @Test func theRequestedViewDecidesAboutAnImage() throws {
        let made = question().outputs[0]
        func subject(_ view: String) -> ImageVerdictV1.Subject { .init(kind: .location, entityID: "location", name: "Location", view: view) }
        func judged(_ looks: [(view: String, matches: Bool, advice: String?)]) throws -> GeneratedImageQuestion.Output {
            let verdicts = try looks.map { look -> ImageVerdictV1 in
                var verdict = try ImageVerdictFixture.verdict(media: made.id, sha256: try #require(made.image.sha256), subject: subject(look.view),
                    mismatch: look.matches ? nil : "Shows another view.")
                if !look.matches {
                    verdict.checks = ["subject": .match, "depictedContent": .match, "state": .notApplicable, "view": .mismatch,
                                      "panels": .notApplicable, "oneSidedDetails": .notApplicable]
                }
                verdict.recommendation = look.advice.map { ImageVerdictV1.Recommendation(reason: $0) }
                return verdict
            }
            var output = made
            try output.judge(by: .init(document: .init(schema: ImageVerdictDocument.schemaVersion, project: "fixture", verdicts: verdicts),
                draft: nil, dataRoot: URL(fileURLWithPath: "/fixture/project")), phase: "bible")
            return output
        }
        let otherMatches = try judged([("view 1", false, nil), ("profile", true, nil)])
        #expect(otherMatches.verdict == .mismatch(line: "Shows another view.", answered: false))
        let plain = question()
        #expect(GeneratedImageQuestion(batchID: plain.batchID, projectKey: plain.projectKey, phase: plain.phase,
            outputs: [otherMatches]).preselected == [made.id])
        #expect(try judged([("profile", true, nil)]).verdict == .missing)
        let requested = try judged([("view 1", true, nil), ("profile", true, "Too dark.")])
        #expect(requested.verdict == .match && requested.recommendation == nil && requested.entityID == "location")
        #expect(try judged([("view 1", true, "Horizon tilts.")]).recommendation?.reason == "Horizon tilts.")
    }

    @Test func aFaultInAnotherViewNeverNamesTheElement() throws {
        let made = question().outputs[0], sha256 = try #require(made.image.sha256)
        func look(_ entityID: String, _ view: String, fault: String? = nil) throws -> ImageVerdictV1 {
            var verdict = try ImageVerdictFixture.verdict(media: made.id, sha256: sha256,
                subject: .init(kind: .location, entityID: entityID, name: "Location", view: view), mismatch: fault)
            if fault != nil {
                verdict.checks = ["subject": .mismatch, "depictedContent": .match, "state": .notApplicable, "view": .match,
                                  "panels": .notApplicable, "oneSidedDetails": .notApplicable]
            }
            return verdict
        }
        func judged(_ looks: [ImageVerdictV1]) throws -> GeneratedImageQuestion.Output {
            var output = made
            try output.judge(by: .init(document: .init(schema: ImageVerdictDocument.schemaVersion, project: "fixture", verdicts: looks),
                draft: nil, dataRoot: URL(fileURLWithPath: "/fixture/project")), phase: "bible")
            return output
        }
        let both = try judged([look("location", "view 1"), look("location-old", "profile", fault: "Shows another pier.")])
        #expect(both.isMismatch && both.entityID == "location")
        #expect(try judged([look("location-old", "profile", fault: "Shows another pier.")]).entityID == nil)
    }

    @Test func aLookForAnotherElementOrViewNeverConfirmsAnImage() throws {
        let made = question().outputs[0]
        func verdict(_ name: String, _ entityID: String, _ view: String) throws -> GeneratedImageQuestion.Verdict? {
            let look = try ImageVerdictFixture.verdict(media: made.id, sha256: try #require(made.image.sha256),
                subject: .init(kind: .location, entityID: entityID, name: name, view: view))
            var output = made
            try output.judge(by: .init(document: .init(schema: ImageVerdictDocument.schemaVersion, project: "fixture", verdicts: [look]),
                draft: nil, dataRoot: URL(fileURLWithPath: "/fixture/project")), phase: "bible")
            return output.verdict
        }
        #expect(try verdict("Old Location", "old", "profile") == .missing)
        #expect(try verdict("Old Location", "old", "view 1") == .missing)
        #expect(try verdict("The pier", "location", "profile") == .missing)
        #expect(try verdict("The pier", "location", "view 1") == .match)
    }

    @Test func recommendedImagesComeFirstMarkedAndSelected() {
        let question = advisedQuestion()
        #expect(question.preselected == ["image-2", "image-6", "image-7", "image-8"])
        #expect(question.reviewOrder.prefix(5).map(\.id) == ["image-2", "image-6", "image-7", "image-8", "image-1"])
        #expect(question.reviewOrder.prefix(5).map(\.mark) == ["Suggested: Horizon tilts.", "Suggested: Horizon tilts.", "The door is missing.",
                                                              "Suggested: Horizon tilts.", nil])
        #expect(question.reviewSummary == "12 images · 3 suggested to regenerate · 1 does not match")
        #expect(question.selectionSummary(["image-9", "image-2"]) == "Regenerate: Harbour · view 2, Pier · view 9")
        #expect(question.selectionSummary([]) == nil)
        #expect(self.question().preselected.isEmpty && self.question().reviewSummary == "3 images")
    }

    @Test func aDeclinedRecommendationStaysUsableAndUnselected() throws {
        let answered = try JSONDecoder().decode(GeneratedImageQuestion.self, from: JSONEncoder().encode(advisedQuestion(answered: true)))
            .rebased(to: URL(fileURLWithPath: "/fixture/reopened"))
        #expect(answered.preselected.isEmpty)
        #expect(answered.outputs[1].mark == "Suggested: Horizon tilts.")
        let lines = answered.answerContext(selected: []).components(separatedBy: "\n")
        let declined = try #require(lines.first { $0.contains("asset=image-2,") })
        #expect(declined.contains("action=keep") && declined.contains("stays usable") && !declined.contains("does not become a reference"))
        #expect(answered.outputs.filter { $0.keptAsMismatch([]) }.map(\.id) == ["image-7"])
    }

    @Test func theIntroNamesNoImageWithoutAMark() {
        let question = advisedQuestion()
        #expect(question.unmarkedName(in: "I would redo the pier once more.") == "Pier")
        #expect(question.unmarkedName(in: "I would redo the harbour and the office.") == nil)
        #expect(question.unmarkedName(in: "Choose what to keep.") == nil)
        let advised: [(name: String, advice: ImageVerdictV1.Recommendation?)] = [("Blue Hour", nil), ("Noon", .init(reason: "Too pale."))]
        let looks = advised.map { name, advice in
            GeneratedImageQuestion.Output(image: question.outputs[0].image, subject: nil, verdict: .match, title: name, recommendation: advice)
        }
        let design = GeneratedImageQuestion(batchID: "batch", projectKey: "project", phase: "production_design", outputs: looks)
        #expect(design.unmarkedName(in: "I would redo Blue Hour.") == "Blue Hour")
        #expect(design.unmarkedName(in: "I would redo Noon.") == nil)
    }

    @Test func aLargeSelectionKeepsTheFixedLineShortAndItsNamesReachable() throws {
        let question = advisedQuestion(), all = question.outputs.map(\.id)
        let four = Set(all.prefix(4)), six = Set(all.prefix(6))
        #expect(question.selectionSummary(four)?.contains("Harbour · view 4") == true && question.fullSelection(four) == nil)
        #expect(question.selectionSummary(Set(all.dropLast())) == "Regenerate: all except Pier · view 12")
        #expect(question.fullSelection(Set(all.dropLast())) == nil)
        #expect(question.selectionSummary(Set(all)) == "Regenerate: all 12 images" && question.fullSelection(Set(all)) == nil)
        #expect(question.selectionSummary(six)?.hasSuffix(" and 2 more") == true)
        let full = try #require(question.fullSelection(six))
        #expect(question.outputs.prefix(6).allSatisfy { full.contains($0.image.title) })
        let home = URL(fileURLWithPath: "/fixture/project"), long = String(repeating: "x", count: 150)
        let wordy = GeneratedImageQuestion(batchID: "batch", projectKey: "project", phase: "bible", outputs: (1...5).map {
            .init(image: .init(id: "\($0)", home: home, root: home, path: "media/\($0).png", title: long, group: "Look"), subject: nil)
        })
        #expect(wordy.selectionSummary(["1", "2", "3"]) == "Regenerate: \(long) and 2 more")
        #expect(wordy.fullSelection(["1", "2", "3"]) != nil)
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
}
