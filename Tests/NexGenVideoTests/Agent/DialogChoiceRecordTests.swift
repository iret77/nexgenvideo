import Foundation
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Dialog choice transcript records")
struct DialogChoiceRecordTests {
    private func setupDialog() -> AgentDialog {
        AgentDialog(
            id: "setup",
            title: "Lock project setup",
            symbol: "lock",
            intro: nil,
            costHint: nil,
            confirmLabel: "Lock",
            textField: nil,
            sections: [
                AgentDialog.Section(
                    id: "rhythm",
                    label: "Cut rhythm — how tightly the edit follows the music",
                    kind: .choices(options: [
                        .init(id: "phrase", label: "Phrase — cuts on musical phrases"),
                        .init(id: "beat", label: "Beat — cuts on every beat"),
                    ], multiSelect: false)
                ),
                AgentDialog.Section(
                    id: "source",
                    label: "How shots are sourced",
                    kind: .choices(options: [
                        .init(id: "generated", label: "Generated — AI renders every shot"),
                        .init(id: "imported", label: "Imported — use existing footage"),
                    ], multiSelect: false)
                ),
            ]
        )
    }

    @Test("Long questions and option explanations compact to the owner-approved summary")
    func compactSummary() {
        let response = AgentService.dialogResponse(
            from: setupDialog(),
            result: AgentDialogResult(
                selectedLabels: [
                    "rhythm": ["Phrase — cuts on musical phrases"],
                    "source": ["Generated — AI renders every shot"],
                ],
                toggles: [:],
                direction: ""
            )
        )

        #expect(response.presentation.choiceRecord?.summary == "Cut rhythm: Phrase · Shots: Generated")
        #expect(response.presentation.typedText == nil)
        #expect(response.agentText.contains("Phrase — cuts on musical phrases"))
    }

    @Test("choice chip titles have a hard display-length limit")
    func choiceDisplayLengthIsBounded() {
        let fullLabel = String(repeating: "Long option wording ", count: 6)
        let derived = AgentDialog.Choice(id: "derived", label: fullLabel)
        let explicit = AgentDialog.Choice(
            id: "explicit",
            label: "Full semantic explanation",
            shortLabel: fullLabel
        )

        #expect(derived.label == fullLabel)
        #expect(derived.shortLabel.count == AgentDialog.maxChoiceDisplayLength)
        #expect(derived.shortLabel.hasSuffix("…"))
        #expect(explicit.shortLabel.count == AgentDialog.maxChoiceDisplayLength)
        #expect(explicit.shortLabel.hasSuffix("…"))
    }

