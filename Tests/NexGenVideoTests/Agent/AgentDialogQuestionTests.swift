import Foundation
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Agent questions carry their own label and answer")
struct AgentDialogQuestionTests {
    private func card(title: String = "Shape the story", intro: String? = nil, _ sections: [[String: Any]]) -> [String: Any] {
        var args: [String: Any] = ["title": title, "sections": sections]
        if let intro { args["intro"] = intro }
        return args
    }

    private func written(_ label: String, id: String = "ending", _ extra: [String: Any] = [:]) -> [String: Any] {
        let base: [String: Any] = ["id": id, "label": label, "type": "text"]
        return base.merging(extra) { _, new in new }
    }

    private func pick(_ label: String, id: String = "pov", _ extra: [String: Any] = [:]) -> [String: Any] {
        let base: [String: Any] = ["id": id, "label": label, "type": "choices", "options": [
            ["id": "courier", "label": "The courier"], ["id": "stranger", "label": "The stranger"],
        ]]
        return base.merging(extra) { _, new in new }
    }

    @Test("a question that exists only as a placeholder is refused by the tool and by the parser")
    func placeholderQuestionIsRefused() async throws {
        for field in ["textField", "textPlaceholder"] {
            var args = card([pick("Whose story is it?")])
            args[field] = field == "textField" ? ["placeholder": "How does it end?"] : "How does it end?"
            #expect(throws: ToolError.self) { try AgentDialog.parse(args) }
        }
        let harness = ToolHarness()
        harness.editor.agentService.newChat()
        let session = try #require(harness.editor.agentService.currentSessionId)
        let hidden = await harness.executor.execute(name: "show_dialog",
            args: ["title": "Shape the story", "textField": ["placeholder": "How does it end?"]],
            origin: .inAppChat(sessionID: session))
        #expect(hidden.isError)
        #expect(harness.editor.agentService.pendingDialog == nil)
        let unlabelled = await harness.executor.execute(name: "show_dialog",
            args: card([["id": "ending", "type": "text"]]), origin: .inAppChat(sessionID: session))
        #expect(unlabelled.isError)
        let asked = await harness.executor.execute(name: "show_dialog",
            args: card([written("How does it end?", ["offersProposals": true]), pick("Whose story is it?")]),
            origin: .inAppChat(sessionID: session))
        #expect(!asked.isError)
        #expect(harness.editor.agentService.pendingDialog?.sections.map(\.label) == ["How does it end?", "Whose story is it?"])
    }

