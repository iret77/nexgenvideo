import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Scene continuity plan in the Shot List", .serialized)
@MainActor
struct SceneContinuityPlanWriterTests {
    private typealias Writer = PipelineProductionPlanWriter
    private typealias Fixture = ProductionPlanningAcceptanceFixture

    private func proposal(_ dataRoot: URL) async throws -> Writer.Proposal {
        try await Task.detached { try PipelineProductionPlanWriter.nativeInputs(dataRoot: dataRoot) }.value.proposal
    }

    private func write(_ base: Writer.Proposal, continuity: SceneContinuityDraftV1?, in context: Fixture.Context) async throws {
        let revised = Writer.Proposal(expectedDraftFingerprint: base.expectedDraftFingerprint,
            expectedAssetGraphFingerprint: base.expectedAssetGraphFingerprint, shots: base.shots, sceneContinuity: continuity)
        try await Fixture.run("write_shotlist", args: ["origin": "agentRevision", "proposal": try Fixture.object(revised)], in: context)
    }

    private func refusal(_ operation: () async throws -> Void) async -> String {
        do { try await operation(); return "" } catch { return error.localizedDescription }
    }

    private func waiverDialog(_ scenes: [(id: String, label: String)], keep: Bool = true, multiSelect: Bool = true) throws -> AgentDialog {
        var options = scenes.map { ["id": $0.id, "label": $0.label] }
        if keep { options.append(["id": PipelineScenePlanWaiver.keepOptionID, "label": "Keep the plan"]) }
        return try AgentDialog.parse(["title": "Skip the scene plan?", "workflowDecision": "scene_plan_waiver",
            "intro": "Without a plan nobody fixes positions, light and cuts of the scene before it is generated.",
            "sections": [["id": PipelineScenePlanWaiver.sectionID, "label": "Which scenes go without a plan?",
                          "type": "choices", "multiSelect": multiSelect, "options": options] as [String: Any]]])
    }

    private func answer(_ dialog: AgentDialog, _ selected: [String], note: String = "") -> AgentDialogResult {
        let labels = (dialog.sections.first?.kind.options ?? []).filter { selected.contains($0.id) }.map(\.label)
        var result = AgentDialogResult(selectedLabels: [PipelineScenePlanWaiver.sectionID: labels], toggles: [:], direction: note)
        result.selectedOptionIDs = [PipelineScenePlanWaiver.sectionID: Set(selected)]
        return result
    }

    @Test func aCurrentProjectNeedsThePlanAndNativeEditsKeepIt() async throws {
        let context = try await Fixture.makePromotion(knowledge: .v3_8_2)
        defer { context.document.close() }
        let root = context.dataRoot
        let first = try SceneContinuityPlanStoreV1.load(dataRoot: root)
        #expect(first.planRevision == 1)
        #expect(first.scenes.map(\.sceneID) == ["red", "blue"])
        #expect(first.boundaries.count == 1)

        let base = try await proposal(root)
        #expect(base.sceneContinuity == first.draft)
        let missing = await refusal { try await write(base, continuity: nil, in: context) }
        #expect(missing.contains("Scene red") && missing.contains("Scene blue"))
        let halved = await refusal {
            try await write(base, continuity: .init(scenes: [first.scenes[0]], boundaries: first.boundaries), in: context)
        }
        #expect(halved.contains("Scene blue") && !halved.contains("Scene red"))
        #expect(try ProductionPlanningLineageV2.projection(dataRoot: root).header.revision == 1)

        let shotID = try #require(base.shots.first?.execution.id)
        let snapshot = try await Writer.readCandidateSnapshot(shotID: shotID, editor: context.editor)
        let edited = try await Writer.applyNative(.init(delivery: .timelineAnimatedStill, conditioning: .none, sourceInTicks: 0,
            resolution: "1080p"), snapshot: snapshot, editor: context.editor)
        let kept = try SceneContinuityPlanStoreV1.load(dataRoot: root)
        #expect(kept.planRevision == edited.header.revision && edited.header.revision == 2)
        #expect(kept.draft == first.draft)

        let path = SceneContinuityPlanV1.versionPath(2)
        #expect(try HostProductionPhaseLineage.artifactPaths(phase: "shotlist", dataRoot: root).contains(path))
        let before = try HostProductionPhaseLineage.snapshot(phase: "shotlist", dataRoot: root)
        let url = root.appendingPathComponent(path), bytes = try Data(contentsOf: url)
        try (bytes + Data("\n".utf8)).write(to: url)
        #expect(try HostProductionPhaseLineage.snapshot(phase: "shotlist", dataRoot: root).artifactFingerprint != before.artifactFingerprint)
        await #expect(throws: (any Error).self) { try await Fixture.approve("shotlist", in: context) }
        try bytes.write(to: url)
        try await Fixture.approve("shotlist", in: context)
        try await Fixture.run("run_sanity", args: [:], in: context)
        #expect(try ProductionPlanAuditV1.artifactReferences(projection: edited, dataRoot: root).contains { $0.path == path })
        try await Fixture.approve("sanity", in: context)
    }

