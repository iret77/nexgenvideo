import AVFoundation
import CryptoKit
import Foundation
import Testing
@testable import NexGenVideo
import NexGenEngine
@testable import MusicvideoPlugin

/// M7: the production-pipeline (engine) tools driven through ToolExecutor against a temp scaffolded
/// project. Each tool is passed an explicit `project_dir` (the harness editor has no open project),
/// exercising the same native NexGenEngine paths the `nexgen` MCP will call. Return shapes are
/// asserted against the Python `mcp_server` contract (and, for state, the committed golden's keys).
@MainActor
@Suite("Workflow (engine) tools")
struct WorkflowToolsTests {

    /// A throwaway core production; returns (harness, dataRoot, cleanup-root).
    private func scaffold(
        enforceHardGates: Bool = false,
        providerActivation: @escaping () -> ProviderActivation = {
            ProviderActivation.current()
        },
        productionRouteCandidates: @escaping ProductionRouteCandidateProvider = {
            ModelCatalog.shared.productionRouteCandidates(activation: $0)
        },
        catalogReadiness: @escaping ToolExecutor.CatalogReadiness = {
            await CatalogDiscovery.ensureCurrent()
        },
        modelAvailability: ModelAvailabilityGate = .shared,
        isModelEnabled: @escaping @MainActor (String) -> Bool = {
            !ModelPreferences.shared.disabledIds.contains($0)
        }
    ) throws -> (ToolHarness, URL, URL) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("wf-tools-\(UUID().uuidString)", isDirectory: true)
        let home = tmp.appendingPathComponent("proj", isDirectory: true)
        let dataRoot = try CurrentProductionProjectFixture.create(at: home, name: "demo")
        return (
            ToolHarness(
                enforceHardGates: enforceHardGates,
                providerActivation: providerActivation,
                productionRouteCandidates: productionRouteCandidates,
                catalogReadiness: catalogReadiness,
                modelAvailability: modelAvailability,
                isModelEnabled: isModelEnabled
            ),
            dataRoot,
            tmp
        )
    }

    private func falRoutingDependencies() -> (
        activation: ProviderActivation,
        candidates: ProductionRouteCandidateProvider
    ) {
        let catalog = ModelCatalog()
        catalog.load(entries: ModelCatalog.launchEntries)
        let activation = ProviderActivation(active: [
            ProviderActivation.Key(provider: .fal, transport: .api),
        ])
        return (
            activation,
            { catalog.productionRouteCandidates(activation: $0) }
        )
    }

    private func declineIntakeStep(
        _ id: String,
        pack: String = "musicvideo",
        dataRoot: URL
    ) throws {
        let loaded = try #require(PackCatalog.pack(named: pack))
        let manifest = try #require(HardStepManifest.load(pack: loaded))
        let step = try #require(manifest.allSteps.first { $0.id == id })
        try IntakeLedger.recordDecline(step, dataRoot: dataRoot)
    }

    /// Mark the given data root's project package (parent of `pipeline`) active with `pack` by writing
    /// its `ngv.json` — the same file `ProjectPluginSettings` reads. Proves the pack resolves from the
    /// project HOME, not the data root.
    @discardableResult
    private func activatePack(
        _ pack: String,
        dataRoot: URL
    ) throws -> ProjectPackBinding {
        try #require(pack == "musicvideo")
        let home = FrameInventory.projectHome(of: dataRoot)
        try ProjectPluginSettings.setProductionContract(nil, projectURL: home)
        return try CurrentMusicvideoFixture.activate(at: home)
    }

    private func recordLineage(_ phase: String, dataRoot: URL) throws {
        try CurrentMusicvideoFixture.load()
        let registry = PackCatalog.registry(activePack: "musicvideo")
        let provider = try #require(registry.phaseLineageProviders[phase])
        try PipelineLineageStore.record(
            phase: phase,
            snapshot: try provider(dataRoot),
            dataRoot: dataRoot
        )
    }

    private func recordAnalysisLineage(dataRoot: URL) throws {
        try recordLineage("analysis", dataRoot: dataRoot)
    }

    private func addGeneratedImage(
        _ id: String,
        at url: URL,
        to harness: ToolHarness
    ) throws {
        try Data(id.utf8).write(to: url)
        let input = GenerationInput(
            prompt: "Compiled provider prompt for \(id).",
            model: "image-model",
            duration: 0,
            aspectRatio: "1:1"
        )
        harness.editor.mediaAssets.append(
            MediaAsset(
                id: id,
                url: url,
                type: .image,
                name: id,
                generationInput: input
            )
        )
    }

    private func writeMeasuredAnalysis(dataRoot: URL, readableTrack: Bool = false) throws -> URL {
        try CurrentMusicvideoFixture.seedAnalysis(dataRoot: dataRoot, readableTrack: readableTrack)
    }

    private func writeUnresolvedAnalysis(dataRoot: URL) throws -> URL {
        let url = try writeMeasuredAnalysis(dataRoot: dataRoot)
        var object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        object["sections"] = [[
            "index": 0,
            "start": 0.0,
            "end": 12.0,
            "cluster": 0,
            "source": "unresolved_structure",
        ]]
        object["structure_candidates"] = [[
            "source": "librosa",
            "sections": [["index": 0, "start": 0.0, "end": 12.0, "cluster": 0]],
        ]]
        object["structure_resolution"] = [
            "version": "adaptive-structure/v5",
            "status": "needs_review",
            "method": "unresolved",
            "detector_sources": ["librosa"],
            "minimum_section_bars": 0,
            "candidate_boundary_count": 0,
            "consensus_boundary_count": 0,
            "alignment_marker_count": 0,
            "resolved_alignment_marker_count": 0,
            "accepted_boundary_count": 0,
            "discarded_boundary_count": 0,
            "boundary_evidence": [],
            "detail": "No complete system hierarchy is available.",
        ]
        object["alignment"] = []
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        try recordAnalysisLineage(dataRoot: dataRoot)
        return url
    }

    private func validBriefArgs(dataRoot: URL) -> [String: Any] {
        [
            "project_dir": dataRoot.path,
            "mission": "single_release",
            "target_platform": "YouTube",
            "aspect_ratio": "16:9",
            "project_mode": "section",
            "concept_type": "narrative",
            "visual_medium": "live_action_realistic",
            "figures": "artist_only",
            "lyrics_integration": "literal",
        ]
    }

    // MARK: - get_project_state

    @Test("a plain editing project sends production tools to Start Production, not to a reopen")
    func plainProjectHasNoProduction() async throws {
        let h = ToolHarness()
        let package = FileManager.default.temporaryDirectory.appendingPathComponent("plain-\(UUID().uuidString).ngv", isDirectory: true)
        try Fixtures.prepareProjectPackage(at: package)
        h.editor.projectURL = package
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: package)
        }
        let result = await h.runRaw("get_project_state")
        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("Start Production in the app first"), "\(ToolHarness.textOf(result))")
    }

    @Test("get_project_state of a new production carries the state.json golden keys")
    func newProductionState() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let state = try await h.runOK("get_project_state", args: ["project_dir": dataRoot.path]) as? [String: Any]
        // The committed golden's top-level keys (Tests/NexGenEngineTests/Goldens/basic-project/state.json).
        for key in ["project", "mode", "budget_eur", "budget_spent_eur", "budget_remaining_eur", "phases", "next_phase"] {
            #expect(state?[key] != nil, "state missing key \(key)")
        }
        #expect(state?["project"] as? String == "demo")
        #expect(state?["next_phase"] as? String == "project_init")
        let phases = try #require(state?["phases"] as? [[String: Any]])
        #expect(phases.first?["phase"] as? String == "project_init")
        #expect(phases.first?["state"] as? String == "pending")
    }

    // MARK: - list_phases / get_ui_contract

    @Test("without an open project list_phases and get_ui_contract describe the current production phases")
    func phasesWithoutProject() async throws {
        let h = ToolHarness()
        let phases = try #require(try await h.runOK("list_phases") as? [String])
        #expect(phases == ["project_init", "brief", "production_design", "treatment", "script", "storyboard",
            "shot_planning", "bible", "shotlist", "sanity", "frames", "render_review", "render"])
        let contract = try #require(try await h.runOK("get_ui_contract") as? [String: Any])
        #expect(contract["surfaces"] as? [String] == ["choice", "prose", "review"])
        let surfaces = try #require(contract["phases"] as? [String: [String: Any]])
        #expect(Set(surfaces.keys) == Set(phases))
        #expect(surfaces["brief"]?["surface"] as? String == "prose")
        #expect(surfaces["shot_planning"]?["surface"] as? String == "review")
    }

    @Test("list_phases folds in the active pack's phases at their declared placement")
    func listPhasesWithPack() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        try activatePack("musicvideo", dataRoot: dataRoot)

        let phases = try await h.runOK("list_phases", args: ["project_dir": dataRoot.path]) as? [String]
        #expect(phases?.first == "project_init")
        #expect(phases?.contains("analysis") == true)  // the pack gate is present…
        // musicvideo declares `analysis` right after project_init (it gates before brief).
        #expect(phases?[1] == "analysis")
        #expect(phases?.dropFirst(2).first == "brief")  // analysis precedes brief
        #expect(phases == CurrentMusicvideoFixture.phases)
    }

    @Test("get_project_state places the active pack's analysis gate before brief")
    func stateWithPack() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        try activatePack("musicvideo", dataRoot: dataRoot)

        let state = try await h.runOK("get_project_state", args: ["project_dir": dataRoot.path]) as? [String: Any]
        let phases = try #require(state?["phases"] as? [[String: Any]])
        let names = phases.compactMap { $0["phase"] as? String }
        #expect(names.contains("analysis"))
        // analysis is inserted right after project_init, ahead of brief — not appended at the end.
        let analysisIdx = try #require(names.firstIndex(of: "analysis"))
        let briefIdx = try #require(names.firstIndex(of: "brief"))
        #expect(names[analysisIdx - 1] == "project_init")
        #expect(analysisIdx < briefIdx)
    }

    // MARK: - approve_gate / set_gate_state / rewind round-trip

    @Test("approve_gate, set_gate_state, and rewind round-trip through gates.yaml")
    func gateRoundTrip() async throws {
        let (h, savedRoot, cleanup) = try scaffold()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let dataRoot = try h.openProject(dataRoot: savedRoot)
        let dir = dataRoot.path

        // approve_gate surfaces a user confirmation; runGate stands in for the user tapping Approve.
        let approved = try await h.runGateOK("approve_gate", args: ["project_dir": dir, "phase": "project_init", "notes": "ok"]) as? [String: Any]
        #expect(approved?["approved"] as? Bool == true)
        #expect(approved?["phase"] as? String == "project_init")
        #expect(approved?["notes"] as? String == "ok")

        let gatesURL = dataRoot.appendingPathComponent(PipelineLayout.gatesFile)
        let before = try Data(contentsOf: gatesURL)
        let refused = await h.runRaw("set_gate_state", args: ["project_dir": dir, "phase": "project_init", "state": "needs_revision", "notes": "redo"])
        #expect(refused.isError)
        #expect(try Data(contentsOf: gatesURL) == before)
        for reason in ["Missing location_view_request.", "Show wide.dawn."] {
            let invalid = await h.runRaw("rewind", args: ["project_dir": dir, "target_phase": "project_init",
                "change": "Focus on the singer.", "reason": reason])
            #expect(invalid.isError && invalid.turnDisposition == .continueTurn)
            #expect(ToolHarness.textOf(invalid).contains("Rewrite rewind.reason"))
            #expect(h.editor.agentService.pendingGateApproval == nil)
        }
        let pending = await h.runRaw("rewind", args: ["project_dir": dir, "target_phase": "project_init",
            "change": "Focus on the singer.", "reason": "Her return needs a clearer setup."])
        #expect(!pending.isError)
        #expect(pending.turnDisposition == .suspendTurn)
        #expect(try Data(contentsOf: gatesURL) == before)
        #expect(h.editor.agentService.pendingGateApproval?.isRewind == true)
        _ = await h.editor.agentService.resolveGate(.approved, approvalID: h.editor.agentService.pendingGateApproval?.id ?? "missing")
        let revised = try await h.runOK("set_gate_state", args: ["project_dir": dir, "phase": "project_init", "state": "needs_revision", "notes": "redo"]) as? [String: Any]
        #expect(revised?["approved"] as? Bool == false)

        // Approved through treatment, a rewind to brief resets brief and everything after it.
        _ = try await h.runGateOK("approve_gate", args: ["project_dir": dir, "phase": "project_init"])
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        for phase in ["brief", "production_design", "treatment"] { GatesOperations.approve(&gates, phase: phase) }
        try store.save(gates, to: PipelineLayout.gatesFile)
        var rewindMarkedProjectChanged = false
        h.editor.onPipelineChanged = {
            rewindMarkedProjectChanged = true
        }
        let rewound = try await h.runGateOK("rewind", args: ["project_dir": dir, "target_phase": "brief", "change": "Focus on the singer.", "reason": "Revise the creative brief"]) as? [String: Any]
        #expect(rewound?["target"] as? String == "brief")
        #expect(rewindMarkedProjectChanged)
        let reset = try #require(rewound?["reset_phases"] as? [String])
        #expect(reset.first == "brief")
        #expect(reset.contains("treatment"))
        #expect(reset.last == "render")
        #expect(try store.load(Gates.self, at: PipelineLayout.gatesFile).get("project_init").approved)
    }

    @Test("an approved or future phase is refused on every approval path")
    func approvalRequiresCurrentPhase() async throws {
        let (h, savedRoot, cleanup) = try scaffold()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let dataRoot = try h.openProject(dataRoot: savedRoot)
        let dir = dataRoot.path
        let home = FrameInventory.projectHome(of: dataRoot)
        let gatesURL = dataRoot.appendingPathComponent(PipelineLayout.gatesFile)
        let pending = await h.runRaw("approve_gate", args: ["project_dir": dir, "phase": "project_init"])
        #expect(!pending.isError)
        let approval = try #require(h.editor.agentService.pendingGateApproval)
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        GatesOperations.approve(&gates, phase: "project_init", notes: "Approved before the click")
        try store.save(gates, to: PipelineLayout.gatesFile)
        let approved = try Data(contentsOf: gatesURL)
        let commit = try #require(await h.editor.agentService.resolveGate(.approved, approvalID: approval.id))
        #expect(commit.isError)
        #expect(ToolHarness.textOf(commit).contains("\"brief\" is the current phase"))
        #expect(try Data(contentsOf: gatesURL) == approved)

        for phase in ["project_init", "production_design"] {
            let request = await h.runRaw("approve_gate", args: ["project_dir": dir, "phase": phase])
            #expect(request.isError)
            #expect(ToolHarness.textOf(request).contains("\"brief\" is the current phase"))
            #expect(h.editor.agentService.pendingGateApproval == nil)
            let state = await h.runRaw("set_gate_state", args: [
                "project_dir": dir, "phase": phase, "state": "approved_with_notes", "notes": "again",
            ])
            #expect(state.isError)
            #expect(h.editor.agentService.pendingGateApproval == nil)
            let readiness = await NativeGateWriter.controlReadiness(
                projectDir: home, phase: phase, declaredPack: nil, declaredProductionContract: .current,
                executionCoordinator: h.editor.pipelinePhaseRunCoordinator
            ).approval
            #expect(!readiness.isReady)
            do {
                try await NativeGateWriter.approve(
                    projectDir: home, phase: phase, declaredPack: nil, declaredProductionContract: .current,
                    executionCoordinator: h.editor.pipelinePhaseRunCoordinator
                )
                Issue.record("Native approval accepted the non-current phase \(phase)")
            } catch {
                #expect(error.localizedDescription.contains("\"brief\" is the current phase"))
            }
            #expect(try Data(contentsOf: gatesURL) == approved)
        }
    }

    @Test("approve_gate is hard-blocked for analysis until a real artifact exists")
    func analysisGateHardBlocked() async throws {
        let (h, savedRoot, cleanup) = try scaffold(enforceHardGates: true)
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let binding = try activatePack("musicvideo", dataRoot: savedRoot)
        let dataRoot = try h.openProject(dataRoot: savedRoot)
        try FileManager.default.createDirectory(
            at: dataRoot.appendingPathComponent("audio"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: dataRoot.appendingPathComponent("lyrics"),
            withIntermediateDirectories: true
        )
        try Data("track".utf8).write(
            to: dataRoot.appendingPathComponent("audio/song.wav")
        )
        try Data("lyrics".utf8).write(
            to: dataRoot.appendingPathComponent("lyrics/lyrics.txt")
        )

        // Approve the predecessor first, so the analysis block is attributable to the ARTIFACT hard
        // gate (no measured beats/downbeats), not merely to ordering.
        let ok = try await h.runGateOK("approve_gate", args: ["project_dir": dataRoot.path, "phase": "project_init"]) as? [String: Any]
        #expect(ok?["approved"] as? Bool == true)

        let nativeReadiness = await NativeGateWriter.controlReadiness(
            projectDir: FrameInventory.projectHome(of: dataRoot),
            phase: "analysis",
            declaredPack: "musicvideo",
            declaredBinding: binding,
            declaredProductionContract: nil,
            executionCoordinator: h.editor.pipelinePhaseRunCoordinator
        )
        #expect(!nativeReadiness.approval.isReady)
        #expect(nativeReadiness.approval.blocker?.contains("no analysis artifact") == true)
        #expect(nativeReadiness.artifact == .missing)
        let dock = PhaseDockReadiness(phase: "analysis", mutation: .ready, approval: nativeReadiness.approval,
                                      artifact: nativeReadiness.artifact)
        #expect(!dock.approves)
        let userMessage = dock.message
        #expect(userMessage == "The AI analyses the approved track for the production. It usually needs no paid generation. Paid generation asks for your approval separately.")
        #expect(!userMessage.contains(dataRoot.path))
        #expect(!userMessage.contains("run_phase"))
        do {
            try await NativeGateWriter.approve(
                projectDir: FrameInventory.projectHome(of: dataRoot),
                phase: "analysis",
                declaredPack: "musicvideo",
                declaredBinding: binding,
                declaredProductionContract: nil,
                executionCoordinator: h.editor.pipelinePhaseRunCoordinator
            )
            Issue.record("Native approval ignored its blocked readiness")
        } catch let error as NativeGateWriter.WriteError {
            #expect(error.localizedDescription == nativeReadiness.approval.blocker)
        } catch {
            Issue.record("Native approval exposed an unexpected error type: \(error)")
        }

        // No analysis artifact → approve_gate("analysis") is refused by requireRealAnalysis (points at
        // run_phase). The hard gate is enforced BEFORE the user is ever asked to confirm — the tool
        // errors without surfacing an approval card.
        let blocked = await h.runGate("approve_gate", args: ["project_dir": dataRoot.path, "phase": "analysis"])
        #expect(blocked.isError == true)
        #expect(ToolHarness.textOf(blocked).contains("run_phase"))
        #expect(h.editor.agentService.pendingGateApproval == nil, "a blocked gate must not surface an approval card")

        // set_gate_state to an approved state is refused the same way — no bypass, no card.
        let blocked2 = await h.runGate("set_gate_state", args: [
            "project_dir": dataRoot.path, "phase": "analysis", "state": "approved",
        ])
        #expect(blocked2.isError == true)
        #expect(ToolHarness.textOf(blocked2).contains("run_phase"))

        _ = try writeMeasuredAnalysis(dataRoot: dataRoot)
        _ = try await h.runOK(
            "write_analysis_interpretation",
            args: [
                "project_dir": dataRoot.path,
                "tempo_multiplier": 1.0,
                "section_labels": [
                    [
                        "index": 0,
                        "label": "intro",
                        "confidence": 0.9,
                    ],
                    [
                        "index": 1,
                        "label": "verse",
                        "confidence": 0.9,
                    ],
                ],
                "anomalies": [],
                "overall_character": "Measured pulse with a clear opening and development.",
            ]
        )
        let ready = await NativeGateWriter.controlReadiness(
            projectDir: FrameInventory.projectHome(of: dataRoot),
            phase: "analysis",
            declaredPack: "musicvideo",
            declaredBinding: binding,
            declaredProductionContract: nil,
            executionCoordinator: h.editor.pipelinePhaseRunCoordinator
        ).approval
        #expect(ready.isReady)
        #expect(ready.blocker == nil)
    }

    @Test("the bar tells changed inputs, an unclear track and missing content apart")
    func analysisBlockersNameTheirCause() async throws {
        let (h, dataRoot, cleanup) = try scaffold(enforceHardGates: true)
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let binding = try activatePack("musicvideo", dataRoot: dataRoot)
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        GatesOperations.approve(&gates, phase: "project_init")
        try store.save(gates, to: PipelineLayout.gatesFile)
        _ = try writeMeasuredAnalysis(dataRoot: dataRoot)
        func userMessage() async -> String? {
            await NativeGateWriter.controlReadiness(
                projectDir: FrameInventory.projectHome(of: dataRoot), phase: "analysis", declaredPack: "musicvideo",
                declaredBinding: binding, declaredProductionContract: nil,
                executionCoordinator: h.editor.pipelinePhaseRunCoordinator
            ).approval.userMessage
        }
        let outdated = PipelineReadinessPresentation.outdatedMessage(phase: "analysis")
        #expect(await userMessage() != outdated)

        let provider = try #require(PackCatalog.registry(activePack: "musicvideo").phaseLineageProviders["analysis"])
        let current = try provider(dataRoot)
        try PipelineLineageStore.record(phase: "analysis", snapshot: PhaseLineageSnapshot(
            inputFingerprint: String(repeating: "0", count: 64), artifactFingerprint: current.artifactFingerprint), dataRoot: dataRoot)
        #expect(await userMessage() == outdated)

        try Data("second track".utf8).write(to: dataRoot.appendingPathComponent("audio/second.wav"))
        #expect(await userMessage() == PipelineReadinessPresentation.analysisTrackMessage)
        #expect(PhaseArtifactReadState.read(phase: "analysis", dataRoot: dataRoot) == .unknown)
    }

    @Test("gate mutations are refused while a phase runner is active")
    func gateMutationBlockedDuringPhaseRun() async throws {
        let (h, dataRoot, cleanup) = try scaffold(enforceHardGates: true)
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let binding = try activatePack("musicvideo", dataRoot: dataRoot)
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        GatesOperations.approve(&gates, phase: "project_init")
        try store.save(gates, to: PipelineLayout.gatesFile)
        _ = try writeMeasuredAnalysis(dataRoot: dataRoot)
        _ = try await h.runOK(
            "write_analysis_interpretation",
            args: [
                "project_dir": dataRoot.path,
                "tempo_multiplier": 1.0,
                "section_labels": [
                    [
                        "index": 0,
                        "label": "intro",
                        "confidence": 0.9,
                    ],
                    [
                        "index": 1,
                        "label": "verse",
                        "confidence": 0.9,
                    ],
                ],
                "anomalies": [],
                "overall_character": "Measured pulse with a clear opening and development.",
            ]
        )
        try await h.editor.pipelineAgentHarness.recordPhaseMutation(
            phase: "analysis",
            dataRoot: dataRoot,
            declaredPack: "musicvideo",
            declaredBinding: binding,
            declaredProductionContract: nil
        )
        let latch = PhaseRunnerLatch()
        async let phaseRun = h.editor.pipelinePhaseRunCoordinator.run(
            projectRoot: dataRoot,
            phase: "analysis",
            sourceFilename: "song.wav",
            runner: { _ in latch.block() },
            progressRunner: nil,
            state: h.editor.pipelinePhaseExecution
        )
        await latch.waitUntilEntered()

        let blocked = await h.runGate("approve_gate", args: [
            "project_dir": dataRoot.path,
            "phase": "analysis",
        ])

        #expect(blocked.isError)
        #expect(
            ToolHarness.textOf(blocked)
                .contains("while analysis is running")
        )
        #expect(h.editor.agentService.pendingGateApproval == nil)

        let stateBlocked = await h.runRaw("set_gate_state", args: [
            "project_dir": dataRoot.path,
            "phase": "analysis",
            "state": "needs_revision",
        ])
        #expect(stateBlocked.isError)
        #expect(
            ToolHarness.textOf(stateBlocked)
                .contains("while analysis is running")
        )

        let rewindBlocked = await h.runRaw("rewind", args: [
            "project_dir": dataRoot.path,
            "target_phase": "project_init",
            "change": "Use a wider frame.",
            "reason": "The scene needs more space.",
        ])
        #expect(rewindBlocked.isError)
        #expect(
            ToolHarness.textOf(rewindBlocked)
                .contains("while analysis is running")
        )

        let nativeReadiness = await NativeGateWriter.controlReadiness(
            projectDir: FrameInventory.projectHome(of: dataRoot),
            phase: "analysis",
            declaredPack: "musicvideo",
            declaredBinding: binding,
            declaredProductionContract: nil,
            executionCoordinator: h.editor.pipelinePhaseRunCoordinator
        ).approval
        #expect(!nativeReadiness.isReady)
        #expect(nativeReadiness.blocker?.contains("while analysis is running") == true)

        let writerBlocked = await h.runRaw("attach_song", args: [
            "project_dir": dataRoot.path,
            "path": cleanup.appendingPathComponent("replacement.wav").path,
        ])
        #expect(writerBlocked.isError)
        #expect(
            ToolHarness.textOf(writerBlocked)
                .contains("while analysis is running")
        )

        do {
            try NativeGateWriter.rewind(
                projectDir: FrameInventory.projectHome(of: dataRoot),
                targetPhase: "project_init",
                declaredPack: nil,
                declaredProductionContract: nil,
                executionCoordinator: h.editor.pipelinePhaseRunCoordinator
            )
            Issue.record("The native gate writer rewound an active phase")
        } catch {
            #expect(
                error.localizedDescription
                    .contains("while analysis is running")
            )
        }
        latch.allowCompletion()
        #expect(await phaseRun == .completed)
        let settledReadiness = await NativeGateWriter.controlReadiness(
            projectDir: FrameInventory.projectHome(of: dataRoot),
            phase: "analysis",
            declaredPack: "musicvideo",
            declaredBinding: binding,
            declaredProductionContract: nil,
            executionCoordinator: h.editor.pipelinePhaseRunCoordinator
        )
        #expect(settledReadiness.mutations.isReady)
        #expect(settledReadiness.approval.isReady)
    }

    @Test("completed pipeline keeps rewind controls available without an approval target")
    func completedPipelineKeepsRewindAvailable() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        for phase in ProductionWorkflowV2.corePhases {
            GatesOperations.approve(&gates, phase: phase)
        }
        try store.save(gates, to: PipelineLayout.gatesFile)

        let readiness = await NativeGateWriter.controlReadiness(
            projectDir: FrameInventory.projectHome(of: dataRoot),
            phase: nil,
            declaredPack: nil,
            declaredProductionContract: .current,
            executionCoordinator: h.editor.pipelinePhaseRunCoordinator
        )

        #expect(readiness.mutations.isReady)
        #expect(!readiness.approval.isReady)
        #expect(readiness.approval.blocker?.contains("already approved") == true)
    }

    @Test("A native edit holding the project lock reports busy phase controls, not a failure")
    func nativeEditLockIsBusyNotFailed() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let coordinator = h.editor.pipelinePhaseRunCoordinator, home = FrameInventory.projectHome(of: dataRoot)
        let id = try #require(coordinator.beginMutation(projectRoot: dataRoot, label: "Edit Shot Planning"))
        let busy = await NativeGateWriter.controlReadiness(projectDir: home, phase: nil, declaredPack: nil, declaredProductionContract: .current,
            executionCoordinator: coordinator)
        #expect(busy.activeOperation == "Edit Shot Planning")
        #expect(PhaseControlReadiness(busy) == .busy("Edit Shot Planning"))
        coordinator.endMutation(projectRoot: dataRoot, id: id)
        let settled = await NativeGateWriter.controlReadiness(projectDir: home, phase: nil, declaredPack: nil, declaredProductionContract: .current,
            executionCoordinator: coordinator)
        #expect(PhaseControlReadiness(settled) == .ready)
    }

    @Test("Brief work is structurally blocked until its host-owned intake is resolved")
    func briefWaitsForCreativeIntake() async throws {
        let cleanup = FileManager.default.temporaryDirectory
            .appendingPathComponent("brief-intake-\(UUID().uuidString)", isDirectory: true)
        let package = cleanup.appendingPathComponent("Project.ngv", isDirectory: true)
        try Fixtures.prepareProjectPackage(at: package)
        try CurrentMusicvideoFixture.load()
        let packageDataRoot = try ProjectScaffold.initProject(
            home: package,
            name: "demo",
            mode: .beat,
            extraDirs: PackCatalog.projectDirs(activePack: "musicvideo")
        )
        _ = try activatePack("musicvideo", dataRoot: packageDataRoot)

        let store = YAMLArtifactStore(dataRoot: packageDataRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        GatesOperations.approve(&gates, phase: "project_init")
        GatesOperations.approve(&gates, phase: "analysis")
        try store.save(gates, to: PipelineLayout.gatesFile)

        let h = ToolHarness(enforceHardGates: true)
        h.editor.projectURL = package
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let dataRoot = try #require(
            h.editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) }
        )
        let reconciliation = h.editor.pipelineAgentHarness.reconcile(editor: h.editor)
        #expect(!reconciliation.isReady)
        #expect(h.editor.agentService.pendingDialog?.title == "Existing story")
        let intakeReadiness = await NativeGateWriter.controlReadiness(
            projectDir: FrameInventory.projectHome(of: dataRoot), phase: "brief",
            declaredPack: h.editor.declaredPluginName, declaredBinding: h.editor.declaredPluginBinding, declaredProductionContract: h.editor.declaredProductionContract,
            executionCoordinator: h.editor.pipelinePhaseRunCoordinator
        ).approval
        #expect(!intakeReadiness.isReady)
        #expect(intakeReadiness.userMessage?.contains("Existing story") == true)
        #expect(intakeReadiness.userMessage?.contains("host-owned") == false)
        let blocked = await h.runRaw(
            "write_brief",
            args: validBriefArgs(dataRoot: dataRoot)
        )

        #expect(blocked.isError)
        #expect(ToolHarness.textOf(blocked).contains("host-owned Existing story card"))

        let blockedDialog = await h.runRaw(
            "show_dialog",
            args: [
                "title": "Choose a story direction",
                "sections": [[
                    "id": "direction",
                    "label": "Direction",
                    "type": "choices",
                    "options": [
                        ["id": "one", "label": "One"],
                        ["id": "two", "label": "Two"],
                    ],
                ]],
            ]
        )
        #expect(blockedDialog.isError)
        #expect(ToolHarness.textOf(blockedDialog).contains("host-owned Existing story card"))
    }

    @Test("list_project_files + copy_project_file stage files and refuse to escape the project")
    func projectFileTools() async throws {
        let context = try await CurrentMusicvideoFixture.makeScript(beforeDesignWrite: { context in
            let h = ToolHarness(editor: context.editor, executor: context.executor)
            let dataRoot = context.dataRoot
            let importDir = dataRoot.appendingPathComponent("import/characters/mouse", isDirectory: true)
            try FileManager.default.createDirectory(at: importDir, withIntermediateDirectories: true)
            try FullflowAcceptanceFixture.writeReference(to: importDir.appendingPathComponent("face.png"))
            try ConfirmedIdentityAssetStoreV1.recordIntake(
                role: .character,
                identityName: "Mouse",
                identitySlug: "mouse",
                paths: ["import/characters/mouse/face.png"],
                dataRoot: dataRoot,
                confirmedAt: "2026-09-09T00:00:00Z"
            )

            let list = try #require(try await h.runOK("list_project_files", args: [
                "project_dir": dataRoot.path, "subdir": "import",
            ]) as? [String: Any])
            #expect((list["files"] as? [String])?.contains("import/characters/mouse/face.png") == true)

            let intakeURL = dataRoot.appendingPathComponent(PipelineLayout.confirmedIdentityAssetsFile)
            let adoptionsURL = dataRoot.appendingPathComponent(PipelineLayout.confirmedIdentityAdoptionsFile)
            let gatesURL = dataRoot.appendingPathComponent(PipelineLayout.gatesFile)
            let intakeBefore = try Data(contentsOf: intakeURL)
            let adoptionsBefore = try? Data(contentsOf: adoptionsURL)
            let gatesBefore = try Data(contentsOf: gatesURL)
            let confirmed = try #require(try ConfirmedIdentityAssetStoreV1.currentEntry(
                "import/characters/mouse/face.png",
                dataRoot: dataRoot
            ))
            let expectedLookPath = try ProductionOutputNamespace.outputPath(area: "production_design/refs", leaf: "mouse.png", dataRoot: dataRoot)
            let identityAsLook = try #require(try await h.runOK("copy_project_file", args: [
                "project_dir": dataRoot.path,
                "from": "import/characters/mouse/face.png",
                "to": "production_design/refs/mouse.png",
            ]) as? [String: Any])
            let lookPath = try #require(identityAsLook["to"] as? String)
            #expect(lookPath == expectedLookPath)
            #expect(lookPath != "production_design/refs/mouse.png")
            #expect(!FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent("production_design/refs/mouse.png").path))
            #expect(identityAsLook["identity_look_reference_provenance"] as? Bool == true)
            #expect(identityAsLook["confirmed_identity_provenance"] as? Bool == false)
            let lookURL = dataRoot.appendingPathComponent(lookPath)
            #expect(try Data(contentsOf: lookURL) == Data(contentsOf: importDir.appendingPathComponent("face.png")))
            let lookProof = try PipelineAssetProofDocument.load(dataRoot: dataRoot, scope: "production_design")
            let lookRecord = try #require(lookProof.sourceRecords[lookPath])
            #expect(lookRecord.sourceKind == .identityLookReference)
            let lookSHA256 = try FileDigest.sha256(of: lookURL)
            #expect(lookRecord.sha256 == lookSHA256)
            #expect(lookRecord.sourcePath == "import/characters/mouse/face.png")
            #expect(lookRecord.sourceConfirmationID == confirmed.id)
            #expect(lookRecord.role == .character)
            #expect(lookProof.proof.entries[lookPath] == nil)
            let rawLookProof = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: dataRoot.appendingPathComponent(
                PipelineLayout.assetProofFile(scope: "production_design")
            ))) as? [String: Any])
            #expect(((rawLookProof["source_records"] as? [String: Any])?[lookPath] as? [String: Any])?["source_kind"] as? String
                == "identity_look_reference")
            #expect(try Data(contentsOf: intakeURL) == intakeBefore)
            #expect((try? Data(contentsOf: adoptionsURL)) == adoptionsBefore)
            #expect(try Data(contentsOf: gatesURL) == gatesBefore)
            #expect(try ConfirmedIdentityAssetStoreV1.currentEntry(
                "import/characters/mouse/face.png",
                dataRoot: dataRoot
            ) == confirmed)
            #expect(try !ConfirmedIdentityAssetStoreV1.isCurrent(lookPath, dataRoot: dataRoot))

            let identityOutsideRefs = await h.runRaw("copy_project_file", args: [
                "project_dir": dataRoot.path,
                "from": "import/characters/mouse/face.png",
                "to": "production_design/mouse.png",
            ])
            #expect(identityOutsideRefs.isError)
            #expect(ToolHarness.textOf(identityOutsideRefs).contains("writes only Production Design or Bible image assets"))
            #expect(!FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent("production_design/mouse.png").path))
            #expect(try Data(contentsOf: intakeURL) == intakeBefore)

            let styleURL = dataRoot.appendingPathComponent("import/western.png")
            try FullflowAcceptanceFixture.writeReference(to: styleURL)
            let styleBytes = try Data(contentsOf: styleURL)
            let stylePath = try ProductionOutputNamespace.outputPath(area: "production_design/refs", leaf: "western.png", dataRoot: dataRoot)
            _ = try await h.runOK("copy_project_file", args: [
                "project_dir": dataRoot.path,
                "from": "import/western.png",
                "to": stylePath,
            ])
            #expect(try Data(contentsOf: dataRoot.appendingPathComponent(stylePath)) == styleBytes)

            // The same confirmed image as Media with an assigned role.
            let mediaURL = FrameInventory.projectHome(of: dataRoot).appendingPathComponent("mouse-media.png")
            try FileManager.default.copyItem(at: importDir.appendingPathComponent("face.png"), to: mediaURL)
            context.editor.mediaAssets.append(MediaAsset(id: "mouse-media", url: mediaURL, type: .image, name: "Mouse"))
            let proofURL = dataRoot.appendingPathComponent(PipelineLayout.assetProofFile(scope: "production_design"))
            let mediaArgs: [String: Any] = ["project_dir": dataRoot.path, "media": "mouse-media", "to": "production_design/refs/mouse-media.png"]
            let mediaPath = try ProductionOutputNamespace.outputPath(area: "production_design/refs", leaf: "mouse-media.png", dataRoot: dataRoot)
            let proofBefore = try Data(contentsOf: proofURL)
            for role in ["song", "lyrics", "script"] {
                context.editor.mediaManifest.intakeRoleByAssetID["mouse-media"] = role
                let refused = await h.runRaw("copy_project_file", args: mediaArgs)
                #expect(refused.isError)
                #expect(ToolHarness.textOf(refused).contains("is assigned as \(role), which cannot become a look reference"))
            }
            #expect(!FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(mediaPath).path))
            #expect(try Data(contentsOf: proofURL) == proofBefore)
            context.editor.mediaManifest.intakeRoleByAssetID["mouse-media"] = "character"
            let fromMedia = try #require(try await h.runOK("copy_project_file", args: mediaArgs) as? [String: Any])
            #expect(fromMedia["to"] as? String == mediaPath)
            #expect(fromMedia["identity_look_reference_provenance"] as? Bool == true)
            let mediaRecord = try #require(try PipelineAssetProofDocument.load(dataRoot: dataRoot, scope: "production_design").sourceRecords[mediaPath])
            #expect(mediaRecord.sourceConfirmationID == confirmed.id)
            #expect(mediaRecord.role == .character)

            // An unrelated confirmation without its file doesn't matter, the same image for a second character does.
            let otherDir = dataRoot.appendingPathComponent("import/characters/cat", isDirectory: true)
            try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
            let faceBytes = try Data(contentsOf: importDir.appendingPathComponent("face.png"))
            try faceBytes.write(to: otherDir.appendingPathComponent("face.png"))
            try (faceBytes + Data([0])).write(to: otherDir.appendingPathComponent("back.png"))
            try ConfirmedIdentityAssetStoreV1.recordIntake(
                role: .character, identityName: "Cat", identitySlug: "cat",
                paths: ["import/characters/cat/back.png", "import/characters/cat/face.png"], dataRoot: dataRoot
            )
            try FileManager.default.removeItem(at: otherDir.appendingPathComponent("back.png"))
            var secondArgs = mediaArgs
            secondArgs["to"] = "production_design/refs/mouse-second.png"
            let ambiguous = await h.runRaw("copy_project_file", args: secondArgs)
            #expect(ambiguous.isError)
            #expect(ToolHarness.textOf(ambiguous).contains("Cat (import/characters/cat/face.png), Mouse (import/characters/mouse/face.png)"))
            try FileManager.default.removeItem(at: otherDir)
            let second = try #require(try await h.runOK("copy_project_file", args: secondArgs) as? [String: Any])
            let secondPath = try #require(second["to"] as? String)
            #expect(try PipelineAssetProofDocument.load(dataRoot: dataRoot, scope: "production_design")
                .sourceRecords[secondPath]?.sourceConfirmationID == confirmed.id)
            try intakeBefore.write(to: intakeURL)

            // Another image at the same path no longer comes from the confirmed one.
            try FileManager.default.removeItem(at: dataRoot.appendingPathComponent(mediaPath))
            _ = try await h.runOK("copy_project_file", args: ["project_dir": dataRoot.path, "from": "import/western.png", "to": mediaPath])
            let replaced = try PipelineAssetProofDocument.load(dataRoot: dataRoot, scope: "production_design")
            #expect(replaced.sourceRecords[mediaPath] == nil)
            #expect(replaced.sourceRecords[lookPath] != nil)
        })
        defer { context.document.close() }
        try await ProductionPlanningAcceptanceFixture.approve("script", in: context)
        _ = try await ProductionPlanningAcceptanceFixture.writeStoryboard(in: context)
        _ = try await ProductionPlanningAcceptanceFixture.attachSketches(in: context)
        try await ProductionPlanningAcceptanceFixture.approve("storyboard", in: context)
        _ = try await ProductionPlanningAcceptanceFixture.writeShotPlanning(in: context)
        try await ProductionPlanningAcceptanceFixture.approve("shot_planning", in: context)
        let h = ToolHarness(editor: context.editor, executor: context.executor)
        let dataRoot = context.dataRoot
        let cleanup = context.packageURL.deletingLastPathComponent().appendingPathComponent("copy-escape-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let importDir = dataRoot.appendingPathComponent("import/characters/mouse", isDirectory: true)
        let mousePath = try ProductionOutputNamespace.outputPath(area: "bible", leaf: "mouse/front.png", dataRoot: dataRoot)
        let variantPath = try ProductionOutputNamespace.outputPath(area: "bible", leaf: "mouse-red/front.png", dataRoot: dataRoot)

        let confirmationURL = dataRoot.appendingPathComponent(
            PipelineLayout.confirmedIdentityAssetsFile
        )
        let confirmationBeforeCopy = try Data(contentsOf: confirmationURL)
        let identityBytes = try Data(contentsOf: importDir.appendingPathComponent("face.png"))
        let copy = try #require(try await h.runOK("copy_project_file", args: [
            "project_dir": dataRoot.path,
            "from": "import/characters/mouse/face.png", "to": mousePath,
        ]) as? [String: Any])
        #expect(copy["confirmed_identity_provenance"] as? Bool == true)
        let copiedURL = dataRoot.appendingPathComponent(mousePath)
        #expect(try Data(contentsOf: copiedURL) == identityBytes)
        #expect(try Data(contentsOf: importDir.appendingPathComponent("face.png")) == identityBytes)
        #expect(try ConfirmedIdentityAssetStoreV1.isCurrent(
            mousePath,
            dataRoot: dataRoot
        ))
        #expect(try Data(contentsOf: confirmationURL) == confirmationBeforeCopy)
        let variantImport = dataRoot.appendingPathComponent(
            "import/characters/mouse-red/front.png"
        )
        try FileManager.default.createDirectory(
            at: variantImport.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FullflowAcceptanceFixture.writeReference(to: variantImport)
        try ConfirmedIdentityAssetStoreV1.recordIntake(
            role: .character,
            identityName: "Mouse — red outfit",
            identitySlug: "mouse-red",
            paths: ["import/characters/mouse-red/front.png"],
            dataRoot: dataRoot,
            confirmedAt: "2026-09-09T00:00:00Z"
        )
        _ = try await h.runOK("copy_project_file", args: [
            "project_dir": dataRoot.path,
            "from": "import/characters/mouse-red/front.png",
            "to": variantPath,
        ])
        _ = try await h.runOK("write_bible", args: [
            "project_dir": dataRoot.path,
            "look": ["style": "restrained hand-drawn animation"],
            "characters": [[
                "id": "mouse",
                "name": "Mouse",
                "visual_prompt": "A small grey mouse in a magenta waistcoat.",
                "attributes": [
                    ["key": "species", "value": "grey mouse"],
                    ["key": "wardrobe", "value": "purple waistcoat"],
                ],
                "reference_images": [],
                "sheets": [[
                    "view": "front",
                    "path": mousePath,
                ]],
            ], [
                "id": "mouse_red",
                "name": "Mouse — red outfit",
                "visual_prompt": "The same small grey mouse in a red waistcoat.",
                "attributes": [
                    ["key": "species", "value": "grey mouse"],
                    ["key": "wardrobe", "value": "red waistcoat"],
                ],
                "reference_images": [],
                "sheets": [[
                    "view": "front",
                    "path": variantPath,
                ]],
            ]],
            "ensembles": [],
            "props": [],
            "locations": [],
            "identity_variants": [[
                "base_entity_id": "mouse",
                "variant_entity_id": "mouse_red",
                "changed_attributes": [[
                    "attribute": "wardrobe",
                    "value": "red waistcoat",
                ]],
                "inherited_identity_paths": [
                    mousePath,
                ],
            ]],
        ])
        #expect(try loadBible(dataRoot: dataRoot)?.characters.first?
            .sheets["front"] == mousePath)
        let variants = try #require(
            try BibleIdentityVariantStoreV1.loadIfPresent(dataRoot: dataRoot)
        )
        #expect(variants.revision == 1)
        #expect(variants.variants.first?.variantEntityID == "mouse_red")

        // A lexically escaping path is refused.
        let escape = await h.runRaw("copy_project_file", args: [
            "project_dir": dataRoot.path, "from": "import/characters/mouse/face.png", "to": "../escape.png",
        ])
        #expect(escape.isError == true)

        let canonicalArtifact = await h.runRaw("copy_project_file", args: [
            "project_dir": dataRoot.path,
            "from": "import/characters/mouse/face.png",
            "to": PipelineLayout.bibleFile,
        ])
        #expect(canonicalArtifact.isError == true)

        let canonicalSourceDestination = try ProductionOutputNamespace.outputPath(area: "bible", leaf: "mouse/gates.png", dataRoot: dataRoot)
        let gatesBeforeCanonicalSource = try Data(contentsOf: dataRoot.appendingPathComponent(PipelineLayout.gatesFile))
        let canonicalSource = await h.runRaw("copy_project_file", args: [
            "project_dir": dataRoot.path,
            "from": PipelineLayout.gatesFile,
            "to": canonicalSourceDestination,
        ])
        #expect(canonicalSource.isError == true)
        #expect(ToolHarness.textOf(canonicalSource).contains("can stage uploaded files only from import/"))
        #expect(!FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(canonicalSourceDestination).path))
        #expect(try Data(contentsOf: dataRoot.appendingPathComponent(PipelineLayout.gatesFile)) == gatesBeforeCanonicalSource)

        // A symlink escaping the project is refused too.
        let outside = cleanup.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let symlinkDestination = try ProductionOutputNamespace.outputPath(area: "bible", leaf: "link/stolen.png", dataRoot: dataRoot)
        try FileManager.default.createSymbolicLink(
            at: dataRoot.appendingPathComponent(symlinkDestination).deletingLastPathComponent(),
            withDestinationURL: outside
        )
        let symlinkEscape = await h.runRaw("copy_project_file", args: [
            "project_dir": dataRoot.path,
            "from": "import/characters/mouse/face.png",
            "to": symlinkDestination,
        ])
        #expect(symlinkEscape.isError == true)
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("stolen.png").path))
    }

    @Test("Production V2 stages generated and confirmed identity lighting anchors in the output folder")
    func productionV2LightingAnchor() async throws {
        let context = try await CurrentMusicvideoFixture.makeScript(lightingAnchor: { context in
            let h = ToolHarness(editor: context.editor, executor: context.executor)
            let dataRoot = context.dataRoot
            let generatedURL = FrameInventory.projectHome(of: dataRoot).appendingPathComponent("generated-anchor.png")
            try FullflowAcceptanceFixture.writeReference(to: generatedURL)
            context.editor.mediaAssets.append(MediaAsset(id: "generated-anchor", url: generatedURL, type: .image,
                name: "generated-anchor", generationInput: GenerationInput(prompt: "Compiled empty representative scene.",
                    model: "image-model", duration: 0, aspectRatio: "16:9")))
            let anchorArgs: [String: Any] = [
                "project_dir": dataRoot.path, "media": "generated-anchor", "to": "production_design/lighting_anchor.png",
            ]
            let generated = try #require(try await h.runOK("copy_project_file", args: anchorArgs) as? [String: Any])
            let generatedPath = try #require(generated["to"] as? String)
            #expect(generatedPath.hasSuffix("/lighting_anchor.png"))
            #expect(ProductionOutputNamespace.isNamespacedOutput(generatedPath, area: "production_design/lighting", dataRoot: dataRoot))
            #expect(generated["generated_provenance"] as? Bool == true)
            #expect(try Data(contentsOf: dataRoot.appendingPathComponent(generatedPath)) == Data(contentsOf: generatedURL))
            #expect(!FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent("production_design/lighting_anchor.png").path))
            let repeated = await h.runRaw("copy_project_file", args: anchorArgs)
            #expect(repeated.isError)
            #expect(ToolHarness.textOf(repeated).contains("new file name in production_design/lighting/"))

            let identitySource = "import/locations/harbor/wide.png"
            try FullflowAcceptanceFixture.writeReference(to: dataRoot.appendingPathComponent(identitySource))
            try ConfirmedIdentityAssetStoreV1.recordIntake(role: .location, identityName: "Harbor", identitySlug: "harbor",
                paths: [identitySource], dataRoot: dataRoot, confirmedAt: "2026-09-09T00:00:00Z")
            let confirmed = try #require(try ConfirmedIdentityAssetStoreV1.currentEntry(identitySource, dataRoot: dataRoot))
            let intakeURL = dataRoot.appendingPathComponent(PipelineLayout.confirmedIdentityAssetsFile)
            let intakeBefore = try Data(contentsOf: intakeURL)
            let identity = try #require(try await h.runOK("copy_project_file", args: [
                "project_dir": dataRoot.path, "from": identitySource, "to": "production_design/lighting/harbor.png",
            ]) as? [String: Any])
            let identityPath = try #require(identity["to"] as? String)
            #expect(identityPath.hasSuffix("/harbor.png"))
            #expect(ProductionOutputNamespace.isNamespacedOutput(identityPath, area: "production_design/lighting", dataRoot: dataRoot))
            #expect(identity["identity_look_reference_provenance"] as? Bool == true)
            #expect(identity["confirmed_identity_provenance"] as? Bool == false)
            let proof = try PipelineAssetProofDocument.load(dataRoot: dataRoot, scope: "production_design")
            let record = try #require(proof.sourceRecords[identityPath])
            #expect(record.sourceKind == .identityLookReference)
            #expect(record.sourceConfirmationID == confirmed.id)
            #expect(record.role == .location)
            #expect(try record.sha256 == FileDigest.sha256(of: dataRoot.appendingPathComponent(identityPath)))
            #expect(proof.proof.entries[generatedPath]?.sourceMediaId == "generated-anchor")
            #expect(try Data(contentsOf: intakeURL) == intakeBefore)
            #expect(try ConfirmedIdentityAssetStoreV1.currentEntry(identitySource, dataRoot: dataRoot) == confirmed)

            let outside = await h.runRaw("write_production_design", args: [
                "project_dir": dataRoot.path, "visual_medium": "live_action_realistic", "visual_medium_notes": "",
                "refs": [["path": "production_design/refs/lighting.png", "note": "A quiet, clearly lit composition."]],
                "color_script": [], "lighting_anchor": "production_design/refs/lighting.png",
            ])
            #expect(outside.isError)
            #expect(ToolHarness.textOf(outside).contains("lighting_anchor must be the path copy_project_file returned"))
            return identityPath
        })
        defer { context.document.close() }
        let dataRoot = context.dataRoot
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        var design = try store.load(ProductionDesign.self, at: PipelineLayout.productionDesignFile)
        #expect(ProductionOutputNamespace.isNamespacedOutput(design.lightingAnchor, area: "production_design/lighting", dataRoot: dataRoot))
        #expect(try store.load(Gates.self, at: PipelineLayout.gatesFile).gates["production_design"]?.approved == true)
        try MusicvideoProductionGateV2.requireCurrent(phase: "production_design", dataRoot: dataRoot)

        let foreignNamespace = "production_design/lighting/\(UUID().uuidString.lowercased())/foreign.png"
        try FullflowAcceptanceFixture.writeReference(to: dataRoot.appendingPathComponent(foreignNamespace))
        for outside in ["production_design/refs/lighting.png", foreignNamespace] {
            design.lightingAnchor = outside
            try store.save(design, to: PipelineLayout.productionDesignFile)
            #expect(throws: GateBlocked.self) {
                try MusicvideoProductionGateV2.requireCurrent(phase: "production_design", dataRoot: dataRoot)
            }
        }
    }

    @Test("A checked generated anchor and an existing fixed anchor pass the design write and approval", arguments: [true, false])
    func lightingAnchorThroughWriteAndApproval(isGenerated: Bool) async throws {
        let context = try await CurrentMusicvideoFixture.makeScript(lightingAnchor: { context in
            let dataRoot = context.dataRoot
            guard isGenerated else {
                let fixed = "production_design/lighting_anchor.png"
                try FullflowAcceptanceFixture.writeReference(to: dataRoot.appendingPathComponent(fixed))
                return fixed
            }
            let h = ToolHarness(editor: context.editor, executor: context.executor)
            let url = FrameInventory.projectHome(of: dataRoot).appendingPathComponent("dusk-anchor.png")
            let look = dataRoot.appendingPathComponent("production_design/refs/lighting.png")
            try OwnerFlowData.distinctImage(from: Data(contentsOf: look)).write(to: url)
            context.editor.mediaAssets.append(MediaAsset(id: "dusk-anchor", url: url, type: .image, name: "Dusk",
                generationInput: GenerationInput(prompt: "Compiled empty representative scene.", model: "image-model",
                    duration: 0, aspectRatio: "16:9")))
            try await ImageVerdictFixture.recordMatches([("dusk-anchor", .init(kind: .look, entityID: "Dusk", name: "Dusk"))], in: context)
            let staged = try #require(try await h.runOK("copy_project_file", args: [
                "project_dir": dataRoot.path, "media": "dusk-anchor", "to": "production_design/lighting/dusk.png",
            ]) as? [String: Any])
            return try #require(staged["to"] as? String)
        })
        defer { context.document.close() }
        let store = YAMLArtifactStore(dataRoot: context.dataRoot)
        let anchor = try store.load(ProductionDesign.self, at: PipelineLayout.productionDesignFile).lightingAnchor
        #expect(anchor.hasSuffix(isGenerated ? "/dusk.png" : "production_design/lighting_anchor.png"))
        #expect(try store.load(Gates.self, at: PipelineLayout.gatesFile).gates["production_design"]?.approved == true)
        try MusicvideoProductionGateV2.requireCurrent(phase: "production_design", dataRoot: context.dataRoot)
    }

    @Test func aProofWithoutSourceRecordsKeepsTheBytesOfEarlierBuilds() throws {
        let (_, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        var proof = try loadPipelineAssetProof(dataRoot: dataRoot, scope: "production_design")
        proof.entries["production_design/refs/look.png"] = PipelineAssetProofEntry(path: "production_design/refs/look.png",
            sha256: String(repeating: "a", count: 64), providerPrompt: "Quiet side light.", generationModel: "image-model", sourceMediaId: "look")
        let relative = PipelineLayout.assetProofFile(scope: "production_design")
        let url = PipelineLayout.url(relative, in: dataRoot)
        try JSONArtifactStore(dataRoot: dataRoot).save(proof, to: relative)
        let earlier = try Data(contentsOf: url)
        try PipelineAssetProofDocument.load(dataRoot: dataRoot, scope: "production_design").save(dataRoot: dataRoot)
        #expect(try Data(contentsOf: url) == earlier)
    }

    @Test("copy_project_file cannot stage assets across phase boundaries")
    func projectFileCopyStaysInCurrentPhase() throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let source = dataRoot.appendingPathComponent("import/style.png")
        try FileManager.default.createDirectory(
            at: source.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("style".utf8).write(to: source)
        let futureBibleAsset = dataRoot.appendingPathComponent(
            "bible/refs/mouse/model_sheet.png"
        )

        #expect(throws: ToolError.self) {
            try h.executor.copyProjectFileTool(
                h.editor,
                [
                    "project_dir": dataRoot.path,
                    "from": "import/style.png",
                    "to": "bible/refs/mouse/model_sheet.png",
                ],
                currentPhase: "production_design"
            )
        }
        #expect(!FileManager.default.fileExists(atPath: futureBibleAsset.path))

        let productionDesignAsset = dataRoot.appendingPathComponent(
            "production_design/refs/style.png"
        )
        #expect(throws: ToolError.self) {
            try h.executor.copyProjectFileTool(
                h.editor,
                [
                    "project_dir": dataRoot.path,
                    "from": "import/style.png",
                    "to": "production_design/refs/style.png",
                ],
                currentPhase: "bible"
            )
        }
        #expect(!FileManager.default.fileExists(atPath: productionDesignAsset.path))
    }

    @Test("copy_project_file copies ordinary sources and refuses native sources through aliases or media")
    func projectFileCopyPreservesNativeSourceOwnership() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }

        let imports = dataRoot.appendingPathComponent("import")
        try FileManager.default.createDirectory(at: imports, withIntermediateDirectories: true)
        let upload = imports.appendingPathComponent("ordinary.png")
        let uploadBytes = Data("ordinary uploaded image".utf8)
        try uploadBytes.write(to: upload)
        func copied(_ source: [String: Any], to destination: String) async throws -> Data {
            let args = source.merging(["project_dir": dataRoot.path, "to": destination]) { $1 }
            let result = try await h.runOK("copy_project_file", args: args) as? [String: Any]
            return try Data(contentsOf: dataRoot.appendingPathComponent(try #require(result?["to"] as? String)))
        }
        #expect(try await copied(["from": "import/ordinary.png"], to: "bible/refs/upload.png") == uploadBytes)
        let generated = FrameInventory.projectHome(of: dataRoot).appendingPathComponent("ordinary-generated.png")
        try addGeneratedImage("ordinary-generated", at: generated, to: h)
        #expect(try await copied(["media": "ordinary-generated"], to: "production_design/refs/generated.png") == Data(contentsOf: generated))
        let nativeDirectory = imports.appendingPathComponent("filmflow/snapshot/images")
        try FileManager.default.createDirectory(at: nativeDirectory, withIntermediateDirectories: true)
        let nativeSource = nativeDirectory.appendingPathComponent("host.png")
        let nativeBytes = Data("host-owned image".utf8)
        try nativeBytes.write(to: nativeSource)
        let alias = imports.appendingPathComponent("native-alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: nativeDirectory)
        for (id, url) in [("native-direct", nativeSource), ("native-alias", alias.appendingPathComponent("host.png"))] {
            h.editor.mediaAssets.append(MediaAsset(id: id, url: url, type: .image, name: id))
        }
        let requests: [[String: Any]] = [
            ["from": "import/native-alias/host.png", "to": "bible/refs/alias.png"],
            ["media": "native-direct", "to": "bible/refs/native-media.png"],
            ["media": "native-alias", "to": "production_design/refs/native-alias.png"],
        ]
        for var args in requests {
            args["project_dir"] = dataRoot.path
            let refused = await h.runRaw("copy_project_file", args: args)
            #expect(refused.isError)
            #expect(ToolHarness.textOf(refused).contains("Native production receipts"))
            let destination = try #require(args["to"] as? String)
            #expect(!FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(destination).path))
        }
        #expect(try Data(contentsOf: nativeSource) == nativeBytes)
    }

    @Test("copy_project_file stages generated media with exact pipeline provenance")
    func projectMediaCopyRecordsProvenance() async throws {
        let context = try await CurrentMusicvideoFixture.makeStoryboard()
        defer { context.document.close() }
        try await ProductionPlanningAcceptanceFixture.approve("storyboard", in: context)
        _ = try await ProductionPlanningAcceptanceFixture.writeShotPlanning(in: context)
        try await ProductionPlanningAcceptanceFixture.approve("shot_planning", in: context)
        let h = ToolHarness(editor: context.editor, executor: context.executor)
        let dataRoot = context.dataRoot
        let confirmedDestination = try ProductionOutputNamespace.outputPath(area: "bible", leaf: "mouse/confirmed.png", dataRoot: dataRoot)
        let generatedDestination = try ProductionOutputNamespace.outputPath(area: "bible", leaf: "mouse/generated.png", dataRoot: dataRoot)
        let confirmedPath = "import/characters/mouse/front.png"
        let confirmedURL = dataRoot.appendingPathComponent(confirmedPath)
        try FileManager.default.createDirectory(
            at: confirmedURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FullflowAcceptanceFixture.writeReference(to: confirmedURL)
        try ConfirmedIdentityAssetStoreV1.recordIntake(
            role: .character,
            identityName: "Mouse",
            identitySlug: "mouse",
            paths: [confirmedPath],
            dataRoot: dataRoot,
            confirmedAt: "2026-09-21T00:00:00Z"
        )
        _ = try await h.runOK("copy_project_file", args: [
            "project_dir": dataRoot.path,
            "from": confirmedPath,
            "to": confirmedDestination,
        ])
        #expect(try ConfirmedIdentityAssetStoreV1.currentEntry(
            confirmedDestination,
            dataRoot: dataRoot
        ) != nil)
        let source = FrameInventory.projectHome(of: dataRoot)
            .appendingPathComponent("sheet.png")
        try addGeneratedImage("sheet-media", at: source, to: h)
        try FullflowAcceptanceFixture.writeReference(to: source)

        let confirmedBytes = try Data(contentsOf: dataRoot.appendingPathComponent(confirmedDestination))
        let overwrite = await h.runRaw("copy_project_file", args: [
            "project_dir": dataRoot.path, "media": "sheet-media", "to": confirmedDestination,
        ])
        #expect(overwrite.isError)
        #expect(try Data(contentsOf: dataRoot.appendingPathComponent(confirmedDestination)) == confirmedBytes)
        #expect(try ConfirmedIdentityAssetStoreV1.currentEntry(confirmedDestination, dataRoot: dataRoot) != nil)

        let result = try #require(try await h.runOK(
            "copy_project_file",
            args: [
                "project_dir": dataRoot.path,
                "media": "sheet-media",
                "to": generatedDestination,
            ]
        ) as? [String: Any])
        #expect(result["generated_provenance"] as? Bool == true)
        #expect(try ConfirmedIdentityAssetStoreV1.loadAdoptions(
            dataRoot: dataRoot
        ).entries[generatedDestination] == nil)

        let proof = try loadPipelineAssetProof(
            dataRoot: dataRoot,
            scope: "bible"
        )
        let entry = try #require(
            proof.entries[generatedDestination]
        )
        let staged = dataRoot.appendingPathComponent(
            generatedDestination
        )
        #expect(entry.sha256 == (try FileDigest.sha256(of: staged)))
        #expect(entry.generationModel == "image-model")
        #expect(entry.sourceMediaId == "sheet-media")
    }

    private func outputNamespaceID(dataRoot: URL) throws -> String {
        let url = dataRoot.appendingPathComponent(ProductionOutputNamespace.relativePath)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try #require(object["id"] as? String)
    }

    @Test("References binds a generated image at the path copy_project_file returns, not the requested one")
    func referencesBindsReturnedCopyPath() async throws {
        let context = try await CurrentMusicvideoFixture.makeStoryboard()
        defer { context.document.close() }
        try await ProductionPlanningAcceptanceFixture.approve("storyboard", in: context)
        _ = try await ProductionPlanningAcceptanceFixture.writeShotPlanning(in: context)
        try await ProductionPlanningAcceptanceFixture.approve("shot_planning", in: context)
        let h = ToolHarness(editor: context.editor, executor: context.executor)
        let dataRoot = context.dataRoot
        let requested = "bible/look/main_street.png"
        let source = FrameInventory.projectHome(of: dataRoot).appendingPathComponent("main_street.png")
        try addGeneratedImage("street-media", at: source, to: h)
        try FullflowAcceptanceFixture.writeReference(to: source)

        let copy = try #require(try await h.runOK("copy_project_file", args: [
            "project_dir": dataRoot.path, "media": "street-media", "to": requested,
        ]) as? [String: Any])
        let returned = try #require(copy["to"] as? String)
        let namespace = try outputNamespaceID(dataRoot: dataRoot)
        #expect(returned == "bible/" + namespace + "/look/main_street.png")
        #expect(returned != requested)
        #expect(copy["generated_provenance"] as? Bool == true)
        let staged = dataRoot.appendingPathComponent(returned)
        #expect(try Data(contentsOf: staged) == Data(contentsOf: source))
        #expect(!FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(requested).path))
        let proof = try loadPipelineAssetProof(dataRoot: dataRoot, scope: "bible")
        let entry = try #require(proof.entries[returned])
        #expect(entry.sha256 == (try FileDigest.sha256(of: staged)))
        #expect(entry.generationModel == "image-model")
        #expect(entry.sourceMediaId == "street-media")
        #expect(proof.entries[requested] == nil)

        func bibleArgs(_ path: String) -> [String: Any] {
            ["project_dir": dataRoot.path, "look": ["style": "restrained hand-drawn animation"],
             "characters": [["id": "walker", "name": "Walker", "visual_prompt": "A lone walker on a quiet main street.",
                             "attributes": [["key": "wardrobe", "value": "grey coat"]], "reference_images": [],
                             "sheets": [["view": "front", "path": path]]]],
             "ensembles": [], "props": [], "locations": []]
        }
        let bibleURL = dataRoot.appendingPathComponent(PipelineLayout.bibleFile)
        let bibleBefore = try? Data(contentsOf: bibleURL)
        let refused = await h.runRaw("write_bible", args: bibleArgs(requested))
        #expect(refused.isError)
        let reason = ToolHarness.textOf(refused)
        #expect(reason.contains("'\(requested)' is missing or is not a regular file in this project."))
        #expect(reason.contains("Bind the exact path that copy_project_file returned in `to`."))
        #expect((try? Data(contentsOf: bibleURL)) == bibleBefore)

        let unchecked = await h.runRaw("write_bible", args: bibleArgs(returned))
        #expect(unchecked.isError)
        #expect(ToolHarness.textOf(unchecked).contains("(media street-media, character walker, view front) has no recorded visual check"))
        #expect((try? Data(contentsOf: bibleURL)) == bibleBefore)

        let ordered = await h.runRaw("compile_prompt", args: ["intent": "The walker from behind.", "shotId": "none",
            "model": try #require(ModelCatalog.launchEntries.first { $0.kind == .image }).id, "referenceMediaRefs": ["street-media"]])
        #expect(ordered.isError)
        #expect(ToolHarness.textOf(ordered).contains("(media street-media) has no recorded visual check"))

        let walker = ImageVerdictV1.Subject(kind: .character, entityID: "walker", name: "Walker", view: "front")
        try await ImageVerdictFixture.recordMatches([("street-media", walker)], in: context)
        let look = try await ProductionPlanningAcceptanceFixture.run("inspect_media", args: ["mediaRef": "street-media"], in: context)
        let observed = try #require(try JSONSerialization.jsonObject(with: Data(look.utf8)) as? [String: Any])
        let receipt = try #require(observed["observationReceipt"] as? String)
        #expect(observed["expected"] as? String == "street-media")
        let several = try #require(try await h.runOK("record_image_verdict", args: ["verdicts": [
            ImageVerdictFixture.arguments(media: "street-media", receipt: receipt,
                subject: .init(kind: .character, entityID: "rider", name: "Rider", view: "side"), mismatch: "The satchel hangs on the wrong side."),
            ImageVerdictFixture.arguments(media: "street-media", receipt: "unknown",
                subject: .init(kind: .character, entityID: "rider", name: "Rider", view: "back")),
        ]]) as? [String: Any])
        #expect((several["recorded"] as? [[String: Any]])?.map { $0["result"] as? String } == ["mismatch"])
        #expect((several["refused"] as? [Any])?.count == 1)
        #expect(try ImageVerdictDocument.load(dataRoot: dataRoot).verdicts.map(\.subject.view) == ["front", "side"])
        h.executor.resetPipelineRepairAttempts()
        _ = try await h.runOK("write_bible", args: bibleArgs(returned))
        #expect(try loadBible(dataRoot: dataRoot)?.characters.first?.sheets["front"] == returned)
    }

    @Test("Production Design binds a generated look image at the path copy_project_file returns")
    func productionDesignBindsReturnedCopyPath() async throws {
        let context = try await CurrentMusicvideoFixture.makeScript(beforeDesignWrite: { context in
            let h = ToolHarness(editor: context.editor, executor: context.executor)
            let dataRoot = context.dataRoot
            let requested = "production_design/refs/look_test.png"
            let source = FrameInventory.projectHome(of: dataRoot).appendingPathComponent("look_test.png")
            try self.addGeneratedImage("look-media", at: source, to: h)
            try FullflowAcceptanceFixture.writeReference(to: source)

            let copy = try #require(try await h.runOK("copy_project_file", args: [
                "project_dir": dataRoot.path, "media": "look-media", "to": requested,
            ]) as? [String: Any])
            let returned = try #require(copy["to"] as? String)
            let namespace = try self.outputNamespaceID(dataRoot: dataRoot)
            #expect(returned == "production_design/refs/" + namespace + "/look_test.png")
            #expect(returned != requested)
            #expect(copy["generated_provenance"] as? Bool == true)
            let staged = dataRoot.appendingPathComponent(returned)
            #expect(try Data(contentsOf: staged) == Data(contentsOf: source))
            #expect(!FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(requested).path))
            let proof = try loadPipelineAssetProof(dataRoot: dataRoot, scope: "production_design")
            let entry = try #require(proof.entries[returned])
            #expect(entry.sha256 == (try FileDigest.sha256(of: staged)))
            #expect(entry.generationModel == "image-model")
            #expect(entry.sourceMediaId == "look-media")

            func designArgs(_ path: String) -> [String: Any] {
                ["project_dir": dataRoot.path, "visual_medium": "live_action_realistic", "visual_medium_notes": "",
                 "refs": [["path": path, "note": "Generated look test."]], "color_script": [], "lighting_anchor": ""]
            }
            let refused = await h.runRaw("write_production_design", args: designArgs(requested))
            #expect(refused.isError)
            let reason = ToolHarness.textOf(refused)
            #expect(reason.contains("refs.path must name a real file inside the project: '\(requested)'."))
            #expect(reason.contains("Bind the exact path that copy_project_file returned in `to`."))
            let unchecked = await h.runRaw("write_production_design", args: designArgs(returned))
            #expect(unchecked.isError)
            #expect(ToolHarness.textOf(unchecked).contains("(media look-media, look) has no recorded visual check"))
            #expect(h.editor.projectState?.nextPhaseName == "production_design")
            let imported = MediaAsset(id: "library-media", url: source, type: .image, name: "library-media")
            h.editor.mediaAssets.append(imported)
            let options: [[String: Any]] = ["look-media", "library-media"].map { ["id": $0, "label": $0, "mediaRef": $0] }
            let choice = await h.runRaw("show_dialog", args: ["title": "Lighting anchor", "sections": [
                ["id": "anchor", "label": "Which light do you prefer?", "type": "choices", "options": options]]])
            #expect(choice.isError)
            #expect(ToolHarness.textOf(choice).contains("look-media (media look-media)"))
            #expect(!ToolHarness.textOf(choice).contains("(media library-media)"))
            #expect(h.editor.agentService.pendingDialog == nil)
            // A choice opened before the check was required is checked when it is answered.
            let service = h.editor.agentService
            let opened = try AgentDialog.parse(["title": "Lighting anchor", "sections": [
                ["id": "anchor", "label": "Which light do you prefer?", "type": "choices", "options": options]]])
            try service.presentDialog(opened)
            service.submitDialog(opened, result: .init(selectedLabels: ["anchor": ["look-media"]], toggles: [:], direction: "",
                selectedOptionIDs: ["anchor": ["look-media"]]))
            for _ in 0..<500 where service.submittingDialogID != nil { try await Task.sleep(for: .milliseconds(10)) }
            #expect(service.pendingDialog?.id == opened.id)
            #expect(service.pendingDialog?.sections.isEmpty == true && service.pendingDialog?.confirmLabel == "Let AI Check")
            service.abandonDialog()

            // A reopened choice shows its images only once each generated one has a look.
            let original = service.currentSessionId, chat = ChatSession(title: "Work")
            service.sessions.append(chat)
            service.selectSession(chat.id)
            var saved = ChatSession(title: "Light")
            let decision = ChatSessionDecision(dialog: opened, origin: .inAppChat(sessionID: saved.id), draft: AgentDialogDraft(),
                selections: ["anchor": ["library-media"]])
            saved.decision = decision
            service.sessions.append(saved)
            @MainActor func reopen() async throws {
                let index = try #require(service.sessions.firstIndex { $0.id == saved.id })
                service.sessions[index].decision = decision
                service.selectSession(saved.id)
                #expect(service.pendingDialog?.showsImages == false && service.submittingDialogID == opened.id)
                for _ in 0..<1_000 where service.submittingDialogID != nil { try await Task.sleep(for: .milliseconds(10)) }
                #expect(service.submittingDialogID == nil && service.pendingDialog?.id == opened.id)
            }
            try await reopen()
            #expect(service.pendingDialog?.showsImages == false && service.pendingDialog?.confirmLabel == "Let AI Check")
            #expect(service.sessions.first { $0.id == saved.id }?.decision == decision)
            #expect(opened.lookHandover("Look first.").contains("Look first. Then ask it again with show_dialog: Which light do you prefer? [look-media (media look-media)"))
            service.selectSession(chat.id)
            try await ImageVerdictFixture.recordMatches([("look-media", .init(kind: .look, entityID: "Dusk", name: "Dusk"))], in: context)
            let made = try #require(h.editor.mediaAssets.first { $0.id == "look-media" })
            #expect(try await GeneratedImageQuestion.unchecked([made, imported], editor: h.editor).isEmpty)
            try await reopen()
            #expect(service.pendingDialog == opened)
            #expect(service.dialogChoiceSelections == ["anchor": ["library-media"]])
            service.selectSession(chat.id)
            if let original { service.selectSession(original) }
            h.executor.resetPipelineRepairAttempts()
            _ = try await h.runOK("write_production_design", args: designArgs(returned))
            try PipelineProductionAssetEvidence.requireDesign(dataRoot: dataRoot)
            let verdicts = dataRoot.appendingPathComponent(ImageVerdictDocument.path)
            let recorded = try Data(contentsOf: verdicts)
            try FileManager.default.removeItem(at: verdicts)
            #expect(throws: GateBlocked.self) { try PipelineProductionAssetEvidence.requireDesign(dataRoot: dataRoot) }
            try recorded.write(to: verdicts)
            let design = try YAMLArtifactStore(dataRoot: dataRoot).load(ProductionDesign.self, at: PipelineLayout.productionDesignFile)
            #expect(design.refs.map(\.path) == [returned])
        })
        context.document.close()
    }

    @Test("Scene3D extraction refuses path-bearing identifiers and external panoramas")
    func scene3dExtractionStaysInsidePipeline() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }

        let identifierEscape = await h.runRaw(
            "extract_scene3d_povs",
            args: [
                "project_dir": dataRoot.path,
                "location_id": "../../outside",
            ]
        )
        #expect(identifierEscape.isError)

        let panoramaEscape = await h.runRaw(
            "extract_scene3d_povs",
            args: [
                "project_dir": dataRoot.path,
                "location_id": "studio",
                "panorama": "../outside.png",
            ]
        )
        #expect(panoramaEscape.isError)
    }

    @Test("set_gate_state rejects an unknown state")
    func setGateStateBadValue() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let result = await h.runRaw("set_gate_state", args: ["project_dir": dataRoot.path, "phase": "brief", "state": "vibes"])
        #expect(result.isError)
    }

    @Test("rewind rejects unreadable live format settings")
    func rewindRejectsUnreadableFormatSettings() async throws {
        let (h, savedDataRoot, cleanup) = try scaffold()
        try activatePack("musicvideo", dataRoot: savedDataRoot)
        let package = FrameInventory.projectHome(of: savedDataRoot)
        try Fixtures.prepareProjectPackage(at: package)
        h.editor.projectURL = package
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let workingHome = try #require(h.editor.workingRoot)
        let workingDataRoot = try #require(
            DataRootResolver.dataRoot(of: workingHome)
        )
        let gatesURL = workingDataRoot.appendingPathComponent(
            PipelineLayout.gatesFile
        )
        let gatesBefore = try Data(contentsOf: gatesURL)
        try Data("{broken".utf8).write(
            to: workingHome.appendingPathComponent("ngv.json"),
            options: .atomic
        )

        let result = await h.runRaw("rewind", args: [
            "project_dir": workingDataRoot.path,
            "target_phase": "project_init",
            "change": "Use a wider frame.",
            "reason": "The scene needs more space.",
        ])

        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("unreadable"))
        #expect(try Data(contentsOf: gatesURL) == gatesBefore)

        let mismatchedSettings = try JSONSerialization.data(
            withJSONObject: ["activePlugin": "other", "activePluginVersion": "1.0.0",
                             "activePluginProjectSchema": "other/1.0.0"]
        )
        try mismatchedSettings.write(
            to: workingHome.appendingPathComponent("ngv.json"),
            options: .atomic
        )
        let mismatch = await h.runRaw("rewind", args: [
            "project_dir": workingDataRoot.path,
            "target_phase": "project_init",
            "change": "Use a wider frame.",
            "reason": "The scene needs more space.",
        ])
        #expect(mismatch.isError)
        #expect(ToolHarness.textOf(mismatch).contains("musicvideo"))
        #expect(ToolHarness.textOf(mismatch).contains("other"))
        #expect(try Data(contentsOf: gatesURL) == gatesBefore)
    }

    @Test("same-ID pack schema changes block agent and native gate mutations byte-exactly")
    func gateMutationsRejectSameIDPackSchemaChange() async throws {
        let (h, savedDataRoot, cleanup) = try scaffold()
        let trusted = try activatePack("musicvideo", dataRoot: savedDataRoot)
        let package = FrameInventory.projectHome(of: savedDataRoot)
        try Fixtures.prepareProjectPackage(at: package)
        h.editor.projectURL = package
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let workingHome = try #require(h.editor.workingRoot)
        let workingDataRoot = try #require(
            DataRootResolver.dataRoot(of: workingHome)
        )
        let gatesURL = PipelineLayout.url(
            PipelineLayout.gatesFile,
            in: workingDataRoot
        )
        let gatesBefore = try Data(contentsOf: gatesURL)
        let sibling = try #require(ProjectPackBinding(
            id: trusted.id,
            version: trusted.version,
            projectSchema: "musicvideo/2.0.1"
        ))
        try ProjectPluginSettings.setActivePlugin(
            sibling,
            projectURL: workingHome
        )

        let agentResult = await h.runRaw("rewind", args: [
            "project_dir": workingDataRoot.path,
            "target_phase": "project_init",
            "change": "Use a wider frame.",
            "reason": "The scene needs more space.",
        ])
        #expect(agentResult.isError)
        #expect(try Data(contentsOf: gatesURL) == gatesBefore)

        #expect(throws: NativeGateWriter.WriteError.self) {
            try NativeGateWriter.rewind(
                projectDir: workingHome,
                targetPhase: "project_init",
                declaredPack: trusted.id,
                declaredBinding: trusted,
                declaredProductionContract: nil,
                executionCoordinator: h.editor.pipelinePhaseRunCoordinator
            )
        }
        #expect(try Data(contentsOf: gatesURL) == gatesBefore)
    }

    @Test("gate approval rechecks the exact pack binding before the click writes")
    func deferredGateApprovalRejectsBindingChange() async throws {
        let (h, savedDataRoot, cleanup) = try scaffold()
        let trusted = try activatePack("musicvideo", dataRoot: savedDataRoot)
        let package = FrameInventory.projectHome(of: savedDataRoot)
        try Fixtures.prepareProjectPackage(at: package)
        let track = savedDataRoot.appendingPathComponent("audio/song.wav")
        try FileManager.default.createDirectory(
            at: track.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeStub(track)
        try declineIntakeStep(
            "project_init.lyrics",
            dataRoot: savedDataRoot
        )
        h.editor.projectURL = package
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let workingHome = try #require(h.editor.workingRoot)
        let workingDataRoot = try #require(
            DataRootResolver.dataRoot(of: workingHome)
        )
        let gatesURL = PipelineLayout.url(
            PipelineLayout.gatesFile,
            in: workingDataRoot
        )
        let gatesBefore = try Data(contentsOf: gatesURL)
        let pending = await h.runRaw("approve_gate", args: [
            "project_dir": workingDataRoot.path,
            "phase": "project_init",
        ])
        #expect(!pending.isError)
        #expect(h.editor.agentService.pendingGateApproval?.declaredBinding == trusted)

        let sibling = try #require(ProjectPackBinding(
            id: trusted.id,
            version: "0.4.5",
            projectSchema: trusted.projectSchema
        ))
        try ProjectPluginSettings.setActivePlugin(
            sibling,
            projectURL: workingHome
        )
        let result = try #require(
            await h.editor.agentService.resolveGate(.approved, approvalID: h.editor.agentService.pendingGateApproval?.id ?? "missing")
        )
        #expect(result.isError)
        #expect(try Data(contentsOf: gatesURL) == gatesBefore)
    }

    @Test("agent and native rewinds reject a declared but unwired pack")
    func rewindsRejectUnwiredPack() async throws {
        let (h, savedDataRoot, cleanup) = try scaffold()
        let package = FrameInventory.projectHome(of: savedDataRoot)
        let pack = "unwired-\(UUID().uuidString.lowercased())"
        let binding = try #require(ProjectPackBinding(
            id: pack,
            version: "1.0.0",
            projectSchema: "\(pack)/1.0.0"
        ))
        try ProjectPluginSettings.setProductionContract(nil, projectURL: package)
        try ProjectPluginSettings.setActivePlugin(binding, projectURL: package)
        try Fixtures.prepareProjectPackage(at: package)
        h.editor.projectURL = package
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let workingHome = try #require(h.editor.workingRoot)
        let workingDataRoot = try #require(
            DataRootResolver.dataRoot(of: workingHome)
        )
        let gatesURL = workingDataRoot.appendingPathComponent(
            PipelineLayout.gatesFile
        )
        let gatesBefore = try Data(contentsOf: gatesURL)

        let agentResult = await h.runRaw("rewind", args: [
            "project_dir": workingDataRoot.path,
            "target_phase": "project_init",
            "change": "Use a wider frame.",
            "reason": "The scene needs more space.",
        ])
        #expect(agentResult.isError)
        #expect(ToolHarness.textOf(agentResult).contains("isn't the pack code active"))
        #expect(try Data(contentsOf: gatesURL) == gatesBefore)

        let agentStateResult = await h.runRaw("set_gate_state", args: [
            "project_dir": workingDataRoot.path,
            "phase": "project_init",
            "state": "needs_revision",
        ])
        #expect(agentStateResult.isError)
        #expect(ToolHarness.textOf(agentStateResult).contains("isn't the pack code active"))
        #expect(try Data(contentsOf: gatesURL) == gatesBefore)

        #expect(throws: NativeGateWriter.WriteError.self) {
            try NativeGateWriter.rewind(
                projectDir: workingHome,
                targetPhase: "project_init",
                declaredPack: pack,
                declaredProductionContract: nil,
                executionCoordinator: h.editor.pipelinePhaseRunCoordinator
            )
        }
        await #expect(throws: NativeGateWriter.WriteError.self) {
            try await NativeGateWriter.setState(
                projectDir: workingHome,
                phase: "project_init",
                state: .needsRevision,
                declaredPack: pack,
                declaredProductionContract: nil,
                executionCoordinator: h.editor.pipelinePhaseRunCoordinator
            )
        }
        #expect(try Data(contentsOf: gatesURL) == gatesBefore)
    }

    @Test("run_sanity refuses a project without a production plan")
    func sanityWithoutPlan() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let report = await h.runRaw("run_sanity", args: ["project_dir": dataRoot.path])
        #expect(report.isError)
        #expect(ToolHarness.textOf(report).contains("No production plan exists"))
    }

    @Test("agent prompt includes only host-activated production profiles")
    func agentPromptUsesActiveProductionProfiles() throws {
        let (_, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let binding = try activatePack("musicvideo", dataRoot: dataRoot)
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        let workflow = try #require(try PhaseContractRuntime.resolveWorkflow(
            dataRoot: dataRoot, expectedPack: binding, expectedProductionContract: nil))
        let order = try PhaseContractRuntime.order(workflow: workflow)
        let planningIndex = try #require(order.firstIndex(of: "shot_planning"))
        for phase in order[..<planningIndex] {
            GatesOperations.approve(&gates, phase: phase)
        }
        try store.save(gates, to: PipelineLayout.gatesFile)

        func saveBrief(conceptType: ConceptType) throws {
            try store.save(
                try Brief(
                    project: "demo",
                    generated: "2026-08-10T00:00:00Z",
                    mission: .artPiece,
                    targetPlatform: "Festival",
                    aspectRatio: .landscape16x9,
                    projectMode: "section",
                    budgetEur: 50,
                    conceptType: conceptType,
                    visualMedium: .liveActionRealistic,
                    tone: [.quiet],
                    figures: .artistOnly,
                    lyricsIntegration: .metaphorical
                ),
                to: PipelineLayout.briefFile
            )
        }

        try saveBrief(conceptType: .performance)
        let performanceContext = try PipelineAgentHarness().runtimeContext(
            dataRoot: dataRoot, declaredBinding: binding, declaredProductionContract: nil)
        #expect(performanceContext.currentPhase == "shot_planning")
        let performancePrompt = try #require(performanceContext.instructions)
        #expect(performancePrompt.contains("Core production profile: generative_film"))
        #expect(!performancePrompt.contains("Core production profile: narrative_storytelling"))
        #expect(performancePrompt.contains("Production library: film-craft-baseline/"))
        #expect(!performancePrompt.contains("execution_plan.has_start_end_states"))

        try saveBrief(conceptType: .narrative)
        let narrativeContext = try PipelineAgentHarness().runtimeContext(
            dataRoot: dataRoot, declaredBinding: binding, declaredProductionContract: nil)
        #expect(narrativeContext.currentPhase == "shot_planning")
        let narrativePrompt = try #require(narrativeContext.instructions)
        #expect(narrativePrompt.contains("Core production profile: generative_film"))
        #expect(narrativePrompt.contains("Core production profile: narrative_storytelling"))
        #expect(narrativePrompt.contains("Production library: continuity-and-coverage/"))
        #expect(!narrativePrompt.contains("execution_plan.narrative_beat_is_declared"))

        try Data("concept_type: [unterminated".utf8).write(
            to: PipelineLayout.url(PipelineLayout.briefFile, in: dataRoot)
        )
        #expect(throws: ToolError.self) {
            _ = try PipelineAgentHarness().runtimeContext(dataRoot: dataRoot, declaredBinding: binding, declaredProductionContract: nil).instructions
        }
    }

    // MARK: - estimate_cost / render manifest / show_artifact / run_phase / get_bible

    @Test("estimate_cost returns the spent/remaining budget picture")
    func estimateCost() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let cost = try await h.runOK("estimate_cost", args: ["project_dir": dataRoot.path]) as? [String: Any]
        #expect(cost?["project"] as? String == "demo")
        #expect(cost?["budget_eur"] as? Double == 50.0)
        #expect(cost?["spent_eur"] as? Double == 0.0)
        #expect(cost?["remaining_eur"] is NSNull)
        #expect(cost?["over_budget"] as? Bool == false)
        #expect(cost?["spend_complete"] as? Bool == true)
        #expect(cost?["verified_spend_eur"] as? Double == 0.0)
        #expect(cost?["active_reservations"] as? Int == 0)
        #expect(cost?.keys.contains("next_phase") == true)
    }

    @Test("estimate_cost names the next phase of a Music Video project")
    func estimateCostOfMusicVideo() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        try activatePack("musicvideo", dataRoot: dataRoot)
        let args = ["project_dir": dataRoot.path]
        let fresh = try await h.runOK("estimate_cost", args: args) as? [String: Any]
        #expect(fresh?["project"] as? String == "demo")
        #expect(fresh?["budget_eur"] as? Double == 50.0)
        #expect(fresh?["next_phase"] as? String == "project_init")

        let store = YAMLArtifactStore(dataRoot: dataRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        GatesOperations.approve(&gates, phase: "project_init")
        try store.save(gates, to: PipelineLayout.gatesFile)
        let started = try await h.runOK("estimate_cost", args: args) as? [String: Any]
        #expect(started?["next_phase"] as? String == "analysis")
    }

    @Test("estimate_cost never presents an unpriced reservation as a complete zero total")
    func estimateCostReportsIncompleteMoney() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        var log = GenerationLog()
        log.spendEvents = [GenerationSpendEvent(
            transactionId: "unpriced-render",
            kind: .reserved,
            model: "provider/model",
            provider: .fal,
            transport: .api,
            endpoint: "provider/model"
        )]
        try JSONEncoder().encode(log).write(
            to: FrameInventory.projectHome(of: dataRoot)
                .appendingPathComponent(Project.generationLogFilename),
            options: .atomic
        )

        let cost = try await h.runOK(
            "estimate_cost",
            args: ["project_dir": dataRoot.path]
        ) as? [String: Any]
        let state = try await h.runOK(
            "get_project_state",
            args: ["project_dir": dataRoot.path]
        ) as? [String: Any]
        #expect(cost?["spend_complete"] as? Bool == false)
        #expect(cost?["spent_eur"] is NSNull)
        #expect(cost?["remaining_eur"] is NSNull)
        #expect(cost?["over_budget"] as? Bool == false)
        #expect(cost?["in_flight_runs"] as? Int == 0)
        #expect(cost?["unresolved_runs"] as? Int == 1)
        #expect(cost?["unknown_cost_runs"] as? Int == 0)
        #expect(state?["spend_complete"] as? Bool == false)
        #expect(state?["budget_remaining_eur"] is NSNull)
    }

    @Test("pipeline cockpit state reads the same spend journal as estimate_cost")
    func projectStateUsesGenerationMoneyJournal() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let money = GenerationMoney(
            nativeAmount: 12,
            nativeCurrency: "USD",
            eurAmount: 10,
            eurPerNativeUnit: 10 / 12,
            exchangeRateDate: "2026-09-09",
            pricingSource: "https://provider.example/pricing",
            exchangeRateSource: "https://www.ecb.europa.eu/"
        )
        var log = GenerationLog()
        log.spendEvents = [GenerationSpendEvent(
            transactionId: "bible-sheet",
            kind: .reserved,
            model: "image/bible",
            provider: .fal,
            transport: .api,
            endpoint: "image/bible",
            money: money
        )]
        try JSONEncoder().encode(log).write(
            to: FrameInventory.projectHome(of: dataRoot)
                .appendingPathComponent(Project.generationLogFilename),
            options: .atomic
        )

        let state = try await h.runOK(
            "get_project_state",
            args: ["project_dir": dataRoot.path]
        ) as? [String: Any]
        let cost = try await h.runOK(
            "estimate_cost",
            args: ["project_dir": dataRoot.path]
        ) as? [String: Any]

        #expect(state?["budget_spent_eur"] as? Double == 0)
        #expect(state?["budget_remaining_eur"] is NSNull)
        #expect(state?["spend_complete"] as? Bool == false)
        #expect(state?["active_reservations"] as? Int == 1)
        #expect(state?["in_flight_runs"] as? Int == 0)
        #expect(state?["unresolved_runs"] as? Int == 1)
        #expect(cost?["verified_spend_eur"] as? Double == 0)
        #expect(cost?["in_flight_runs"] as? Int == 0)
        #expect(cost?["unresolved_runs"] as? Int == 1)
        #expect(cost?["remaining_eur"] is NSNull)
    }

    @Test("estimate_cost keeps its keys but never reports a limit, even above the budget")
    func estimateCostNeverReportsALimit() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        func money(_ eur: Double) -> GenerationMoney {
            GenerationMoney(nativeAmount: eur, nativeCurrency: "EUR", eurAmount: eur, eurPerNativeUnit: 1,
                exchangeRateDate: "2026-10-16", pricingSource: "https://api.fal.ai/v1/models/billing-events?request_id=fal-job",
                exchangeRateSource: "https://www.ecb.europa.eu/")
        }
        let brief = try Brief(project: "demo", generated: "2026-10-16", mission: .demo,
            targetPlatform: "web", aspectRatio: .landscape16x9, projectMode: "beat", budgetEur: 8,
            conceptType: .abstract, visualMedium: .liveActionRealistic, figures: .none, lyricsIntegration: .ignored)
        try YAMLArtifactStore(dataRoot: dataRoot).save(brief, to: PipelineLayout.briefFile)
        var log = GenerationLog()
        log.spendEvents = [GenerationSpendEvent.Kind.reserved, .submitted, .charged].map {
            GenerationSpendEvent(transactionId: "priced-render", kind: $0, model: "video/final", provider: .fal,
                transport: .api, endpoint: "video/final", providerRequestId: $0 == .submitted ? "fal-job" : nil, money: money(60))
        }
        try JSONEncoder().encode(log).write(
            to: FrameInventory.projectHome(of: dataRoot).appendingPathComponent(Project.generationLogFilename),
            options: .atomic
        )

        let raw = try await h.runOK("estimate_cost", args: ["project_dir": dataRoot.path])
        let result = try #require(raw as? [String: Any])
        for key in ["budget_eur", "spent_eur", "verified_spend_eur", "remaining_eur",
                    "over_budget", "spend_complete", "active_reservations",
                    "unpriced_transactions", "legacy_generations", "next_phase", "in_flight_runs",
                    "unknown_cost_runs", "provider_credits"] {
            #expect(result.keys.contains(key), "estimate_cost dropped \(key)")
        }
        let budget = try #require(result["budget_eur"] as? Double)
        #expect(budget < 60)
        #expect(result["verified_spend_eur"] as? Double == 60)
        #expect(result["spent_eur"] as? Double == 60)
        #expect(result["over_budget"] as? Bool == false)
        #expect(result["remaining_eur"] is NSNull)
    }

    @Test("estimate_cost and project state show billed money, provider credits and unknown runs honestly")
    func estimateCostShowsHonestSpendPicture() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        func money(_ eur: Double, source: String) -> GenerationMoney {
            GenerationMoney(nativeAmount: eur, nativeCurrency: "EUR", eurAmount: eur, eurPerNativeUnit: 1,
                exchangeRateDate: "2026-10-16", pricingSource: source, exchangeRateSource: "https://www.ecb.europa.eu/")
        }
        func event(_ tx: String, _ kind: GenerationSpendEvent.Kind, _ provider: GenerationProvider,
                   money: GenerationMoney? = nil, request: String? = nil,
                   cost: GenerationProviderCost? = nil) -> GenerationSpendEvent {
            GenerationSpendEvent(transactionId: tx, kind: kind, model: "\(provider.rawValue)/m", provider: provider,
                transport: .api, endpoint: "\(provider.rawValue)/m", providerRequestId: request, money: money,
                providerCost: cost)
        }
        let estimate = money(1, source: "https://fal.ai/models/m/pricing")
        let bill = money(2.5, source: "https://api.fal.ai/v1/models/billing-events?request_id=fal-job")
        var log = GenerationLog()
        log.spendEvents = [
            event("billed", .reserved, .fal, money: estimate),
            event("billed", .submitted, .fal, money: estimate, request: "fal-job"),
            event("billed", .charged, .fal, money: bill),
            event("credits", .reserved, .runway),
            event("credits", .submitted, .runway, request: "task"),
            event("credits", .settled, .runway,
                  cost: GenerationProviderCost(amount: 60, unit: "credits", source: "Runway GET /v1/tasks/{id} cost.credits")),
            event("unknown", .reserved, .higgsfield),
            event("unknown", .submitted, .higgsfield, request: "mcp-job"),
            event("unknown", .settled, .higgsfield),
            event("running", .reserved, .fal, money: estimate),
        ]
        log.entries = [GenerationLogEntry(model: "legacy/image", costCredits: 12, createdAt: Date())]
        log.stampVersion()
        try JSONEncoder().encode(log).write(
            to: FrameInventory.projectHome(of: dataRoot).appendingPathComponent(Project.generationLogFilename),
            options: .atomic
        )

        let rawCost = try await h.runOK("estimate_cost", args: ["project_dir": dataRoot.path])
        let cost = try #require(rawCost as? [String: Any])
        #expect(cost["verified_spend_eur"] as? Double == 2.5)
        #expect(cost["spend_complete"] as? Bool == false)
        #expect(cost["spent_eur"] is NSNull)
        #expect(cost["unknown_cost_runs"] as? Int == 1)
        #expect(cost["in_flight_runs"] as? Int == 0)
        #expect(cost["unresolved_runs"] as? Int == 1)
        #expect(cost["legacy_generations"] as? Int == 1)
        #expect(cost["over_budget"] as? Bool == false)
        #expect(cost["remaining_eur"] is NSNull)
        let credits = try #require(cost["provider_credits"] as? [[String: Any]])
        #expect(credits.count == 1)
        #expect(credits.first?["provider"] as? String == "runway")
        #expect(credits.first?["unit"] as? String == "credits")
        #expect(credits.first?["amount"] as? Double == 60)
        #expect(credits.first?["runs"] as? Int == 1)

        let rawState = try await h.runOK("get_project_state", args: ["project_dir": dataRoot.path])
        let state = try #require(rawState as? [String: Any])
        let decoded = try JSONDecoder().decode(
            ProjectStateData.self,
            from: JSONSerialization.data(withJSONObject: state)
        )
        #expect(decoded.budgetSpentEur == 2.5)
        #expect(!decoded.spendComplete)
        #expect(decoded.unknownCostRuns == 1)
        #expect(decoded.inFlightRuns == 0)
        #expect(decoded.unresolvedRuns == 1)
        #expect(decoded.legacyGenerations == 1)
        #expect(decoded.providerCredits.map(\.amount) == [60])
        #expect(decoded.budgetRemainingEur == nil)
    }

    @Test("Project Activity labels billed, reported and estimated costs distinctly")
    func projectActivityCostLabels() {
        let entry = GenerationLogEntry(model: "m", costCredits: 12, createdAt: nil, spendTransactionId: "tx")
        let bill = GenerationMoney(nativeAmount: 0.5, nativeCurrency: "USD", eurAmount: 0.42, eurPerNativeUnit: 0.84,
            exchangeRateDate: "2026-10-16", pricingSource: "https://api.fal.ai/v1/models/billing-events?request_id=r",
            exchangeRateSource: "https://www.ecb.europa.eu/")
        func outcome(billed: GenerationMoney? = nil, cost: GenerationProviderCost? = nil) -> GenerationSpendOutcome {
            GenerationSpendOutcome(transactionId: "tx", model: "m", provider: .fal, status: .finished,
                billedMoney: billed, estimate: nil, providerCost: cost)
        }
        #expect(ProjectActivityView.costLabel(entry: entry, outcome: outcome(billed: bill)) == "€0.42")
        #expect(ProjectActivityView.costLabel(
            entry: entry,
            outcome: outcome(cost: GenerationProviderCost(amount: 60, unit: "credits", source: "fixture"))
        ) == "60 credits")
        #expect(ProjectActivityView.costLabel(entry: entry, outcome: outcome()) == "est. 12 credits")
        let unpriced = GenerationLogEntry(model: "m", costCredits: nil, createdAt: nil, spendTransactionId: "tx")
        #expect(ProjectActivityView.costLabel(entry: unpriced, outcome: outcome()) == "Cost unknown")
    }

    @Test("typed planning writers persist current canonical artifacts")
    func typedPlanningWritersPersistArtifacts() async throws {
        let project = try await prepareReferenceShotlistProject(timedActionBeats: [.init(timeSeconds: 0, action: "The shape settles")])
        let context = project.context
        defer {
            context.document.close()
            context.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: context.packageURL)
        }
        let board = try PlanningWriterIO.storyboard(dataRoot: context.dataRoot)
        let script = try PlanningWriterIO.script(dataRoot: context.dataRoot)
        #expect(script.scenes.count == 2)
        #expect(board.timing.shots.allSatisfy { $0.framing.scale == "wide" })
        let draft = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: context.dataRoot, storyboard: board)
        #expect(draft.shots.map(\.shotID) == board.timing.shots.map(\.id))
        let bible = try #require(try loadBible(dataRoot: context.dataRoot))
        #expect(!bible.look.style.isEmpty)
        let result = try await project.harness.runOK("write_shotlist", args: [
            "origin": "agentProposal", "proposal": ProductionPlanningAcceptanceFixture.object(project.proposal),
        ]) as? [String: Any]
        #expect(result?["written"] as? Bool == true)
        let plan = try ProductionPlanningLineageV2.projection(dataRoot: context.dataRoot)
        #expect(plan.header.projectID == "demo")
        #expect(plan.mode == .section)
        #expect(plan.shots.map(\.id) == board.timing.shots.map(\.id))
        #expect(plan.timings.map(\.durationTicks) == board.timing.shots.map(\.durationTicks))
        #expect(plan.shots.allSatisfy { $0.sourceMode == .generated && $0.primaryAction.isEmpty == false })
        let analysis = try JSONSerialization.jsonObject(with: Data(contentsOf: try #require(
            AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: context.dataRoot)))) as? [String: Any]
        #expect((analysis?["bpm"] as? NSNumber)?.doubleValue == 120)
        try await ProductionPlanningAcceptanceFixture.approve("shotlist", in: context)
        let sanity = try #require(try await project.harness.runOK("run_sanity") as? [String: Any])
        #expect(sanity["project"] as? String == "demo")
        // Six seconds hold one action beat in both shots.
        let report = try JSONDecoder().decode(SanityData.self, from: JSONSerialization.data(withJSONObject: sanity))
        let rule = try #require(report.rules.first { $0.code == .shotPacingImplausible })
        #expect(rule.line == "Shots 1 and 2: the action does not fit the length.")
        #expect(rule.messages.count == 2 && rule.shotID == plan.shots.first?.id)
        #expect(report.summary.contains("note"))
        let saved = try ProductionPlanAuditV1.requireCurrent(projection: plan, dataRoot: context.dataRoot)
        #expect(saved.findings.map(\.code) == report.findings.map(\.code.rawValue))
    }

    private struct PublishedReferenceRoute {
        let offeringID: String
        let semanticJobID: String
        let inputSlotID: String
        let modality: String
        let modeID: String
        let resolution: VideoResolution
    }

    /// Contract anchor plus a published route that takes one image anchor in a 16:9 shot of the given length.
    private func publishedReferenceRoute(
        _ harness: ToolHarness,
        dataRoot: URL,
        durationSeconds: Double = 6
    ) async throws -> PublishedReferenceRoute {
        let stateObject = try await harness.runOK(
            "get_project_state",
            args: ["project_dir": dataRoot.path]
        )
        let state = try #require(stateObject as? [String: Any])
        let contract = try #require(state["execution_input_contract"] as? [String: Any])
        let anchor = try #require(contract["reference_anchor"] as? [String: String])
        let semanticJobID = try #require(anchor["semantic_job_id"])
        let slotID = try #require(anchor["input_slot_id"])
        let modality = try #require(anchor["modality"])
        let modelsObject = try await harness.runOK("list_models")
        let models = try #require(modelsObject as? [String: Any])
        let routes = try #require(models["production_routes"] as? [[String: Any]])
        let reservedModes: Set<String> = ["edit", "video-edit", "extend", "video-extend"]
        var choices: [(offeringID: String, mode: String, resolution: VideoResolution)] = []
        for route in routes {
            guard let capabilities = route["capabilities"] as? [String: Any],
                  let offering = capabilities["offering"] as? [String: Any],
                  offering["modality"] as? String == "video",
                  let offeringID = offering["offering_id"] as? String,
                  let effective = capabilities["effective"] as? [String: Any],
                  let fields = effective["fields"] as? [String: Any],
                  let slots = route["input_slots"] as? [[String: Any]],
                  let slot = slots.first(where: {
                      $0["id"] as? String == slotID && $0["modality"] as? String == modality
                  }),
                  let published = (slot["mode_ids"] as? [String])?
                      .filter({ !reservedModes.contains($0) }).sorted(),
                  let mode = published.first(where: { $0.contains("reference") }) ?? published.first else {
                continue
            }
            func value(_ group: String, _ field: String) -> Any? {
                ((fields[group] as? [String: Any])?[field] as? [String: Any])?["value"]
            }
            func strings(_ field: String) -> [String] { value("strings", field) as? [String] ?? [] }
            func integer(_ field: String) -> Int { (value("integers", field) as? NSNumber)?.intValue ?? 0 }
            func decimal(_ field: String) -> Double? { (value("decimals", field) as? NSNumber)?.doubleValue }
            let durations = (value("integer_lists", CapabilityFieldIDV1.durationValues) as? [NSNumber])?
                .map(\.doubleValue) ?? []
            let fitsDuration = durations.isEmpty
                ? (decimal(CapabilityFieldIDV1.durationMinimum) ?? .infinity) <= durationSeconds
                    && (decimal(CapabilityFieldIDV1.durationMaximum) ?? 0) >= durationSeconds
                : durations.contains(durationSeconds)
            let kinds = strings(CapabilityFieldIDV1.inputKinds)
            guard kinds.isEmpty || kinds.contains(modality),
                  strings(CapabilityFieldIDV1.aspectRatios).contains("16:9"),
                  let resolution = ["720p", "1080p"]
                      .first(where: strings(CapabilityFieldIDV1.resolutions).contains)
                      .flatMap(VideoResolution.init(rawValue:)),
                  integer(CapabilityFieldIDV1.visibleCharacters) >= 1,
                  integer(CapabilityFieldIDV1.referenceImages) >= 1,
                  integer(CapabilityFieldIDV1.totalReferences) >= 1,
                  fitsDuration else {
                continue
            }
            choices.append((offeringID, mode, resolution))
        }
        let choice = try #require(
            choices.sorted { $0.offeringID < $1.offeringID }.first,
            "No published route takes an image anchor in a \(durationSeconds) s 16:9 shot."
        )
        return PublishedReferenceRoute(
            offeringID: choice.offeringID,
            semanticJobID: semanticJobID,
            inputSlotID: slotID,
            modality: modality,
            modeID: choice.mode,
            resolution: choice.resolution
        )
    }

    private struct CurrentReferenceShotlistProject {
        let context: ProductionPlanningAcceptanceFixture.Context
        let harness: ToolHarness
        let proposal: PipelineProductionPlanWriter.Proposal
        let candidates: ProductionRouteCandidateProvider
        let activation: ProviderActivation
        let assetID: String
    }

    private func prepareReferenceShotlistProject(timedActionBeats: [TimedActionBeatV1] = []) async throws -> CurrentReferenceShotlistProject {
        let routing = falRoutingDependencies()
        let (probe, probeRoot, cleanup) = try scaffold(providerActivation: { routing.activation },
            productionRouteCandidates: routing.candidates, catalogReadiness: { true },
            modelAvailability: ModelAvailabilityGate(), isModelEnabled: { _ in true })
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let route = try await publishedReferenceRoute(probe, dataRoot: probeRoot, durationSeconds: 6)
        let candidate = try #require(routing.candidates(routing.activation).first {
            $0.candidate.capabilities.offering.offeringID == route.offeringID
        })
        let context = try await CurrentMusicvideoFixture.makeScript(seedAnalysis: { root in
            _ = try writeMeasuredAnalysis(dataRoot: root, readableTrack: true)
        }, finalResolution: route.resolution, makeExecutor: { editor in
            ToolExecutor(editor: editor, providerActivation: { routing.activation },
                productionRouteCandidates: routing.candidates, catalogReadiness: { true },
                modelAvailability: ModelAvailabilityGate(), isModelEnabled: { _ in true })
        })
        var ready = false
        defer { if !ready { context.document.close() } }
        try await ProductionPlanningAcceptanceFixture.approve("script", in: context)
        _ = try await ProductionPlanningAcceptanceFixture.writeStoryboard(in: context)
        let board = try await ProductionPlanningAcceptanceFixture.attachSketches(in: context)
        try await ProductionPlanningAcceptanceFixture.approve("storyboard", in: context)
        _ = try await ProductionPlanningAcceptanceFixture.writeShotPlanning(in: context)
        try await ProductionPlanningAcceptanceFixture.approve("shot_planning", in: context)
        try await ProductionPlanningAcceptanceFixture.writeBible(in: context)
        let assetPath = "production_design/refs/lighting.png"
        try await ProductionPlanningAcceptanceFixture.run("prepare_production_assets", args: ["assets": [[
            "path": assetPath, "modality": route.modality, "allowed_use_ids": [route.semanticJobID],
        ]]], in: context)
        let asset = try #require(PipelineShotPlanningPromotionStore.availableAssets(dataRoot: context.dataRoot).first {
            $0.path == assetPath
        })
        try await ProductionPlanningAcceptanceFixture.approve("bible", in: context)
        let steps = Dictionary(uniqueKeysWithValues: board.storyboard.steps.map { ($0.id, $0) })
        let shots = try board.timing.shots.map { planned -> PipelineProductionPlanWriter.ShotProposal in
            let action = try planned.stepIDs.map { try #require(steps[$0]).action }.joined(separator: "\n")
            let demand = ReferenceDemandV1(id: "\(planned.id)-look", assetID: asset.id, modality: .image,
                semanticJobID: route.semanticJobID, isRequired: true, priority: 0,
                inputSlotID: route.inputSlotID, modeID: route.modeID)
            let execution = ExecutionShotV1(id: planned.id, sourceMode: .generated,
                startState: .init(summary: "The pale background is unobstructed."),
                endState: .init(summary: "The approved coloured shape fills its planned composition."),
                primaryAction: action, camera: .init(movementID: "static", framingID: planned.framing.scale),
                timedActionBeats: timedActionBeats, renderability: .green,
                acceptance: [.init(id: "composition", requirement: "Preserve the approved composition and reference.", severity: "error")],
                generationRequirement: .init(modalityID: "video", modeIDs: [route.modeID], visibleEntityCount: 0,
                    referenceDemandIDs: [demand.id],
                    resolution: route.resolution.rawValue, aspectRatio: "16:9"))
            return .init(execution: execution, nativeDurationTicks: nil,
                sourceInTicks: 0, coreInputs: .init(), referenceDemands: [demand],
                selectedModelID: candidate.modelID, selectedOffering: candidate.candidate.capabilities.offering)
        }
        let music = try await ProductionPlanningAcceptanceFixture.musicvideoPlan(in: context)
        let proposal = try ProductionPlanningAcceptanceFixture.productionProposal(in: context,
            generatedShots: shots, musicvideoPlan: music)
        ready = true
        return CurrentReferenceShotlistProject(context: context,
            harness: ToolHarness(editor: context.editor, executor: context.executor), proposal: proposal,
            candidates: routing.candidates, activation: routing.activation, assetID: asset.id)
    }

    @Test("get_project_state and list_models publish the reference contract and routed input slots")
    func referenceContractIsPublished() async throws {
        let routing = falRoutingDependencies()
        let (h, dataRoot, cleanup) = try scaffold(
            providerActivation: { routing.activation },
            productionRouteCandidates: routing.candidates,
            catalogReadiness: { true },
            modelAvailability: ModelAvailabilityGate(),
            isModelEnabled: { _ in true }
        )
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let stateObject = try await h.runOK("get_project_state", args: ["project_dir": dataRoot.path])
        let state = try #require(stateObject as? [String: Any])
        let contract = try #require(state["execution_input_contract"] as? [String: Any])
        #expect(contract["identifier_pattern"] as? String == PipelineExecutionIdentifierContract.pattern)
        let anchor = try #require(contract["reference_anchor"] as? [String: String])
        #expect(anchor["semantic_job_id"] == CoreReferenceSemanticJobIDV1.referenceAnchor)
        #expect(anchor["input_slot_id"] == CoreReferenceInputSlotIDV1.referenceImage)
        #expect(anchor["modality"] == AssetPhysicalModalityV1.image.rawValue)
        let roles = try #require(contract["reference_roles"] as? [String: [String]])
        #expect(Set(roles.keys) == Set(ProductionReferenceDemandSemanticsV1.selectableModalities.keys))
        #expect(roles[CoreReferenceSemanticJobIDV1.referenceAnchor] == ["image"])
        #expect(roles[CoreReferenceSemanticJobIDV1.voiceReference] == ["audio"])
        let retired = try #require(contract["retired_input_slots"] as? [String: String])
        #expect(retired["reference.image.anchor"] == CoreReferenceInputSlotIDV1.referenceImage)
        #expect((contract["capability_discovery"] as? String)?.contains("one activated video route") == true)

        let modelsObject = try await h.runOK("list_models")
        let models = try #require(modelsObject as? [String: Any])
        #expect(models["execution_input_contract"] as? [String: Any] != nil)
        let routes = try #require(models["production_routes"] as? [[String: Any]])
        #expect(!routes.isEmpty)
        for route in routes {
            #expect(route["provider_activated"] as? Bool == true)
            #expect(route["live_available"] as? Bool == true)
            for slot in route["input_slots"] as? [[String: Any]] ?? [] {
                #expect((slot["id"] as? String)?.contains(".") == true)
                #expect((slot["mode_ids"] as? [String])?.isEmpty == false)
            }
        }
        #expect(routes.contains { route in
            (route["input_slots"] as? [[String: Any]] ?? []).contains {
                $0["id"] as? String == CoreReferenceInputSlotIDV1.referenceImage
            }
        })
    }

    @Test("Autonomous current Bible to Shot List run preserves approvals and exact published references")
    func autonomousBibleToShotlistRun() async throws {
        let project = try await prepareReferenceShotlistProject()
        let context = project.context
        defer {
            context.document.close()
            context.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: context.packageURL)
        }
        let store = YAMLArtifactStore(dataRoot: context.dataRoot)
        let earlier = Array(CurrentMusicvideoFixture.phases.prefix { $0 != "shotlist" })
        let before = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        #expect(earlier.allSatisfy { before.get($0).approved })
        #expect(context.editor.projectState?.nextPhaseName == "shotlist")
        let proposal = try #require(try ProductionPlanningAcceptanceFixture.object(project.proposal) as? [String: Any])
        var guessed = proposal
        var shots = try #require(guessed["shots"] as? [[String: Any]])
        var demands = try #require(shots[0]["referenceDemands"] as? [[String: Any]])
        demands[0]["semantic_job_id"] = "location"
        shots[0]["referenceDemands"] = demands
        guessed["shots"] = shots
        let refused = await project.harness.runRaw("write_shotlist", args: ["origin": "agentProposal", "proposal": guessed])
        #expect(refused.isError)
        #expect(ToolHarness.textOf(refused).contains("referenceDemands[0].semantic_job_id"), "\(ToolHarness.textOf(refused))")
        #expect(ToolHarness.textOf(refused).contains(CoreReferenceSemanticJobIDV1.referenceAnchor))
        #expect(try ProductionPlanningLineageV2.latestProjectionRevision(dataRoot: context.dataRoot) == nil)
        _ = try await project.harness.runOK("write_shotlist", args: ["origin": "agentProposal", "proposal": proposal])
        #expect(context.editor.agentService.pendingDialog == nil)
        let after = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        for phase in earlier {
            #expect(after.get(phase) == before.get(phase), "gate \(phase) changed")
        }
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: context.dataRoot)
        let shotIDs = projection.shots.map { "`\($0.id)`" }
        let scenes = try ProductionPlanningLineageV2.script(dataRoot: context.dataRoot).scenes.map(\.title)
        let board = try store.load(StoryboardV2.self, at: StoryboardV2.currentPath)
        let planned = projection.shots.map { "**`\($0.id)`** · \($0.sourceMode.rawValue)" }
        for (gate, names) in [("script", scenes), ("storyboard", shotIDs + [board.summary] + board.steps.map(\.action)),
                              ("shot_planning", planned),
                              ("shotlist", shotIDs + projection.shots.map(\.primaryAction))] {
            let shown = try await project.harness.runOK("show_artifact", args: ["gate": gate]) as? [String: Any]
            let markdown = try #require(shown?["markdown"] as? String)
            for name in names { #expect(markdown.contains(name), "\(gate): \(name)") }
        }
        let promotion = try PipelineShotPlanningPromotionStore.requireCurrent(projection: projection, dataRoot: context.dataRoot)
        for shot in projection.shots {
            let demands = try PipelineShotPlanningPromotionStore.plannedDemands(for: shot.id, promotion: promotion, dataRoot: context.dataRoot)
            #expect(demands.demands.map(\.assetID) == [project.assetID])
            let allDemandsAreRequired = demands.demands.allSatisfy(\.isRequired)
            #expect(allDemandsAreRequired)
            let route = try PipelineShotPlanningPromotionStore.route(for: shot.id, promotion: promotion, dataRoot: context.dataRoot)
            #expect(project.candidates(project.activation).contains {
                $0.candidate.capabilities.offering == route.offering && $0.target != nil
            })
        }
        let home = try #require(context.editor.workingRoot)
        let binding = try CurrentMusicvideoFixture.binding
        let readiness = await NativeGateWriter.controlReadiness(projectDir: home,
            phase: "shotlist", declaredPack: "musicvideo", declaredBinding: binding, declaredProductionContract: nil,
            editor: context.editor, executionCoordinator: context.editor.pipelinePhaseRunCoordinator).approval
        #expect(readiness.isReady, "\(readiness.blocker ?? "")")
    }

    @Test("write_treatment refuses an empty summary and a body without the Brief's look, then stores the corrected text")
    func treatmentCarriesSummaryAndLook() async throws {
        let look = "restrained hand-drawn animation"
        let context = try await ProductionPlanningAcceptanceFixture.makeScript(beforeDesignApproval: { context in
            try await ProductionPlanningAcceptanceFixture.run("write_production_design", args: [
                "visual_medium": "2d_animation", "visual_medium_notes": look, "color_script": [],
                "refs": [["path": "production_design/refs/lighting.png", "note": "Hard side light and a pale neutral background."]],
            ], in: context)
        }, beforeBriefApproval: { context in
            try await ProductionPlanningAcceptanceFixture.run("write_brief", args: ProductionPlanningAcceptanceFixture.coreBrief
                .merging(["visual_medium": "2d_animation", "visual_medium_notes": look]) { $1 }, in: context)
        }, stopBeforeTreatment: true)
        defer { context.document.close() }
        let current = context.dataRoot.appendingPathComponent(PipelineLayout.treatmentCurrentFile)
        let arguments = try ProductionPlanningAcceptanceFixture.treatmentArguments()
        let body = try #require(arguments["body_markdown"] as? String)

        try ProductionPlanningAcceptanceFixture.recordStoryChoice(in: context)
        let withoutLook = await context.executor.execute(name: "write_treatment", args: arguments)
        #expect(withoutLook.isError)
        #expect(ToolHarness.textOf(withoutLook).contains("word for word: \"\(look)\""), "\(ToolHarness.textOf(withoutLook))")
        let complete = arguments.merging(["body_markdown": body + "\n\nLook: " + look + "."]) { $1 }
        let withoutSummary = await context.executor.execute(name: "write_treatment", args: complete.merging(["summary_oneline": " "]) { $1 })
        #expect(withoutSummary.isError)
        #expect(ToolHarness.textOf(withoutSummary).contains("summary_oneline"))
        #expect(!FileManager.default.fileExists(atPath: current.path))

        try await ProductionPlanningAcceptanceFixture.run("write_treatment", args: complete, in: context)
        #expect(try TreatmentStore.load(dataRoot: context.dataRoot).bodyMarkdown.contains(look))
    }

    @Test("the first treatment follows the user's recorded path and story variant")
    func firstTreatmentNeedsTheUsersChoice() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeScript(stopBeforeTreatment: true)
        defer { context.document.close() }
        let root = context.dataRoot
        let arguments = try ProductionPlanningAcceptanceFixture.treatmentArguments()
        func refusal(_ args: [String: Any]) async -> String {
            let result = await context.executor.execute(name: "write_treatment", args: args)
            return result.isError ? ToolHarness.textOf(result) : "written"
        }
        func choosePath(_ id: String) throws {
            let dialog = AgentDialog(id: "path", title: "Treatment setup", symbol: "film", intro: nil, costHint: nil, confirmLabel: "Continue",
                textField: nil, sections: [.init(id: "treatment_path", label: "Who writes the treatment?", kind: .choices(options: [
                    .init(id: "agent_proposal", label: "Develop variants for me"), .init(id: "user_supplied", label: "Write my own"),
                ], multiSelect: false), allowsCustom: true)], workflowDecision: .treatmentPath)
            let label = try #require(AgentDialog.treatmentPathLabels[id])
            try PhaseDecisionLedger.record(dialog, result: AgentDialogResult(selectedLabels: ["treatment_path": [label]], toggles: [:],
                direction: "", selectedOptionIDs: ["treatment_path": [id]]), phase: "treatment", dataRoot: root)
        }
        #expect(await refusal(arguments).contains("who writes the treatment"))
        try choosePath("user_supplied")
        #expect(await refusal(arguments).contains("chose to write the treatment"))
        try choosePath("agent_proposal")
        #expect(await refusal(arguments).contains("record_story_variants"))
        #expect(await refusal(arguments.merging(["origin": "user_supplied"]) { $1 }).contains("did not choose to write"))

        try ProductionPlanningAcceptanceFixture.recordStoryChoice(in: context)
        let changed: [[String: Any]] = [("contrast", "Contrast"), ("drift", "Drift")].map {
            ["id": $0.0, "title": $0.1, "logline": "A new story for \($0.1).", "approach": "Quiet abstract shapes.", "key_images": ["A lit wall"]]
        }
        try await ProductionPlanningAcceptanceFixture.run("record_story_variants", args: ["variants": changed], in: context)
        #expect(await refusal(arguments).contains("has not chosen"), "variants recorded again need a new choice")
        #expect(try TreatmentStore.checkedVersions(dataRoot: root).isEmpty)

        try ProductionPlanningAcceptanceFixture.recordStoryChoice(in: context)
        #expect(await refusal(arguments) == "written")
    }

    @Test("planning writers reject project-path symlink escapes")
    func planningWriterRejectsSymlinkEscape() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let outside = cleanup.appendingPathComponent("outside.png")
        try Data("outside".utf8).write(to: outside)
        let link = dataRoot.appendingPathComponent("style-link.png")
        try FileManager.default.createSymbolicLink(
            at: link,
            withDestinationURL: outside
        )

        let result = await h.runRaw("write_production_design", args: [
            "project_dir": dataRoot.path,
            "visual_medium": "2d_animation",
            "refs": [["path": "style-link.png", "note": "style"]],
            "color_script": [],
        ])

        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("inside the project"))
        #expect(
            !FileManager.default.fileExists(
                atPath: dataRoot.appendingPathComponent(
                    "production_design/production_design.yaml"
                ).path
            )
        )
    }

    @Test("planning writers reject non-image reference files")
    func planningWriterRejectsNonImageReference() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let reference = dataRoot.appendingPathComponent(
            "production_design/refs/style.txt"
        )
        try FileManager.default.createDirectory(
            at: reference.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("not an image".utf8).write(to: reference)

        let result = await h.runRaw("write_production_design", args: [
            "project_dir": dataRoot.path,
            "visual_medium": "2d_animation",
            "refs": [[
                "path": "production_design/refs/style.txt",
                "note": "style",
            ]],
            "color_script": [],
        ])

        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("must name an image"))
        #expect(
            !FileManager.default.fileExists(
                atPath: dataRoot.appendingPathComponent(
                    "production_design/production_design.yaml"
                ).path
            )
        )
    }

    @Test("get_bible returns null on a fresh project")
    func bibleNull() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let result = await h.runRaw("get_bible", args: ["project_dir": dataRoot.path])
        #expect(result.isError == false)
        #expect(ToolHarness.textOf(result).trimmingCharacters(in: .whitespacesAndNewlines) == "null")
    }

    @Test("run_phase reports the agent-driven no-runner shape for a planning phase")
    func runPhaseNoRunner() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let result = try await h.runOK("run_phase", args: ["project_dir": dataRoot.path, "phase": "brief"]) as? [String: Any]
        #expect(result?["phase"] as? String == "brief")
        #expect(result?["runner"] is NSNull)
        #expect((result?["note"] as? String)?.contains("agent-driven") == true)
    }

    @Test("write_analysis_interpretation preserves measurements and detector anomalies")
    func writeAnalysisInterpretation() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        try activatePack("musicvideo", dataRoot: dataRoot)
        let analysisURL = try writeMeasuredAnalysis(dataRoot: dataRoot)

        let result = try await h.runOK(
            "write_analysis_interpretation",
            args: [
                "project_dir": dataRoot.path,
                "tempo_multiplier": 0.5,
                "section_labels": [
                    [
                        "index": 0,
                        "label": "intro",
                        "confidence": 0.8,
                        "note": "low-energy opening",
                    ],
                    [
                        "index": 1,
                        "label": "verse",
                        "confidence": 0.9,
                    ],
                ],
                "anomalies": [[
                    "kind": "low_label_confidence",
                    "time": 4.0,
                    "detail": "Uncertain delivery within the measured verse.",
                ]],
                "overall_character": "Half-time pulse with a restrained opening and a broad release.",
            ]
        ) as? [String: Any]
        #expect(result?["tempo_multiplier"] as? Double == 0.5)
        #expect(result?["perceived_bpm"] as? Double == 60)

        let persisted = try #require(
            try JSONSerialization.jsonObject(
                with: Data(contentsOf: analysisURL)
            ) as? [String: Any]
        )
        #expect(persisted["bpm"] as? Double == 120)
        let sections = try #require(persisted["sections"] as? [[String: Any]])
        #expect(sections[0]["start"] as? Double == 0)
        #expect(sections[0]["end"] as? Double == 4)
        #expect(sections[0]["label"] as? String == "intro")
        #expect(sections[0]["confidence"] as? Double == 0.95)
        #expect(sections[1]["label"] as? String == "verse")
        #expect(sections[1]["confidence"] as? Double == 0.95)
        let interpretation = try #require(
            persisted["interpretation"] as? [String: Any]
        )
        let labels = try #require(
            interpretation["section_labels"] as? [[String: Any]]
        )
        #expect(labels[0]["confidence"] as? String == "0.800")
        let anomalies = try #require(
            interpretation["anomalies"] as? [[String: Any]]
        )
        #expect(anomalies.contains {
            $0["kind"] as? String == "boundary_divergence"
        })
        #expect(anomalies.contains {
            $0["kind"] as? String == "low_label_confidence"
        })
        let encoded = try Data(contentsOf: analysisURL)
        #expect(encoded.last == 0x0A)
        #expect(String(decoding: encoded, as: UTF8.self).contains("audio/song.wav"))
        #expect(!String(decoding: encoded, as: UTF8.self).contains(#"audio\/song.wav"#))
    }

    @Test("analysis interpretation rejects wrong lyric labels without changing bytes, then accepts correction")
    func analysisInterpretationRejectsWrongLabelsThenRecovers() async throws {
        let (h, savedRoot, cleanup) = try scaffold(enforceHardGates: true)
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        try activatePack("musicvideo", dataRoot: savedRoot)
        let dataRoot = try h.openProject(dataRoot: savedRoot)
        let analysisURL = try writeMeasuredAnalysis(dataRoot: dataRoot)
        _ = try await h.runGateOK("approve_gate", args: [
            "project_dir": dataRoot.path, "phase": "project_init",
        ])
        let before = try Data(contentsOf: analysisURL)
        let lineageURL = dataRoot.appendingPathComponent(PipelineLayout.lineageFile)
        let lineageBefore = try Data(contentsOf: lineageURL)
        var arguments: [String: Any] = [
            "project_dir": dataRoot.path,
            "tempo_multiplier": 0.5,
            "section_labels": [
                ["index": 0, "label": "intro", "confidence": 0.8],
                ["index": 1, "label": "verse1", "confidence": 0.9],
            ],
            "anomalies": [],
            "overall_character": "Half-time interpretation of the measured song.",
        ]
        let rejected = await h.runRaw("write_analysis_interpretation", args: arguments)
        #expect(rejected.isError)
        #expect(ToolHarness.textOf(rejected).contains("must be labelled exactly"))
        #expect(try Data(contentsOf: analysisURL) == before)
        #expect(try Data(contentsOf: lineageURL) == lineageBefore)

        arguments["section_labels"] = [
            ["index": 0, "label": "intro", "confidence": 0.8],
            ["index": 1, "label": "verse", "confidence": 0.9],
        ]
        _ = try await h.runOK("write_analysis_interpretation", args: arguments)
        try MusicvideoGateChecks.requireRealAnalysis(dataRoot: dataRoot)
        try MusicvideoProductionLineageV2.requireCurrent(phase: "analysis", dataRoot: dataRoot)
    }

    @Test("analysis interpretation repairs a previously persisted wrong label without reanalysis")
    func analysisInterpretationRepairsPersistedWrongLabel() async throws {
        let (h, savedRoot, cleanup) = try scaffold(enforceHardGates: true)
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        try activatePack("musicvideo", dataRoot: savedRoot)
        let dataRoot = try h.openProject(dataRoot: savedRoot)
        let analysisURL = try writeMeasuredAnalysis(dataRoot: dataRoot)
        _ = try await h.runGateOK("approve_gate", args: [
            "project_dir": dataRoot.path, "phase": "project_init",
        ])
        var broken = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: analysisURL)) as? [String: Any]
        )
        var sections = try #require(broken["sections"] as? [[String: Any]])
        sections[1]["label"] = "verse1"
        broken["sections"] = sections
        broken["tempo_multiplier"] = 0.5
        broken["interpretation"] = [
            "section_labels": [
                ["index": "0", "label": "intro", "confidence": "0.8"],
                ["index": "1", "label": "verse1", "confidence": "0.9"],
            ],
            "anomalies": [],
            "overall_character": "Previously saved interpretation.",
        ]
        try JSONSerialization.data(withJSONObject: broken).write(to: analysisURL)
        try recordAnalysisLineage(dataRoot: dataRoot)
        let proofURL = try #require(AnalysisMeasurementProofStore.url(dataRoot: dataRoot))
        let proofBefore = try Data(contentsOf: proofURL)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: dataRoot)
        }

        _ = try await h.runOK("write_analysis_interpretation", args: [
            "project_dir": dataRoot.path,
            "tempo_multiplier": 0.5,
            "section_labels": [
                ["index": 0, "label": "intro", "confidence": 0.8],
                ["index": 1, "label": "verse", "confidence": 0.9],
            ],
            "anomalies": [],
            "overall_character": "Corrected labels, unchanged measurements.",
        ])
        let repaired = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: analysisURL)) as? [String: Any]
        )
        sections[1]["label"] = "verse"
        broken["sections"] = sections
        broken["interpretation"] = repaired["interpretation"]
        #expect(NSDictionary(dictionary: repaired).isEqual(to: broken))
        #expect(try Data(contentsOf: proofURL) == proofBefore)
        try MusicvideoGateChecks.requireRealAnalysis(dataRoot: dataRoot)
        try MusicvideoProductionLineageV2.requireCurrent(phase: "analysis", dataRoot: dataRoot)
    }

    @Test("write_analysis_interpretation requires the exact measured alignment source")
    func writeAnalysisInterpretationRejectsMissingAlignmentSource() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        try activatePack("musicvideo", dataRoot: dataRoot)
        _ = try writeMeasuredAnalysis(dataRoot: dataRoot)
        try FileManager.default.removeItem(
            at: dataRoot.appendingPathComponent("analysis/stems/vocals.wav")
        )

        let result = await h.runRaw(
            "write_analysis_interpretation",
            args: [
                "project_dir": dataRoot.path,
                "tempo_multiplier": 1.0,
                "section_labels": [
                    ["index": 0, "label": "intro", "confidence": 1.0],
                    ["index": 1, "label": "verse", "confidence": 1.0],
                ],
                "anomalies": [],
                "overall_character": "Measured structure.",
            ]
        )

        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("measured alignment source is missing"))
    }

    @Test("write_analysis_interpretation rejects an unresolved structure")
    func writeAnalysisInterpretationRejectsUnresolvedFixture() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        try activatePack("musicvideo", dataRoot: dataRoot)
        _ = try writeUnresolvedAnalysis(dataRoot: dataRoot)

        let result = await h.runRaw(
            "write_analysis_interpretation",
            args: [
                "project_dir": dataRoot.path,
                "tempo_multiplier": 1.0,
                "section_labels": [[
                    "index": 0,
                    "label": "full track",
                    "confidence": 0.6,
                ]],
                "anomalies": [],
                "overall_character": "One measured span awaiting explicit review.",
            ]
        )

        #expect(result.isError)
    }

    @Test("write_analysis_interpretation rejects a forged unresolved structure without changing bytes")
    func writeAnalysisInterpretationRejectsForgedUnresolvedStructure() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        try activatePack("musicvideo", dataRoot: dataRoot)
        let analysisURL = try writeMeasuredAnalysis(dataRoot: dataRoot)
        var object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: analysisURL)) as? [String: Any]
        )
        var resolution = try #require(object["structure_resolution"] as? [String: Any])
        resolution["status"] = "needs_review"
        resolution["method"] = "unresolved"
        object["structure_resolution"] = resolution
        try JSONSerialization.data(withJSONObject: object).write(to: analysisURL)
        try recordAnalysisLineage(dataRoot: dataRoot)
        let before = try Data(contentsOf: analysisURL)

        let result = await h.runRaw(
            "write_analysis_interpretation",
            args: [
                "project_dir": dataRoot.path,
                "tempo_multiplier": 1.0,
                "section_labels": [
                    ["index": 0, "label": "intro", "confidence": 0.8],
                    ["index": 1, "label": "verse", "confidence": 0.8],
                ],
                "anomalies": [],
                "overall_character": "Must not be written.",
            ]
        )

        #expect(result.isError)
        #expect(ToolHarness.textOf(result) == "The unresolved analysis does not match its canonical measured candidates, grid and DSP evidence. Re-run analysis.")
        #expect(try Data(contentsOf: analysisURL) == before)
    }

    @Test("write_analysis_interpretation rejects incomplete coverage without changing analysis")
    func writeAnalysisInterpretationRejectsPartialCoverage() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        try activatePack("musicvideo", dataRoot: dataRoot)
        let analysisURL = try writeMeasuredAnalysis(dataRoot: dataRoot)
        let before = try Data(contentsOf: analysisURL)

        let result = await h.runRaw(
            "write_analysis_interpretation",
            args: [
                "project_dir": dataRoot.path,
                "tempo_multiplier": 1.0,
                "section_labels": [[
                    "index": 0,
                    "label": "intro",
                    "confidence": 0.8,
                ]],
                "anomalies": [],
                "overall_character": "Incomplete on purpose.",
            ]
        )

        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("exactly one entry"))
        #expect(try Data(contentsOf: analysisURL) == before)
    }

    @Test("write_analysis_interpretation rejects analysis for replaced track without changing it")
    func writeAnalysisInterpretationRejectsReplacedTrack() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        try activatePack("musicvideo", dataRoot: dataRoot)
        let analysisURL = try writeMeasuredAnalysis(dataRoot: dataRoot)
        let before = try Data(contentsOf: analysisURL)
        try Data("replacement".utf8).write(
            to: dataRoot.appendingPathComponent("audio/song.wav"),
            options: .atomic
        )

        let result = await h.runRaw(
            "write_analysis_interpretation",
            args: [
                "project_dir": dataRoot.path,
                "tempo_multiplier": 1.0,
                "section_labels": [
                    [
                        "index": 0,
                        "label": "intro",
                        "confidence": 0.8,
                    ],
                    [
                        "index": 1,
                        "label": "chorus",
                        "confidence": 0.9,
                    ],
                ],
                "anomalies": [],
                "overall_character": "Should never be persisted.",
            ]
        )

        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("current project track"))
        #expect(try Data(contentsOf: analysisURL) == before)
    }

    @Test("write_analysis_interpretation fails closed when the active pack is unavailable")
    func writeAnalysisInterpretationRejectsUnavailablePack() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let analysisURL = try writeMeasuredAnalysis(dataRoot: dataRoot)
        let before = try Data(contentsOf: analysisURL)
        let home = FrameInventory.projectHome(of: dataRoot)
        try ProjectPluginSettings.setProductionContract(nil, projectURL: home)
        let unavailable = try #require(ProjectPackBinding(id: "unavailable-pack", version: "1.0.0", projectSchema: "unavailable-pack/1.0.0"))
        try ProjectPluginSettings.setActivePlugin(unavailable, projectURL: home)

        let result = await h.runRaw(
            "write_analysis_interpretation",
            args: [
                "project_dir": dataRoot.path,
                "tempo_multiplier": 1.0,
                "section_labels": [
                    ["index": 0, "label": "intro", "confidence": 0.8],
                    ["index": 1, "label": "verse", "confidence": 0.8],
                ],
                "anomalies": [],
                "overall_character": "Must not be written.",
            ]
        )

        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("isn't the pack code active in this session"))
        #expect(try Data(contentsOf: analysisURL) == before)
    }

    @Test("run_phase reaches the active pack's engine-pinned analysis machinery (resolved from home)")
    func runPhaseReachesPackRunner() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        try activatePack("musicvideo", dataRoot: dataRoot)

        // With the pack active but no song in audio/, the pack's engine-pinned one_song_contract step
        // (#174) fires and blocks analysis upfront with its actionable message — proving the pack
        // resolved (only a wired pack registers that step), NOT the "no code runner" shape the pre-fix
        // nil-pack resolution gave.
        let result = await h.runRaw(
            "run_phase",
            args: ["project_dir": dataRoot.path, "phase": "analysis"]
        )
        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("one_song_contract"))
        #expect(ToolHarness.textOf(result).contains("audio/"))
    }

    @Test("run_phase rejects a mismatched exact pack before deterministic work")
    func runPhaseRejectsMismatchedPackVersion() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let trusted = try activatePack("musicvideo", dataRoot: dataRoot)
        let sibling = try #require(ProjectPackBinding(
            id: trusted.id,
            version: "0.4.5",
            projectSchema: trusted.projectSchema
        ))
        try ProjectPluginSettings.setActivePlugin(
            sibling,
            projectURL: FrameInventory.projectHome(of: dataRoot)
        )

        let result = await h.runRaw(
            "run_phase",
            args: ["project_dir": dataRoot.path, "phase": "analysis"]
        )
        #expect(result.isError)
        #expect(!ToolHarness.textOf(result).contains("one_song_contract"))
    }

    // MARK: - attach_song

    private func writeStub(_ url: URL, frequency: Double = 440) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard AudioProjectLayout.audioExtensions.contains(
            url.pathExtension.lowercased()
        ) else {
            try Data("not-audio".utf8).write(to: url)
            return
        }
        let format = try #require(
            AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 44_100,
                channels: 1,
                interleaved: false
            )
        )
        let file = try AVAudioFile(
            forWriting: url,
            settings: format.settings,
            commonFormat: format.commonFormat,
            interleaved: format.isInterleaved
        )
        let frames: AVAudioFrameCount = 4_410
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)
        )
        buffer.frameLength = frames
        for index in 0..<Int(frames) {
            buffer.floatChannelData![0][index] = Float(
                0.25 * sin(2 * Double.pi * frequency * Double(index) / 44_100)
            )
        }
        try file.write(from: buffer)
    }

    @Test("attach_song copies an absolute-path song into audio/ and returns filename + audio_dir")
    func attachSongFromPath() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let song = cleanup.appendingPathComponent("song.wav")
        try writeStub(song)

        let out = try #require(try await h.runOK("attach_song", args: [
            "project_dir": dataRoot.path, "path": song.path,
        ]) as? [String: Any])
        #expect(out["filename"] as? String == "song.wav")
        let audioDir = try #require(out["audio_dir"] as? String)
        let copied = URL(fileURLWithPath: audioDir).appendingPathComponent("song.wav")
        #expect(FileManager.default.fileExists(atPath: copied.path))
        // The original is untouched (a copy, not a move).
        #expect(FileManager.default.fileExists(atPath: song.path))
        let anchorRef = try #require(out["asset_id"] as? String)
        let anchorId = try #require(
            h.editor.mediaAssets.first { $0.id.hasPrefix(anchorRef) }?.id
        )
        #expect(h.editor.mediaManifest.songAnchorAssetId == anchorId)
        #expect(h.editor.mediaManifest.intakeRoleByAssetID[anchorId] == "song")

        let repeated = try #require(try await h.runOK("attach_song", args: [
            "project_dir": dataRoot.path, "path": song.path,
        ]) as? [String: Any])
        #expect(repeated["asset_id"] as? String == anchorRef)
        let anchorClips = h.editor.timeline.tracks
            .filter { $0.type == .audio }
            .flatMap(\.clips)
            .filter { $0.mediaRef == anchorId }
        #expect(anchorClips.count == 1)
        #expect(anchorClips.first?.startFrame == 0)

    }

    @Test("attach_song copies a media-library asset's file into audio/")
    func attachSongFromMedia() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let hash = String(repeating: "4", count: 64)
        let song = cleanup.appendingPathComponent("\(hash).wav")
        try writeStub(song)
        let asset = MediaAsset(
            id: UUID().uuidString,
            url: song,
            type: .audio,
            name: "Claude Mouse",
            originalFilename: "Claude Mouse.wav"
        )
        h.editor.mediaAssets.append(asset)

        // Pass an id prefix — expandingIdPrefixes must resolve it, then the file is copied in.
        let ref = String(asset.id.prefix(8))
        let out = try #require(try await h.runOK("attach_song", args: [
            "project_dir": dataRoot.path, "media": ref,
        ]) as? [String: Any])
        #expect(out["filename"] as? String == "Claude Mouse.wav")
        let audioDir = try #require(out["audio_dir"] as? String)
        #expect(FileManager.default.fileExists(
            atPath: URL(fileURLWithPath: audioDir)
                .appendingPathComponent("Claude Mouse.wav").path
        ))
        #expect(FileManager.default.fileExists(
            atPath: URL(fileURLWithPath: audioDir)
                .appendingPathComponent("\(hash).wav").path
        ) == false)
    }

    @Test("attach_song reconstructs a readable filename for a legacy library asset")
    func attachSongFromLegacyMedia() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let hash = String(repeating: "8", count: 64)
        let song = cleanup.appendingPathComponent("\(hash).wav")
        try writeStub(song)
        let asset = MediaAsset(
            id: UUID().uuidString,
            url: song,
            type: .audio,
            name: "Claude Mouse"
        )
        h.editor.mediaAssets.append(asset)

        let out = try #require(try await h.runOK("attach_song", args: [
            "project_dir": dataRoot.path,
            "media": String(asset.id.prefix(8)),
        ]) as? [String: Any])

        #expect(out["filename"] as? String == "Claude Mouse.wav")
        let audioDir = URL(fileURLWithPath: try #require(out["audio_dir"] as? String))
        #expect(FileManager.default.fileExists(
            atPath: audioDir.appendingPathComponent("Claude Mouse.wav").path
        ))
    }

    @Test("attach_song rejects a non-audio source")
    func attachSongRejectsNonAudio() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let notAudio = cleanup.appendingPathComponent("frame.png")
        try writeStub(notAudio)
        let result = await h.runRaw("attach_song", args: ["project_dir": dataRoot.path, "path": notAudio.path])
        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("audio type"))
    }

    @Test("attach_song refuses a different existing song without replace, then swaps it with replace")
    func attachSongReplace() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let first = cleanup.appendingPathComponent("first.wav")
        let second = cleanup.appendingPathComponent("second.wav")
        try writeStub(first, frequency: 220)
        try writeStub(second, frequency: 880)

        let firstResult = try #require(try await h.runOK(
            "attach_song",
            args: ["project_dir": dataRoot.path, "path": first.path]
        ) as? [String: Any])
        let firstRef = try #require(firstResult["asset_id"] as? String)
        let firstId = try #require(
            h.editor.mediaAssets.first { $0.id.hasPrefix(firstRef) }?.id
        )

        // A different song without replace → actionable error naming the existing one.
        let refused = await h.runRaw("attach_song", args: ["project_dir": dataRoot.path, "path": second.path])
        #expect(refused.isError)
        #expect(ToolHarness.textOf(refused).contains("first.wav"))

        // replace: true swaps — first.wav is gone, second.wav is the only song.
        let swapped = try #require(try await h.runOK("attach_song", args: [
            "project_dir": dataRoot.path, "path": second.path, "replace": true,
        ]) as? [String: Any])
        let audioDir = URL(fileURLWithPath: try #require(swapped["audio_dir"] as? String))
        #expect(FileManager.default.fileExists(atPath: audioDir.appendingPathComponent("second.wav").path))
        #expect(FileManager.default.fileExists(atPath: audioDir.appendingPathComponent("first.wav").path) == false)
        let secondRef = try #require(swapped["asset_id"] as? String)
        let secondId = try #require(
            h.editor.mediaAssets.first { $0.id.hasPrefix(secondRef) }?.id
        )
        #expect(secondRef != firstRef)
        #expect(h.editor.mediaManifest.songAnchorAssetId == secondId)
        #expect(h.editor.mediaManifest.intakeRoleByAssetID[secondId] == "song")
        #expect(h.editor.mediaManifest.intakeRoleByAssetID[firstId] == nil)
        #expect(h.editor.mediaAssets.contains { $0.id == firstId } == false)
        let audioClips = h.editor.timeline.tracks
            .filter { $0.type == .audio }
            .flatMap(\.clips)
        #expect(audioClips.filter { $0.mediaRef == firstId }.isEmpty)
        #expect(audioClips.filter { $0.mediaRef == secondId && $0.startFrame == 0 }.count == 1)
    }

    @Test("choosing or replacing the song keeps the user's own cuts of the same audio")
    func attachSongKeepsUserCuts() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let first = cleanup.appendingPathComponent("first.wav")
        let second = cleanup.appendingPathComponent("second.wav")
        try writeStub(first, frequency: 220)
        try writeStub(second, frequency: 880)
        _ = try await h.runOK("attach_song", args: ["project_dir": dataRoot.path, "path": first.path])
        let asset = try #require(h.editor.mediaManifest.songAnchorAssetId)
        let cuts = [10, 50].map {
            Clip(mediaRef: asset, mediaType: .audio, sourceClipType: .audio, startFrame: $0, durationFrames: 2)
        }
        let userTrack = Track(type: .audio, clips: cuts)
        // The state before a song is chosen: the audio is in the library and only the user's cuts use it.
        h.editor.timeline.tracks = [userTrack]
        h.editor.mediaManifest.songAnchorAssetId = nil
        h.editor.mediaManifest.songAnchorClip = nil

        _ = try await h.runOK("attach_song", args: ["project_dir": dataRoot.path, "path": first.path])
        let placed = try #require(h.editor.mediaManifest.songAnchorClip?.id)
        #expect(h.editor.timeline.tracks.first { $0.id == userTrack.id }?.clips == cuts)
        let songClips = h.editor.timeline.tracks.flatMap(\.clips).filter { !cuts.map(\.id).contains($0.id) }
        #expect(songClips.map(\.id) == [placed] && songClips.first?.startFrame == 0)

        h.editor.mediaManifest.songAnchorOwnsAsset = true
        _ = try await h.runOK("attach_song", args: ["project_dir": dataRoot.path, "path": second.path, "replace": true])
        #expect(h.editor.timeline.tracks.first { $0.id == userTrack.id }?.clips == cuts)
        let replaced = h.editor.timeline.tracks.flatMap(\.clips).filter { !cuts.map(\.id).contains($0.id) }
        let replacement = try #require(h.editor.mediaManifest.songAnchorClip?.id)
        #expect(replaced.map(\.id) == [replacement] && replacement != placed)
        #expect(replaced.first?.mediaRef == h.editor.mediaManifest.songAnchorAssetId && replaced.first?.mediaRef != asset)
        let kept = try #require(h.editor.mediaAssets.first { $0.id == asset })
        #expect(FileManager.default.fileExists(atPath: kept.url.path))
    }

    @Test("replacing the song removes only the clip the app placed and nobody changed",
          arguments: ["source", "trim", "volume"], ["edited", "undone", "redone", "reopened"])
    func attachSongKeepsAnEditedSongClip(edit: String, history: String) async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let first = cleanup.appendingPathComponent("first.wav")
        let second = cleanup.appendingPathComponent("second.wav")
        try writeStub(first, frequency: 220)
        try writeStub(second, frequency: 880)
        _ = try await h.runOK("attach_song", args: ["project_dir": dataRoot.path, "path": first.path])
        let placed = try #require(h.editor.mediaManifest.songAnchorClip)
        let other = MediaAsset(url: cleanup.appendingPathComponent("other.wav"), type: .audio, name: "Other", duration: 1)
        h.editor.mediaAssets.append(other)

        let undo = UndoManager()
        h.editor.undoManager = undo
        if edit == "source" {
            h.editor.replaceClipMediaRef(clipId: placed.id, newAssetId: other.id)
        } else {
            h.editor.mutateClips(ids: [placed.id], actionName: "Edit Clip") { clip in
                if edit == "trim" { clip.durationFrames -= 1; clip.trimEndFrame = 1 } else { clip.volume = 0.5 }
            }
        }
        let edited = try #require(h.editor.clipFor(id: placed.id))
        #expect(edited != placed)
        if history == "undone" || history == "redone" { undo.undo() }
        if history == "redone" { undo.redo() }
        if history == "reopened" {
            h.editor.timeline = try JSONDecoder().decode(Timeline.self, from: JSONEncoder().encode(h.editor.timeline))
            h.editor.mediaManifest = try JSONDecoder().decode(MediaManifest.self, from: JSONEncoder().encode(h.editor.mediaManifest))
        }
        h.editor.undoManager = nil

        _ = try await h.runOK("attach_song", args: ["project_dir": dataRoot.path, "path": second.path, "replace": true])
        let current = try #require(h.editor.mediaManifest.songAnchorClip)
        let clips = h.editor.timeline.tracks.flatMap(\.clips)
        #expect(Set(clips.map(\.id)) == (history == "undone" ? [current.id] : [placed.id, current.id]))
        #expect(h.editor.clipFor(id: placed.id) == (history == "undone" ? nil : edited))
    }

    @Test("another song starts where an insert moved the song clip the app placed")
    func attachSongKeepsTheShiftedStart() async throws {
        let (h, savedRoot, cleanup) = try scaffold()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let dataRoot = try h.openProject(dataRoot: savedRoot)
        let first = cleanup.appendingPathComponent("first.wav")
        let second = cleanup.appendingPathComponent("second.wav")
        try writeStub(first, frequency: 220)
        try writeStub(second, frequency: 880)
        _ = try await h.runOK("attach_song", args: ["project_dir": dataRoot.path, "path": first.path])
        let placed = try #require(h.editor.mediaManifest.songAnchorClip)
        let effect = MediaAsset(url: cleanup.appendingPathComponent("effect.wav"), type: .audio, name: "Effect", duration: 1)
        let track = h.editor.insertTrack(at: h.editor.timeline.tracks.count, type: .audio)
        let inserted = h.editor.rippleInsertClips(specs: [.init(asset: effect, durationFrames: 30, trimStartFrame: nil, trimEndFrame: nil)],
            trackIndex: track, atFrame: 0)
        #expect(h.editor.clipFor(id: placed.id)?.startFrame == 30)

        _ = try await h.runOK("attach_song", args: ["project_dir": dataRoot.path, "path": second.path, "replace": true])
        let current = try #require(h.editor.mediaManifest.songAnchorClip)
        #expect(current.id != placed.id && h.editor.clipFor(id: current.id)?.startFrame == 30)
        #expect(Set(h.editor.timeline.tracks.flatMap(\.clips).map(\.id)) == Set(inserted + [current.id]))
    }

    @Test("a new frame rate leaves the song clip the app's own", arguments: [false, true])
    func attachSongAfterFrameRateChange(undone: Bool) async throws {
        let (h, savedRoot, cleanup) = try scaffold()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let dataRoot = try h.openProject(dataRoot: savedRoot)
        let first = cleanup.appendingPathComponent("first.wav")
        let second = cleanup.appendingPathComponent("second.wav")
        try writeStub(first, frequency: 220)
        try writeStub(second, frequency: 880)
        _ = try await h.runOK("attach_song", args: ["project_dir": dataRoot.path, "path": first.path])
        let placed = try #require(h.editor.mediaManifest.songAnchorClip)
        let undo = UndoManager()
        h.editor.undoManager = undo
        h.editor.applyTimelineSettings(fps: h.editor.timeline.fps * 2, width: h.editor.timeline.width, height: h.editor.timeline.height)
        #expect(h.editor.clipFor(id: placed.id) != placed)
        if undone { undo.undo() }
        h.editor.undoManager = nil

        _ = try await h.runOK("attach_song", args: ["project_dir": dataRoot.path, "path": second.path, "replace": true])
        let current = try #require(h.editor.mediaManifest.songAnchorClip)
        #expect(h.editor.timeline.tracks.flatMap(\.clips).map(\.id) == [current.id])
    }

    @Test("choosing another song is one undoable step that keeps every clip on its file")
    func attachSongUndoRestoresTheFile() async throws {
        let (h, savedRoot, cleanup) = try scaffold()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let dataRoot = try h.openProject(dataRoot: savedRoot)
        let home = try #require(h.editor.workingRoot)
        let first = cleanup.appendingPathComponent("first.wav"), second = cleanup.appendingPathComponent("second.wav")
        try writeStub(first, frequency: 220)
        try writeStub(second, frequency: 880)
        let undo = UndoManager()
        undo.groupsByEvent = false
        h.editor.undoManager = undo

        /// Song name on disk and in the editor, checked against the files every reader uses.
        func requireSong(_ name: String) throws {
            let anchor = try #require(h.editor.mediaManifest.songAnchorAssetId)
            let asset = try #require(h.editor.mediaAssets.first { $0.id == anchor })
            #expect(asset.originalFilename == name)
            #expect(FileManager.default.fileExists(atPath: asset.url.path))
            #expect(h.editor.timeline.tracks.flatMap(\.clips).map(\.mediaRef) == [anchor])
            #expect(AudioProjectLayout.songFiles(dataRoot: dataRoot).map(\.lastPathComponent) == [name])
            let timeline = try JSONDecoder().decode(Timeline.self, from: Data(contentsOf: home.appendingPathComponent(Project.timelineFilename)))
            let manifest = try JSONDecoder().decode(MediaManifest.self, from: Data(contentsOf: home.appendingPathComponent(Project.manifestFilename)))
            #expect(timeline.tracks.flatMap(\.clips).map(\.mediaRef) == [anchor])
            #expect(manifest.songAnchorAssetId == anchor && manifest.entries.map(\.id).contains(anchor))
        }

        _ = try await h.runOK("attach_song", args: ["project_dir": dataRoot.path, "path": first.path])
        try requireSong("first.wav")
        _ = try await h.runOK("attach_song", args: ["project_dir": dataRoot.path, "path": second.path, "replace": true])
        try requireSong("second.wav")
        #expect(undo.undoActionName == "Choose Song")
        let later = h.addAsset()

        undo.undo()
        try requireSong("first.wav")
        #expect(h.editor.mediaAssets.contains { $0.id == later.id })
        undo.redo()
        try requireSong("second.wav")
        undo.undo()
        undo.undo()
        #expect(h.editor.mediaManifest.songAnchorAssetId == nil)
        #expect(h.editor.timeline.tracks.flatMap(\.clips).isEmpty)
        #expect(AudioProjectLayout.songFiles(dataRoot: dataRoot).isEmpty)
        undo.redo()
        try requireSong("first.wav")
    }

    @Test("undo brings the previous song back after Save As")
    func attachSongUndoSurvivesSaveAs() async throws {
        let (_, savedRoot, cleanup) = try scaffold()
        let package = FrameInventory.projectHome(of: savedRoot)
        try Fixtures.prepareProjectPackage(at: package)
        _ = try ProjectIdentity.uuid(for: package)
        let document = try await VideoProject.load(from: package, agentService: AgentService(refreshBackendStatusOnInit: false))
        let editor = document.editorViewModel
        defer {
            document.close()
            editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        document.prepareEditorSession(presentation: .editorSession)
        await document.generationRestorationTask?.value
        let executor = ToolExecutor(editor: editor, enforceHardGates: false)
        let undo = UndoManager()
        undo.groupsByEvent = false
        editor.undoManager = undo
        for (name, frequency) in [("first.wav", 220.0), ("second.wav", 880.0)] {
            let source = cleanup.appendingPathComponent(name)
            try writeStub(source, frequency: frequency)
            let dataRoot = try #require(editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) })
            let result = await executor.execute(name: "attach_song", args: ["project_dir": dataRoot.path, "path": source.path, "replace": true])
            #expect(!result.isError, "\(ToolHarness.textOf(result))")
        }
        let oldRoot = try #require(editor.workingRoot)

        let copy = cleanup.appendingPathComponent("Copy.ngv")
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            document.save(to: copy, ofType: VideoProject.typeIdentifier, for: .saveToOperation) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        document.fileURL = copy
        let root = try #require(editor.workingRoot)
        #expect(root != oldRoot && !FileManager.default.fileExists(atPath: oldRoot.path))

        for (name, redoes) in [("first.wav", false), ("second.wav", true), ("first.wav", false)] {
            if redoes { undo.redo() } else { undo.undo() }
            let anchor = try #require(editor.mediaManifest.songAnchorAssetId)
            let song = try #require(editor.mediaAssets.first { $0.id == anchor })
            #expect(song.originalFilename == name)
            #expect(song.url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/"))
            #expect(FileManager.default.fileExists(atPath: song.url.path))
            let dataRoot = try #require(DataRootResolver.dataRoot(of: root))
            #expect(AudioProjectLayout.songFiles(dataRoot: dataRoot).map(\.lastPathComponent) == [name])
        }
    }

    @Test("an undo that can't reach the previous song changes nothing")
    func attachSongUndoWithoutItsFile() async throws {
        let (h, savedRoot, cleanup) = try scaffold()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let dataRoot = try h.openProject(dataRoot: savedRoot)
        let first = cleanup.appendingPathComponent("first.wav"), second = cleanup.appendingPathComponent("second.wav")
        try writeStub(first, frequency: 220)
        try writeStub(second, frequency: 880)
        let undo = UndoManager()
        undo.groupsByEvent = false
        h.editor.undoManager = undo
        _ = try await h.runOK("attach_song", args: ["project_dir": dataRoot.path, "path": first.path])
        _ = try await h.runOK("attach_song", args: ["project_dir": dataRoot.path, "path": second.path, "replace": true])
        let media = try #require(h.editor.workingRoot).appendingPathComponent(Project.mediaDirectoryName)
        for stash in try FileManager.default.contentsOfDirectory(at: media, includingPropertiesForKeys: nil)
        where stash.lastPathComponent.hasPrefix(".song-undo-") {
            try FileManager.default.removeItem(at: stash)
        }
        let timeline = h.editor.timeline, manifest = h.editor.mediaManifest

        #expect(await h.runRaw("undo").isError)
        #expect(h.editor.timeline == timeline && h.editor.mediaManifest == manifest)
        #expect(AudioProjectLayout.songFiles(dataRoot: dataRoot).map(\.lastPathComponent) == ["second.wav"])
        #expect(h.editor.mediaPanelToast != nil)
    }

    @Test("attach_song preserves the current song when replacement staging fails")
    func attachSongFailedReplacementPreservesCurrentSong() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let first = cleanup.appendingPathComponent("first.wav")
        let second = cleanup.appendingPathComponent("second.wav")
        try writeStub(first, frequency: 220)
        try Data("not-audio".utf8).write(to: second)
        _ = try await h.runOK("attach_song", args: [
            "project_dir": dataRoot.path,
            "path": first.path,
        ])
        let audioDir = dataRoot.appendingPathComponent("audio", isDirectory: true)
        let before = try Data(contentsOf: audioDir.appendingPathComponent("first.wav"))
        let result = await h.runRaw("attach_song", args: [
            "project_dir": dataRoot.path,
            "path": second.path,
            "replace": true,
        ])

        #expect(result.isError)
        #expect(try Data(contentsOf: audioDir.appendingPathComponent("first.wav")) == before)
    }

    @Test("the explicit song anchor survives save and recovery reopen")
    func attachSongSurvivesSaveAndReopen() async throws {
        let cleanup = FileManager.default.temporaryDirectory
            .appendingPathComponent("song-reopen-\(UUID().uuidString)", isDirectory: true)
        let package = cleanup.appendingPathComponent("Project.ngv", isDirectory: true)
        let source = cleanup.appendingPathComponent("spine.wav")
        try Fixtures.prepareProjectPackage(at: package)
        _ = try ProjectScaffold.initProject(
            home: package,
            name: "reopen",
            mode: .beat
        )
        try writeStub(source)
        let h = ToolHarness()
        h.editor.projectURL = package
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let dataRoot = try #require(
            h.editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) }
        )
        let attached = try #require(try await h.runOK(
            "attach_song",
            args: ["project_dir": dataRoot.path, "path": source.path]
        ) as? [String: Any])
        let anchorRef = try #require(attached["asset_id"] as? String)
        let anchorId = try #require(
            h.editor.mediaAssets.first { $0.id.hasPrefix(anchorRef) }?.id
        )
        let key = try #require(h.editor.openWorkingCopyKey)

        try ProjectWorkingCopy.checkpoint(
            key: key,
            snapshot: .init(
                timeline: try JSONEncoder().encode(h.editor.timeline),
                manifest: try JSONEncoder().encode(h.editor.mediaManifest),
                generationLog: try JSONEncoder().encode(h.editor.generationLog),
                thumbnail: nil,
                chatSessionFiles: []
            )
        )
        try ProjectWorkingCopy.persist(key: key, to: package)
        ProjectWorkingCopy.discard(key: key)
        let reopened = try ProjectWorkingCopy.open(
            key: key,
            packageURL: package
        )
        let manifest = try JSONDecoder().decode(
            MediaManifest.self,
            from: Data(
                contentsOf: reopened.home.appendingPathComponent(
                    Project.manifestFilename
                )
            )
        )
        let timeline = try JSONDecoder().decode(
            Timeline.self,
            from: Data(
                contentsOf: reopened.home.appendingPathComponent(
                    Project.timelineFilename
                )
            )
        )

        #expect(manifest.songAnchorAssetId == anchorId)
        #expect(manifest.intakeRoleByAssetID[anchorId] == "song")
        #expect(manifest.entries.contains { $0.id == anchorId })
        let audioTracks = timeline.tracks.filter { $0.type == .audio }
        let audioClips = audioTracks.flatMap(\.clips)
        let anchoredClips = audioClips.filter {
            $0.mediaRef == anchorId && $0.startFrame == 0
        }
        #expect(anchoredClips.count == 1)
    }

    @Test("attach_song requires exactly one of media or path")
    func attachSongExclusiveSource() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        // Neither → error.
        #expect(await h.runRaw("attach_song", args: ["project_dir": dataRoot.path]).isError)
        // Both → error.
        #expect(await h.runRaw("attach_song", args: [
            "project_dir": dataRoot.path, "media": "x", "path": "/tmp/y.wav",
        ]).isError)
    }

    @Test("show_artifact yields a markdown envelope; nothing-yet for a fresh brief")
    func showArtifact() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let shown = try await h.runOK("show_artifact", args: ["project_dir": dataRoot.path, "gate": "brief"]) as? [String: Any]
        #expect(shown?["gate"] as? String == "brief")
        #expect(shown?["markdown"] is String)

        // An unknown gate never raises — it returns the "no display artifact" note.
        let unknown = try await h.runOK("show_artifact", args: ["project_dir": dataRoot.path, "gate": "nope"]) as? [String: Any]
        #expect((unknown?["markdown"] as? String)?.contains("no display artifact") == true)
    }
}
