import Foundation
import NexGenEngine

extension ToolExecutor {
    enum StoryRequestOutcome {
        /// One record per request; nil outside a production workflow.
        case ready([StoryImageRequestV1?])
        case asked(ToolResult)
    }

    /// The one check of agent-written image requests, single or batch, before any price or spending decision.
    func checkStoryRequests(_ requests: [[String: Any]], editor: EditorViewModel, origin: ToolCallOrigin) throws -> StoryRequestOutcome {
        guard !requests.isEmpty, let workflow = try PipelineProductionPromptCompiler.workflow(editor: editor), workflow.isProductionV2,
              let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
              let phase = try currentPhaseIfEnforced(tool: .generateImage, editor: editor, dataRoot: root) else {
            return .ready(Array(repeating: nil, count: requests.count))
        }
        if phase == "production_design" { return .ready(try requests.map { try designRequest(.parse($0)) }) }
        guard requests.allSatisfy({ $0["look"] == nil }) else { throw ToolError("look names an image of Production Design. Leave it out in this phase.") }
        guard phase == "bible" else {
            return .ready(try requests.map { request in
                try expectedLine(request, phase: phase, editor: editor, dataRoot: root).map { StoryImageRequestV1(expected: StoryContext.collapsed($0)) }
            })
        }
        let check = try StoryImageRequestCheck.load(workflow: workflow, dataRoot: root)
        let outcomes = try requests.map { try check.resolve(.parse($0)) }
        var questions: [StoryDecisionPlan.Question] = []
        for question in outcomes.flatMap(\.questions) where !questions.contains(where: { $0.isSame(as: question) }) { questions.append(question) }
        guard !questions.isEmpty else { return .ready(outcomes.map(\.request)) }
        return .asked(try presentStoryDecision(.init(context: check.context, phase: phase, questions: questions), editor: editor, origin: origin))
    }

    /// A Production Design image names the look it sets, so that another run for the same look is recognised.
    private func designRequest(_ input: StoryImageRequestInput) throws -> StoryImageRequestV1 {
        guard let look = input.look, look.count <= StoryImageRequestInput.maximumLookLength, !StoryNameMatcher.lookKey(look).isEmpty else {
            throw ToolError("look: name the look this image sets in at most \(StoryImageRequestInput.maximumLookLength) characters, for example Night street light. "
                + "Another try keeps the name; a number or a word such as new makes no other look.")
        }
        return .init(expected: input.expected, look: look)
    }

