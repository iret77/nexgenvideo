import AppKit
import Foundation
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Production activity decisions and diagnostics")
struct ProductionActivityHistoryTests {
    private func call(_ id: String, _ path: String, failed: Bool) -> [AgentMessage] {
        [AgentMessage(role: .assistant, blocks: [.toolUse(id: id, name: "Write", inputJSON: "{\"file_path\":\"\(path)\"}")]),
         AgentMessage(role: .user, blocks: [.toolResult(toolUseId: id, content: [.text(failed ? "Structural rejection" : "Written")], isError: failed)])]
    }

    @Test("A success at another write target does not resolve a rejected save")
    func retryTarget() throws {
        let first = call("first", "treatment/current.md", failed: true)
        let other = call("other", "brief.yaml", failed: false)
        let unresolved = DiagnosticsProjection(messages: first + other)
        #expect(unresolved.problems.count == 1)
        #expect(unresolved.problems.first?.resolved == false)
        let resolved = DiagnosticsProjection(messages: first + other + call("retry", "treatment/current.md", failed: false))
        #expect(resolved.problems.count == 1)
        #expect(resolved.problems.first?.resolved == true)
        #expect(resolved.problems.first?.detail == "Structural rejection")
    }

    private func tool(_ id: String, _ name: String, _ input: String = "{}", failed: Bool) -> [AgentMessage] {
        [AgentMessage(role: .assistant, blocks: [.toolUse(id: id, name: name, inputJSON: input)]),
         AgentMessage(role: .user, blocks: [.toolResult(toolUseId: id, content: [.text(failed ? "Refused" : "Done")], isError: failed)])]
    }

    @Test("A corrected call is not open; one after which nothing worked stays open")
    func callsWithoutTarget() throws {
        let failed = tool("first", "compile_prompt", failed: true)
        let corrected = DiagnosticsProjection(messages: failed + tool("again", "compile_prompt", failed: false))
        #expect(corrected.problems.map(\.resolved) == [true])
        #expect(corrected.status == "No open problems · 1 resolved · 0 notes")
        let movedOn = DiagnosticsProjection(messages: failed + tool("next", "get_timeline", failed: false))
        #expect(movedOn.problems.map(\.unclear) == [true])
        #expect(movedOn.status == "No open problems · 0 resolved · 0 notes · 1 without a recorded outcome")
        for blocking in [failed, tool("before", "compile_prompt", failed: false) + failed, failed + tool("again", "compile_prompt", failed: true)] {
            #expect(DiagnosticsProjection(messages: blocking).problems.allSatisfy { $0.isOpen })
        }
        // A save that was never repeated leaves its document unwritten, whatever succeeded since.
        let unsaved = DiagnosticsProjection(messages: call("save", "brief.yaml", failed: true) + tool("next", "get_timeline", failed: false))
        #expect(unsaved.problems.map(\.isOpen) == [true])
    }