    @Test("internal markers never reach the user, wherever the agent puts them")
    func internalMarkersAreRefused() throws {
        let refused = [
            card([written("ASSUMED: the courier wants to go home")]),
            card([written("What is the premise (X leads to Y)?")]),
            card(intro: "Assumed: the courier tells the story.", [written("How does it end?")]),
            card([pick("Whose story is it?", ["options": [
                ["id": "a", "label": "The courier (ASSUMED)"], ["id": "b", "label": "The stranger"],
            ]])]),
        ]
        for args in refused { #expect(throws: ToolError.self) { try AgentDialog.parse(args) } }
        let suggestion = card(intro: "I suggest the courier tells the story.",
            [pick("Is it the courier's story?"), written("What does greed lead to in this story?")])
        #expect(try AgentDialog.parse(suggestion).sections.count == 2)
    }

    @Test("proposals are an answer option, never a phrase to type")
    func typedPhrasesAreRefused() throws {
        #expect(throws: ToolError.self) {
            try AgentDialog.parse(card([written(#"How does it end? Write "propose two" to get proposals"#)]))
        }
        let sign = pick("What does the sign say?", ["options": [
            ["id": "help", "label": #"Write "HELP" on the wall"#], ["id": "blank", "label": "Leave it blank"],
        ]])
        #expect(throws: Never.self) { try AgentDialog.parse(card([sign])) }
        let offered = try AgentDialog.parse(card([written("How does it end?", ["offersProposals": true])]))
        #expect(offered.sections[0].kind.options?.map(\.id) == [AgentDialog.proposalChoice.id])
        let plain = try AgentDialog.parse(card([written("Artist name")]))
        #expect(plain.sections[0].kind.options == nil)
    }

    @Test("the title and intro cannot claim a number of questions")
    func questionCountsAreRefused() throws {
        for intro in ["Three story items are still open, plus two technical choices.", "4 questions remain.",
                      "One remaining question.", "One story item is still open."] {
            #expect(throws: ToolError.self) { try AgentDialog.parse(card(intro: intro, [written("How does it end?")])) }
        }
        for intro in ["The song has two verses and seven approved images.", "The courier drops one item at the door."] {
            #expect(throws: Never.self) { try AgentDialog.parse(card(intro: intro, [written("How does it end?")])) }
        }
    }

    @Test("the card never says where a message is")
    func placesAreRefused() throws {
        for intro in ["My reading of the song is in the message above this card.", "See above.", "This follows the summary below.",
                      "Read the message above before choosing", "Use the text below.", "Read my message above this card.",
                      "Lies die Nachricht oben, bevor du wählst.", "Siehe oben."] {
            #expect(throws: ToolError.self, "\(intro)") { try AgentDialog.parse(card(intro: intro, [written("How does it end?")])) }
        }
        #expect(throws: ToolError.self) { try AgentDialog.parse(card([pick("Is it as described above?")])) }
        for label in ["What does the message above the door say?", "Who lives below this apartment?",
                      "Should the portrait go on top and the text below?", "Should the logo float above this cardboard box?",
                      "Should she read the message above this card table?", "Should the title be shown below?", "Should the sign read “See below”?", "Soll der Text unten stehen?",
                      "What does the message above Alice's head say?", #"What is written above "EXIT"?"#,
                      "Soll die Kamera über dieser Karte schweben?", "Soll der Autor oben genannt werden?"] {
            #expect(throws: Never.self, "\(label)") { try AgentDialog.parse(card([written(label)])) }
        }
        func offering(_ option: String) -> [String: Any] {
            card([pick("Which look fits?", ["options": [["id": "a", "label": option], ["id": "b", "label": "A new look"]]])])
        }
        for option in ["The look described above", "Wie oben beschrieben"] {
            #expect(throws: ToolError.self, "\(option)") { try AgentDialog.parse(offering(option)) }
        }
        let sent = ["id": "a", "label": "The letter", "shortLabel": "The letter she hid in the wall, exactly as described above"]
        #expect(throws: ToolError.self) {
            try AgentDialog.parse(card([pick("Which look fits?", ["options": [sent, ["id": "b", "label": "A new look"]]])]))
        }
        for option in ["Text below", "Use the text below", "Message above the door", "The credits as listed below\nthe photo",
                       "Now the camera slowly reveals the message above the door"] {
            #expect(throws: Never.self, "\(option)") { try AgentDialog.parse(offering(option)) }
        }
    }

    @Test("each question gets its own answer control")
    func bundledQuestionsAreRefused() throws {
        #expect(throws: ToolError.self) { try AgentDialog.parse(card([written("Where does it start? How does it end?")])) }
        #expect(throws: ToolError.self) {
            try AgentDialog.parse(card(intro: "Who tells the story?", [written("How does it end?")]))
        }
        #expect(throws: Never.self) { try AgentDialog.parse(card(title: "How does it end?", [written("How does it end?")])) }
        for joined in ["Who tells the story, and how does it end?", "Who tells the story and how does it end?",
                       "Wer erzählt die Geschichte und was passiert am Ende?"] {
            #expect(throws: ToolError.self, "\(joined)") { try AgentDialog.parse(card([written(joined)])) }
        }
        #expect(throws: Never.self) {
            try AgentDialog.parse(card([written("Should the chorus show the line “Who am I?” on screen?")]))
        }
        #expect(throws: Never.self) { try AgentDialog.parse(card([written("Is it day or night?")])) }
        #expect(throws: Never.self) { try AgentDialog.parse(card([written("Should we contrast what she says and what she does?")])) }
    }

    @Test("a listed Other option is dropped when the card adds its own Other field")
    func listedOtherIsNotDoubled() throws {
        let options: [[String: Any]] = [["id": "courier", "label": "The courier"], ["id": "stranger", "label": "The stranger"],
                                        ["id": "other", "label": "Other…"]]
        let open = try AgentDialog.parse(card([pick("Whose story is it?", ["allowsCustom": true, "options": options])]))
        #expect(open.sections[0].kind.options?.map(\.id) == ["courier", "stranger"])
        let closed = try AgentDialog.parse(card([pick("Whose story is it?", ["allowsCustom": false, "options": options])]))
        #expect(closed.sections[0].kind.options?.map(\.id) == ["courier", "stranger", "other"])
        // The card shows the short label.
        let short = [options[0], options[1], ["id": "own", "label": "Choose another direction", "shortLabel": "Other…"]]
        let shown = try AgentDialog.parse(card([pick("Whose story is it?", ["allowsCustom": true, "options": short])]))
        #expect(shown.sections[0].kind.options?.map(\.id) == ["courier", "stranger"])
    }

    @Test("a typed answer replaces the request for suggestions")
    func typedAnswerReplacesSuggestionRequest() throws {
        let dialog = try AgentDialog.parse(card([written("How does it end?", ["offersProposals": true]), pick("Whose story is it?")]))
        let asked: [String: Set<String>] = ["ending": [AgentDialog.proposalChoice.id], "pov": ["courier"]]
        let typed = dialog.submittedSelections(asked, customValues: ["ending": "He gets home."])
        #expect(typed["ending"] == nil)
        #expect(typed["pov"] == ["courier"])
        #expect(dialog.submittedSelections(asked, customValues: ["ending": "  "]) == asked)
    }

    @Test("a question from the AI offers no way to dismiss it; a task the user started does")
    func onlyUserTasksAreDismissible() throws {
        let question = try AgentDialog.parse(card([pick("Whose story is it?")]))
        #expect(!AgentDialogCard.offersDismiss(question))
        let organize = AgentDialog(id: "o", title: "Organize media", symbol: "folder", intro: nil, costHint: nil,
            confirmLabel: "Apply", textField: nil, sections: [], purpose: .mediaOrganization)
        #expect(AgentDialogCard.offersDismiss(organize))
        let models = AgentDialog(id: "m", title: "Choose a model", symbol: "square.stack.3d.up", intro: nil, costHint: nil,
            confirmLabel: "Use Model", textField: nil, sections: [], purpose: .modelChoice)
        #expect(AgentDialogCard.offersDismiss(models))
    }

    @Test("a closed image question stays open for the agent")
    func aClosedImageQuestionIsNotSettled() throws {
        let batchID = String(repeating: "a", count: 64)
        let images = try AgentDialog.parse(["title": "Review sheets", "imageBatchID": batchID])
        #expect(images.dismissalMessage.contains(batchID) && images.dismissalMessage.contains("still wait"))
        #expect(!images.dismissalMessage.contains("move on"))
        #expect(try AgentDialog.parse(card([pick("Whose story is it?")])).dismissalMessage.contains("move on"))
    }

    @Test("the chosen model stays in view when the search or a closed family leaves it out")
    func theChosenModelStaysInView() {
        let rows = [("a", "Alpha One", "Alpha"), ("b", "Beta Two", "Beta")].map { id, title, family in
            ModelChoiceRow(id: id, title: title, family: family, reason: nil, strength: nil, price: "Price unknown", recommended: false)
        }
        func concealed(_ selected: Set<String>, expanded: Bool, search: String = "", collapsed: Set<String> = []) -> String? {
            AgentDialogCard.concealedSelection(rows, shortlistIDs: ["a"], selected: selected, isExpanded: expanded, search: search,
                collapsedFamilies: collapsed)?.id
        }
        #expect(concealed(["a"], expanded: false) == nil && concealed(["b"], expanded: false) == "b")
        #expect(concealed(["b"], expanded: true) == nil)
        #expect(concealed(["b"], expanded: true, search: "alpha") == "b" && concealed(["b"], expanded: true, search: "beta") == nil)
        #expect(concealed(["b"], expanded: true, collapsed: ["Beta"]) == "b" && concealed(["b"], expanded: true, collapsed: ["Alpha"]) == nil)
        #expect(concealed([], expanded: true, search: "alpha") == nil)
    }

    @Test("one image answer and several image answers use different selection marks")
    func imageChoiceShowsSingleOrMultiple() {
        let single = [false, true].map { MediaChoiceMark.symbol(isOn: $0, multiSelect: false) }
        let multiple = [false, true].map { MediaChoiceMark.symbol(isOn: $0, multiSelect: true) }
        #expect(Set(single + multiple).count == 4)
        #expect(single[0] != single[1] && multiple[0] != multiple[1])
    }

    @Test("Storyboard sequences are accepted from the text section and refused when blank")
    func storyboardSequencesAreAccepted() throws {
        let harness = PipelineAgentHarness()
        let current = try AgentDialog.parse(["title": "Provide the sequences", "workflowDecision": "storyboard_input",
            "sections": [["id": "sequences", "label": "Paste the step sequences", "type": "text", "multiline": true]]])
        func submit(_ sequences: String) throws {
            try harness.recordAgentDecision(current, result: .init(selectedLabels: [:], toggles: [:], direction: "",
                customValues: ["sequences": sequences]), selectedOptionIDs: [:])
        }
        #expect(throws: Never.self) { try submit("1. Door opens") }
        #expect(throws: ToolError.self) { try submit(" ") }
    }

    @Test("a saved Storyboard sequences card is accepted after a relaunch, also in its Build 180 form")
    func savedStoryboardSequencesSurviveARelaunch() throws {
        let chosen = PhaseDecisionLedger.Answer(sectionID: "storyboard_mode", question: "How should the Storyboard be created?",
            optionIDs: ["agent_created", "user_supplied"], selectedOptionIDs: ["user_supplied"], answer: "Paste my own sequences")
        #expect(PipelineAgentHarness.storyboardCreationPath(answers: [chosen]) == .userSupplied)
        #expect(PipelineAgentHarness.storyboardCreationPath(answers: []) == nil)
        let saved = AgentDialog(id: "saved", title: "Provide the sequences", symbol: "text.alignleft", intro: nil, costHint: nil,
            confirmLabel: "Continue", textField: .init(placeholder: "Sequences", multiline: true), sections: [],
            workflowDecision: .storyboardInput)
        try PipelineAgentHarness.guardStoryboardDecision(saved,
            creationPath: PipelineAgentHarness.storyboardCreationPath(answers: [chosen]), inputReceived: false)
        let harness = PipelineAgentHarness()
        try harness.recordAgentDecision(saved, result: .init(selectedLabels: [:], toggles: [:], direction: "1. Door opens"),
            selectedOptionIDs: [:])
        #expect(throws: ToolError.self) {
            try harness.recordAgentDecision(saved, result: .init(selectedLabels: [:], toggles: [:], direction: " "), selectedOptionIDs: [:])
        }
    }

    @Test("every choice question takes the user's own answer, which alone answers it")
    func everyChoiceTakesAnOwnAnswer() throws {
        let dialog = try AgentDialog.parse(card([pick("Whose story is it?"), pick("Who sees it?", id: "witness"),
            pick("Who is lost?", id: "lost", ["allowsCustom": true])]))
        #expect(dialog.sections.map(\.allowsCustom) == [true, true, true])
        let own = ["pov": "The dog", "witness": "Nobody", "lost": "Both of them"]
        #expect(dialog.permitsSubmission(hasFiles: false, direction: "", isSubmitting: false, selections: [:], customValues: own))
        #expect(dialog.missingAnswers(selections: [:], customValues: ["pov": "The dog", "witness": "Nobody"]).count == 1)
        let response = AgentService.dialogResponse(from: dialog, result: .init(selectedLabels: [:], toggles: [:], direction: "", customValues: own))
        #expect(response.presentation.choiceRecord?.selections.map(\.userText) == ["The dog", "Nobody", "Both of them"])
        for line in ["Whose story is it?: The dog", "Who sees it?: Nobody", "Who is lost?: Both of them"] {
            #expect(response.agentText.contains(line), "\(line)")
        }
    }

    @Test("one possible answer is typed or chosen, several can be both")
    func typingReplacesASingleChoice() throws {
        let dialog = try AgentDialog.parse(card([pick("Whose story is it?"), pick("Who sees it?", id: "witness", ["multiSelect": true])]))
        let chosen: [String: Set<String>] = ["pov": ["courier"], "witness": ["stranger"]]
        #expect(dialog.submittedSelections(chosen, customValues: ["pov": "The dog", "witness": "The dog"]) == ["witness": ["stranger"]])
        #expect(dialog.submittedSelections(chosen, customValues: ["pov": " "]) == chosen)
        let service = AgentService(refreshBackendStatusOnInit: false)
        try service.presentDialog(dialog)
        service.dialogDraft.customValues = ["pov": "The dog", "witness": "The dog"]
        service.chooseDialogOption("courier", in: "pov")
        service.chooseDialogOption("stranger", in: "witness")
        #expect(service.dialogChoiceSelections == chosen)
        #expect(service.dialogDraft.customValues == ["witness": "The dog"])
    }

    @Test("only a question closed on purpose, or a decision the phase owns, has no own answer")
    func closedQuestionsStayClosed() throws {
        let mixed = try AgentDialog.parse(card([pick("Is it night?", ["allowsCustom": false]), pick("Who sees it?", id: "witness")]))
        #expect(mixed.sections.map(\.allowsCustom) == [false, true])
        var owned = card([pick("Which tempo?", id: "tempo")])
        owned["workflowDecision"] = "analysis_tempo"
        #expect(try AgentDialog.parse(owned).sections.map(\.allowsCustom) == [false])
    }

    @Test("Continue opens only when every required question has an answer and names what is missing")
    func continueFollowsRequiredAnswers() throws {
        let dialog = try AgentDialog.parse(card([
            pick("Whose story is it?", ["shortLabel": "Point of view"]),
            written("How does it end?", ["shortLabel": "Ending", "offersProposals": true]),
            written("Anything else?", id: "note", ["required": false]),
        ]))
        func expect(_ selections: [String: Set<String>], _ typed: [String: String], missing: [String],
                    line: SourceLocation = #_sourceLocation) {
            #expect(dialog.missingAnswers(selections: selections, customValues: typed) == missing, sourceLocation: line)
            #expect(dialog.permitsSubmission(hasFiles: false, direction: "", isSubmitting: false,
                selections: selections, customValues: typed) == missing.isEmpty, sourceLocation: line)
        }
        expect([:], [:], missing: ["Point of view", "Ending"])
        expect(["pov": ["courier"]], ["ending": "  \n"], missing: ["Ending"])
        expect(["pov": ["courier"]], ["ending": "He gets home."], missing: [])
        expect(["pov": ["courier"], "ending": [AgentDialog.proposalChoice.id]], [:], missing: [])
        expect(["pov": [], "ending": [AgentDialog.proposalChoice.id]], [:], missing: ["Point of view"])
        #expect(!dialog.permitsSubmission(hasFiles: false, direction: "", isSubmitting: true,
                                          selections: ["pov": ["courier"]], customValues: ["ending": "He gets home."]))
    }

    @Test("written answers reach the agent with their questions")
    func writtenAnswersKeepTheirQuestions() throws {
        let dialog = try AgentDialog.parse(card([written("How does it end?"), written("What does it prove?", id: "premise")]))
        let both = AgentService.dialogResponse(from: dialog, result: .init(selectedLabels: [:], toggles: [:], direction: "",
            customValues: ["ending": "He gets home.", "premise": "Patience pays."]))
        #expect(both.agentText.contains("How does it end?: He gets home."))
        #expect(both.agentText.contains("What does it prove?: Patience pays."))
        #expect(both.presentation.typedText == nil)
        #expect(both.presentation.choiceRecord?.selections.map(\.userText) == ["He gets home.", "Patience pays."])
        let one = AgentService.dialogResponse(from: dialog, result: .init(selectedLabels: [:], toggles: [:], direction: "",
            customValues: ["ending": "He gets home."]))
        #expect(one.presentation.typedText == "He gets home.")
    }

    @Test("a question saved before required answers existed still reopens")
    func savedQuestionReopens() throws {
        let saved = Data(#"{"id":"pace","label":"Pace","shortLabel":"Pace","kind":{"toggle":{"defaultOn":true}},"allowsCustom":false}"#.utf8)
        #expect(try JSONDecoder().decode(AgentDialog.Section.self, from: saved)
            == AgentDialog.Section(id: "pace", label: "Pace", kind: .toggle(defaultOn: true)))
    }
}