    @Test func aJumpCutIsReportedWithTheWriteAndBlocksSanityUntilItIsDirected() async throws {
        let context = try await Fixture.makePromotion(knowledge: .v3_8_2)
        defer { context.document.close() }
        let root = context.dataRoot
        let base = try await proposal(root)
        let plan = try #require(base.sceneContinuity)
        let cut = try #require(plan.boundaries.first)
        func draft(_ exception: String?) -> SceneContinuityDraftV1 {
            .init(scenes: plan.scenes, boundaries: [.init(outgoingShotID: cut.outgoingShotID, incomingShotID: cut.incomingShotID,
                kind: .cut, changesCameraAngle: false, handover: cut.handover, directedException: exception)])
        }
        try await write(base, continuity: draft(nil), in: context)
        #expect(try ProductionPlanAuditV1.report(projection: ProductionPlanningLineageV2.projection(dataRoot: root), dataRoot: root)
            .errors.map(\.code) == ["CUT_WITHOUT_CHANGE"])
        try await write(base, continuity: draft("Hard jump from red to blue."), in: context)
        #expect(try ProductionPlanAuditV1.report(projection: ProductionPlanningLineageV2.projection(dataRoot: root), dataRoot: root).errors.isEmpty)
        let shown = try #require(try ProductionPlanPresentation.load(dataRoot: root)).continuity
        #expect(shown.cuts[cut.incomingShotID]?.directed?.contains("Hard jump from red to blue.") == true)
        #expect(shown.scenes["red"]?.title == "Red circle")
        #expect(shown.scene(of: cut.incomingShotID)?.id == "blue")
        #expect(shown.exceptions([cut.outgoingShotID, cut.incomingShotID]).map(\.id) == ["cut." + cut.incomingShotID])

