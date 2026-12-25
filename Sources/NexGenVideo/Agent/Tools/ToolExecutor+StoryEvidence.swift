import Foundation
import NexGenEngine

extension ToolExecutor {
    enum StoryRequestOutcome {
        /// One record per request; nil where the request belongs to no approved story fact.
        case ready([StoryImageRequestV1?])
        case asked(ToolResult)
    }

    /// The one check of agent-written image requests, single or batch, before any price or spending decision.
    func checkStoryRequests(_ requests: [[String: Any]], editor: EditorViewModel, origin: ToolCallOrigin) throws -> StoryRequestOutcome {
        let none = StoryRequestOutcome.ready(Array(repeating: nil, count: requests.count))
        guard !requests.isEmpty, let workflow = try PipelineProductionPromptCompiler.workflow(editor: editor), workflow.requiresContinuityLedger,
              let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
              let phase = try currentPhaseIfEnforced(tool: .generateImage, editor: editor, dataRoot: root) else { return none }
        if phase == "production_design" {
            return .ready(try requests.map { StoryImageRequestV1(expected: try StoryImageRequestInput.parse($0).expected) })
        }
        func isPlanned(_ request: [String: Any]) -> Bool { phase == "shotlist" || (request.string("shotId") ?? "none") != "none" }
        let planned = try requests.contains(where: isPlanned) ? plannedRequests(requests.map { isPlanned($0) ? $0 : [:] }, editor: editor, dataRoot: root) : []
        let inputs = try requests.filter { !isPlanned($0) }.map(StoryImageRequestInput.parse)
        guard !inputs.isEmpty else { return .ready(planned) }
        let check = try StoryImageRequestCheck.load(workflow: workflow, dataRoot: root, userTexts: Self.userTexts(editor))
        let outcomes = try inputs.map(check.resolve)
        var questions: [StoryDecisionPlan.Question] = []
        let undecided = outcomes.compactMap(\.open)
        if !undecided.isEmpty { questions = try check.objectQuestions(requested: undecided, claims: inputs.flatMap(\.claims)) }
        for question in outcomes.flatMap(\.questions) where !questions.contains(where: { $0.isSame(as: question) }) { questions.append(question) }
        guard !questions.isEmpty else {
            var records = outcomes.map(\.request)[...]
            return .ready(requests.indices.map { isPlanned(requests[$0]) ? planned[$0] : records.removeFirst() })
        }
        return .asked(try presentStoryDecision(.init(context: check.context, phase: phase, questions: questions), editor: editor, origin: origin))
    }

    /// Sketches and planned frames show what their moment or shot says.
    private func plannedRequests(_ requests: [[String: Any]], editor: EditorViewModel, dataRoot: URL) throws -> [StoryImageRequestV1?] {
        let shots = try PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false).timing.shots
        return try requests.map { request in
            var texts: [String] = []
            if request.string("storyboardCompileReceipt") != nil, let sketch = try storyboardSketchRequest(request, editor: editor) {
                texts = shots.flatMap(\.moments).filter { $0.id == sketch.selection.momentID }.map(\.intent)
            } else if let shotID = request.string("shotId") {
                texts = shots.first { $0.id == shotID }?.moments.map(\.intent) ?? []
            }
            return texts.isEmpty ? nil : StoryImageRequestV1(expected: StoryContext.collapsed(texts.joined(separator: " ")))
        }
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

    /// Saves the user's answer. Leaving something out in References takes the one step back to Shot Planning.
    func applyStoryDecision(_ plan: StoryDecisionPlan, selections: [String: Set<String>], editor: EditorViewModel) throws -> String {
        guard let home = editor.workingRoot, let root = DataRootResolver.dataRoot(of: home), let key = editor.openWorkingCopyKey else {
            throw ToolError(String(localized: "Reopen the project, then answer again."))
        }
        let decisions = try plan.decisions(from: selections)
        let removed: [StoryContext.Open]
        do {
            let lease = try reservePipelineMutation(label: "Story decision", dataRoot: root, editor: editor)
            defer { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: root, id: lease) }
            guard let context = try? StoryContext.load(dataRoot: root), context.draftReference == plan.draft,
                  let access = try? PipelinePlanningWriteAccess(dataRoot: root,
                    declaration: mutationPackDeclaration(editor, dataRoot: root), phase: plan.phase) else {
                return "Shot Planning changed after this question, so the answer was not saved. Read the current draft and repeat the call."
            }
            try ProjectWorkingCopy.markDirty(key: key)
            let saved = try StoryEvidenceStore.record(context, adding: decisions, access: access).decisions
            removed = context.open.filter { StoryContext.decision(for: $0, in: saved)?.answer == .leaveOut }
        }
        let reopens = plan.phase == "bible" && !removed.isEmpty
        if reopens { try reopenShotPlanning(home: home, dataRoot: root, editor: editor) }
        return plan.agentContext(for: decisions, removed: removed, reopened: reopens)
    }

    private func reopenShotPlanning(home: URL, dataRoot: URL, editor: EditorViewModel) throws {
        let phase = "shot_planning"
        let order = try PipelineProductionPromptCompiler.workflow(editor: editor).map { try PhaseContractRuntime.order(workflow: $0) } ?? []
        let gates = try FileDigest.sha256(of: PipelineLayout.url(PipelineLayout.gatesFile, in: dataRoot))
        let decision = editor.agentService.nativeGateDecision(phase: phase,
            action: .rewind(gatesSHA256: gates, phases: Array(order.drop { $0 != phase })))
        try NativeGateWriter.rewind(projectDir: home, targetPhase: phase, declaredPack: editor.declaredPluginName,
            declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract,
            executionCoordinator: editor.pipelinePhaseRunCoordinator)
        if let decision { editor.agentService.recordGateDecision(decision, state: .rewound, note: "Reopened by the user.") }
        editor.phaseSpendApproval.reconcile(editor: editor)
        editor.onPipelineChanged?()
    }

    /// What the user wrote in this project's chats, without anything the host or the agent composed.
    static func userTexts(_ editor: EditorViewModel) -> [String] {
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
        guard access.workflow.requiresContinuityLedger else { return ([], []) }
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
        guard access.workflow.requiresContinuityLedger else { throw ToolError("shots: send every planned shot.") }
        let context = try StoryContext.load(dataRoot: access.dataRoot)
        let check = StoryImageRequestCheck(context: context,
            decisions: try StoryEvidenceStore.load(projectID: context.projectID, dataRoot: access.dataRoot)?.decisions ?? [],
            designPaths: [], skipped: [], userTexts: Self.userTexts(editor))
        let questions = try check.objectQuestions(requested: [], claims: claims)
        guard !questions.isEmpty else {
            let story = try recordShotPlanningStory(access: access)
            return try jsonResult(["written": false, "story_gaps": story.gaps, "story_left_out": story.leftOut])
        }
        return try presentStoryDecision(.init(context: context, phase: access.phase, questions: questions), editor: editor, origin: origin)
    }
}