    @Test("image choices preserve the filename for the user and mediaRef for the agent")
    func imageChoiceIdentityIsDurable() {
        let dialog = AgentDialog(
            id: "anchor",
            title: "Choose the anchor",
            symbol: "photo",
            intro: nil,
            costHint: nil,
            confirmLabel: "Set anchor",
            textField: nil,
            sections: [
                AgentDialog.Section(
                    id: "anchor",
                    label: "Which image becomes the anchor?",
                    shortLabel: "Anchor",
                    kind: .choices(options: [
                        .init(
                            id: "dusk",
                            label: "Dusk street",
                            shortLabel: "Dusk street",
                            mediaRef: "asset-dusk"
                        ),
                        .init(
                            id: "studio",
                            label: "Warm studio",
                            shortLabel: "Warm studio",
                            mediaRef: "asset-studio"
                        ),
                    ], multiSelect: false)
                ),
            ]
        )
        let response = AgentService.dialogResponse(
            from: dialog,
            result: AgentDialogResult(
                selectedLabels: ["anchor": ["Dusk street"]],
                toggles: [:],
                direction: "",
                selectedOptionIDs: ["anchor": ["dusk"]],
                selectedMediaFilenames: [
                    "anchor": ["dusk": "lighting-anchor-dusk.png"],
                ]
            )
        )

        #expect(
            response.presentation.choiceRecord?.summary
                == "Anchor: Dusk street · lighting-anchor-dusk.png"
        )
        #expect(response.agentText.contains("mediaRef: asset-dusk"))
        #expect(response.agentText.contains("lighting-anchor-dusk.png"))
    }

    @Test("Typed direction remains separate user prose")
    func typedDirectionIsSeparate() {
        let response = AgentService.dialogResponse(
            from: setupDialog(),
            result: AgentDialogResult(
                selectedLabels: ["rhythm": ["Phrase"]],
                toggles: [:],
                direction: "Keep the chorus restless."
            )
        )

        #expect(response.presentation.choiceRecord?.summary == "Cut rhythm: Phrase")
        #expect(response.presentation.typedText == "Keep the chorus restless.")
        #expect(response.presentation.choiceRecord?.summary.contains("Dialog") == false)
    }

    @Test("A text answer records its question and preserves user words apart from option values")
    func textOnlyRecordsQuestion() {
        let dialog = AgentDialog(
            id: "note",
            title: "Add direction",
            symbol: "text.cursor",
            intro: nil,
            costHint: nil,
            confirmLabel: "Continue",
            textField: .init(placeholder: "Direction", multiline: false),
            sections: []
        )
        let response = AgentService.dialogResponse(
            from: dialog,
            result: AgentDialogResult(selectedLabels: [:], toggles: [:], direction: "Use hard cuts.")
        )

        #expect(response.presentation.choiceRecord?.selections.first?.questionKey == "text")
        #expect(response.presentation.choiceRecord?.selections.first?.values == [])
        #expect(response.presentation.choiceRecord?.selections.first?.userText == "Use hard cuts.")
        #expect(response.presentation.typedText == "Use hard cuts.")
    }

    @Test("A failed file import is not shown as an attached user choice")
    func failedFileIsNotPresentedAsAttached() {
        let dialog = AgentDialog(
            id: "asset",
            title: "Choose footage",
            symbol: "film",
            intro: nil,
            costHint: nil,
            confirmLabel: "Continue",
            textField: nil,
            sections: []
        )
        let result = AgentDialogResult(
            selectedLabels: [:],
            toggles: [:],
            direction: "",
            fileURLs: [URL(fileURLWithPath: "/missing/clip.mp4")]
        )

        let response = AgentService.dialogResponse(
            from: dialog,
            result: result,
            presentedAttachmentNames: [],
            userNotice: "clip.mp4 couldn't be copied into the project."
        )

        #expect(response.presentation.choiceRecord == nil)
        #expect(response.presentation.notice?.contains("couldn't be copied") == true)
        #expect(response.agentText.contains("clip.mp4") == false)
    }

    @Test("A content-addressed path is never presented as an attachment name")
    func storageHashIsNeverPresented() {
        let hash = String(repeating: "a", count: 64)
        let dialog = AgentDialog(
            id: "asset",
            title: "Choose track",
            symbol: "music.note",
            intro: nil,
            costHint: nil,
            confirmLabel: "Continue",
            textField: nil,
            sections: []
        )
        let response = AgentService.dialogResponse(
            from: dialog,
            result: AgentDialogResult(
                selectedLabels: [:],
                toggles: [:],
                direction: "",
                fileURLs: [URL(fileURLWithPath: "/project/media/\(hash).mp3")]
            )
        )

        #expect(response.agentText.contains(hash) == false)
        #expect(response.presentation.choiceRecord?.summary.contains(hash) == false)
        #expect(response.agentText.contains("Media file.mp3"))
    }

    @Test("Review accept is a compact control record, not generated user prose")
    func reviewAcceptControlRecord() {
        let turn = ReviewPanelView.acceptTurn(frameName: "frame-03", shotId: "S012")

        #expect(turn.command == "For shot S012, use the frame candidate \u{201C}frame-03\u{201D} as the selected keyframe.")
        #expect(turn.presentation.choiceRecord?.summary == "Keyframe: frame-03 · Shot: S012")
        #expect(turn.presentation.typedText == nil)
    }

    @Test("Review regenerate keeps the note as separate user text")
    func reviewRegenerateSeparatesNote() {
        let command = "Regenerate S012. Note: Keep the silhouette."
        let turn = ReviewPanelView.regenerateTurn(
            command: command,
            frameName: "frame-03",
            shotId: "S012",
            reason: "Composition",
            note: "Keep the silhouette."
        )

        #expect(turn.command == command)
        #expect(turn.presentation.choiceRecord?.summary.contains("Action: Regenerate") == true)
        #expect(turn.presentation.typedText == "Keep the silhouette.")
    }

    @Test("Apply Brief is shown as a control record")
    func applyBriefControlRecord() {
        let command = "Update brief fields and rerun the brief phase."
        let turn = StoryPanelView.applyBriefTurn(command)

        #expect(turn.command == command)
        #expect(turn.presentation.choiceRecord?.summary == "Brief: Changes applied")
        #expect(turn.presentation.typedText == nil)
    }

    @Test("Story prose hides its generated command and preserves the typed text")
    func storyProseIsSeparate() {
        let command = "Revise the treatment: Make it colder. Then present it for review."
        let turn = StoryPanelView.proseTurn(
            command: command,
            action: "Revise treatment",
            typedText: "Make it colder."
        )

        #expect(turn.command == command)
        #expect(turn.presentation.choiceRecord == nil)
        #expect(turn.presentation.typedText == "Make it colder.")
    }
}
