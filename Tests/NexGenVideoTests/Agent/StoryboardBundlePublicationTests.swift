import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Storyboard publication binds actual audio, prepared sketches and archived identity")
struct StoryboardBundlePublicationTests {
    private func fixture(sketches: Bool = false) async throws -> (ProductionPlanningAcceptanceFixture.Context, StoryboardBundleSnapshot) {
        let context = try await ProductionPlanningAcceptanceFixture.makeScript()
        var ready = false
        defer { if !ready { context.document.close() } }
        try await ProductionPlanningAcceptanceFixture.approve("script", in: context)
        let board = try await ProductionPlanningAcceptanceFixture.writeStoryboard(in: context)
        let result = sketches ? try await ProductionPlanningAcceptanceFixture.attachSketches(in: context) : board
        ready = true
        return (context, result)
    }

    private func write(_ proposal: PipelineStoryboardBundleWriter.Proposal,
                       in context: ProductionPlanningAcceptanceFixture.Context,
                       reassignments: [PipelineStoryboardImageReassignment.Prepared] = []) throws -> StoryboardBundleSnapshot {
        let editor = context.editor
        guard let lease = editor.pipelinePhaseRunCoordinator.beginMutation(projectRoot: context.dataRoot, label: "Storyboard") else {
            throw GateBlocked("The test's actual Storyboard writer is busy.")
        }
        defer { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: context.dataRoot, id: lease) }
        let access = try PipelinePlanningWriteAccess(dataRoot: context.dataRoot,
            declaration: .init(packName: editor.declaredPluginName, binding: editor.declaredPluginBinding,
                productionContract: editor.declaredProductionContract), phase: "storyboard")
        return try PipelineStoryboardBundleWriter.write(proposal, origin: .userRevision, access: access,
            nativeReassignments: reassignments)
    }

    private func proposal(_ board: StoryboardBundleSnapshot, audio: StoryboardTimingV1.AudioBinding? = nil,
                          shots: [PipelineStoryboardBundleWriter.ShotProposal]? = nil) -> PipelineStoryboardBundleWriter.Proposal {
        .init(summary: board.storyboard.summary, steps: board.storyboard.steps, bindings: board.causality.bindings,
            timebase: board.timing.timebase, mode: board.timing.mode, rangeStartTicks: board.timing.rangeStartTicks,
            rangeDurationTicks: board.timing.rangeDurationTicks, audio: audio, shots: shots ?? board.timing.shots.map {
                .init(id: $0.id, primaryStepID: $0.primaryStepID, additionalStepIDs: $0.additionalStepIDs,
                    startTicks: $0.startTicks, durationTicks: $0.durationTicks, cameraID: $0.cameraID,
                    framing: $0.framing, moments: $0.moments)
            })
    }

    @Test func missingAudioCannotPublishAndChangedActualAudioInvalidatesSnapshot() async throws {
        let (context, board) = try await fixture()
        defer { context.document.close() }
        let missing = CanonicalArtifactReferenceV1(id: "audio", role: "core.storyboard-audio", path: "audio/missing.wav",
            sha256: String(repeating: "0", count: 64))
        #expect(throws: (any Error).self) {
            try write(proposal(board, audio: .init(source: missing, durationTicks: board.timing.rangeDurationTicks)), in: context)
        }
        #expect(try PlanningWriterIO.storyboard(dataRoot: context.dataRoot, requireVisuals: false).fingerprint == board.fingerprint)
        let root = context.dataRoot
        _ = try ProjectLocalFile.ensureDirectory("audio", dataRoot: root)
        let url = root.appendingPathComponent("audio/storyboard.wav")
        try FullflowAcceptanceFixture.writeTone(to: url, duration: board.timing.timebase.seconds(for: board.timing.rangeDurationTicks))
        let bytes = try Data(contentsOf: url)
        let audio = CanonicalArtifactReferenceV1(id: "audio", role: "core.storyboard-audio", path: "audio/storyboard.wav",
            sha256: FileDigest.sha256(of: bytes))
        let written = try write(proposal(board, audio: .init(source: audio, durationTicks: board.timing.rangeDurationTicks)), in: context)
        #expect(written.references.contains { $0.path == audio.path && $0.sha256 == audio.sha256 })
        #expect(written.timing.header.inputs.contains { $0.path == audio.path && $0.sha256 == audio.sha256 })
        try Data("changed audio".utf8).write(to: url)
        #expect(throws: (any Error).self) { try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false) }
        try bytes.write(to: url)
        #expect(try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false).fingerprint == written.fingerprint)
    }

    @Test func oneRejectionNamesEveryWrongShotAndACorrectionResendsOnlyThose() async throws {
        typealias Fixture = ProductionPlanningAcceptanceFixture
        let (context, board) = try await fixture()
        defer { context.document.close() }
        func shots(first offsets: [Int64]) -> [PipelineStoryboardBundleWriter.ShotProposal] {
            zip(board.timing.shots, offsets).map { shot, offset in
                .init(id: shot.id, primaryStepID: shot.primaryStepID, additionalStepIDs: shot.additionalStepIDs, startTicks: shot.startTicks,
                    durationTicks: shot.durationTicks, cameraID: shot.cameraID, framing: shot.framing,
                    moments: shot.moments.map { .init(id: $0.id, offsetTicks: offset, intent: $0.intent) })
            }
        }
        func write(_ args: [String: Any]) async -> ToolResult { await context.executor.execute(name: "write_storyboard_bundle", args: args) }
        let refused = await write(["origin": "agentRevision", "proposal": try Fixture.object(proposal(board, shots: shots(first: [24, 48])))])
        let text = ToolHarness.textOf(refused)
        #expect(refused.isError && text.contains("the first moment has offsetTicks 0"), "\(text)")
        for part in ["Shot 1", "moment-1", "offsetTicks is 24", "Shot 2", "moment-2", "offsetTicks is 48"] { #expect(text.contains(part), "\(part): \(text)") }
        #expect(try PlanningWriterIO.storyboard(dataRoot: context.dataRoot, requireVisuals: false).fingerprint == board.fingerprint)

        let found = try #require(text.firstMatch(of: #/"rejectionID": "([0-9a-f-]+)"/#))
        let right = try #require(try Fixture.object(shots(first: [0, 0])) as? [[String: Any]])
        func correction(_ positions: [Int], id: String) -> [String: Any] {
            ["origin": "agentRevision", "correction": ["rejectionID": id, "shots": positions.map { ["position": $0, "shot": right[$0 - 1]] as [String: Any] }] as [String: Any]]
        }
        #expect(await write(correction([1, 2], id: "another")).isError)
        // The whole Storyboard is checked again, so a shot left wrong is refused again.
        let half = await write(correction([1], id: String(found.1))), halfText = ToolHarness.textOf(half)
        #expect(half.isError && halfText.contains("Shot 2") && !halfText.contains("Shot 1 "), "\(halfText)")
        let next = try #require(halfText.firstMatch(of: #/"rejectionID": "([0-9a-f-]+)"/#))
        let written = await write(correction([2], id: String(next.1)))
        #expect(!written.isError, "\(ToolHarness.textOf(written))")
        #expect(try PlanningWriterIO.storyboard(dataRoot: context.dataRoot, requireVisuals: false).timing.shots.flatMap(\.moments).map(\.offsetTicks) == [0, 0])
    }

    @Test func theSchemaAndThePhaseInstructionsStateTheOffsetRules() throws {
        func descriptions(_ value: Any) -> [String] {
            if let fields = value as? [String: Any] {
                return ([fields["description"] as? String].compactMap { $0 }) + fields.values.flatMap { descriptions($0) }
            }
            return (value as? [Any])?.flatMap { descriptions($0) } ?? []
        }
        let schema = descriptions(PipelineArtifactWriteContract.storyboardBundleSchema)
        for rule in ["first moment has offsetTicks 0", "strictly increasing and less than durationTicks"] {
            #expect(schema.contains { $0.contains(rule) }, "\(rule)")
        }
        let folder = try #require(AppResourceLocator.url(forResource: "ProductionWorkflow"))
        let guide = try String(contentsOf: folder.appendingPathComponent("storyboard.md"), encoding: .utf8)
        #expect(guide.contains("the first moment has 0") && guide.contains("stay below the durationTicks"))
    }

    @Test func aScriptEventNoStepUsesNeedsOneReasonAndShowsItInTheApproval() async throws {
        typealias Fixture = ProductionPlanningAcceptanceFixture
        let context = try await Fixture.makeScript()
        defer { context.document.close() }
        let root = context.dataRoot
        let first = try PlanningWriterIO.script(dataRoot: root)
        let scenes = first.scenes.map { scene in
            scene.id != "red" ? scene : ScriptV1.Scene(id: scene.id, title: scene.title, adaptation: scene.adaptation,
                events: scene.events + [.init(id: "event-dust", action: "Dust settles behind the circle.", treatmentBeatIDs: ["beat-red"])])
        }
        try await Fixture.run("write_script", args: ["origin": "agentRevision", "summary": first.summary,
            "scenes": try Fixture.object(scenes)], in: context)
        try await Fixture.approve("script", in: context)

        let mode = try YAMLArtifactStore(dataRoot: root).load(ProjectMeta.self, at: PipelineLayout.projectFile).mode
        let steps = scenes.map { scene in
            StoryboardV2.StoryStep(id: "step-\(scene.id)", sceneID: scene.id, eventIDs: [scene.events[0].id], function: .story,
                action: scene.events[0].action)
        }
        let bindings = scenes.map { scene in
            StoryboardCausalityV2.Binding(stepID: "step-\(scene.id)", beatIDs: scene.events[0].treatmentBeatIDs,
                reason: "Shows the same composition.")
        }
        let shots = steps.enumerated().map { index, step in
            PipelineStoryboardBundleWriter.ShotProposal(id: nil, primaryStepID: step.id, additionalStepIDs: [],
                startTicks: Int64(index) * 2_400, durationTicks: 2_400, cameraID: nil,
                framing: .init(scale: "wide", composition: "centered", cameraView: "frontal"),
                moments: [.init(id: "moment-\(index + 1)", offsetTicks: 0, intent: step.action)])
        }
        func arguments(_ unused: [StoryboardUnusedEventsV1.Entry]?, origin: String) throws -> [String: Any] {
            let proposal = PipelineStoryboardBundleWriter.Proposal(summary: first.summary, steps: steps, bindings: bindings,
                timebase: Fixture.timebase, mode: mode, rangeStartTicks: 0, rangeDurationTicks: 4_800, audio: nil, shots: shots,
                continuity: shots.flatMap(\.moments).map { .init(targetID: $0.id, shows: []) }, unusedEvents: unused)
            return ["origin": origin, "proposal": try Fixture.object(proposal)]
        }
        let refused = await context.executor.execute(name: "write_storyboard_bundle", args: try arguments(nil, origin: "agentProposal"))
        #expect(refused.isError)
        #expect(ToolHarness.textOf(refused).contains("No Storyboard step uses these Script events: event-dust."))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(StoryboardTimingV1.currentPath).path))
        let twice = await context.executor.execute(name: "write_storyboard_bundle", args: try arguments(["One reason.", "Another reason."]
            .map { StoryboardUnusedEventsV1.Entry(eventID: "event-dust", reason: $0) }, origin: "agentProposal"))
        #expect(twice.isError && ToolHarness.textOf(twice).contains("names an event twice"))

        try await Fixture.run("write_storyboard_bundle", args: arguments([.init(eventID: "event-dust",
            reason: "The circle already carries the scene.")], origin: "agentProposal"), in: context)
        #expect(try StoryboardUnusedEventsV1.approvalLine(dataRoot: root)
            == "Not shown from the Script: Dust settles behind the circle. (The circle already carries the scene.)")

        let invented = await context.executor.execute(name: "write_storyboard_bundle",
            args: try arguments([.init(eventID: "event-red", reason: "Not needed.")], origin: "agentRevision"))
        #expect(invented.isError && ToolHarness.textOf(invented).contains("unusedEvents names event-red"))
    }

    @Test func preparedSketchIntentOrFramingMismatchRollsBackAllNewReceiptFiles() async throws {
        let (context, initial) = try await fixture(sketches: true)
        defer { context.document.close() }
        var current = initial
        for changeFraming in [false, true] {
            let shot = try #require(current.timing.shots.first), moment = try #require(shot.moments.first)
            let asset = try #require(moment.asset)
            let prepared = try PipelineStoryboardImageReassignment.prepare(originalAsset: asset, targetShotID: shot.id,
                targetMoment: moment, framing: shot.framing, projectID: current.storyboard.header.projectID,
                expectedFingerprint: current.fingerprint, dataRoot: context.dataRoot)
            let valid = PipelineStoryboardBundleWriter.proposal(from: current, replacing: moment.id, in: shot.id, with: prepared.asset)
            let invalidShots = valid.shots.map { value in
                guard value.id == shot.id else { return value }
                let framing = changeFraming ? StoryboardTimingV1.FramingIntent(scale: value.framing.scale + " changed after preparation",
                    composition: value.framing.composition, cameraView: value.framing.cameraView) : value.framing
                return PipelineStoryboardBundleWriter.ShotProposal(id: value.id, primaryStepID: value.primaryStepID,
                    additionalStepIDs: value.additionalStepIDs, startTicks: value.startTicks, durationTicks: value.durationTicks,
                    cameraID: value.cameraID, framing: framing, moments: value.moments.map {
                        guard $0.id == moment.id, !changeFraming else { return $0 }
                        return .init(id: $0.id, offsetTicks: $0.offsetTicks, intent: $0.intent + " changed after preparation", asset: $0.asset)
                    })
            }
            let next = current.storyboard.header.revision + 1
            #expect(throws: (any Error).self) { try write(proposal(current, shots: invalidShots), in: context, reassignments: [prepared]) }
            #expect(try PlanningWriterIO.storyboard(dataRoot: context.dataRoot).fingerprint == current.fingerprint)
            #expect(!FileManager.default.fileExists(atPath: context.dataRoot.appendingPathComponent(StoryboardV2.versionPath(next)).path))
            #expect(prepared.files.allSatisfy { !FileManager.default.fileExists(atPath: context.dataRoot.appendingPathComponent($0.path).path) })
            current = try write(valid, in: context, reassignments: [prepared])
            #expect(current.sketchProblems.isEmpty && current.sketchProofs[prepared.asset.proof.path] != nil)
        }
    }

    @Test func scriptRevisionRebuildsStoryboardUsingArchivedIdentityWithoutApprovingStaleInputs() async throws {
        let (context, initial) = try await fixture()
        defer { context.document.close() }
        let script = try PlanningWriterIO.script(dataRoot: context.dataRoot)
        let home = try #require(context.editor.workingRoot)
        try NativeGateWriter.rewind(projectDir: home, targetPhase: "script", declaredPack: nil,
            declaredProductionContract: .current, executionCoordinator: context.editor.pipelinePhaseRunCoordinator)
        try await ProductionPlanningAcceptanceFixture.run("write_script", args: ["origin": "agentRevision",
            "summary": script.summary + " Reconsidered order.", "scenes": try ProductionPlanningAcceptanceFixture.object(script.scenes)], in: context)
        #expect(throws: (any Error).self) { try PlanningWriterIO.storyboard(dataRoot: context.dataRoot, requireVisuals: false) }
        let prior = try #require(try ProductionPlanningStoreV1.readStoryboardIdentityHistory(dataRoot: context.dataRoot, through: 1))
        #expect(prior == initial.identity)
        try await ProductionPlanningAcceptanceFixture.approve("script", in: context)
        let replacement = try write(proposal(initial), in: context)
        #expect(replacement.storyboard.header.revision == 2 && replacement.timing.shots.map(\.id) == initial.timing.shots.map(\.id))
        let gates = try YAMLArtifactStore(dataRoot: context.dataRoot).load(Gates.self, at: PipelineLayout.gatesFile)
        #expect(gates.get("script").approved && !gates.get("storyboard").approved)
        let archivedScript = context.dataRoot.appendingPathComponent(ScriptV1.versionPath(script.header.revision))
        let bytes = try Data(contentsOf: archivedScript)
        try Data("changed archived Script".utf8).write(to: archivedScript)
        #expect(throws: (any Error).self) {
            try ProductionPlanningStoreV1.readStoryboardIdentityHistory(dataRoot: context.dataRoot, through: 2)
        }
        try bytes.write(to: archivedScript)
        #expect(try ProductionPlanningStoreV1.readStoryboardIdentityHistory(dataRoot: context.dataRoot, through: 2) == replacement.identity)
    }

    @Test func agentPlanningWriterRefreshesTheVisibleProjectState() async throws {
        let (context, _) = try await fixture()
        defer { context.document.close() }
        let script = try PlanningWriterIO.script(dataRoot: context.dataRoot)
        let home = try #require(context.editor.workingRoot)
        try NativeGateWriter.rewind(projectDir: home, targetPhase: "script", declaredPack: nil,
            declaredProductionContract: .current, executionCoordinator: context.editor.pipelinePhaseRunCoordinator)
        await context.editor.refreshEngineState()
        let revision = context.editor.engineStateRevision
        let result = await context.executor.execute(name: "write_script", args: ["origin": "agentRevision",
            "summary": script.summary + " Reconsidered order.", "scenes": try ProductionPlanningAcceptanceFixture.object(script.scenes)])
        try #require(!result.isError && result.turnDisposition == .continueTurn)
        #expect(context.editor.engineStateRevision != revision)
    }

    @Test func staleNativeImageAssignmentCannotOverwriteTheCurrentBundle() async throws {
        let (context, original) = try await fixture(sketches: true)
        defer { context.document.close() }
        let shot = try #require(original.timing.shots.first), moment = try #require(shot.moments.first)
        let asset = try #require(moment.asset)
        let current = try await PipelineStoryboardEditor.apply(.reorder(shotIDs: Array(original.timing.shots.map(\.id).reversed())),
            expectedFingerprint: original.fingerprint, editor: context.editor)
        await #expect(throws: (any Error).self) {
            try await PipelineStoryboardEditor.apply(.assignExistingSketch(shotID: shot.id, momentID: moment.id, asset: asset),
                expectedFingerprint: original.fingerprint, editor: context.editor)
        }
        #expect(try PlanningWriterIO.storyboard(dataRoot: context.dataRoot).fingerprint == current.fingerprint)
    }

    @Test func locationSketchEntryPassesTheStoryboardBundleValidator() async throws {
        let (context, board) = try await fixture()
        defer { context.document.close() }
        let root = context.dataRoot
        let shot = try #require(board.timing.shots.first), moment = try #require(shot.moments.first)
        let binding = PipelineSpatialDerivationWriter.StoryboardBinding(shotID: shot.id, momentID: moment.id,
            intentSHA256: FileDigest.sha256(of: Data(moment.intent.utf8)), framingSHA256: try shot.framing.fingerprint())
        let entry = try PipelineSpatialDerivationWriter.storyboardSketchEntry(derivationID: UUID(),
            derivationData: Data("spatial derivation".utf8), outputFilename: "clay-00000000.png",
            outputSHA256: String(repeating: "a", count: 64), projectID: board.storyboard.header.projectID,
            binding: binding, dataRoot: root)
        #expect(entry.asset.image.path == entry.directory + "/clay-00000000.png")
        let timing = StoryboardTimingV1(header: board.timing.header, timebase: board.timing.timebase, mode: board.timing.mode,
            rangeStartTicks: board.timing.rangeStartTicks, rangeDurationTicks: board.timing.rangeDurationTicks,
            audio: board.timing.audio, shots: board.timing.shots.map { value -> StoryboardTimingV1.PlannedShot in
                .init(id: value.id, primaryStepID: value.primaryStepID, additionalStepIDs: value.additionalStepIDs,
                    startTicks: value.startTicks, durationTicks: value.durationTicks, cameraID: value.cameraID,
                    framing: value.framing, moments: value.moments.map { item -> StoryboardTimingV1.Moment in
                        guard value.id == shot.id, item.id == moment.id else { return item }
                        return .init(id: item.id, offsetTicks: item.offsetTicks, intent: item.intent, asset: entry.asset)
                    })
            })
        try StoryboardBundleValidator.validate(storyboard: board.storyboard, causality: board.causality, timing: timing,
            identity: board.identity, script: try PlanningWriterIO.script(dataRoot: root),
            priorIdentity: try ProductionPlanningStoreV1.readStoryboardIdentityHistory(dataRoot: root,
                through: board.identity.header.revision - 1), requireVisuals: false)
    }
}
