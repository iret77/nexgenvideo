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
            let planned = try requests.map { try plannedImage($0, phase: phase, editor: editor) }
            let records = try await Task.detached(priority: .userInitiated) {
                try ToolExecutor.plannedRequests(planned, workflow: workflow, dataRoot: root)
            }.value
            try requireOpen(root, editor: editor)
            return records
        }
        let inputs = try requests.map { try StoryImageRequestInput.parse($0) }
        let prompts = requests.map { $0.bool("rawPrompt") == true ? nil : $0.string("prompt") }
        let records = try await Task.detached(priority: .userInitiated) {
            let check = try StoryImageRequestCheck.load(workflow: workflow, dataRoot: root)
            return try zip(inputs, prompts).map { input, prompt in
                let record = try check.resolve(input)
                if let prompt { try check.requireLettering(record, in: prompt) }
                return record
            }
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

    private enum PlannedImage: Sendable {
        case sketch(shotID: String, momentID: String)
        case frame(shotID: String, role: String)
        case described(StoryImageRequestV1)
        /// A frame without a valid compiled prompt, which the generation refuses.
        case uncompiledFrame
    }

    /// A sketch shows what its moment says, a planned frame its start or end state; for any other image the agent says it.
    private func plannedImage(_ request: [String: Any], phase: String, editor: EditorViewModel) throws -> PlannedImage {
        if let sketch = try storyboardSketchRequest(request, phase: phase, editor: editor) {
            return .sketch(shotID: sketch.selection.shotID, momentID: sketch.selection.momentID)
        }
        guard let shotID = request.string("shotId"), shotID != "none" else {
            return .described(try StoryImageRequestV1(expected: StoryContext.collapsed(StoryImageRequestInput.parse(request).expected)))
        }
        guard let token = request.string("compileToken"), let prompt = request.string("prompt"),
              let model = PromptCompiler.rememberedModelID(token: token, text: prompt),
              let role = PromptCompiler.rememberedBinding(token: token, text: prompt, modelId: model)?.frameRole else { return .uncompiledFrame }
        return .frame(shotID: shotID, role: role)
    }

    /// Reads the plan once for all images.
    private nonisolated static func plannedRequests(_ images: [PlannedImage], workflow: HostWorkflowKey, dataRoot: URL) throws -> [StoryImageRequestV1?] {
        var hasSketch = false, hasFrame = false
        for image in images {
            switch image {
            case .sketch: hasSketch = true
            case .frame: hasFrame = true
            case .described, .uncompiledFrame: break
            }
        }
        let board = try hasSketch ? PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false).timing : nil
        let shots = try hasFrame ? ProductionPlanningLineageV2.projection(dataRoot: dataRoot).shots : []
        let plan = hasSketch || hasFrame ? StoryContext.PlannedLettering(board: board, workflow: workflow, dataRoot: dataRoot) : nil
        return images.map { image -> StoryImageRequestV1? in
            switch image {
            case .sketch(let shotID, let momentID):
                let intent = board?.shots.flatMap(\.moments).first { $0.id == momentID }?.intent
                return intent.map { StoryImageRequestV1.planned($0, showing: plan?.lettering(shotID: shotID, momentID: momentID)) }
            case .frame(let shotID, let role):
                return shots.first { $0.id == shotID }.map { shot in
                    StoryImageRequestV1.planned(role == "end" ? shot.endState.summary : shot.startState.summary,
                        showing: plan?.lettering(shotID: shotID, frameRole: role))
                }
            case .described(let request): return request
            case .uncompiledFrame: return nil
            }
        }
    }

    /// The Shot Planning obligation a free image fulfils.
    struct ImageObligation: Sendable {
        let value: ShotPlanningDraftV1.Obligation
        let subjects: [LedgerDirectives.ShotRefs]
        let element: StoryElement?
        let projectID: String
        let name: String
        let content: StoryEvidenceV2.Content?
        /// Planned lettering this view does not show.
        var hiddenLettering: [String] = []

        var contentDirective: String? {
            content.flatMap { $0.directive(name: name, isPlace: element?.kind == .location, hiding: hiddenLettering) }
        }

        var showsLettering: Bool { content?.texts.contains { !hiddenLettering.contains($0.text) } == true }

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
        let lettering = try args["lettering"].map {
            try Self.decodePlanningArgument([StoryContentClaim.Lettering].self, value: $0, field: "lettering")
        }
        let because = args.string("blankBecause").flatMap(StoryEvidenceV2.Content.BlankReason.init(rawValue:))
        let hidden = args["hiddenLettering"] as? [String] ?? []
        let found = try await imageObligation(args, editor: editor)
        guard var planned = found, let element = planned.element else {
            guard given == nil, lettering == nil, because == nil, hidden.isEmpty else {
                throw ToolError("depicts, lettering, blankBecause and hiddenLettering belong to a planned object or location. Name its obligation with referenceShotID "
                    + "and obligationID, or leave them out.")
            }
            return found
        }
        planned.hiddenLettering = hidden
        if let settled = planned.content {
            let isSame = given.map { settled.says($0) || settled.shows.hasPrefix($0 + "; ") } ?? true
            guard isSame, lettering.map({ $0.map { StoryContext.collapsed($0.text) } == settled.texts.map(\.text) }) ?? true, because == nil || settled.isBlank else {
                throw ToolError("\"\(element.subject)\" shows the same in every image: \"\(settled.text)\". Leave depicts, lettering and blankBecause out. "
                    + "Only a change in Shot Planning changes it.")
            }
            try StoryImageRequestCheck.requirePlanned(hidden, in: settled, name: element.subject)
            return planned
        }
        guard given != nil || lettering != nil || because != nil else {
            guard !element.needsLettering else {
                throw ToolError("Shot Planning does not say which lettering belongs to \"\(element.subject)\". Say it now, once for every image: in lettering the exact text and "
                    + "place of each sign, headline or place name people need to recognize it, or in blankBecause and blankReason why it has none.")
            }
            guard !element.carriesContent else {
                throw ToolError("depicts: say what is on \"\(element.subject)\", or \"\(StoryEvidenceV2.Content.blank)\". It then holds for every image of it.")
            }
            return planned
        }
        if let given {
            guard given.count <= StoryContentClaim.maximumLength else {
                throw ToolError("depicts: use at most \(StoryContentClaim.maximumLength) characters.")
            }
            try FinishedPromptGate.requireShownViews(in: given, label: "depicts")
        }
        let claim = StoryContentClaim(entityID: element.entityID, shows: given, lettering: lettering, blankBecause: because,
            blankReason: args.string("blankReason"), userQuote: args.string("userQuote"))
        let chats = Self.userChats(editor), projectID = planned.projectID
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else {
            throw ToolError(String(localized: "Reopen the project, then try again."), kind: .reopenProject)
        }
        // compile_prompt is a durable write, so the executor already holds the pipeline lease here.
        let declaration = try mutationPackDeclaration(editor, dataRoot: root)
        try await Task.detached(priority: .userInitiated) {
            let earlier = try StoryEvidenceStore.load(projectID: projectID, dataRoot: root).contents
            let content = try StoryUserTexts.load(dataRoot: root, chats: chats).content(claim, earlier: earlier, label: "compile_prompt")
            try StoryImageRequestCheck.requirePlanned(hidden, in: content, name: element.subject)
            try StoryEvidenceStore.decide(content, for: element,
                projectID: projectID, access: .init(dataRoot: root, declaration: declaration, phase: "bible"))
        }.value
        try requireOpen(root, editor: editor)
        editor.onPipelineChanged?()
        var decided = try await imageObligation(args, editor: editor)
        decided?.hiddenLettering = hidden
        return decided
    }

    /// Nil when the model's knowledge card lists readable text as a strength.
    func letteringModelNote(_ modelID: String) -> String? {
        guard let index = try? modelIndex(), let listing = index.listing(modelID) else { return nil }
        let tag = ModelKnowledgeTag.textRendering
        if listing.card?.tags.contains(tag) == true { return nil }
        let task = listing.primaryTask ?? .imageConcept, name = ProjectModelRouting.displayName(modelID, index: index)
        let able = index.listings(serving: task).filter { $0.card?.tags.contains(tag) == true && index.isRunnable($0.id) && isModelEnabled($0.id) }
        let finding = listing.card == nil ? "The catalog has no knowledge card for \(name), so nothing says whether it renders readable text."
            : "The knowledge card of \(name) does not list readable text as a strength."
        guard let best = Self.fitOrder(able.map(\.id), task: task, needs: [tag], index: index).first else {
            return finding + " No other model the user can run now lists it either. Tell the user before you order the image."
        }
        return finding + " \(ProjectModelRouting.displayName(best, index: index)) (\(ModelCatalog.deriveLogicalId(best))) does. Tell the user before you order the image and "
            + "propose that model with propose_model; the choice stays with them."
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
            let answers = (presentation.choiceRecord?.selections ?? []).compactMap { selection -> StoryUserTexts.Message? in
                guard StoryDecisionPlan.isAnswer(selection) else { return selection.userText.map { .init(id: message.id, text: $0) } }
                // A chosen option is no wording of the user's, but it marks when they answered.
                return .init(id: message.id, text: selection.userText ?? "", isCardAnswer: true, about: selection.label)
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