    @Test("Only a later call on the same object counts as a retry; without proof the outcome stays unrecorded", arguments: [
        ("inspect_media", #"{"mediaRef":"a"}"#, #"{"mediaRef":"b"}"#, false),
        ("inspect_media", #"{"mediaRef":"a"}"#, #"{"mediaRef":"a","maxFrames":4}"#, true),
        ("get_frame_audit", #"{"shot_id":"s1","role":"start"}"#, #"{"shot_id":"s1","role":"end"}"#, false),
        ("add_clips", #"{"entries":[{"mediaRef":"a"}]}"#, #"{"entries":[{"mediaRef":"b"}]}"#, false),
        ("set_clip_properties", #"{"clipIds":["c"],"volume":2}"#, #"{"clipIds":["c"],"speed":2}"#, false),
        ("inspect_timeline", #"{"startFrame":0}"#, #"{"startFrame":90}"#, false),
        ("inspect_timeline", #"{"startFrame":0,"endFrame":9}"#, #"{"endFrame":9,"startFrame":0}"#, true),
        ("get_production_knowledge", #"{"operation":"read_plan","technique":"C"}"#, #"{"operation":"read_plan","technique":"B"}"#, false),
        ("get_production_knowledge", #"{"operation":"read_plan","technique":"C"}"#,
            #"{"operation":"read_plan","technique":"C","mediumID":"m"}"#, true),
        ("get_production_knowledge", #"{"operation":"read_plan"}"#, #"{"operation":"read_plan","technique":"B"}"#, false),
        ("inspect_media", #"{"mediaRef":"a","someNewSelector":1}"#, #"{"mediaRef":"a","someNewSelector":2}"#, false),
        ("inspect_media", #"{"mediaRef":"a","someNewSelector":1}"#, #"{"mediaRef":"a"}"#, false),
        ("record_render", #"{"phase":"p"}"#, #"{"phase":"p","shot_id":"s"}"#, false),
        ("get_media", "{}", #"{"someNewSelector":1}"#, false),
        ("inspect_media", #"{"mediaRef":"a","maxFrames":99}"#, #"{"mediaRef":"a","maxFrames":4}"#, true),
    ] as [(String, String, String, Bool)])
    func retryNeedsTheSameObject(name: String, first: String, later: String, resolved: Bool) {
        let problems = DiagnosticsProjection(messages: tool("first", name, first, failed: true) + tool("later", name, later, failed: false)).problems
        #expect(problems.map(\.resolved) == [resolved])
        #expect(problems.map(\.unclear) == [!resolved])
    }

    @Test("A corrected document resolves its rejected save although its content changed")
    func correctedSave() {
        let first = tool("first", "write_storyboard_bundle", #"{"scenes":[{"shot_id":"s1"}],"extra":1}"#, failed: true)
        let later = tool("later", "write_storyboard_bundle", #"{"scenes":[{"shot_id":"s2"}]}"#, failed: false)
        #expect(DiagnosticsProjection(messages: first + later).problems.map(\.resolved) == [true])
    }

    @Test("A file save keeps its target through corrected content, but not through another cell or path", arguments: [
        ("Edit", #"{"file_path":"a.md","old_string":"x"}"#, #"{"file_path":"a.md","old_string":"y"}"#, true),
        ("Write", #"{"file_path":"a.md","content":"x"}"#, #"{"file_path":"b.md","content":"x"}"#, false),
        ("NotebookEdit", #"{"notebook_path":"a","cell_id":"1","new_source":"x"}"#, #"{"notebook_path":"a","cell_id":"2","new_source":"x"}"#, false),
    ] as [(String, String, String, Bool)])
    func correctedFileSave(name: String, first: String, later: String, resolved: Bool) {
        let problems = DiagnosticsProjection(messages: tool("first", name, first, failed: true) + tool("later", name, later, failed: false)).problems
        #expect(problems.map(\.resolved) == [resolved])
        #expect(problems.map(\.isOpen) == [!resolved])
    }

    @Test("A step with another selecting argument is not marked retried")
    func otherSelectorIsNoRetry() {
        let now = Date(timeIntervalSince1970: 100), name = "get_production_knowledge"
        var events = AgentActivityEvent.startingCall(id: "c", tool: name, inputJSON: #"{"operation":"read_plan","technique":"C"}"#, at: now, in: [])
        events = AgentActivityEvent.completingCall(id: "c", tool: name, failed: true, continuesTurn: true, detail: nil, at: now, in: events)
        events = AgentActivityEvent.startingCall(id: "b", tool: name, inputJSON: #"{"operation":"read_plan","technique":"B"}"#, at: now, in: events)
        #expect(events.first(where: { $0.rejected })?.retried == false)
        events = AgentActivityEvent.startingCall(id: "again", tool: name, inputJSON: #"{"technique":"C","operation":"read_plan"}"#, at: now, in: events)
        #expect(events.first(where: { $0.rejected })?.retried == true)
    }

    @Test("Generation batches lead the problems and count as open")
    func batchesLead() {
        let batch = DiagnosticsProjection.Problem(id: "batch-1", title: "Images", detail: "Paused", retryEvidence: nil, order: -1)
        let projection = DiagnosticsProjection(messages: tool("first", "compile_prompt", failed: true), batches: [batch])
        #expect(projection.problems.map(\.id) == ["batch-1", "first"])
        #expect(projection.status.hasPrefix("2 open problems"))
    }

    @Test("A host rejection and tool failure of one call count once")
    func oneProblemPerCall() {
        var sequence = call("first", "treatment/current.md", failed: true)
        sequence.append(AgentMessage(role: .assistant, blocks: [], hostStateRecords: [.init(toolUseID: "first",
            state: .writeRejected, phase: "treatment", toolName: "Write", action: .agentCorrection,
            artifactPath: "treatment/current.md", byteComparison: .unchanged, previousSHA256: nil, currentSHA256: nil)]))
        #expect(DiagnosticsProjection(messages: sequence).problems.count == 1)
    }

    @Test("Only a matching second attempt marks a rejected step retried and Now stays current")
    func stepIdentity() {
        let now = Date(timeIntervalSince1970: 100)
        var events = AgentActivityEvent.startingCall(id: "first", tool: "Write", inputJSON: #"{"file_path":"treatment/current.md"}"#, at: now, in: [])
        events = AgentActivityEvent.completingCall(id: "first", tool: "Write", failed: true, continuesTurn: true,
            detail: "Missing beat", at: now, in: events)
        #expect(AgentActivityEvent.currentStep(events) == "Planning the next step")
        #expect(AgentActivityEvent.shownStep(events) == "Correcting the file")
        #expect(events.first(where: { $0.rejected })?.detail == "Missing beat")
        events = AgentActivityEvent.startingCall(id: "other", tool: "Write", inputJSON: #"{"file_path":"brief.yaml"}"#, at: now, in: events)
        #expect(events.first(where: { $0.rejected })?.retried == false)
        events = AgentActivityEvent.startingCall(id: "retry", tool: "Write", inputJSON: #"{"file_path":"treatment/current.md"}"#, at: now, in: events)
        #expect(events.first(where: { $0.rejected })?.retried == true)
        #expect(AgentActivityEvent.currentStep(events) == "Writing · current.md")
        let center = PhaseWorkActivity.resolve(phase: "treatment", hostRun: nil, agentTaskPhase: "treatment",
            agentEvents: events, agentStartedAt: now)
        #expect(center?.step == "Writing · current.md")
    }

    @Test("A rejected save reads as its correction until a later save succeeds")
    func correctingStep() {
        let now = Date(timeIntervalSince1970: 100)
        let tool = "mcp__nexgen__write_storyboard_bundle"
        var events = AgentActivityEvent.startingCall(id: "first", tool: tool, inputJSON: "{}", at: now, in: [])
        #expect(AgentActivityEvent.shownStep(events) == "Saving the storyboard")
        events = AgentActivityEvent.completingCall(id: "first", tool: tool, failed: true, continuesTurn: true, detail: "Missing field", at: now, in: events)
        #expect(AgentActivityEvent.shownStep(events) == "Correcting the storyboard")
        events = AgentActivityEvent.startingCall(id: "second", tool: tool, inputJSON: "{}", at: now, in: events)
        events = AgentActivityEvent.completingCall(id: "second", tool: tool, failed: false, continuesTurn: true, detail: nil, at: now, in: events)
        #expect(AgentActivityEvent.shownStep(events) == "Planning the next step")
    }

    @Test("Finishing one parallel call keeps the other call as the current step")
    func parallelStep() {
        let now = Date(timeIntervalSince1970: 100)
        var events = AgentActivityEvent.startingCall(id: "one", tool: "Read", inputJSON: #"{"file_path":"brief.yaml"}"#, at: now, in: [])
        events = AgentActivityEvent.startingCall(id: "two", tool: "Read", inputJSON: #"{"file_path":"treatment.md"}"#, at: now, in: events)
        events = AgentActivityEvent.completingCall(id: "two", tool: "Read", failed: false, continuesTurn: true, detail: nil, at: now, in: events)
        #expect(AgentActivityEvent.currentStep(events) == "Reading · brief.yaml")
    }

    private func decision(_ selections: [AgentChoiceRecord.Selection], scope: String? = nil) -> AgentMessage {
        AgentMessage(role: .user, blocks: [], userPresentation: .init(choiceRecord: .init(selections: selections,
            attachmentNames: [], confirmed: false, dialogTitle: "Video setup", phase: "brief", scope: scope), typedText: nil))
    }

    @Test("Question identity preserves sibling answers, previous values and one-off scope")
    func decisionIdentity() throws {
        let first = decision([.init(label: "Video model", values: ["Model A"], questionKey: "video"),
            .init(label: "Preview", values: ["Draft"], questionKey: "preview"),
            .init(label: "Cut handles", values: ["One second"], questionKey: "handles")])
        let second = decision([.init(label: "Video model", values: ["Model B"], questionKey: "video")])
        let oneOff = decision([.init(label: "Video model", values: ["Model C"], questionKey: "video")], scope: "oneOff")
        let note = decision([.init(label: "Video model", values: [], questionKey: "video", userText: "Seedance oder Minimax H3?")])
        let answers = DecisionHistoryProjection(messages: [first, second, oneOff, note]).answers
        #expect(answers.count == 4)
        let video = try #require(answers.first { $0.id == "brief|video" })
        #expect(video.values == ["Model B"])
        #expect(video.history == ["Model A"])
        #expect(video.userNotes == ["Seedance oder Minimax H3?"])
        #expect(answers.first { $0.id == "brief|preview" }?.values == ["Draft"])
        #expect(answers.first { $0.scope == "oneOff" }?.values == ["Model C"])
        #expect(answers.first { $0.scope == "oneOff" }?.canEdit == false)
        #expect(!video.canEdit, "a question without a control of its own has nowhere to edit it")

        let both = decision([.init(label: "Video model", values: ["Model D"], questionKey: "video", userText: "Only for the chorus")])
        let changed = try #require(DecisionHistoryProjection(messages: [first, second, both]).answers.first { $0.id == "brief|video" })
        #expect(changed.values == ["Model D"] && changed.history == ["Model A", "Model B"])
        #expect(changed.userNotes == ["Only for the chorus"])
        func model(_ scope: String) throws -> DecisionHistoryProjection.Answer {
            let chosen = decision([.init(label: "Model", values: ["Model A"], questionKey: "model", subject: GenerationTask.imageEdit.rawValue)], scope: scope)
            return try #require(DecisionHistoryProjection(messages: [chosen]).answers.first)
        }
        #expect(try model("project").canEdit)
        #expect(try !model("oneOff").canEdit)
    }

    @Test("Only records of older builds are listed as earlier; a current answer outside a phase is not")
    func earlierRecords() throws {
        func answer(_ presentation: AgentUserPresentation) throws -> DecisionHistoryProjection.Answer {
            try #require(DecisionHistoryProjection(messages: [AgentMessage(role: .user, blocks: [], userPresentation: presentation)]).answers.first)
        }
        let control = AgentControlTurn(command: "Edit", selections: [.init(label: "Action", values: ["Regenerate"])]).presentation
        #expect(try !answer(control).isEarlier)
        let old = AgentChoiceRecord(selections: [.init(label: "Action", values: ["Regenerate"])], attachmentNames: [], confirmed: false)
        #expect(try answer(.init(choiceRecord: old, typedText: nil)).isEarlier)
        for (version, earlier) in [(nil, true), (1, false)] as [(Int?, Bool)] {
            var material = AgentWorkflowRecord(title: "Lyrics", symbol: "doc", detail: nil, attachmentNames: [], outcome: .attached)
            material.decisionContextVersion = version
            #expect(try answer(.init(choiceRecord: nil, typedText: nil, workflowRecord: material)).isEarlier == earlier)
        }
    }

    @Test("Attached files and a plain confirmation appear in the history, with or without a phase")
    func attachmentsAndConfirmationsAreKept() throws {
        func answers(_ record: AgentChoiceRecord, typed: String? = nil) -> [DecisionHistoryProjection.Answer] {
            DecisionHistoryProjection(messages: [AgentMessage(role: .user, blocks: [],
                userPresentation: .init(choiceRecord: record, typedText: typed))]).answers
        }
        for phase in ["brief", nil] as [String?] {
            let files = answers(.init(selections: [], attachmentNames: ["a.png", "b.png"], confirmed: false, dialogTitle: "Look photos", phase: phase))
            #expect(files.count == 1 && files.first?.phase == phase)
            #expect(files.first?.materials.map(DecisionHistoryProjection.line) == ["Look photos · Attached · 2 files"])
        }
        let both = answers(.init(selections: [.init(label: "Look", values: ["Warm"], questionKey: "look")],
            attachmentNames: ["a.png"], confirmed: false, dialogTitle: "Look", phase: "brief"))
        #expect(both.map(\.values) == [["Warm"]] && both.first?.materials.count == 1)
        #expect(answers(.init(selections: [], attachmentNames: [], confirmed: true)).map(\.values) == [["Confirmed"]])
        let reply = answers(.init(selections: [.init(label: "Task", values: ["Reply"])], attachmentNames: ["a.png"], confirmed: true,
            decisionContextVersion: 1), typed: "The quiet one")
        #expect(reply.first?.userText == "The quiet one" && reply.first?.materials.count == 1 && reply.first?.isEarlier == false)
    }

    @Test("An answer picked and typed shows both parts once")
    func pickedAndTypedAnswersShowBoth() {
        func summary(_ values: [String], _ typed: String?) -> String {
            AgentChoiceRecord(selections: [.init(label: "Mood", values: values, userText: typed)], attachmentNames: [], confirmed: false).summary
        }
        #expect(summary(["Warm", "Quiet"], "Like a home movie") == "Mood: Warm, Quiet, Like a home movie")
        #expect(summary(["Warm"], " Warm ") == "Mood: Warm")
        #expect(summary([], "Cold") == "Mood: Cold")
    }

    @Test("Text typed in the Inspector stays as typed in the history and the chat")
    func typedControlTextIsUnchanged() throws {
        let words = "Rotes Licht wie in Look.png, KAI_7"
        let turn = AgentControlTurn(command: "Update", selections: [.init(label: "Visual prompt", values: [], userText: words)])
        #expect(turn.presentation.choiceRecord?.summary == "Visual prompt: " + words)
        let answer = try #require(DecisionHistoryProjection(messages: [AgentMessage(role: .user, blocks: [], userPresentation: turn.presentation)]).answers.first)
        #expect(answer.userText == words && answer.values == ["Visual prompt"])
    }

    @Test("Questions that differ only in a decimal number stay two questions")
    func decimalQuestionsStayApart() {
        #expect(PhaseDecisionLedger.identity("Hold for 1.5 s?") != PhaseDecisionLedger.identity("Hold for 15 s?"))
        #expect(PhaseDecisionLedger.identity("Hold for 1,5 s?") == PhaseDecisionLedger.identity("hold for 1.5 s"))
        #expect(PhaseDecisionLedger.identity("Shots 1 2") != PhaseDecisionLedger.identity("Shots 12"))
        #expect(PhaseDecisionLedger.identity("How does it end?") == PhaseDecisionLedger.identity("How does it end"))
        func message(_ label: String, _ value: String) -> AgentMessage {
            AgentMessage(role: .user, blocks: [], userPresentation: .init(choiceRecord: .init(selections: [.init(label: label, values: [value],
                questionKey: "hold", subject: "dialog:x")], attachmentNames: [], confirmed: false, dialogTitle: "Timing", phase: "brief"), typedText: nil))
        }
        let answers = DecisionHistoryProjection(messages: [message("Hold for 1.5 s?", "Yes"), message("Hold for 15 s?", "No")]).answers
        #expect(answers.map(\.value) == ["Yes", "No"])
    }

    @MainActor
    @Test("Independent agent questions with default or reused section IDs never overwrite each other")
    func dialogQuestionIdentity() throws {
        func message(_ title: String, _ label: String, sectionID: String?) throws -> AgentMessage {
            var section: [String: Any] = ["label": label, "options": [["id": "yes", "label": "Yes"], ["id": "no", "label": "No"]]]
            if let sectionID { section["id"] = sectionID }
            let dialog = try AgentDialog.parse(["title": title, "sections": [section]])
            let response = AgentService.dialogResponse(from: dialog,
                result: .init(selectedLabels: [dialog.sections[0].id: ["Yes"]], toggles: [:], direction: ""), phase: "brief")
            return AgentMessage(role: .user, blocks: [], userPresentation: response.presentation)
        }
        let sectionIDs: [String?] = [nil, "style"]
        for id in sectionIDs {
            let first = try message("Story choice", "Keep the ending?", sectionID: id)
            let second = try message("Visual choice", "Keep the lighting?", sectionID: id)
            let answers = DecisionHistoryProjection(messages: [first, second]).answers
            #expect(answers.map(\.label) == ["Keep the ending?", "Keep the lighting?"])
            #expect(answers.allSatisfy { $0.values == ["Yes"] && $0.history.isEmpty })
        }
    }

    @MainActor
    @Test("A question the AI asks again counts every changed answer, chosen or typed")
    func aRepeatedQuestionCountsItsAnswers() throws {
        func message(_ title: String, answer: AgentDialogResult) throws -> AgentMessage {
            let dialog = try AgentDialog.parse(["title": title, "sections": [["id": "ending", "label": "How does it end?", "type": "choices",
                "options": [["id": "open", "label": "Open"], ["id": "happy", "label": "Happy"]]]]])
            return AgentMessage(role: .user, blocks: [],
                userPresentation: AgentService.dialogResponse(from: dialog, result: answer, phase: "brief").presentation)
        }
        func chosen(_ label: String) -> AgentDialogResult { .init(selectedLabels: ["ending": [label]], toggles: [:], direction: "") }
        let typed = AgentDialogResult(selectedLabels: [:], toggles: [:], direction: "", customValues: ["ending": "He gets home."])
        let messages = try [message("Story", answer: chosen("Open")), message("Story", answer: typed), message("Story", answer: chosen("Happy"))]
        let answers = DecisionHistoryProjection(messages: messages).answers
        #expect(answers.map(\.values) == [["Happy"]])
        #expect(answers.first?.history == ["Open", "He gets home."])
        #expect(answers.first?.userText == nil && answers.first?.userNotes.isEmpty == true)
        let other = try DecisionHistoryProjection(messages: messages + [message("Epilogue", answer: chosen("Open"))]).answers
        #expect(other.map(\.history.count) == [2, 0])
    }

    @MainActor
    @Test("An ordinary question with the section ID scope is kept; only the model choice scope is omitted")
    func scopeSectionIDs() throws {
        let dialog = try AgentDialog.parse(["title": "Story", "sections": [
            ["id": "scope", "label": "Which part of the song should the story cover?", "type": "choices",
             "options": [["id": "chorus", "label": "Chorus"], ["id": "whole", "label": "Whole song"]]],
        ]])
        let response = AgentService.dialogResponse(from: dialog,
            result: .init(selectedLabels: ["scope": ["Chorus"]], toggles: [:], direction: ""), phase: "brief")
        let ordinary = AgentMessage(role: .user, blocks: [], userPresentation: response.presentation)
        let model = decision([.init(label: "Video model", values: ["Model A"], questionKey: "video"),
            .init(label: "Use", values: ["For the whole project"], questionKey: ProjectModelChoicePlan.scopeSection)], scope: "project")
        let answers = DecisionHistoryProjection(messages: [ordinary, model]).answers
        #expect(answers.map(\.label) == ["Which part of the song should the story cover?", "Video model"])
        #expect(answers.first?.values == ["Chorus"])
    }

    @Test("A single written answer without a phase is quoted once")
    func legacyWrittenAnswer() throws {
        let written = AgentMessage(role: .user, blocks: [], userPresentation: .init(choiceRecord: .init(
            selections: [.init(label: "Ending", values: ["A quiet ending"], questionKey: "ending", subject: "dialog:story",
                userText: "A quiet ending ")], attachmentNames: [], confirmed: false, dialogTitle: "Story"),
            typedText: "A quiet ending"))
        let legacy = try #require(DecisionHistoryProjection(messages: [written]).answers.first)
        #expect(legacy.phase == nil)
        #expect(legacy.userText == "A quiet ending")
        #expect(legacy.values == ["Ending"], "the words stand once")

        let twice = AgentMessage(role: .user, blocks: [], userPresentation: .init(choiceRecord: .init(
            selections: [.init(label: "Opening", values: [], userText: "Quiet"), .init(label: "Ending", values: [], userText: "Quiet")],
            attachmentNames: [], confirmed: false), typedText: "Quiet"))
        let both = try #require(DecisionHistoryProjection(messages: [twice]).answers.first)
        #expect(both.values == ["Opening", "Ending"] && both.userText == "Quiet\nQuiet")

        let filesOnly = AgentMessage(role: .user, blocks: [], userPresentation: .init(choiceRecord: .init(
            selections: [], attachmentNames: ["board.png"], confirmed: false), typedText: nil))
        let files = try #require(DecisionHistoryProjection(messages: [filesOnly]).answers.first)
        #expect(files.userText == nil && files.values.isEmpty && files.materials.count == 1)

        let recorded = decision([.init(label: "Reference", values: ["materials/hero_look.png"], questionKey: "reference"),
            .init(label: "Ending", values: ["keep_original_ending"], questionKey: "ending")])
        let answers = DecisionHistoryProjection(messages: [recorded]).answers
        #expect(answers.map(\.value) == ["Attached material", "keep original ending"])
    }

    @Test("No identifier, hash, file name or schema word reaches the history or the chat; the user's words stay as written")
    func internalsStayOutOfSight() throws {
        let hash = String(repeating: "a1", count: 32)
        let uuid = "6F9619FF-8B86-D011-B42D-00C04FC964FF"
        let internals = [hash, uuid, "candidate-\(hash)", "sha256:\(hash)", "frames/iterations/\(hash).v1.json", "hero_look.png",
                         "Evening street.png", "(clip.mov)", "video-prompting-d576683e0d76", "render-review/v1", "core.dolly_in", "/tmp/project/media"]
        let leaks = [hash, hash.uppercased(), uuid, "candidate-", "sha256", "iterations", ".png", ".mov", ".json", "d576683e0d76", "/v1", "core.", "_", "/tmp"]
        let words = "Keep hero_look.png as it is"
        var messages: [AgentMessage] = []
        for (phase, key) in [("frames", "choice"), (nil, nil)] as [(String?, String?)] {
            for (index, value) in internals.enumerated() {
                messages.append(AgentMessage(role: .user, blocks: [], userPresentation: .init(choiceRecord: .init(
                    selections: [.init(label: "Take \(value)", values: [value, "Use \(value) here"], questionKey: key.map { "\($0)\(index)" })],
                    attachmentNames: ["hero_look.png"], confirmed: false, dialogTitle: "About \(value)", phase: phase), typedText: words)))
            }
        }
        messages.append(AgentMessage(role: .user, blocks: [], userPresentation: .init(choiceRecord: .init(
            selections: [.init(label: "Task", values: ["Revise hero_look.png"]), .init(label: "Phase", values: ["render_review"])],
            attachmentNames: [], confirmed: true), typedText: nil)))
        messages.append(AgentMessage(role: .assistant, blocks: [], hostStateRecords: internals.map {
            .init(state: .rewound, phase: "frames", toolName: "rewind_phase", action: .none, artifactPath: $0, byteComparison: nil,
                  previousSHA256: hash, currentSHA256: hash, note: "Replace \($0)")
        }))
        let material = AgentWorkflowRecord(title: "hero_look.png", symbol: "photo", detail: nil, attachmentNames: ["hero_look.png", "clip.mov"], outcome: .needsAction)

        let answers = DecisionHistoryProjection(messages: messages).answers
        #expect(answers.filter { !$0.values.isEmpty }.count == internals.count * 3)
        // An answer is a recorded value or the user's own words; the words stand alone, without a value.
        let wordsOnly = answers.filter { $0.values.isEmpty }
        #expect(wordsOnly.count == internals.count && wordsOnly.allSatisfy { $0.userText == words })
        var shown = answers.flatMap { [$0.label] + $0.values + [$0.reason].compactMap { $0 } }
        shown += messages.compactMap { $0.userPresentation?.choiceRecord?.summary }
        shown += (answers.flatMap(\.materials) + [material]).map(DecisionHistoryProjection.line)
        for text in shown {
            #expect(!text.isEmpty)
            for leak in leaks { #expect(!text.contains(leak), "\(text) shows \(leak)") }
        }
        #expect(DecisionHistoryProjection.line(material) == "Attached material · Needs action · 2 files")
        #expect(answers.compactMap(\.userText).allSatisfy { $0 == words })
    }

    @MainActor
    @Test("An answer in the user's own words leaves no empty line above them")
    func wordsAloneLeaveNoEmptyLine() throws {
        func height(_ value: String, note: String? = nil) -> CGFloat {
            let fact = AgentResultSummary.Fact(kind: .note, label: "Direction", value: value, state: .info, note: note)
            let host = NSHostingView(rootView: AgentResultFactRow(fact: fact, columns: .init(facts: [fact], scale: 1), stacked: true, probe: "row")
                .frame(width: 240))
            return host.fittingSize.height
        }
        let label = NSHostingView(rootView: Text("Direction").interfaceFont(size: AppTheme.FontSize.sm).frame(width: 240)).fittingSize.height
        #expect(abs(height("") - label) < 1)
        #expect(height("Draft") > height("") + label / 2)
        #expect(height("", note: "For this generation only") > height("") + label / 2)

        // Without a phase, a written answer names its question once and adds no empty value.
        let written = AgentMessage(role: .user, blocks: [], userPresentation: .init(choiceRecord: .init(
            selections: [.init(label: "Ending", values: [], questionKey: "ending", userText: "A quiet ending")],
            attachmentNames: [], confirmed: false, dialogTitle: "Story"), typedText: "A quiet ending"))
        let answer = try #require(DecisionHistoryProjection(messages: [written]).answers.first)
        #expect(answer.value == "Ending")
        #expect(answer.userText == "A quiet ending")
    }

    @Test("Ordinary answers read as recorded")
    func plainAnswersStay() {
        for text in ["Seedance oder Minimax H3?", "112 BPM", "Start/end frame", "Phrase — cuts on musical phrases", "Kling 3.0 · 1080p", "Wide, slow push-in"] {
            #expect(DecisionText.visible(text) == text)
        }
    }

    @Test("Old choice records decode without context and only host task titles are omitted")
    func legacyRecords() throws {
        let legacy = try JSONDecoder().decode(AgentChoiceRecord.self,
            from: Data(#"{"selections":[{"label":"Video model","values":["Seedance oder Minimax H3?"]}],"attachmentNames":[],"confirmed":false}"#.utf8))
        let message = AgentMessage(role: .user, blocks: [], userPresentation: .init(choiceRecord: legacy, typedText: nil))
        let task = AgentMessage(role: .user, blocks: [], userPresentation: .init(choiceRecord: .init(
            selections: [.init(label: "Task", values: ["Continue Production Design"])], attachmentNames: [], confirmed: true), typedText: nil))
        let result = DecisionHistoryProjection(messages: [message, task]).answers
        #expect(result.count == 1)
        #expect(result.first?.phase == nil)
        #expect(result.first?.value == "Video model: Seedance oder Minimax H3?")
    }

    @Test("Recorded outcomes and note states survive diagnostic grouping without implying readiness")
    func recordedNotes() {
        let message = AgentMessage(role: .assistant, blocks: [.toolUse(id: "summary", name: "show_result_summary",
            inputJSON: #"{"title":"Audio interpreted","outcome":"done","facts":[{"kind":"tempo","label":"Tempo","value":"112 BPM","state":"ok"},{"kind":"structure","label":"Sections","value":"1:51 by alignment only","state":"attention","note":"Cuts may miss the section change"},{"kind":"note","label":"Music understanding","value":"Not available","state":"info"}]}"#)])
        let projection = DiagnosticsProjection(messages: [message])
        #expect(projection.notes.first?.summary.outcome == .done)
        #expect(projection.notes.first?.summary.facts.map(\.state) == [.attention, .info])
        #expect(projection.notes.first?.summary.facts.first?.value == "1:51 by alignment only")
        #expect(projection.checks.first?.summary.facts.map(\.label) == ["Tempo"])
        #expect(projection.status == "No open problems · 0 resolved · 2 notes")
    }

    @Test("Approvals, changes and reopen keep their version and verbatim reason")
    func approvalHistory() {
        func event(_ state: AgentHostStateRecord.State, phase: String, path: String?, note: String?) -> AgentMessage {
            AgentMessage(role: .assistant, blocks: [], hostStateRecords: [.init(state: state, phase: phase,
                toolName: "phase_decision", action: .none, artifactPath: path, byteComparison: nil,
                previousSHA256: nil, currentSHA256: nil, note: note)])
        }
        let results = DecisionHistoryProjection(messages: [
            event(.approved, phase: "treatment", path: "treatment/v2.md", note: nil),
            event(.declined, phase: "treatment", path: nil, note: "Keep the cause visible."),
            event(.rewound, phase: "storyboard", path: nil, note: "Change the camera plan.")]).answers
        #expect(results.map(\.value) == ["Approved v2", "Changes requested: Keep the cause visible.", "Reopened: Change the camera plan."])
    }
}
