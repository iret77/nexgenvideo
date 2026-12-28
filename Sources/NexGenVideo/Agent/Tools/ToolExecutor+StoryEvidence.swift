import Foundation
import NexGenEngine

extension ToolExecutor {
    /// The one check of agent-written image requests, single or batch, before any price or spending decision.
    /// Returns one record per request; nil outside a production workflow.
    func checkStoryRequests(_ requests: [[String: Any]], editor: EditorViewModel) async throws -> [StoryImageRequestV1?] {
        guard !requests.isEmpty, let workflow = try PipelineProductionPromptCompiler.workflow(editor: editor),
              let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
              let phase = try currentPhaseIfEnforced(tool: .generateImage, editor: editor, dataRoot: root) else {
            return Array(repeating: nil, count: requests.count)
        }
        if phase == "production_design" { return try requests.map { try designRequest(.parse($0)) } }
        guard requests.allSatisfy({ $0["look"] == nil }) else { throw ToolError("look names an image of Production Design. Leave it out in this phase.") }
        guard phase == "bible" else {
            return try requests.map { request in
                try expectedLine(request, phase: phase, editor: editor, dataRoot: root).map { StoryImageRequestV1(expected: StoryContext.collapsed($0)) }
            }
        }
        let inputs = try requests.map { try StoryImageRequestInput.parse($0) }
        let records = try await Task.detached(priority: .userInitiated) {
            let check = try StoryImageRequestCheck.load(workflow: workflow, dataRoot: root)
            return try inputs.map { try check.resolve($0) }
        }.value
        try requireOpen(root, editor: editor)
        return records
    }

    /// A Production Design image names the look it sets, for the user.
    private func designRequest(_ input: StoryImageRequestInput) throws -> StoryImageRequestV1 {
        guard let look = input.look, look.count <= StoryImageRequestInput.maximumLookLength else {
            throw ToolError("look: name the look this image sets in at most \(StoryImageRequestInput.maximumLookLength) characters, for example Night street light.")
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

    /// The Shot Planning obligation a free image fulfils.
    struct ImageObligation: Sendable {
        let value: ShotPlanningDraftV1.Obligation
        let subjects: [LedgerDirectives.ShotRefs]
        let element: StoryElement?
        let projectID: String
        let name: String
        let content: StoryEvidenceV2.Content?

        var contentDirective: String? { content.map { $0.isBlank ? "\(name) is blank" : "On \(name): \($0.text)" } }

        func sha256() throws -> String {
            FileDigest.sha256(of: try PlanningWriterIO.json(value) + Data((content?.text ?? "").utf8))
        }
    }

    func imageObligation(_ args: [String: Any], editor: EditorViewModel) async throws -> ImageObligation? {
        guard args.string("shotId") == "none", let shotID = args.string("referenceShotID"), let id = args.string("obligationID"),
              let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return nil }
        let planned = try await Task.detached(priority: .userInitiated) {
            let context = try StoryContext.load(dataRoot: root), value = try context.obligation(shotID: shotID, id: id)
            let element = context.element(of: value), names = (try? ProductionReferenceNames.bible(dataRoot: root)) ?? .init()
            return ImageObligation(value: value, subjects: try context.ledgerSubjects(of: value, dataRoot: root), element: element,
                projectID: context.draft.header.projectID, name: names.subject(value.subject), content: element.flatMap { context.evidence.content(for: $0) })
        }.value
        try requireOpen(root, editor: editor)
        return planned
    }

    /// What the plan leaves open on an object, the agent decides once, before the first prompt that shows it.
    func compiledObligation(_ args: [String: Any], editor: EditorViewModel) async throws -> ImageObligation? {
        let given = args.string("depicts").map(StoryContext.collapsed).flatMap { $0.isEmpty ? nil : $0 }
        let found = try await imageObligation(args, editor: editor)
        guard let planned = found, let element = planned.element else {
            guard given == nil else {
                throw ToolError("depicts belongs to a planned object. Name its obligation with referenceShotID and obligationID, or leave depicts out.")
            }
            return found
        }
        if let settled = planned.content {
            guard given.map(settled.says) ?? true else {
                throw ToolError("\"\(element.subject)\" shows the same in every image: \"\(settled.text)\". Leave depicts out. "
                    + "Only a change in Shot Planning changes it.")
            }
            return planned
        }
        guard let depicts = given else {
            guard !element.carriesContent else {
                throw ToolError("depicts: say what is on \"\(element.subject)\", or \"\(StoryEvidenceV2.Content.blank)\". It then holds for every image of it.")
            }
            return planned
        }
        guard depicts.count <= StoryContentClaim.maximumLength else {
            throw ToolError("depicts: use at most \(StoryContentClaim.maximumLength) characters.")
        }
        try FinishedPromptGate.requireShownViews(in: depicts, label: "depicts")
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else {
            throw ToolError(String(localized: "Reopen the project, then try again."), kind: .reopenProject)
        }
        // compile_prompt is a durable write, so the executor already holds the pipeline lease here.
        let declaration = try mutationPackDeclaration(editor, dataRoot: root)
        try await Task.detached(priority: .userInitiated) {
            try StoryEvidenceStore.decide(.init(entityID: element.entityID, shows: depicts, source: .agent), for: element,
                projectID: planned.projectID, access: .init(dataRoot: root, declaration: declaration, phase: "bible"))
        }.value
        try requireOpen(root, editor: editor)
        editor.onPipelineChanged?()
        return try await imageObligation(args, editor: editor)
    }

    private func requireOpen(_ dataRoot: URL, editor: EditorViewModel) throws {
        guard editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) == dataRoot else {
            throw ToolError("Another project was opened meanwhile. Nothing was requested.")
        }
    }