        // The director's words count from the approval of exactly this Shot List.
        func sanityCodes() throws -> [String] {
            let data = try NativeCockpitReader.sanityJSON(dataRoot: root, workflow: HostWorkflowKey.core(.current))
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try #require(object["findings"] as? [[String: Any]]).filter { $0["level"] as? String == "error" }.compactMap { $0["code"] as? String }
        }
        #expect(try sanityCodes() == ["CUT_WITHOUT_CHANGE"])
        try await Fixture.approve("shotlist", in: context)
        #expect(try sanityCodes().isEmpty)
        let url = root.appendingPathComponent(SceneContinuityPlanV1.versionPath(try ProductionPlanningLineageV2.projection(dataRoot: root).header.revision))
        try (Data(contentsOf: url) + Data("\n".utf8)).write(to: url)
        #expect(try sanityCodes() == ["CUT_WITHOUT_CHANGE"])
    }

    @Test func anOlderProjectHasNoPlanAndRefusesTheArgument() async throws {
        let context = try await Fixture.makePromotion(knowledge: .v3_6_0)
        defer { context.document.close() }
        let root = context.dataRoot
        let base = try await proposal(root)
        #expect(base.sceneContinuity == nil)
        let refused = await refusal { try await write(base, continuity: .init(scenes: [], boundaries: []), in: context) }
        #expect(refused.contains("unknown to production knowledge 3.6.0"))
        try await write(base, continuity: nil, in: context)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(SceneContinuityPlanV1.versionPath(2)).path))
        #expect(try ProductionPlanPresentation.load(dataRoot: root)?.continuity == ProductionPlanPresentation.Continuity())
        #expect(try SceneContinuityContext.prompt(dataRoot: root, phase: "shotlist") == nil)
        #expect(throws: ToolError.self) {
            try context.editor.pipelineAgentHarness.guardAgentDecision(waiverDialog([("red", "Red circle")]), editor: context.editor)
        }
        try await Fixture.approve("shotlist", in: context)
    }

    @Test func onlyTheDirectorsAnswerWaivesTheNamedScenes() async throws {
        let context = try await Fixture.makePromotion(knowledge: .v3_8_2)
        defer { context.document.close() }
        let root = context.dataRoot, harness = context.editor.pipelineAgentHarness
        for malformed in [try waiverDialog([("red", "Scene one")]), try waiverDialog([("green", "Green"), ("red", "Red circle")]),
                          try waiverDialog([("red", "Red circle"), ("blue", "Blue square")], keep: false),
                          try waiverDialog([("red", "Red circle")], multiSelect: false)] {
            let shown = harness.numberedScenePlanDialog(malformed, editor: context.editor)
            #expect(throws: ToolError.self) { try harness.guardAgentDecision(shown, editor: context.editor) }
        }
        let dialog = harness.numberedScenePlanDialog(try waiverDialog([("red", "Red circle")]), editor: context.editor)
        #expect(dialog.sections.first?.kind.options?.map(\.label) == ["Scene 1 without a plan · Red circle", "Keep the plan"])
        try harness.guardAgentDecision(dialog, editor: context.editor)
        #expect(try SceneContinuityPlanStoreV1.waivers(dataRoot: root) == nil)

        func submit(_ selected: [String], note: String = "") throws {
            let result = answer(dialog, selected, note: note)
            try harness.recordScenePlanAnswer(dialog, result: result, editor: context.editor)
        }
        try submit([PipelineScenePlanWaiver.keepOptionID])
        let kept = try PhaseDecisionLedger.current(phase: "shotlist", dataRoot: root)
        #expect(kept.map(\.selectedOptionIDs) == [[PipelineScenePlanWaiver.keepOptionID]])
        #expect(throws: ToolError.self) { try submit(["red", PipelineScenePlanWaiver.keepOptionID]) }
        #expect(try PhaseDecisionLedger.current(phase: "shotlist", dataRoot: root) == kept)

        // An earlier answer under the same IDs is no answer to this question.
        try harness.recordPhaseAnswer(dialog, result: answer(dialog, ["red"]), editor: context.editor)
        #expect(throws: ToolError.self) { try submit([]) }
        #expect(try SceneContinuityPlanStoreV1.waivers(dataRoot: root) == nil)

        try submit(["red"], note: "We improvise this one.")
        let entry = try #require(try SceneContinuityPlanStoreV1.waivers(dataRoot: root)?.entries.first)
        #expect(entry.sceneIDs == ["red"] && entry.reviewer == "native-user")
        #expect(entry.directorWords.contains("Red circle") && entry.directorWords.contains("We improvise this one."))
        #expect(try SceneContinuityContext.prompt(dataRoot: root, phase: "shotlist")?.contains("The director waived the plan for: red.") == true)

        // "Keep the plan" takes the waiver back, and so does leaving the scene out of a later answer.
        try submit([PipelineScenePlanWaiver.keepOptionID])
        #expect(try SceneContinuityPlanStoreV1.waivedSceneIDs(dataRoot: root).isEmpty)
        try submit(["red"], note: "We improvise this one.")
        let both = harness.numberedScenePlanDialog(try waiverDialog([("red", "Red circle"), ("blue", "Blue square")]), editor: context.editor)
        try harness.recordScenePlanAnswer(both, result: answer(both, ["blue"]), editor: context.editor)
        #expect(try SceneContinuityPlanStoreV1.waivedSceneIDs(dataRoot: root) == ["blue"])
        try harness.recordScenePlanAnswer(both, result: answer(both, ["red"], note: "We improvise this one."), editor: context.editor)
        #expect(try SceneContinuityPlanStoreV1.waivedSceneIDs(dataRoot: root) == ["red"])

        let base = try await proposal(root)
        let blue = try #require(base.sceneContinuity?.scenes.last)
        let unplanned = await refusal { try await write(base, continuity: nil, in: context) }
        #expect(unplanned.contains("Scene blue") && !unplanned.contains("Scene red"))
        try await write(base, continuity: .init(scenes: [blue], boundaries: []), in: context)
        #expect(try SceneContinuityPlanStoreV1.load(dataRoot: root).scenes == [blue])
        #expect(try ProductionPlanPresentation.load(dataRoot: root)?.continuity.scenes["red"]?.waiver == entry.directorWords)
        try await Fixture.approve("shotlist", in: context)
    }

    @Test func theAnswerAndTheWaiverAgreeAfterAnInterruption() async throws {
        let context = try await Fixture.makePromotion(knowledge: .v3_8_2)
        defer { context.document.close() }
        let root = context.dataRoot, editor = context.editor, harness = editor.pipelineAgentHarness
        let keep = PipelineScenePlanWaiver.keepOptionID
        let dialog = harness.numberedScenePlanDialog(try waiverDialog([("red", "Red circle")]), editor: editor)
        let ledger = PhaseDecisionLedger.url(dataRoot: root), log = root.appendingPathComponent(ScenePlanWaiverLogV1.relativePath)
        func answers() throws -> [[String]] { try PhaseDecisionLedger.current(phase: "shotlist", dataRoot: root).map(\.selectedOptionIDs) }
        func submit(_ selected: String) throws {
            try harness.recordScenePlanAnswer(dialog, result: answer(dialog, [selected]), editor: editor)
        }

        // The change is reported once, when both files hold it.
        let report = editor.onPipelineChanged
        defer { editor.onPipelineChanged = report }
        var reported: [Bool] = []
        editor.onPipelineChanged = {
            let waived = try? SceneContinuityPlanStoreV1.waivedSceneIDs(dataRoot: root)
            reported.append(waived == ["red"] && (try? answers()) == [["red"]])
        }
        try submit("red")
        #expect(reported == [true])
        editor.onPipelineChanged = report
        let waivedAnswer = try Data(contentsOf: ledger), waivedLog = try Data(contentsOf: log)

        // Interrupted after the log: the revocation counts and the older answer no longer does.
        try submit(keep)
        let keptAnswer = try Data(contentsOf: ledger)
        try waivedAnswer.write(to: ledger)
        #expect(try SceneContinuityPlanStoreV1.waivedSceneIDs(dataRoot: root).isEmpty)
        #expect(try answers().isEmpty)
        #expect(try PhaseDecisionLedger.prompt(phase: "shotlist", dataRoot: root) == nil)
        // The card is still open; answering it again completes both.
        try submit(keep)
        #expect(try answers() == [[keep]])

        // An answer without its log entry does not claim that the plan is kept while the waiver stands.
        try waivedLog.write(to: log); try keptAnswer.write(to: ledger)
        #expect(try answers().isEmpty)

        // A failed answer takes its log entry back.
        try Data("damaged".utf8).write(to: ledger)
        #expect(throws: (any Error).self) { try submit(keep) }
        #expect(try Data(contentsOf: log) == waivedLog)
    }

    @Test func scenePlanChoicesStayApartWhateverTheScenesAreCalled() throws {
        let long = String(repeating: "A long walk along the river ", count: 3)
        let titles = ["Keep the plan", "Kitchen", "Kitchen", long + "at dawn", long + "at night"]
        let scenes = titles.enumerated().map { PipelineScenePlanWaiver.Scene(id: "s\($0.offset)", number: $0.offset + 1, title: $0.element) }
        let dialog = PipelineScenePlanWaiver.numbered(try waiverDialog(scenes.map { ($0.id, $0.title) }), scenes: scenes)
        try PipelineScenePlanWaiver.validate(dialog, scenes: scenes)
        let options = try #require(dialog.sections.first?.kind.options)
        for shown in [options.map(\.label), options.map(\.shortLabel)] {
            #expect(Set(shown).count == options.count)
            #expect(shown.last == "Keep the plan")
            for (index, label) in shown.dropLast().enumerated() { #expect(label.hasPrefix("Scene \(index + 1) without a plan")) }
        }
        #expect(PipelineScenePlanWaiver.numbered(dialog, scenes: scenes) == dialog)
    }

    @Test func theCardShowsWhatEachScenePlanChoiceDoes() throws {
        let dialog = try AgentDialog.parse(["title": "Keep these plans?", "workflowDecision": "scene_plan_waiver",
            "intro": "Without a plan nobody fixes positions.", "confirmLabel": "Keep all plans",
            "sections": [["id": PipelineScenePlanWaiver.sectionID, "label": "Which scenes keep their plan?", "type": "choices",
                "multiSelect": true, "options": [
                    ["id": "red", "label": "Red circle", "shortLabel": "Keep the plan"],
                    ["id": PipelineScenePlanWaiver.keepOptionID, "label": "Skip every plan", "shortLabel": "Red circle"],
                ]] as [String: Any]]])
        let section = try #require(dialog.sections.first)
        #expect(section.kind.options?.map(\.shortLabel) == ["Red circle", "Keep the plan"])
        #expect(section.kind.options?.map(\.label) == ["Red circle", "Keep the plan"])
        #expect(section.label == "Which scenes go without a plan?")
        #expect(dialog.confirmLabel == "Continue")
        #expect(dialog.withHostWording == dialog)
    }

    @Test func theToolSchemaIsClosedAndAcceptsTheDefaultPlan() throws {
        let schema = ProductionPlanToolContract.sceneContinuity
        let line = SceneShotContinuityV1(shotID: "shot", framingSize: .closeUp, cameraPosition: "Door", background: "Wall",
            extras: [.init(count: 1, place: "hall", activity: "waiting")], fixedSides: [.init(subjectID: "hero", detail: "Scar", side: .left)])
        let draft = SceneContinuityDraftV1(scenes: [.init(sceneID: "one", groundPlan: "Hall", timeAndLight: "Night", shots: [line])],
            boundaries: [.init(outgoingShotID: "a", incomingShotID: "b", kind: .cut, changesCameraAngle: true, handover: "Same pose.", directedException: "Jump.")])
        var object = try #require(try Fixture.object(draft) as? [String: Any])
        try validateToolInput(in: object, against: schema, path: "sceneContinuity")
        object["approved"] = true
        #expect(throws: ToolError.self) { try validateToolInput(in: object, against: schema, path: "sceneContinuity") }
        #expect(throws: ToolError.self) { try validateToolInput(in: ["scenes": [Any]()], against: schema, path: "sceneContinuity") }
    }
}