    /// A sketch shows what its moment says, a planned frame its start or end state; for any other image the agent says it.
    /// Nil only for a frame without a valid compiled prompt, which the generation refuses.
    private func expectedLine(_ request: [String: Any], phase: String, editor: EditorViewModel, dataRoot: URL) throws -> String? {
        if let sketch = try storyboardSketchRequest(request, phase: phase, editor: editor) {
            return try PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false).timing.shots
                .flatMap(\.moments).first { $0.id == sketch.selection.momentID }?.intent
        }
        guard let shotID = request.string("shotId"), shotID != "none" else { return try StoryImageRequestInput.parse(request).expected }
        guard let token = request.string("compileToken"), let prompt = request.string("prompt"),
              let model = PromptCompiler.rememberedModelID(token: token, text: prompt),
              let role = PromptCompiler.rememberedBinding(token: token, text: prompt, modelId: model)?.frameRole,
              let shot = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot).shots.first(where: { $0.id == shotID }) else { return nil }
        return role == "end" ? shot.endState.summary : shot.startState.summary
    }

    /// The Shot Planning obligation a free image names. compile_prompt states its subject's locked decisions and binds it.
    func imageObligation(_ args: [String: Any], editor: EditorViewModel)
        throws -> (value: ShotPlanningDraftV1.Obligation, subjects: [LedgerDirectives.ShotRefs])? {
        guard args.string("shotId") == "none", let shotID = args.string("referenceShotID"), let id = args.string("obligationID"),
              let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return nil }
        let (context, value) = try plannedObligation(shotID: shotID, id: id, editor: editor)
        return (value, try context.ledgerSubjects(of: value, dataRoot: root))
    }

    func plannedObligation(shotID: String, id: String, editor: EditorViewModel)
        throws -> (context: StoryContext, value: ShotPlanningDraftV1.Obligation) {
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else {
            throw ToolError("Open the project before naming an obligation.")
        }
        let context = try StoryContext.load(dataRoot: root)
        guard let value = context.draft.shots.first(where: { $0.shotID == shotID })?.obligations.first(where: { $0.id == id }) else {
            throw ToolError("referenceShotID and obligationID name no obligation of the current Shot Planning.")
        }
        return (context, value)
    }

    /// Saves what the user chose or wrote in the agent's own dialog as the decision about that picture. It replaces the
    /// user's earlier words about the same subject; an answer to the host's question about one picture stays.
    func recordPictureAnswers(_ dialog: AgentDialog, result: AgentDialogResult, editor: EditorViewModel) throws {
        let answers = dialog.sections.compactMap { section -> (picture: AgentDialog.Section.Picture, words: String)? in
            guard let picture = section.picture,
                  let words = section.userWords(selections: result.selectedOptionIDs, customValues: result.customValues) else { return nil }
            return (picture, words)
        }
        guard !answers.isEmpty else { return }
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }), let key = editor.openWorkingCopyKey else {
            throw ToolError(String(localized: "Reopen the project, then answer again."))
        }
        guard let workflow = try PipelineProductionPromptCompiler.workflow(editor: editor), workflow.isProductionV2,
              let phase = try ProjectStateBuilder.buildSnapshot(dataRoot: root, order: PhaseContractRuntime.order(workflow: workflow)).nextPhase
        else { return }
        let lease = try reservePipelineMutation(label: "Story decision", dataRoot: root, editor: editor)
        defer { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: root, id: lease) }
        let decidedAt = ISO8601DateFormatter().string(from: Date())
        let decisions = try answers.map { answer -> StoryEvidenceV1.Decision in
            let (context, value) = try plannedObligation(shotID: answer.picture.shotID, id: answer.picture.obligationID, editor: editor)
            return .init(topic: .picture, subject: value.subject, subjectKey: StoryNameMatcher.normalized(value.subject), value: answer.words,
                valueKey: nil, quote: nil, shotID: answer.picture.shotID, obligationID: value.id,
                draftRevision: context.draft.header.revision, answer: .keep, decidedAt: decidedAt)
        }
        let access = try PipelinePlanningWriteAccess(dataRoot: root, declaration: mutationPackDeclaration(editor, dataRoot: root), phase: phase)
        try ProjectWorkingCopy.markDirty(key: key)
        try StoryEvidenceStore.record(StoryContext.load(dataRoot: root), adding: decisions, access: access)
    }

    func presentStoryDecision(_ plan: StoryDecisionPlan, editor: EditorViewModel, origin: ToolCallOrigin) throws -> ToolResult {
        try requireDialogOrigin(origin)
        let dialog = plan.dialog
        try editor.pipelineAgentHarness.guardAgentDecision(dialog, editor: editor, callerHoldsMutation: true)
        try editor.agentService.presentDialog(dialog, origin: origin)
        editor.agentService.dialogChoiceSelections = plan.initialSelections
        return .suspended("The user decides about: " + plan.questions.map { "\"\($0.subject)\"" }.joined(separator: ", ")
            + ". Nothing was submitted. STOP; the answer arrives as the next user turn.")
    }

    /// Saves the user's answer and says what the agent does with it.
    func applyStoryDecision(_ plan: StoryDecisionPlan, selections: [String: Set<String>], editor: EditorViewModel) throws -> String {
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }), let key = editor.openWorkingCopyKey else {
            throw ToolError(String(localized: "Reopen the project, then answer again."))
        }
        let decisions = try plan.decisions(from: selections)
        let lease = try reservePipelineMutation(label: "Story decision", dataRoot: root, editor: editor)
        defer { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: root, id: lease) }
        guard let context = try? StoryContext.load(dataRoot: root), context.draftReference == plan.draft,
              let access = try? PipelinePlanningWriteAccess(dataRoot: root,
                declaration: mutationPackDeclaration(editor, dataRoot: root), phase: plan.phase) else {
            return "Shot Planning changed after this question, so the answer was not saved. Read the current draft and repeat the call."
        }
        try ProjectWorkingCopy.markDirty(key: key)
        let saved = try StoryEvidenceStore.record(context, adding: decisions, access: access).decisions
        let removed = context.open.filter { StoryContext.decision(for: $0, in: saved)?.answer == .leaveOut }
        return plan.agentContext(for: decisions, removed: removed)
    }

    /// What the user wrote in this project's chats, without anything the host or the agent composed.
    private static func userTexts(_ editor: EditorViewModel) -> [String] {
        let service = editor.agentService
        let stored = service.sessions.filter { $0.id != service.currentSessionId }.flatMap(\.messages)
        return (stored + service.messages).filter { $0.role == .user }.flatMap { message -> [String] in
            if let presentation = message.userPresentation { return [presentation.typedText].compactMap { $0 } }
            guard !message.hidden else { return [] }
            return message.blocks.compactMap { block -> String? in
                guard case .text(let text) = block else { return nil }
                return text
            }
        }
    }

    /// Saves where the draft's subjects occur in the story and names the ones that do not.
    func recordShotPlanningStory(access: PipelinePlanningWriteAccess) throws -> (gaps: [[String: String]], leftOut: [[String: String]]) {
        let context = try StoryContext.load(dataRoot: access.dataRoot)
        let decisions = try StoryEvidenceStore.record(context, access: access).decisions
        func fields(where matches: (StoryEvidenceV1.Decision.Answer?) -> Bool) -> [[String: String]] {
            context.open.filter { matches(StoryContext.decision(for: $0, in: decisions)?.answer) }
                .map { ["shotID": $0.shotID, "obligationID": $0.obligationID, "subject": $0.subject] }
        }
        return (fields { $0 == nil }, fields { $0 == .leaveOut })
    }

    /// The question about the current draft's subjects without a story source, once the agent quoted its passages.
    func askAboutShotPlanningStory(claims: [StoryEvidenceClaim], access: PipelinePlanningWriteAccess, editor: EditorViewModel,
                                   origin: ToolCallOrigin) throws -> ToolResult {
        let context = try StoryContext.load(dataRoot: access.dataRoot)
        let decisions = try StoryEvidenceStore.load(projectID: context.projectID, dataRoot: access.dataRoot)?.decisions ?? []
        let questions = try StoryEvidenceQuestions(context: context, decisions: decisions, userTexts: Self.userTexts(editor)).questions(claims: claims)
        guard !questions.isEmpty else {
            let story = try recordShotPlanningStory(access: access)
            return try jsonResult(["written": false, "story_gaps": story.gaps, "story_left_out": story.leftOut])
        }
        return try presentStoryDecision(.init(context: context, phase: access.phase, questions: questions), editor: editor, origin: origin)
    }
}