    /// The written draft's result, or the one card once only the user's words are missing.
    func shotPlanningResult(_ fields: [String: Any], evidence: StoryEvidenceV2, isComplete: Bool, dataRoot: URL, editor: EditorViewModel,
                            origin: ToolCallOrigin) throws -> ToolResult {
        let gaps = evidence.gaps(.shotPlanning)
        var fields = fields
        fields["story_gaps"] = Self.storyGaps(gaps)
        if isComplete, gaps.allSatisfy({ $0.reason == .waitsForUser }), let plan = StoryDecisionPlan(evidence),
           editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) == dataRoot {
            let dialog = plan.dialog, objects = plan.questions.map { "\"\($0.name)\"" }.joined(separator: ", ")
            do {
                try editor.pipelineAgentHarness.guardAgentDecision(dialog, editor: editor, callerHoldsMutation: true)
                try editor.agentService.presentDialog(dialog, origin: origin)
                guard case .externalMCP = origin else {
                    return .suspended("The draft is written. The user decides what is on: \(objects). STOP; the answer arrives as the next user turn.")
                }
                fields["user_question"] = "The app asks the user now what is on: \(objects). Wait until they have answered there, then request the approval."
            } catch {
                fields["user_question"] = "The app could not ask the user what is on: \(objects). \(error.agentMessage)"
            }
        }
        return try jsonResult(fields)
    }

    static func storyGaps(_ gaps: [StoryEvidenceV2.Gap]) -> [[String: String]] { gaps.map { ["entityID": $0.entityID, "open": $0.detail] } }

    func applyStoryDecision(_ plan: StoryDecisionPlan, selections: [String: Set<String>], customValues: [String: String],
                            editor: EditorViewModel) async throws -> String {
        let last = Self.userChats(editor).compactMap { $0.last?.id }
        let contents = try plan.contents(selections: selections, customValues: customValues, answeredAfter: last)
        for content in contents { try FinishedPromptGate.requireShownView(edited: content.shows) }
        let key = editor.openWorkingCopyKey
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }), key != nil || editor.projectURL == nil else {
            throw ToolError(String(localized: "Reopen the project, then try again."), kind: .reopenProject)
        }
        let declaration = try mutationPackDeclaration(editor, dataRoot: root)
        let lease = try reservePipelineMutation(label: "Story decision", dataRoot: root, editor: editor)
        defer { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: root, id: lease) }
        let open = try await Task.detached(priority: .userInitiated) { () -> [StoryEvidenceV2.Gap]? in
            if let key { try ProjectWorkingCopy.markDirty(key: key) }
            guard let access = try? PipelinePlanningWriteAccess(dataRoot: root, declaration: declaration, phase: "shot_planning"),
                  let context = try? StoryContext.load(dataRoot: root) else { return nil }
            let asked = Set(StoryDecisionPlan(context.evidence)?.questions.map { StoryNameMatcher.normalized($0.entityID) } ?? [])
            guard contents.allSatisfy({ asked.contains($0.key) }) else { return nil }
            _ = try PipelineShotPlanningWriter.write(shots: context.draft.shots, contents: contents, origin: .userRevision, access: access)
            return try StoryContext.load(dataRoot: root).evidence.gaps(.shotPlanning)
        }.value
        try requireOpen(root, editor: editor)
        editor.onPipelineChanged?()
        guard let gaps = open else {
            throw ToolError(String(localized: "Shot Planning changed after this question, so your answer was not saved. Close the question; the AI asks again if it is still open."))
        }
        await editor.refreshEngineState()
        return "The answers are saved in the draft and hold for every image of these objects. Do not write or ask them again. "
            + (gaps.isEmpty ? "Request approval when nothing else is open." : gaps.map(\.detail).joined(separator: " "))
    }

    /// What the user wrote in each of this project's chats, without anything the host or the agent composed.
    static func userChats(_ editor: EditorViewModel) -> [[StoryUserTexts.Message]] {
        let service = editor.agentService
        let stored = service.sessions.filter { $0.id != service.currentSessionId }.map(\.messages)
        return (stored + [service.messages]).map { messages in messages.filter { $0.role == .user }.flatMap { userTexts($0) } }
    }

    private static func userTexts(_ message: AgentMessage) -> [StoryUserTexts.Message] {
        if let presentation = message.userPresentation {
            let answers = (presentation.choiceRecord?.selections ?? []).compactMap { selection in
                selection.userText.map {
                    StoryUserTexts.Message(id: message.id, text: $0, isCardAnswer: StoryDecisionPlan.isAnswer(selection))
                }
            }
            return presentation.typedText.map { [StoryUserTexts.Message(id: message.id, text: $0)] + answers } ?? answers
        }
        guard !message.hidden else { return [] }
        return message.blocks.compactMap { block -> StoryUserTexts.Message? in
            guard case .text(let text) = block else { return nil }
            return .init(id: message.id, text: text)
        }
    }
}
