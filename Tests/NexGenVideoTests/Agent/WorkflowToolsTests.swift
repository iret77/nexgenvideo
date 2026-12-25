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

    /// A throwaway scaffolded project; returns (harness, dataRoot, cleanup-root).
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
        let dataRoot = try ProjectScaffold.initProject(home: home, name: "demo", mode: .beat)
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

    // This unit fixture isolates Ledger transactions in the unversioned core Bible phase.
    private func openLedgerFixture(_ h: ToolHarness, savedRoot: URL) throws -> (root: URL, manager: UndoManager) {
        let store = YAMLArtifactStore(dataRoot: savedRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        for phase in coreGatePhases.prefix(while: { $0 != "bible" }) {
            GatesOperations.approve(&gates, phase: phase)
        }
        try store.save(gates, to: PipelineLayout.gatesFile)
        let home = FrameInventory.projectHome(of: savedRoot)
        try Fixtures.prepareProjectPackage(at: home)
        h.editor.projectURL = home
        let manager = UndoManager()
        h.editor.undoManager = manager
        let root = try #require(h.editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) })
        #expect(try ProjectStateBuilder.buildSnapshot(dataRoot: root).nextPhase == "bible")
        return (root, manager)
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

    private func hybridRoutingDependencies() -> (
        activation: ProviderActivation,
        candidates: ProductionRouteCandidateProvider
    ) {
        let modelID = "fixture-video-edit"
        let endpoint = "generate_video"
        let videoCaps = VideoCaps(
            durations: [6],
            resolutions: ["720p"],
            aspectRatios: ["16:9"],
            supportsFirstFrame: false,
            supportsLastFrame: false,
            maxReferenceImages: 0,
            maxReferenceVideos: 0,
            maxReferenceAudios: 0,
            maxTotalReferences: 0,
            maxCombinedVideoRefSeconds: nil,
            maxCombinedAudioRefSeconds: nil,
            framesAndReferencesExclusive: false,
            referenceTagNoun: "video",
            requiresSourceVideo: true,
            requiresReferenceImage: false
        )
        let resolvedVideo = ResolvedVideoOfferingCapabilitiesV1(
            videoCapabilities: videoCaps,
            supportsNativeAudio: false
        )
        let offer = ProviderOffer(
            provider: .higgsfield,
            transport: .mcp,
            providerRef: endpoint,
            modelParam: modelID,
            mcpMediaRoles: ["video"],
            productionInputPolicy: resolvedVideo.inputPolicy,
            resolvedVideoCapabilities: resolvedVideo
        )
        let offering = CatalogOfferingIdentity.make(
            offer: offer,
            modelID: modelID,
            modality: .video
        )
        let evidence = CapabilityEvidenceV1(
            sourceTitle: "Fixture MCP video-edit schema",
            observedAt: "2026-08-31T00:00:00Z",
            kind: .providerSchema,
            confidence: 1
        )
        let exactOrigin = ResolvedCapabilityOriginV1(
            kind: .exact,
            profileID: "fixture-video-edit"
        )
        let endpointOrigin = ResolvedCapabilityOriginV1(
            kind: .endpointOverlay,
            profileID: "fixture-video-edit-endpoint",
            endpointID: endpoint
        )
        func value<Value>(
            _ value: Value,
            semantics: CapabilityValueSemanticsV1 = .hardAPILimit,
            origin: ResolvedCapabilityOriginV1
        ) -> ResolvedCapabilityValueV1<Value>
        where Value: Codable & Sendable & Equatable {
            ResolvedCapabilityValueV1(
                value: value,
                semantics: semantics,
                origin: origin,
                evidence: [evidence]
            )
        }
        func fields(origin: ResolvedCapabilityOriginV1) -> ResolvedCapabilityFieldsV1 {
            ResolvedCapabilityFieldsV1(
                integers: [
                    CapabilityFieldIDV1.visibleCharacters: value(0, origin: origin),
                    CapabilityFieldIDV1.referenceImages: value(0, origin: origin),
                    CapabilityFieldIDV1.referenceVideos: value(0, origin: origin),
                    CapabilityFieldIDV1.referenceAudios: value(0, origin: origin),
                    CapabilityFieldIDV1.totalReferences: value(0, origin: origin),
                ],
                decimals: [
                    CapabilityFieldIDV1.durationMinimum: value(6.0, origin: origin),
                    CapabilityFieldIDV1.durationMaximum: value(6.0, origin: origin),
                ],
                booleans: [
                    CapabilityFieldIDV1.nativeAudio: value(false, origin: origin),
                    CapabilityFieldIDV1.firstFrame: value(false, origin: origin),
                    CapabilityFieldIDV1.lastFrame: value(false, origin: origin),
                    CapabilityFieldIDV1.sourceVideo: value(true, origin: origin),
                    CapabilityFieldIDV1.sourceVideoRequired: value(true, origin: origin),
                    CapabilityFieldIDV1.framesCountTowardImageReferenceLimit:
                        value(false, origin: origin),
                    CapabilityFieldIDV1.framesCountTowardTotalReferenceLimit:
                        value(false, origin: origin),
                ],
                strings: [
                    CapabilityFieldIDV1.modes: value(
                        ["video-to-video"],
                        semantics: .supportedSet,
                        origin: origin
                    ),
                    CapabilityFieldIDV1.aspectRatios: value(
                        ["16:9"],
                        semantics: .supportedSet,
                        origin: origin
                    ),
                    CapabilityFieldIDV1.resolutions: value(
                        ["720p"],
                        semantics: .supportedSet,
                        origin: origin
                    ),
                ],
                integerLists: [
                    CapabilityFieldIDV1.durationValues: value(
                        [6],
                        semantics: .supportedSet,
                        origin: origin
                    ),
                ]
            )
        }
        let capability = ResolvedOfferingCapabilityProfileV1(
            offering: offering,
            intrinsic: ResolvedCapabilityProfileV1(
                requestedIdentity: nil,
                resolvedIdentity: nil,
                defensiveProfileID: nil,
                researchNeeded: false,
                fields: fields(origin: exactOrigin)
            ),
            effective: ResolvedCapabilityProfileV1(
                requestedIdentity: nil,
                resolvedIdentity: nil,
                defensiveProfileID: nil,
                researchNeeded: false,
                fields: fields(origin: endpointOrigin)
            )
        )
        let editEntry = CatalogEntry(
            id: modelID,
            kind: .video,
            displayName: "Fixture Video Edit",
            allowedEndpoints: [endpoint],
            responseShape: .video,
            uiCapabilities: .video(videoCaps),
            offers: [offer],
            resolvedOfferingCapabilities: [capability]
        )
        let catalog = ModelCatalog()
        catalog.load(entries: ModelCatalog.launchEntries + [editEntry])
        catalog.applyDiscovered([editEntry], for: .higgsfield)
        catalog.setProviderDiscoveryState(.ready(modelCount: 1), for: .higgsfield)
        let activation = ProviderActivation(active: [
            ProviderActivation.Key(provider: .fal, transport: .api),
            ProviderActivation.Key(provider: .higgsfield, transport: .mcp),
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

    private func recordLegacyLineage(_ phase: String, dataRoot: URL) throws {
        try PipelineLineageStore.record(phase: phase,
            snapshot: MusicvideoPipelineLineage.snapshot(phase: phase, dataRoot: dataRoot), dataRoot: dataRoot)
    }

    private func minimalShotlist(
        project: String = "demo",
        keyframeStrategy: KeyframeStrategy = .start,
        productionPlan: ShotProductionPlan? = nil,
        generator: String = "test",
        duration: Double = 4
    ) throws -> Shotlist {
        let shot = try Shot(
            id: "s001", section: "verse", timeStart: 0.0, timeEnd: duration, durationS: duration,
            type: .performance, description: "d", visualPrompt: "p", mood: "m",
            keyframeStrategy: keyframeStrategy,
            productionPlan: productionPlan
        )
        let song = try Song(title: "t", audioPath: "a.wav", analysisPath: "an.json", bpm: 120.0, durationS: duration)
        return try Shotlist(
            schema_: shotlistSchemaVersion, mode: .section, project: project, song: song,
            generated: "2026-01-01", generator: generator, shots: [shot]
        )
    }

    private func generatedExecutionShotInput(
        id: String = "s001",
        duration: Double = 14,
        firstFrame: Bool = true
    ) -> [String: Any] {
        var input: [String: Any] = [
            "id": id,
            "source_mode": ExecutionSourceModeV1.generated.rawValue,
            "start_state": [
                "summary": "The shot begins.",
                "entity_state_ids": [],
            ],
            "end_state": [
                "summary": "The shot ends.",
                "entity_state_ids": [],
            ],
            "blocking": [],
            "timed_action_beats": [],
            "acceptance": [[
                "id": "accept-\(id)",
                "requirement": "Keep the composition intact.",
                "severity": "required",
            ]],
            "generation_requirement": [
                "modality_id": CapabilityModalityV1.video.rawValue,
                "mode_ids": [firstFrame ? "image-to-video" : "text-to-video"],
                "duration": [
                    "minimum_seconds": duration,
                    "maximum_seconds": duration,
                    "allows_automatic": false,
                ],
                "requires_output_audio": false,
            ],
            "core_inputs": firstFrame
                ? ["first_frame_mode_id": "image-to-video"]
                : [:],
            "reference_demands": [],
        ]
        if firstFrame {
            input["conditioning"] = [
                "strategy": ConditioningStrategyKindV1.firstFrame.rawValue,
                "rationale": "Start from the approved first frame.",
                "mode_ids": ["image-to-video"],
            ]
        }
        return input
    }

    private func importedExecutionShotInput(id: String = "s001") -> [String: Any] {
        [
            "id": id,
            "source_mode": ExecutionSourceModeV1.imported.rawValue,
            "start_state": [
                "summary": "The shot begins.",
                "entity_state_ids": [],
            ],
            "end_state": [
                "summary": "The shot ends.",
                "entity_state_ids": [],
            ],
            "blocking": [],
            "timed_action_beats": [],
            "acceptance": [[
                "id": "accept-\(id)",
                "requirement": "Keep the composition intact.",
                "severity": "required",
            ]],
            "primary_action": "The performer enters the yard.",
            "camera": ["movement_id": "static"],
            "continuity_locks": [],
            "renderability": "green",
            "risks": [],
        ]
    }

    private func executionShotInput(_ shot: Shot) -> [String: Any] {
        var result: [String: Any] = [
            "id": shot.id,
            "source_mode": shot.sourceMode.rawValue,
            "start_state": [
                "summary": "The shot begins.",
                "entity_state_ids": [],
            ],
            "end_state": [
                "summary": "The shot ends.",
                "entity_state_ids": [],
            ],
            "blocking": [],
            "timed_action_beats": [],
            "acceptance": [[
                "id": "accept-\(shot.id)",
                "requirement": "Keep the composition intact.",
                "severity": "required",
            ]],
        ]
        switch shot.sourceMode {
        case .generated, .aiEnhanced:
            var coreInputs: [String: Any] = [:]
            let modeIDs: [String]
            if shot.sourceMode == .aiEnhanced {
                modeIDs = ["video-to-video"]
                coreInputs["source_video_mode_id"] = "video-to-video"
            } else if shot.chainWithPreviousEnd {
                modeIDs = ["image-to-video"]
                coreInputs["predecessor_last_frame_mode_id"] = "image-to-video"
            } else if shot.keyframeStrategy != .none {
                modeIDs = ["image-to-video"]
                coreInputs["first_frame_mode_id"] = "image-to-video"
                if shot.keyframeStrategy == .startEnd {
                    coreInputs["last_frame_mode_id"] = "image-to-video"
                }
            } else {
                modeIDs = ["text-to-video"]
            }
            result["generation_requirement"] = [
                "modality_id": CapabilityModalityV1.video.rawValue,
                "mode_ids": modeIDs,
                "duration": [
                    "minimum_seconds": Double(CutHandles.orderableGrossDuration(for: shot, forceAll: true)),
                    "maximum_seconds": Double(CutHandles.orderableGrossDuration(for: shot, forceAll: true)),
                    "allows_automatic": false,
                ],
                "requires_output_audio": false,
            ]
            result["core_inputs"] = coreInputs
            if shot.sourceMode == .generated {
                result["reference_demands"] = []
            }
        case .imported:
            result["primary_action"] = "The performer enters the yard."
            result["camera"] = ["movement_id": "static"]
            result["continuity_locks"] = []
            result["renderability"] = "green"
            result["risks"] = []
        }
        return result
    }

    private func publishExecutionShotlist(
        _ shotlist: Shotlist,
        dataRoot: URL,
        finalResolution: VideoResolution = .res1080p
    ) throws -> [PipelineExecutionShotInput] {
        let audioURL = dataRoot.appendingPathComponent(shotlist.song.audioPath)
        let analysisURL = dataRoot.appendingPathComponent(shotlist.song.analysisPath)
        for (url, bytes) in [
            (audioURL, Data("audio".utf8)),
            (analysisURL, Data("{}".utf8)),
            (
                PipelineLayout.url(PipelineLayout.productionDesignFile, in: dataRoot),
                Data("production design".utf8)
            ),
            (
                PipelineLayout.url(PipelineLayout.treatmentCurrentFile, in: dataRoot),
                Data("treatment".utf8)
            ),
            (
                PipelineLayout.url(PipelineLayout.storyboardCurrentFile, in: dataRoot),
                Data("storyboard".utf8)
            ),
        ] {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try bytes.write(to: url, options: .atomic)
        }
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        try store.save(
            try Brief(
                project: shotlist.project,
                generated: "2026-08-31T00:00:00Z",
                mission: .demo,
                targetPlatform: "Test",
                aspectRatio: .landscape16x9,
                projectMode: Mode.section.rawValue,
                conceptType: .abstract,
                visualMedium: .animation2d,
                visualMediumNotes: "Flat 2D animation",
                figures: .none,
                lyricsIntegration: .metaphorical,
                finalResolution: finalResolution
            ),
            to: PipelineLayout.briefFile
        )
        try store.save(
            try Bible(
                project: shotlist.project,
                generated: "2026-08-31T00:00:00Z",
                generator: "test"
            ),
            to: PipelineLayout.bibleFile
        )
        let objects = shotlist.shots.map(executionShotInput)
        let inputs = try JSONDecoder().decode(
            [PipelineExecutionShotInput].self,
            from: JSONSerialization.data(withJSONObject: objects, options: [.sortedKeys])
        )
        _ = try PipelineShotlistWriter.write(
            shotlist,
            executionInputs: inputs,
            referenceCheck: .activatedRoutes([], discoveryComplete: true),
            dataRoot: dataRoot,
            declaredPack: nil,
            declaredProductionContract: nil
        )
        return inputs
    }

    private func prepareNativeSourceExecution(
        dataRoot: URL,
        chainedSuccessor: Bool = false,
        finalResolution: VideoResolution = .res1080p
    ) throws -> [PipelineExecutionShotInput] {
        let plan = try ShotProductionPlan(
            primaryAction: "Hold the composition.",
            cameraMovement: .static,
            renderability: .green
        )
        let shots = try [
            Shot(
                id: "s001",
                section: "one",
                timeStart: 0,
                timeEnd: 4,
                durationS: 4,
                type: .performance,
                description: "First shot",
                visualPrompt: "First frame",
                mood: "calm",
                keyframeStrategy: .none,
                productionPlan: plan
            ),
            Shot(
                id: "s002",
                section: "two",
                timeStart: 4,
                timeEnd: 8,
                durationS: 4,
                type: .performance,
                description: "Second shot",
                visualPrompt: "Second frame",
                mood: "calm",
                keyframeStrategy: .none,
                chainWithPreviousEnd: chainedSuccessor,
                productionPlan: plan
            ),
        ]
        let shotlist = try Shotlist(
            schema_: shotlistSchemaVersion,
            mode: .section,
            project: "demo",
            song: try Song(
                title: "Song",
                audioPath: "audio/song.wav",
                analysisPath: "analysis/song.json",
                bpm: 120,
                durationS: 8
            ),
            generated: "2026-08-31T00:00:00Z",
            generator: "test",
            shots: shots
        )
        return try publishExecutionShotlist(
            shotlist,
            dataRoot: dataRoot,
            finalResolution: finalResolution
        )
    }

    private func recursiveFileBytes(in root: URL) throws -> [String: Data] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return [:] }
        var result: [String: Data] = [:]
        for case let url as URL in enumerator {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                continue
            }
            let path = String(url.path.dropFirst(root.path.count + 1))
            result[path] = try Data(contentsOf: url)
        }
        return result
    }

    private func addGeneratedVideo(
        _ id: String,
        at url: URL,
        to harness: ToolHarness,
        dataRoot: URL,
        model: String = "video-model",
        sourceVideoAssetId: String? = nil,
        shotId: String = "s001",
        currentRouting: PipelineProductionRouteSelection? = nil
    ) throws {
        try Data(id.utf8).write(to: url)
        let shot = try #require(
            try loadShotlist(dataRoot: dataRoot)?.shots.first {
                $0.id == shotId
            }
        )
        let requirements = shot.videoProductionPromptRequirements
            .joined(separator: ". ")
        let prompt = "Compiled provider prompt for \(id)."
            + (requirements.isEmpty ? "" : " \(requirements)")
        let selectedModel = currentRouting?.modelID ?? model
        let selectedRequirement = currentRouting?.requirement
        let duration = Int(
            (selectedRequirement?.duration?.preferredSeconds
                ?? selectedRequirement?.duration?.minimumSeconds
                ?? selectedRequirement?.duration?.maximumSeconds
                ?? 4).rounded()
        )
        var input = GenerationInput(
            prompt: prompt,
            model: selectedModel,
            duration: duration,
            aspectRatio: selectedRequirement?.aspectRatio ?? "16:9",
            resolution: selectedRequirement?.resolution
        )
        input.videoDuration = .seconds(duration)
        input.generateAudio = selectedRequirement?.requiresOutputAudio ?? false
        input.promptShotId = shotId
        input.promptProjectKey = dataRoot.standardizedFileURL
            .resolvingSymlinksInPath().path
        input.promptShotFingerprint = try PromptCompiler.shotFingerprint(shot)
        if let currentRouting {
            let (proof, submitted) = try currentRoutingProof(
                currentRouting,
                harness: harness,
                dataRoot: dataRoot
            )
            let grouped = Dictionary(
                grouping: submitted,
                by: { ProductionIdentifierNormalizerV1.canonical($0.semanticJobID) }
            )
            input.sourceVideoAssetId = grouped[
                CoreReferenceSemanticJobIDV1.sourceVideo
            ]?.first?.mediaAssetID
            input.startFrameAssetId = (
                grouped[CoreReferenceSemanticJobIDV1.predecessorLastFrame]
                    ?? grouped[CoreReferenceSemanticJobIDV1.firstFrame]
            )?.first?.mediaAssetID
            input.endFrameAssetId = grouped[
                CoreReferenceSemanticJobIDV1.lastFrame
            ]?.first?.mediaAssetID
            let ordinary = submitted.filter {
                ![
                    CoreReferenceSemanticJobIDV1.sourceVideo,
                    CoreReferenceSemanticJobIDV1.firstFrame,
                    CoreReferenceSemanticJobIDV1.predecessorLastFrame,
                    CoreReferenceSemanticJobIDV1.lastFrame,
                ].contains(ProductionIdentifierNormalizerV1.canonical($0.semanticJobID))
            }
            input.referenceImageAssetIds = ordinary.filter {
                $0.modalityID == AssetPhysicalModalityV1.image.rawValue
            }.map(\.mediaAssetID)
            input.referenceVideoAssetIds = ordinary.filter {
                $0.modalityID == AssetPhysicalModalityV1.video.rawValue
            }.map(\.mediaAssetID)
            input.referenceAudioAssetIds = ordinary.filter {
                $0.modalityID == AssetPhysicalModalityV1.audio.rawValue
            }.map(\.mediaAssetID)
            input.productionRouting = proof
        } else {
            input.sourceVideoAssetId = sourceVideoAssetId
            input.productionRouting = PipelineProductionRoutingTests.generationInput(
                requirement: ProductionRequirementV1(
                    modalityID: CapabilityModalityV1.video.rawValue,
                    modeIDs: ["text-to-video"],
                    visibleEntityCount: 0,
                    duration: RequestedDurationV1(
                        preferredSeconds: 4,
                        minimumSeconds: 4,
                        maximumSeconds: 4
                    ),
                    aspectRatio: "16:9",
                    requiresOutputAudio: false
                ),
                modelID: model,
                projectID: "demo",
                shotID: shotId
            ).productionRouting
        }
        harness.editor.mediaAssets.append(
            MediaAsset(
                id: id,
                url: url,
                type: .video,
                name: id,
                generationInput: input
            )
        )
    }

    private func currentRoutingProof(
        _ selection: PipelineProductionRouteSelection,
        harness: ToolHarness,
        dataRoot: URL
    ) throws -> (
        ProductionGenerationRoutingProofV1,
        [ProductionGenerationRoutingBindingV1]
    ) {
        let offeringCapabilities = try #require(
            selection.target.binding?.resolvedVideoCapabilities
        )
        let (assetGraph, demandSet, _) = try PipelineProductionInputsWriter.load(
            shotID: selection.route.shotID,
            dataRoot: dataRoot
        )
        let submitted = try selection.referencePlan.bindings.map { binding in
            let plannedURL = try ProjectLocalFile.requireHash(
                binding.sha256,
                at: binding.path,
                dataRoot: dataRoot
            ).standardizedFileURL.resolvingSymlinksInPath()
            let media = try #require(harness.editor.mediaAssets.first {
                $0.url.standardizedFileURL.resolvingSymlinksInPath() == plannedURL
            })
            return ProductionGenerationRoutingBindingV1(
                demandID: binding.demandID,
                graphAssetID: binding.assetID,
                graphAssetVersion: binding.assetVersion,
                mediaAssetID: media.id,
                path: binding.path,
                sha256: binding.sha256,
                modalityID: binding.modality.rawValue,
                semanticJobID: binding.semanticJobID,
                inputSlotID: binding.inputSlotID,
                modeID: binding.modeID
            )
        }
        let capabilitiesData = try ReferencePlanCanonicalCodecV2.encode(
            offeringCapabilities
        )
        let proof = ProductionGenerationRoutingProofV1(
            projectID: selection.route.projectID,
            shotID: selection.route.shotID,
            modelID: selection.modelID,
            providerID: selection.target.provider.rawValue,
            transportID: selection.target.transport.rawValue,
            endpointID: selection.target.endpoint,
            modelParam: selection.target.binding?.modelParam,
            offeringID: selection.route.offering.offeringID,
            requirement: selection.requirement,
            route: selection.route,
            referencePlan: selection.referencePlan,
            routeArtifactSHA256: selection.routeArtifactSHA256,
            requirementSHA256: selection.route.requirementSHA256,
            capabilitiesSHA256: selection.route.capabilitiesSHA256,
            routeSHA256: selection.route.routeSHA256,
            referencePlanSHA256: selection.referencePlanSHA256,
            orderedBindingsSHA256: selection.orderedBindingsSHA256,
            orderedBindings: submitted,
            offeringCapabilities: offeringCapabilities,
            offeringCapabilitiesSHA256: FileDigest.sha256(of: capabilitiesData),
            historicalAssetGraph: assetGraph,
            historicalDemandSet: demandSet
        )
        return (proof, submitted)
    }

    private func addSourceVideo(
        _ id: String,
        at url: URL,
        to harness: ToolHarness
    ) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(id.utf8).write(to: url)
        harness.editor.mediaAssets.append(
            MediaAsset(
                id: id,
                url: url,
                type: .video,
                name: id
            )
        )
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

    private func writeApprovableBible(dataRoot: URL) throws {
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        try store.save(
            try Brief(
                project: "demo",
                generated: "2026-07-26T00:00:00Z",
                mission: .demo,
                targetPlatform: "YouTube",
                aspectRatio: .landscape16x9,
                projectMode: "section",
                budgetEur: 50,
                conceptType: .narrative,
                visualMedium: .animation2d,
                visualMediumNotes: "restrained hand-drawn animation",
                tone: [.quiet],
                figures: .none,
                lyricsIntegration: .metaphorical
            ),
            to: PipelineLayout.briefFile
        )
        try store.save(
            try ProductionDesign(
                project: "demo",
                generated: "2026-07-26T00:00:00Z",
                generator: "test",
                visualMedium: .animation2d,
                visualMediumNotes: "restrained hand-drawn animation",
                colorScript: ["intro": "Muted blue dawn."]
            ),
            to: "production_design/production_design.yaml"
        )
        let steps = try (1...4).map { index in
            try Step(
                id: "intro.\(String(format: "%02d", index))",
                function: index == 1 ? .transition : .story,
                subject: "The performer holds opening pose \(index).",
                camera: "Wide static frame.",
                settingHint: "yard, from the gate",
                locationViewRequest: "wide",
                framing: "wide",
                cameraSetup: [
                    "height": "eye_level",
                    "angle": "frontal",
                    "lens_hint": "wide",
                ]
            )
        }
        try StoryboardStore.save(
            try Storyboard(
                meta: try StoryboardMeta(
                    project: "demo",
                    version: 1,
                    generated: "2026-07-26T00:00:00Z",
                    summaryOneline: "A restrained dawn."
                ),
                sections: [
                    try Section(
                        id: "intro",
                        label: "intro",
                        timeStart: 0,
                        timeEnd: 4,
                        energy: "low",
                        function: "aufbau",
                        steps: steps
                    ),
                ]
            ),
            to: dataRoot
        )

        let anchor = dataRoot.appendingPathComponent("bible/yard-wide.png")
        try FileManager.default.createDirectory(
            at: anchor.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FullflowAcceptanceFixture.writeReference(to: anchor)
        try store.save(
            try Bible(
                project: "demo",
                generated: "2026-07-26T00:00:00Z",
                generator: "test",
                look: LookGuide(style: "restrained hand-drawn animation"),
                locations: [
                    try Location(
                        id: "yard",
                        name: "Schoolyard",
                        visualPrompt: "A quiet schoolyard at blue hour.",
                        sheets: ["wide": "bible/yard-wide.png"]
                    ),
                ]
            ),
            to: PipelineLayout.bibleFile
        )
        try savePipelineAssetProof(
            PipelineAssetProof(
                project: "demo",
                scope: "bible",
                entries: [
                    "bible/yard-wide.png": PipelineAssetProofEntry(
                        path: "bible/yard-wide.png",
                        sha256: try FileDigest.sha256(of: anchor),
                        providerPrompt: "Compiled sheet prompt",
                        generationModel: "image-model",
                        sourceMediaId: "generated-sheet"
                    ),
                ]
            ),
            dataRoot: dataRoot
        )
        try MusicvideoGateChecks.requireRealBible(dataRoot: dataRoot)
    }

    private struct LegacyLocationPack: Pack {
        let name: String
        let version = "0.5.16"
        var manifest: PackManifest { .init(id: name, displayName: "Legacy Music Video fixture", tagline: "") }
        var starters: [PackStarter] { [] }
        func register(_ registry: EngineRegistry) {
            let id = name
            registry.registerWiringProbe { PackWiring.token(pack: id, nonce: $0) }
            registry.registerGateRequirement("storyboard") { try MusicvideoGateChecks.requireRealStoryboard(dataRoot: $0) }
            registry.registerGateRequirement("bible") { try MusicvideoGateChecks.requireRealBible(dataRoot: $0) }
        }
    }

    private func activateLegacyLocations(dataRoot: URL) throws -> ProjectPackBinding {
        let pack = LegacyLocationPack(name: "legacy-locations-" + UUID().uuidString.lowercased())
        PackCatalog.register(pack)
        let phases = ["storyboard", "bible"].enumerated().map { index, phase in
            ResolvedPhaseContract.Phase(declaration: .init(id: phase, executionIndex: index,
                dependencies: index == 0 ? [] : ["storyboard"], roles: [.canonicalWriter, .reviewGate],
                selectors: .init(artifact: "host." + phase, writer: "host." + phase + "_writer", gate: "registry." + phase),
                capabilities: .init(phaseBound: [phase == "storyboard" ? "write_storyboard" : "write_bible"], supporting: []),
                instructions: phase + ".md"),
                phaseBoundCapabilities: [phase == "storyboard" ? .writeStoryboard : .writeBible], supportingCapabilities: [],
                nativeLineageProvider: nil, nativeArtifactProvider: nil, nativeLineageRequiresRecord: false)
        }
        PhaseContractStore.register(.init(packID: pack.name, packVersion: pack.version, engineContract: 11,
            historicalCompatibility: true, manifest: .init(contractID: "musicvideo.pipeline.v1", packID: pack.name,
                resourceRoot: "Legacy", hardStepsManifestID: "hardsteps/1.0", display: .init(title: "Legacy"),
                phases: phases.map(\.declaration)), hardSteps: .empty, resourceRoot: dataRoot, phases: phases))
        let binding = try #require(ProjectPackBinding(id: pack.name, version: pack.version, projectSchema: pack.name + "/2.0.0"))
        try ProjectPluginSettings.setActivePlugin(binding, projectURL: FrameInventory.projectHome(of: dataRoot))
        return binding
    }

    @Test("References maps 26 legacy settings through the writer and native approval without changing approved Storyboard")
    func resolvesHistoricalStoryboardLocations() async throws {
        let (h, root, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        try writeApprovableBible(dataRoot: root)
        let binding = try activateLegacyLocations(dataRoot: root)
        defer { PhaseContractStore.remove(packID: binding.id) }
        var board = try #require(try StoryboardStore.load(dataRoot: root))
        let template = try #require(board.allSteps().first)
        let ids = ["main_street", "sheriff_office", "desert_cliff"]
        let views = ["wide", "reverse", "detail"]
        board.sections = try ids.enumerated().map { index, id in
            var section = try #require(board.sections.first)
            section.id = id
            section.steps = (1...(index == 2 ? 8 : 9)).map { number in
                var step = template
                step.id = "\(id).\(String(format: "%02d", number))"
                step.settingHint = "\(id) angle \(number), at sunset"
                step.locationViewRequest = views[(number - 1) % views.count]
                return step
            }
            return section
        }
        let current = try StoryboardStore.save(board, to: root)
        let bytes = try Data(contentsOf: current)
        let store = YAMLArtifactStore(dataRoot: root)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        gates.set("storyboard", Gate(approved: true, approvedAt: "2026-07-26T00:00:00Z", approvedBy: "user"))
        try store.save(gates, to: PipelineLayout.gatesFile)
        let approved = gates.get("storyboard")
        let registry = PackCatalog.registry(activePack: binding.id)
        let rawGate = try #require(registry.gateRequirements["bible"])
        #expect(throws: PhaseArtifactFailure.self) { try rawGate(root) }
        let locations: [[String: Any]] = ids.enumerated().map { index, id in
            ["id": id, "name": id.replacingOccurrences(of: "_", with: " "), "visual_prompt": "A western location.",
             "attributes": [], "reference_images": [], "sheets": views.map { ["view": $0, "path": "bible/yard-wide.png"] },
             "view_purpose": [], "zones": [], "scene3d": ["panorama": "", "provider": "", "povs": []],
             "storyboard_settings": (1...(index == 2 ? 8 : 9)).map { "\(id)_angle_\($0)" }]
        }
        var args: [String: Any] = ["project_dir": root.path, "look": ["style": "restrained hand-drawn animation"],
            "characters": [], "ensembles": [], "props": [], "locations": locations]
        var unmapped = locations
        unmapped[0]["storyboard_settings"] = Array((1...8).map { "main_street_angle_\($0)" })
        var duplicate = locations
        duplicate[1]["storyboard_settings"] = ["main_street_angle_1"] + (1...9).map { "sheriff_office_angle_\($0)" }
        var unknown = locations
        unknown[0]["storyboard_settings"] = ["unknown_setting"]
        for invalidMapping in [unmapped, duplicate, unknown] {
            args["locations"] = invalidMapping
            h.executor.resetPipelineRepairAttempts()
            let rejected = await h.runRaw("write_bible", args: args)
            #expect(rejected.isError)
        }
        var missingView = locations
        missingView[0]["sheets"] = [["view": "wide", "path": "bible/yard-wide.png"]]
        args["locations"] = missingView
        let invalid = await h.runRaw("write_bible", args: args)
        #expect(invalid.isError && ToolHarness.textOf(invalid).contains("reverse"))
        h.executor.resetPipelineRepairAttempts()
        args["locations"] = locations
        try ImageVerdictFixture.saveMatches(path: "bible/yard-wide.png", subjects: ids.flatMap { id in
            views.map { ImageVerdictV1.Subject(kind: .location, entityID: id, name: id, view: $0) }
        }, dataRoot: root)
        _ = try await h.runOK("write_bible", args: args)
        let mapped = try #require(try loadBible(dataRoot: root))
        #expect(mapped.locations.map { $0.attributes[StoryboardLocationMapping.attribute]?.components(separatedBy: "\n").count } == [9, 9, 8])
        let gate = try #require(try PhaseContractRuntime.gateRequirement(activePack: binding.id, phase: "bible", registry: registry))
        try gate(root)
        #expect(throws: PhaseArtifactFailure.self) { try rawGate(root) }
        let home = FrameInventory.projectHome(of: root)
        try await NativeGateWriter.approve(projectDir: home, phase: "bible", declaredPack: binding.id,
            declaredBinding: binding,
            declaredProductionContract: nil, executionCoordinator: h.editor.pipelinePhaseRunCoordinator)
        let after = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        #expect(after.get("bible").approved)
        #expect(after.get("storyboard") == approved)
        #expect(try Data(contentsOf: root.appendingPathComponent(PipelineLayout.storyboardCurrentFile)) == bytes)
        #expect(try Data(contentsOf: current) == bytes)
        try StoryboardLocationPlan.requireForApproval(dataRoot: root)
        for (index, view) in views.enumerated() {
            var incomplete = mapped
            incomplete.locations[index].sheets.removeValue(forKey: view)
            try store.save(incomplete, to: PipelineLayout.bibleFile)
            #expect(throws: PhaseArtifactFailure.self) { try gate(root) }
            #expect(throws: PhaseArtifactFailure.self) { try rawGate(root) }
        }
    }

    @Test("Legacy normal approval rejects absent plans and rechecks every section independently of writer validation")
    func legacyStoryboardLocationApproval() async throws {
        let (h, root, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        try writeApprovableBible(dataRoot: root)
        _ = try writeMeasuredAnalysis(dataRoot: root)
        _ = try h.executor.writeAnalysisInterpretationTool(h.editor, [
            "project_dir": root.path, "tempo_multiplier": 1.0,
            "section_labels": [["index": 0, "label": "intro", "confidence": 1.0],
                               ["index": 1, "label": "verse", "confidence": 1.0]],
            "anomalies": [], "overall_character": "A measured opening followed by a verse.",
        ])
        let binding = try activateLegacyLocations(dataRoot: root)
        defer { PhaseContractStore.remove(packID: binding.id) }
        var board = try #require(try StoryboardStore.load(dataRoot: root))
        var verse = board.sections[0]
        verse.id = "verse"; verse.label = "verse"; verse.timeStart = 4; verse.timeEnd = 12
        verse.steps = verse.steps.enumerated().map { index, original in
            var step = original
            step.id = "verse.\(String(format: "%02d", index + 1))"
            return step
        }
        board.sections.append(verse)
        _ = try StoryboardStore.save(board, to: root)
        let registry = PackCatalog.registry(activePack: binding.id)
        let rawGate = try #require(registry.gateRequirements["storyboard"])
        try rawGate(root)
        let home = FrameInventory.projectHome(of: root)
        let readiness = await NativeGateWriter.controlReadiness(projectDir: home, phase: "storyboard",
            declaredPack: binding.id, declaredBinding: binding, declaredProductionContract: nil, executionCoordinator: h.editor.pipelinePhaseRunCoordinator)
        #expect(!readiness.approval.isReady)
        #expect(readiness.approval.blocker?.contains("planned_location_ids") == true)
        var proposal = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(board)) as? [String: Any])
        proposal.removeValue(forKey: "schema"); proposal.removeValue(forKey: "meta")
        proposal["origin"] = "agent_proposal"; proposal["summary_oneline"] = "Two measured sections."
        proposal["project_dir"] = root.path
        var sections = try #require(proposal["sections"] as? [[String: Any]])
        for index in sections.indices {
            var steps = try #require(sections[index]["steps"] as? [[String: Any]])
            for i in steps.indices { steps[i]["setting_hint"] = "yard"; steps[i]["character_view_request"] = [] }
            sections[index]["steps"] = steps
        }
        proposal["sections"] = sections
        let before = try Data(contentsOf: root.appendingPathComponent(PipelineLayout.storyboardCurrentFile))
        let missingPlan = await h.runRaw("write_storyboard", args: proposal)
        #expect(missingPlan.isError && ToolHarness.textOf(missingPlan).contains("planned_location_ids"))
        for plan in [NSNull(), [], ["Yard"], ["yard", "yard"], ["street"]] as [Any] {
            proposal["planned_location_ids"] = plan
            h.executor.resetPipelineRepairAttempts()
            let rejected = await h.runRaw("write_storyboard", args: proposal)
            #expect(rejected.isError)
            #expect(try Data(contentsOf: root.appendingPathComponent(PipelineLayout.storyboardCurrentFile)) == before)
        }
        proposal["planned_location_ids"] = ["yard"]
        var proseSections = sections
        var proseSteps = try #require(proseSections[1]["steps"] as? [[String: Any]])
        proseSteps[3]["setting_hint"] = "yard, at sunset"
        proseSections[1]["steps"] = proseSteps
        proposal["sections"] = proseSections
        h.executor.resetPipelineRepairAttempts()
        let prose = await h.runRaw("write_storyboard", args: proposal)
        #expect(prose.isError && ToolHarness.textOf(prose).contains("verse.04"))
        #expect(try Data(contentsOf: root.appendingPathComponent(PipelineLayout.storyboardCurrentFile)) == before)
        proposal["sections"] = sections
        h.executor.resetPipelineRepairAttempts()
        _ = try await h.runOK("write_storyboard", args: proposal)
        let written = try #require(try StoryboardStore.load(dataRoot: root))
        #expect(written.sections.map(\.steps.count) == [4, 4])
        #expect(try StoryboardLocationPlan.read(dataRoot: root)?.ids == ["yard"])
        let canonical = root.appendingPathComponent(PipelineLayout.storyboardCurrentFile)
        let version = root.appendingPathComponent(PipelineLayout.storyboardVersionFile(written.meta.version))
        let valid = try Data(contentsOf: canonical)
        #expect(try Data(contentsOf: version) == valid)
        let gate = try #require(try PhaseContractRuntime.gateRequirement(activePack: binding.id, phase: "storyboard", registry: registry))
        for hint in ["yard, at sunset", "street"] {
            let tampered = Data(String(decoding: valid, as: UTF8.self).replacingOccurrences(of: "setting_hint: yard", with: "setting_hint: " + hint).utf8)
            #expect(tampered != valid)
            try tampered.write(to: canonical); try tampered.write(to: version)
            try rawGate(root)
            #expect(throws: GateBlocked.self) { try gate(root) }
        }
        try valid.write(to: canonical); try valid.write(to: version)
        try await NativeGateWriter.approve(projectDir: home, phase: "storyboard", declaredPack: binding.id,
            declaredBinding: binding,
            declaredProductionContract: nil, executionCoordinator: h.editor.pipelinePhaseRunCoordinator)
        #expect(try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile).get("storyboard").approved)
    }

    // MARK: - init_project → get_project_state

    @Test("init_project scaffolds a project and get_project_state matches the state.json golden keys")
    func initThenState() async throws {
        let (h, _, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }

        // init_project into a fresh home, then read its state.
        let freshHome = cleanup.appendingPathComponent("fresh", isDirectory: true)
        let initJSON = try await h.runOK("init_project", args: [
            "home_dir": freshHome.path, "name": "basic-project",
        ]) as? [String: Any]
        #expect(initJSON?["created"] as? Bool == true)
        #expect(initJSON?["project"] as? String == "basic-project")
        let dataRoot = try #require(initJSON?["data_root"] as? String)

        let state = try await h.runOK("get_project_state", args: ["project_dir": dataRoot]) as? [String: Any]
        // The committed golden's top-level keys (Tests/NexGenEngineTests/Goldens/basic-project/state.json).
        for key in ["project", "mode", "budget_eur", "budget_spent_eur", "budget_remaining_eur", "phases", "next_phase"] {
            #expect(state?[key] != nil, "state missing key \(key)")
        }
        #expect(state?["project"] as? String == "basic-project")
        #expect(state?["mode"] as? String == "beat")
        #expect(state?["next_phase"] as? String == "project_init")
        let phases = try #require(state?["phases"] as? [[String: Any]])
        #expect(phases.first?["phase"] as? String == "project_init")
        #expect(phases.first?["state"] as? String == "pending")
    }

    @Test("init_project on an existing project errors, not crashes")
    func initTwiceErrors() async throws {
        let (h, _, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let home = cleanup.appendingPathComponent("dupe", isDirectory: true)
        _ = try await h.runOK("init_project", args: ["home_dir": home.path, "name": "x"])
        let result = await h.runRaw("init_project", args: ["home_dir": home.path, "name": "x"])
        #expect(result.isError)
    }

    @Test("init_project redirects an open saved package to its working copy")
    func initProjectCannotBypassWorkingCopy() async throws {
        let cleanup = FileManager.default.temporaryDirectory
            .appendingPathComponent("wf-init-working-\(UUID().uuidString)", isDirectory: true)
        let savedHome = cleanup.appendingPathComponent("Project.ngv", isDirectory: true)
        try Fixtures.prepareProjectPackage(at: savedHome)
        let h = ToolHarness()
        h.editor.projectURL = savedHome
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let liveHome = try #require(h.editor.workingRoot)

        _ = try await h.runOK("init_project", args: [
            "home_dir": savedHome.path,
            "name": "working-project",
        ])

        #expect(FileManager.default.fileExists(
            atPath: liveHome.appendingPathComponent("pipeline/project.yaml").path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: savedHome.appendingPathComponent("pipeline/project.yaml").path
        ))
    }

    // MARK: - list_phases / get_ui_contract

    @Test("list_phases returns the ordered core pipeline")
    func listPhases() async throws {
        let h = ToolHarness()
        let phases = try await h.runOK("list_phases") as? [Any]
        #expect(phases?.first as? String == "project_init")
        #expect(phases?.last as? String == "render")
        #expect(phases?.count == coreGatePhases.count)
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

    @Test("get_ui_contract exposes surfaces and a per-phase entry")
    func uiContract() async throws {
        let h = ToolHarness()
        let contract = try await h.runOK("get_ui_contract") as? [String: Any]
        #expect(contract?["surfaces"] as? [String] == ["choice", "prose", "review"])
        let phases = try #require(contract?["phases"] as? [String: Any])
        let brief = try #require(phases["brief"] as? [String: Any])
        #expect(brief["surface"] as? String == "prose")
        #expect(brief["task_class"] as? String == "interpretation")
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

        // Gates approve in order — project_init before brief. approve_gate now surfaces a user
        // confirmation; runGate stands in for the user tapping Approve.
        _ = try await h.runGateOK("approve_gate", args: ["project_dir": dir, "phase": "project_init"])
        let approved = try await h.runGateOK("approve_gate", args: ["project_dir": dir, "phase": "brief", "notes": "ok"]) as? [String: Any]
        #expect(approved?["approved"] as? Bool == true)
        #expect(approved?["phase"] as? String == "brief")
        #expect(approved?["notes"] as? String == "ok")

        let gatesURL = dataRoot.appendingPathComponent(PipelineLayout.gatesFile)
        let before = try Data(contentsOf: gatesURL)
        let refused = await h.runRaw("set_gate_state", args: ["project_dir": dir, "phase": "brief", "state": "needs_revision", "notes": "redo"])
        #expect(refused.isError)
        #expect(try Data(contentsOf: gatesURL) == before)
        for reason in ["Missing location_view_request.", "Show wide.dawn."] {
            let invalid = await h.runRaw("rewind", args: ["project_dir": dir, "target_phase": "brief",
                "change": "Focus on the singer.", "reason": reason])
            #expect(invalid.isError && invalid.turnDisposition == .continueTurn)
            #expect(ToolHarness.textOf(invalid).contains("Rewrite rewind.reason"))
            #expect(h.editor.agentService.pendingGateApproval == nil)
        }
        let pending = await h.runRaw("rewind", args: ["project_dir": dir, "target_phase": "brief",
            "change": "Focus on the singer.", "reason": "Her return needs a clearer setup."])
        #expect(!pending.isError)
        #expect(pending.turnDisposition == .suspendTurn)
        #expect(try Data(contentsOf: gatesURL) == before)
        #expect(h.editor.agentService.pendingGateApproval?.isRewind == true)
        _ = await h.editor.agentService.resolveGate(.approved, approvalID: h.editor.agentService.pendingGateApproval?.id ?? "missing")
        let revised = try await h.runOK("set_gate_state", args: ["project_dir": dir, "phase": "brief", "state": "needs_revision", "notes": "redo"]) as? [String: Any]
        #expect(revised?["approved"] as? Bool == false)

        // Re-approve brief, then approve in order through treatment; rewind to brief resets brief + after.
        _ = try await h.runGateOK("approve_gate", args: ["project_dir": dir, "phase": "brief"])
        _ = try await h.runGateOK("approve_gate", args: ["project_dir": dir, "phase": "production_design"])
        _ = try await h.runGateOK("approve_gate", args: ["project_dir": dir, "phase": "treatment"])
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
    }

    @Test("legacy generic projects refuse approving an approved or future phase on every approval path")
    func genericApprovalRequiresCurrentPhase() async throws {
        let (h, savedRoot, cleanup) = try scaffold()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let dataRoot = try h.openProject(dataRoot: savedRoot)
        let dir = dataRoot.path
        let home = FrameInventory.projectHome(of: dataRoot)
        let gatesURL = dataRoot.appendingPathComponent(PipelineLayout.gatesFile)
        _ = try await h.runGateOK("approve_gate", args: ["project_dir": dir, "phase": "project_init"])
        let approved = try Data(contentsOf: gatesURL)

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
                projectDir: home, phase: phase, declaredPack: nil, declaredProductionContract: nil,
                executionCoordinator: h.editor.pipelinePhaseRunCoordinator
            ).approval
            #expect(!readiness.isReady)
            do {
                try await NativeGateWriter.approve(
                    projectDir: home, phase: phase, declaredPack: nil, declaredProductionContract: nil,
                    executionCoordinator: h.editor.pipelinePhaseRunCoordinator
                )
                Issue.record("Native approval accepted the non-current phase \(phase)")
            } catch {
                #expect(error.localizedDescription.contains("\"brief\" is the current phase"))
            }
            #expect(try Data(contentsOf: gatesURL) == approved)
        }

        let pending = await h.runRaw("approve_gate", args: ["project_dir": dir, "phase": "brief"])
        #expect(!pending.isError)
        let approval = try #require(h.editor.agentService.pendingGateApproval)
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        GatesOperations.approve(&gates, phase: "brief", notes: "Approved before the click")
        try store.save(gates, to: PipelineLayout.gatesFile)
        let approvedBeforeClick = try Data(contentsOf: gatesURL)
        let commit = try #require(await h.editor.agentService.resolveGate(.approved, approvalID: approval.id))
        #expect(commit.isError)
        #expect(ToolHarness.textOf(commit).contains("\"production_design\" is the current phase"))
        #expect(try Data(contentsOf: gatesURL) == approvedBeforeClick)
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
        #expect(userMessage == "The AI analyses the approved track for the production. Paid generation asks for your approval separately.")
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
        for phase in PhaseOrder.merged(packPlacements: []) {
            GatesOperations.approve(&gates, phase: phase)
        }
        try store.save(gates, to: PipelineLayout.gatesFile)

        let readiness = await NativeGateWriter.controlReadiness(
            projectDir: FrameInventory.projectHome(of: dataRoot),
            phase: nil,
            declaredPack: nil,
            declaredProductionContract: nil,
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
        let busy = await NativeGateWriter.controlReadiness(projectDir: home, phase: nil, declaredPack: nil, declaredProductionContract: nil,
            executionCoordinator: coordinator)
        #expect(busy.activeOperation == "Edit Shot Planning")
        #expect(PhaseControlReadiness(busy) == .busy("Edit Shot Planning"))
        coordinator.endMutation(projectRoot: dataRoot, id: id)
        let settled = await NativeGateWriter.controlReadiness(projectDir: home, phase: nil, declaredPack: nil, declaredProductionContract: nil,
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
            let identityAsLook = try #require(try await h.runOK("copy_project_file", args: [
                "project_dir": dataRoot.path,
                "from": "import/characters/mouse/face.png",
                "to": "production_design/refs/mouse.png",
            ]) as? [String: Any])
            let lookPath = try #require(identityAsLook["to"] as? String)
            #expect(lookPath.hasPrefix("production_design/refs/") && lookPath.hasSuffix("/mouse.png"))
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
            let stylePath = try ProductionWorkflowRecoveryMigration.outputPath(area: "production_design/refs", leaf: "western.png", dataRoot: dataRoot)
            _ = try await h.runOK("copy_project_file", args: [
                "project_dir": dataRoot.path,
                "from": "import/western.png",
                "to": stylePath,
            ])
            #expect(try Data(contentsOf: dataRoot.appendingPathComponent(stylePath)) == styleBytes)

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
        let mousePath = try ProductionWorkflowRecoveryMigration.outputPath(area: "bible", leaf: "mouse/front.png", dataRoot: dataRoot)
        let variantPath = try ProductionWorkflowRecoveryMigration.outputPath(area: "bible", leaf: "mouse-red/front.png", dataRoot: dataRoot)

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

        let canonicalSourceDestination = try ProductionWorkflowRecoveryMigration.outputPath(area: "bible", leaf: "mouse/gates.png", dataRoot: dataRoot)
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
        let symlinkDestination = try ProductionWorkflowRecoveryMigration.outputPath(area: "bible", leaf: "link/stolen.png", dataRoot: dataRoot)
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

    @Test("recover_confirmed_identity_provenance performs explicit audited recovery")
    func confirmedIdentityProvenanceRecoveryTool() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try activatePack("musicvideo", dataRoot: dataRoot)
        let sourcePath = "import/characters/mouse/face.png"
        let targetPath = "bible/refs/mouse/face.png"
        for path in [sourcePath, targetPath] {
            let url = dataRoot.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("confirmed".utf8).write(to: url)
        }
        try ConfirmedIdentityAssetStoreV1.recordIntake(
            role: .character,
            identityName: "Mouse",
            identitySlug: "mouse",
            paths: [sourcePath],
            dataRoot: dataRoot,
            confirmedAt: "2026-09-21T00:00:00Z"
        )
        var mixed = try ConfirmedIdentityAssetStoreV1.load(dataRoot: dataRoot)
        let source = try #require(mixed.entries[sourcePath])
        let idData = Data(
            "\(source.id)\n\(targetPath)\n\(source.sha256)".utf8
        )
        mixed.entries[targetPath] = ConfirmedIdentityAssetV1(
            id: "confirmed-identity-\(FileDigest.sha256(of: idData))",
            role: source.role,
            identityName: source.identityName,
            identitySlug: source.identitySlug,
            path: targetPath,
            sha256: source.sha256,
            originalPath: source.path,
            originalSHA256: source.originalSHA256,
            confirmedAt: source.confirmedAt
        )
        try JSONArtifactStore(dataRoot: dataRoot).save(
            mixed,
            to: PipelineLayout.confirmedIdentityAssetsFile
        )
        let gatesURL = PipelineLayout.url(PipelineLayout.gatesFile, in: dataRoot)
        let gatesBefore = try Data(contentsOf: gatesURL)

        let result = try #require(try await h.runOK(
            "recover_confirmed_identity_provenance",
            args: ["project_dir": dataRoot.path]
        ) as? [String: Any])

        #expect(result["recovered_targets"] as? [String] == [targetPath])
        #expect(result["discarded_non_bible_targets"] as? [String] == [])
        #expect(result["discarded_stale_targets"] as? [String] == [])
        #expect(result["gates_changed"] as? Bool == false)
        #expect(try Data(contentsOf: gatesURL) == gatesBefore)
        #expect(try ConfirmedIdentityAssetStoreV1.load(dataRoot: dataRoot)
            .entries[targetPath] == nil)
        #expect(try ConfirmedIdentityAssetStoreV1.currentEntry(
            targetPath,
            dataRoot: dataRoot
        ) != nil)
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
            #expect(ProductionWorkflowRecoveryMigration.isNamespacedOutput(generatedPath, area: "production_design/lighting", dataRoot: dataRoot))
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
            #expect(ProductionWorkflowRecoveryMigration.isNamespacedOutput(identityPath, area: "production_design/lighting", dataRoot: dataRoot))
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
        #expect(ProductionWorkflowRecoveryMigration.isNamespacedOutput(design.lightingAnchor, area: "production_design/lighting", dataRoot: dataRoot))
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

    @Test("Only Music Video versions with the output-folder gate take a namespaced lighting anchor")
    func namespacedLightingAnchorNeedsCurrentGate() {
        func key(_ packID: String?, _ version: String?, _ contract: String) -> HostWorkflowKey {
            HostWorkflowKey(packID: packID, packVersion: version, projectSchema: "musicvideo/3.0.0",
                manifestSchema: "test", contractID: contract, engineContract: 13)
        }
        #expect(!key("musicvideo", "0.7.2", "musicvideo.pipeline.v2").acceptsNamespacedLightingAnchor)
        #expect(key("musicvideo", "0.7.3", "musicvideo.pipeline.v2").acceptsNamespacedLightingAnchor)
        #expect(key("musicvideo", "0.8.0", "musicvideo.pipeline.v2").acceptsNamespacedLightingAnchor)
        #expect(key(nil, nil, "core.production.v2").acceptsNamespacedLightingAnchor)
        #expect(!key("musicvideo", "0.7.3", "musicvideo.pipeline.v1").acceptsNamespacedLightingAnchor)
        #expect(!key("fixture-fiction", "9.0.0", "musicvideo.pipeline.v2").acceptsNamespacedLightingAnchor)
    }

    @Test("Outside production V2 the lighting anchor keeps its fixed path")
    func lightingAnchorKeepsFixedPathOutsideV2() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let generated = FrameInventory.projectHome(of: dataRoot).appendingPathComponent("generated-anchor.png")
        try addGeneratedImage("generated-anchor", at: generated, to: h)
        let copy = try #require(try await h.runOK("copy_project_file", args: [
            "project_dir": dataRoot.path, "media": "generated-anchor", "to": "production_design/lighting_anchor.png",
        ]) as? [String: Any])
        #expect(copy["to"] as? String == "production_design/lighting_anchor.png")
        #expect(try Data(contentsOf: dataRoot.appendingPathComponent("production_design/lighting_anchor.png")) == Data(contentsOf: generated))
        let area = await h.runRaw("copy_project_file", args: [
            "project_dir": dataRoot.path, "media": "generated-anchor", "to": "production_design/lighting/anchor.png",
        ])
        #expect(area.isError)
        #expect(ToolHarness.textOf(area).contains("writes only Production Design or Bible image assets"))
        #expect(!FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent("production_design/lighting/anchor.png").path))
        #expect(MusicvideoGateChecks.isProductionDesignLightingAnchorPath("production_design/lighting_anchor.png", dataRoot: dataRoot))
        #expect(!MusicvideoGateChecks.isProductionDesignLightingAnchorPath("production_design/lighting/anchor.png", dataRoot: dataRoot))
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
        _ = try await h.runOK("copy_project_file", args: [
            "project_dir": dataRoot.path, "from": "import/ordinary.png", "to": "bible/refs/upload.png",
        ])
        #expect(try Data(contentsOf: dataRoot.appendingPathComponent("bible/refs/upload.png")) == uploadBytes)
        let generated = FrameInventory.projectHome(of: dataRoot).appendingPathComponent("ordinary-generated.png")
        try addGeneratedImage("ordinary-generated", at: generated, to: h)
        _ = try await h.runOK("copy_project_file", args: [
            "project_dir": dataRoot.path, "media": "ordinary-generated", "to": "production_design/refs/generated.png",
        ])
        #expect(try Data(contentsOf: dataRoot.appendingPathComponent("production_design/refs/generated.png")) == Data(contentsOf: generated))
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
        let confirmedDestination = try ProductionWorkflowRecoveryMigration.outputPath(area: "bible", leaf: "mouse/confirmed.png", dataRoot: dataRoot)
        let generatedDestination = try ProductionWorkflowRecoveryMigration.outputPath(area: "bible", leaf: "mouse/generated.png", dataRoot: dataRoot)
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
        let url = dataRoot.appendingPathComponent(ProductionWorkflowRecoveryMigration.OutputNamespace.relativePath)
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
        #expect(reason.contains(PipelineProductionAssetEvidence.stagedPathHint))
        #expect((try? Data(contentsOf: bibleURL)) == bibleBefore)

        let unchecked = await h.runRaw("write_bible", args: bibleArgs(returned))
        #expect(unchecked.isError)
        #expect(ToolHarness.textOf(unchecked).contains("(media street-media, character walker, view front) has no recorded visual check"))
        #expect((try? Data(contentsOf: bibleURL)) == bibleBefore)

        let walker = ImageVerdictV1.Subject(kind: .character, entityID: "walker", name: "Walker", view: "front")
        try await ImageVerdictFixture.recordMatches([("street-media", walker)], in: context)
        let look = try await ProductionPlanningAcceptanceFixture.run("inspect_media", args: ["mediaRef": "street-media"], in: context)
        let observed = try #require(try JSONSerialization.jsonObject(with: Data(look.utf8)) as? [String: Any])
        let receipt = try #require(observed["observationReceipt"] as? String)
        #expect(observed["expected"] as? String == "street-media")
        let several = try #require(try await h.runOK("record_image_verdict", args: ["verdicts": [
            ImageVerdictFixture.arguments(media: "street-media", receipt: receipt,
                subject: .init(kind: .character, entityID: "walker", name: "Walker", view: "side"), mismatch: "The satchel hangs on the wrong side."),
            ImageVerdictFixture.arguments(media: "street-media", receipt: "unknown",
                subject: .init(kind: .character, entityID: "walker", name: "Walker", view: "back")),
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
            #expect(reason.contains("'\(requested)'"))
            #expect(reason.contains(PipelineProductionAssetEvidence.stagedPathHint))
            _ = try await h.runOK("write_production_design", args: designArgs(returned))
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
            withJSONObject: ["activePlugin": "other"]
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

    // MARK: - Ledger set / lock / remove

    @Test("an explicit saved-package path is redirected to the open working copy")
    func savedProjectDirCannotBypassWorkingCopy() async throws {
        let (h, savedDataRoot, cleanup) = try scaffold()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let ledgerFixture = try openLedgerFixture(h, savedRoot: savedDataRoot)
        defer { withExtendedLifetime(ledgerFixture.manager) {} }
        let liveDataRoot = ledgerFixture.root

        _ = try await h.runOK("set_ledger_attribute", args: [
            "project_dir": savedDataRoot.path,
            "kind": "look",
            "key": "palette",
            "tag": "working only",
        ])

        #expect(FileManager.default.fileExists(
            atPath: liveDataRoot.appendingPathComponent(PipelineLayout.ledgerFile).path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: savedDataRoot.appendingPathComponent(PipelineLayout.ledgerFile).path
        ))
    }

    @Test("ledger set, lock, and remove round-trip; a locked attribute refuses removal")
    func ledgerRoundTrip() async throws {
        let (h, savedRoot, cleanup) = try scaffold()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let ledgerFixture = try openLedgerFixture(h, savedRoot: savedRoot)
        defer { withExtendedLifetime(ledgerFixture.manager) {} }
        let dataRoot = ledgerFixture.root
        let dir = dataRoot.path

        let set = try await h.runOK("set_ledger_attribute", args: [
            "project_dir": dir, "kind": "look", "key": "palette", "tag": "warm amber",
        ]) as? [String: Any]
        #expect(ledgerFixture.manager.canUndo)
        #expect(set?["tag"] as? String == "warm amber")
        #expect(set?["directive"] as? String == "warm amber")  // directive defaults to tag
        #expect(set?["locked"] as? Bool == false)

        let locked = try await h.runOK("lock_ledger_attribute", args: [
            "project_dir": dir, "kind": "look", "key": "palette",
        ]) as? [String: Any]
        #expect(locked?["locked"] as? Bool == true)

        // Locked → removal refused (the lock guard).
        let refused = await h.runRaw("remove_ledger_attribute", args: ["project_dir": dir, "kind": "look", "key": "palette"])
        #expect(refused.isError)

        // Unlock, then remove.
        _ = try await h.runOK("lock_ledger_attribute", args: ["project_dir": dir, "kind": "look", "key": "palette", "locked": false])
        let removed = try await h.runOK("remove_ledger_attribute", args: ["project_dir": dir, "kind": "look", "key": "palette"]) as? [String: Any]
        #expect(removed?["removed"] as? Bool == true)

        // get_ledger reflects the empty ledger.
        let ledger = try await h.runOK("get_ledger", args: ["project_dir": dir]) as? [String: Any]
        #expect(ledger?["schema"] as? String == "ledger/v1")
        let objects = try #require(ledger?["objects"] as? [String: Any])
        #expect(objects["look"] == nil)
    }

    @Test("set_ledger_attribute for an entity kind without object_id errors")
    func ledgerEntityNeedsObjectId() async throws {
        let (h, savedRoot, cleanup) = try scaffold()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let ledgerFixture = try openLedgerFixture(h, savedRoot: savedRoot)
        defer { withExtendedLifetime(ledgerFixture.manager) {} }
        let dataRoot = ledgerFixture.root
        try YAMLArtifactStore(dataRoot: dataRoot).save(Ledger(), to: PipelineLayout.ledgerFile)
        let ledgerURL = PipelineLayout.url(PipelineLayout.ledgerFile, in: dataRoot)
        let gatesURL = PipelineLayout.url(PipelineLayout.gatesFile, in: dataRoot)
        let ledgerBefore = try Data(contentsOf: ledgerURL)
        let gatesBefore = try Data(contentsOf: gatesURL)
        #expect(!ledgerFixture.manager.canUndo)
        let result = await h.runRaw("set_ledger_attribute", args: [
            "project_dir": dataRoot.path, "kind": "character", "key": "wardrobe", "tag": "red jacket",
        ])
        #expect(result.isError)
        let message = ToolHarness.textOf(result)
        #expect(message.contains("Ledger update rejected:"))
        #expect(message.contains("missingObjectId"))
        #expect(message.contains("character"))
        #expect(try Data(contentsOf: ledgerURL) == ledgerBefore)
        #expect(try Data(contentsOf: gatesURL) == gatesBefore)
        #expect(!ledgerFixture.manager.canUndo)
    }

    @Test("ledger mutation refuses and preserves a corrupt ledger")
    func corruptLedgerIsNotOverwritten() async throws {
        let (h, savedRoot, cleanup) = try scaffold()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let ledgerFixture = try openLedgerFixture(h, savedRoot: savedRoot)
        defer { withExtendedLifetime(ledgerFixture.manager) {} }
        let dataRoot = ledgerFixture.root
        let ledgerURL = PipelineLayout.url(PipelineLayout.ledgerFile, in: dataRoot)
        let corrupt = Data("objects: [broken".utf8)
        try corrupt.write(to: ledgerURL)

        let result = await h.runRaw("set_ledger_attribute", args: [
            "project_dir": dataRoot.path,
            "kind": "look",
            "key": "palette",
            "tag": "warm amber",
        ])

        #expect(result.isError)
        #expect(h.editor.undoManager?.canUndo == false)
        #expect(try Data(contentsOf: ledgerURL) == corrupt)
    }

    // MARK: - resolve_model

    @Test("resolve_model returns the task-class floor and one-step escalation")
    func resolveModel() async throws {
        let h = ToolHarness()
        let distill = try await h.runOK("resolve_model", args: ["task_class": "distill"]) as? [String: Any]
        #expect(distill?["tier"] as? String == "fast")
        #expect(distill?["effort"] as? String == "low")
        #expect(distill?["escalated"] as? Bool == false)
        #expect(distill?["family"] as? String == "haiku")
        if distill?["model_discovered"] as? Bool == true {
            #expect((distill?["model"] as? String)?.isEmpty == false)
        } else {
            #expect(distill?["model"] as? String == ModelRouter.defaultManifest["fast"])
        }

        let escalated = try await h.runOK("resolve_model", args: ["task_class": "distill", "escalate": true]) as? [String: Any]
        #expect(escalated?["tier"] as? String == "medium")
        #expect(escalated?["escalated"] as? Bool == true)
    }

    @Test("resolve_model rejects an unknown task class")
    func resolveModelUnknown() async throws {
        let h = ToolHarness()
        let result = await h.runRaw("resolve_model", args: ["task_class": "vibes"])
        #expect(result.isError)
    }

    // MARK: - run_sanity on a minimal shotlist

    @Test("run_sanity refuses a project with no shotlist")
    func sanityNoShotlist() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let report = await h.runRaw(
            "run_sanity",
            args: ["project_dir": dataRoot.path]
        )
        #expect(report.isError)
        #expect(ToolHarness.textOf(report).contains("No shot list exists"))
    }

    @Test("run_sanity on a minimal shotlist returns findings with the four contract fields")
    func sanityWithShotlist() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(try minimalShotlist(), to: dataRoot)

        let report = try await h.runOK("run_sanity", args: ["project_dir": dataRoot.path]) as? [String: Any]
        #expect(report?["project"] as? String == "demo")
        #expect(report?["path"] as? String == PipelineLayout.sanityReportFile)
        #expect((report?["input_fingerprint"] as? String)?.isEmpty == false)
        #expect(FileManager.default.fileExists(
            atPath: PipelineLayout.url(
                PipelineLayout.sanityReportFile,
                in: dataRoot
            ).path
        ))
        let findings = try #require(report?["findings"] as? [[String: Any]])
        // The "p" prompt is too short → PROMPT_TOO_SHORT proves core checks ran.
        #expect(findings.contains { ($0["code"] as? String) == "PROMPT_TOO_SHORT" })
        for f in findings {
            #expect(f["level"] != nil)
            #expect((f["code"] as? String)?.isEmpty == false)
            #expect((f["message"] as? String)?.isEmpty == false)
            #expect(f.keys.contains("shot_id"))  // present, possibly NSNull
        }
    }

    @Test("legacy sanity reader activates reusable profiles from the registered pack and brief")
    func legacySanityActivatesProductionProfiles() throws {
        let (_, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        try CurrentMusicvideoFixture.load()
        try YAMLArtifactStore(dataRoot: dataRoot).save(
            try Brief(
                project: "demo",
                generated: "2026-08-08T00:00:00Z",
                mission: .artPiece,
                targetPlatform: "Festival",
                aspectRatio: .landscape16x9,
                projectMode: "section",
                budgetEur: 50,
                conceptType: .narrative,
                visualMedium: .liveActionRealistic,
                tone: [.quiet],
                figures: .othersOnly,
                lyricsIntegration: .metaphorical
            ),
            to: PipelineLayout.briefFile
        )
        _ = try saveShotlist(try minimalShotlist(), to: dataRoot)

        let report = try #require(NativeCockpitReader.sanityReport(dataRoot: dataRoot, activePack: "musicvideo"))
        let codes = Set(report.findings.map(\.code))
        #expect(codes.contains("PRODUCTION_PLAN_MISSING"))
        #expect(!codes.contains("NARRATIVE_BEAT_MISSING"))
        #expect(!codes.contains("NARRATIVE_ACTION_MISSING"))
        #expect(!codes.contains("NARRATIVE_CONTEXT_MISSING"))
        #expect(!codes.contains("NARRATIVE_CONSEQUENCE_MISSING"))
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
            dataRoot: dataRoot, declaredPack: "musicvideo", declaredBinding: binding, declaredProductionContract: nil)
        #expect(performanceContext.currentPhase == "shot_planning")
        let performancePrompt = try #require(performanceContext.instructions)
        #expect(performancePrompt.contains("Core production profile: generative_film"))
        #expect(!performancePrompt.contains("Core production profile: narrative_storytelling"))
        #expect(performancePrompt.contains("Production library: film-craft-baseline/"))
        #expect(!performancePrompt.contains("execution_plan.has_start_end_states"))

        try saveBrief(conceptType: .narrative)
        let narrativeContext = try PipelineAgentHarness().runtimeContext(
            dataRoot: dataRoot, declaredPack: "musicvideo", declaredBinding: binding, declaredProductionContract: nil)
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
            _ = try PipelineAgentHarness().runtimeContext(dataRoot: dataRoot, declaredPack: "musicvideo", declaredBinding: binding, declaredProductionContract: nil).instructions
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
        #expect(cost?["budget_stop_eur"] is NSNull)
        #expect(cost?["remaining_eur"] is NSNull)
        #expect(cost?["over_budget"] as? Bool == false)
        #expect(cost?["spend_complete"] as? Bool == true)
        #expect(cost?["verified_spend_eur"] as? Double == 0.0)
        #expect(cost?["active_reservations"] as? Int == 0)
        #expect(cost?.keys.contains("next_phase") == true)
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

    @Test("estimate_cost keeps its keys but never reports a limit, even with a stored stop")
    func estimateCostIgnoresStoredBudgetStop() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        func money(_ eur: Double) -> GenerationMoney {
            GenerationMoney(nativeAmount: eur, nativeCurrency: "EUR", eurAmount: eur, eurPerNativeUnit: 1,
                exchangeRateDate: "2026-10-16", pricingSource: "https://provider.example/pricing",
                exchangeRateSource: "https://www.ecb.europa.eu/")
        }
        let brief = try Brief(project: "demo", generated: "2026-10-16", mission: .demo,
            targetPlatform: "web", aspectRatio: .landscape16x9, projectMode: "beat", budgetStopEur: 8,
            conceptType: .abstract, visualMedium: .liveActionRealistic, figures: .none, lyricsIntegration: .ignored)
        try YAMLArtifactStore(dataRoot: dataRoot).save(brief, to: PipelineLayout.briefFile)
        var log = GenerationLog()
        log.spendEvents = [GenerationSpendEvent(transactionId: "priced-render", kind: .reserved,
            model: "video/final", provider: .fal, transport: .api, endpoint: "video/final", money: money(10))]
        try JSONEncoder().encode(log).write(
            to: FrameInventory.projectHome(of: dataRoot).appendingPathComponent(Project.generationLogFilename),
            options: .atomic
        )

        let raw = try await h.runOK("estimate_cost", args: ["project_dir": dataRoot.path])
        let result = try #require(raw as? [String: Any])
        for key in ["budget_eur", "budget_stop_eur", "spent_eur", "verified_spend_eur", "remaining_eur",
                    "hard_stop_remaining_eur", "over_budget", "spend_complete", "active_reservations",
                    "unpriced_transactions", "legacy_generations", "next_phase", "in_flight_runs",
                    "unknown_cost_runs", "provider_credits"] {
            #expect(result.keys.contains(key), "estimate_cost dropped \(key)")
        }
        #expect(result["budget_stop_eur"] is NSNull)
        #expect(result["over_budget"] as? Bool == false)
        #expect(result["remaining_eur"] is NSNull)
        #expect(result["hard_stop_remaining_eur"] is NSNull)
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

    @Test("storyboard writer rejects declared direction-only set anchors")
    func storyboardWriterRejectsDirectionOnlySetAnchors() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let steps: [[String: Any]] = (1...4).map { index in
            var blocking: [[String: Any]] = []
            if index == 1 {
                blocking = [[
                    "character_ref": "performer",
                    "position": "left third",
                    "pose": "standing",
                    "gaze": "toward camera",
                    "relation_to_set": "beside the screen edge",
                    "set_anchor": "screen-left edge",
                ]]
            }
            return [
                "id": "intro.\(String(format: "%02d", index))",
                "function": "story",
                "source_mode": "generated",
                "subject": "The performer waits.",
                "camera": "Wide static frame.",
                "setting_hint": "yard",
                "location_view_request": "wide",
                "character_view_request": [],
                "prop_request": [],
                "framing": "wide",
                "visible_zones": ["screen-left edge"],
                "zone_introduces": index == 1 ? ["screen-left edge"] : [],
                "camera_setup": [
                    "height": "eye_level",
                    "angle": "frontal",
                    "lens_hint": "wide",
                ],
                "character_blocking": blocking,
            ]
        }

        let result = await h.runRaw("write_storyboard", args: [
            "project_dir": dataRoot.path,
            "origin": "agent_proposal",
            "summary_oneline": "The performer waits.",
            "planned_location_ids": ["yard"],
            "sections": [[
                "id": "intro",
                "label": "intro",
                "time_start": 0,
                "time_end": 12,
                "energy": "low",
                "function": "aufbau",
                "steps": steps,
            ]],
        ])

        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("concrete set_anchor"))
        #expect(try StoryboardStore.load(dataRoot: dataRoot, version: .current) == nil)
    }

    @Test("typed planning writers persist current canonical artifacts")
    func typedPlanningWritersPersistArtifacts() async throws {
        let project = try await prepareReferenceShotlistProject()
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
        let sanity = try await project.harness.runOK("run_sanity") as? [String: Any]
        #expect(sanity?["project"] as? String == "demo")
        #expect(sanity?["findings"] is [[String: Any]])
    }

    @Test("legacy typed planning writers preserve DTO validation and artifact contents")
    func legacyTypedPlanningWritersPersistArtifacts() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }

        _ = try writeMeasuredAnalysis(dataRoot: dataRoot, readableTrack: true)
        try YAMLArtifactStore(dataRoot: dataRoot).save(
            try Brief(
                project: "demo",
                generated: "2026-07-26T00:00:00Z",
                mission: .demo,
                targetPlatform: "YouTube",
                aspectRatio: .landscape16x9,
                projectMode: "section",
                budgetEur: 50,
                conceptType: .narrative,
                visualMedium: .animation2d,
                visualMediumNotes: "restrained hand-drawn animation",
                figures: .none,
                lyricsIntegration: .metaphorical
            ),
            to: PipelineLayout.briefFile
        )
        try recordAnalysisLineage(dataRoot: dataRoot)
        try recordLegacyLineage("brief", dataRoot: dataRoot)

        _ = try await h.runOK("write_production_design", args: [
            "project_dir": dataRoot.path,
            "visual_medium": "2d_animation",
            "refs": [],
            "color_script": [[
                "section": "intro",
                "description": "Muted blue dawn.",
            ]],
        ])
        let design = try YAMLArtifactStore(dataRoot: dataRoot).load(
            ProductionDesign.self,
            at: "production_design/production_design.yaml"
        )
        #expect(design.project == "demo")
        #expect(design.colorScript["intro"] == "Muted blue dawn.")
        try recordLegacyLineage("production_design", dataRoot: dataRoot)

        _ = try await h.runOK("write_treatment", args: [
            "project_dir": dataRoot.path,
            "origin": "agent_proposal",
            "summary_oneline": "A quiet dawn begins the film.",
            "body_markdown": "The empty yard holds until the performer arrives.",
            "causality_plan": [
                "mode": "narrative", "applicationReason": "A single establishing beat opens this section.",
                "beats": [["id": "arrival", "sceneID": "yard", "excerpt": "The empty yard holds until the performer arrives.", "elementIDs": []]],
                "chronology": ["arrival"], "edges": [], "elements": [], "stateChanges": [], "unresolvedDecisions": [],
                "changeReview": [
                    "reviewer": "test director", "upstreamCause": "The approved brief calls for a quiet opening.",
                    "downstreamConsequence": "The yard establishes the later performance space.", "affectedBeatIDs": ["arrival"],
                    "checks": StoryCausalityDraftV1.ReviewQuestion.allCases.map {
                        ["question": $0.rawValue, "verdict": "notApplicable", "explanation": "This initial single-beat section contains no subplot or revision dependency."]
                    },
                ],
            ],
        ])
        let treatment = try TreatmentStore.load(dataRoot: dataRoot)
        #expect(treatment.meta.project == "demo")
        #expect(treatment.meta.version == 1)
        try recordLegacyLineage("treatment", dataRoot: dataRoot)

        let storyboardSections: [[String: Any]] = [("intro", 0, 4), ("verse", 4, 12)].map { section, start, end in
            let steps: [[String: Any]] = (1...4).map { index in
                [
                    "id": "\(section).\(String(format: "%02d", index))",
                    "function": index == 1 ? "transition" : "story",
                    "source_mode": "generated",
                    "subject": "The empty yard waits before sunrise.",
                    "camera": "Wide static frame.",
                    "setting_hint": "yard",
                    "location_view_request": "wide",
                    "character_view_request": [],
                    "prop_request": [],
                    "framing": "wide",
                    "visible_zones": ["yard_main"],
                    "zone_introduces": index == 1 ? ["yard_main"] : [],
                    "camera_setup": [
                        "height": "eye_level",
                        "angle": "frontal",
                        "lens_hint": "wide",
                    ],
                    "character_blocking": [],
                ]
            }
            return ["id": section, "label": section, "time_start": start, "time_end": end,
                "energy": "low", "function": "aufbau", "steps": steps]
        }
        let storyboardSteps = storyboardSections.flatMap { $0["steps"] as? [[String: Any]] ?? [] }
        var proposal: [String: Any] = [
            "project_dir": dataRoot.path,
            "origin": "agent_proposal",
            "summary_oneline": "The yard wakes.",
            "planned_location_ids": ["yard"],
            "causality_bindings": storyboardSteps.map { ["stepID": $0["id"]!, "beatIDs": ["arrival"], "reason": "Coverage of the approved arrival beat."] },
            "sections": storyboardSections,
        ]
        proposal["planned_location_ids"] = ["main_street"]
        let unresolved = await h.runRaw("write_storyboard", args: proposal)
        #expect(unresolved.isError)
        #expect(ToolHarness.textOf(unresolved).contains("intro.01"))
        #expect(try StoryboardStore.load(dataRoot: dataRoot) == nil)
        proposal["planned_location_ids"] = ["yard"]
        _ = try await h.runOK("write_storyboard", args: proposal)
        #expect(try StoryboardLocationPlan.read(dataRoot: dataRoot)?.ids == ["yard"])
        let storyboard = try #require(
            try StoryboardStore.load(
                dataRoot: dataRoot,
                version: .current
            )
        )
        #expect(storyboard.sections.first?.steps.first?.framing == "wide")
        try recordLegacyLineage("storyboard", dataRoot: dataRoot)

        let anchor = dataRoot.appendingPathComponent("bible/yard-wide.png")
        try FileManager.default.createDirectory(
            at: anchor.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FullflowAcceptanceFixture.writeReference(to: anchor)
        try savePipelineAssetProof(
            PipelineAssetProof(
                project: "demo",
                scope: "bible",
                entries: [
                    "bible/yard-wide.png": PipelineAssetProofEntry(
                        path: "bible/yard-wide.png",
                        sha256: try FileDigest.sha256(of: anchor),
                        providerPrompt: "Compiled provider prompt",
                        generationModel: "image-model",
                        sourceMediaId: "yard-wide"
                    ),
                ]
            ),
            dataRoot: dataRoot
        )
        try ImageVerdictFixture.saveMatches(path: "bible/yard-wide.png",
            subjects: [.init(kind: .location, entityID: "yard", name: "Schoolyard", view: "wide")], dataRoot: dataRoot)
        let location: [String: Any] = [
            "id": "yard",
            "name": "Schoolyard",
            "visual_prompt": "A quiet hand-drawn schoolyard at blue hour.",
            "attributes": [],
            "reference_images": [],
            "sheets": [["view": "wide", "path": "bible/yard-wide.png"]],
            "view_purpose": [["view": "wide", "purpose": "establishing"]],
            "floorplan": "",
            "zones": [[
                "id": "yard_main",
                "description": "Main yard",
                "status": "clean",
                "bible_assets": ["bible/yard-wide.png"],
            ]],
            "scene3d": [
                "panorama": "",
                "provider": "",
                "povs": [],
            ],
        ]
        _ = try await h.runOK("write_bible", args: [
            "project_dir": dataRoot.path,
            "look": ["style": "restrained hand-drawn animation"],
            "characters": [],
            "ensembles": [],
            "props": [],
            "locations": [location],
        ])
        let bible = try #require(try loadBible(dataRoot: dataRoot))
        #expect(bible.locations.first?.sheets["wide"] == "bible/yard-wide.png")
        try recordLegacyLineage("bible", dataRoot: dataRoot)

        let shot: [String: Any] = [
            "id": "s001",
            "section": "intro",
            "time_start": 0,
            "time_end": 12,
            "duration_s": 12,
            "type": "performance",
            "source_mode": "generated",
            "description": "The performer enters the yard.",
            "visual_prompt": "At t=0 the empty hand-drawn yard waits in a wide blue-hour frame.",
            "mood": "restrained",
            "character_refs": [],
            "character_views": [],
            "keyframe_strategy": "start",
            "visible_zones": ["yard_main"],
            "zone_introduces": [],
            "character_blocking": [],
            "prop_refs": [],
            "prop_views": [],
            "redo": false,
            "scene_video_provider": "fal",
            "seedance_input_mode": "keyframe",
            "reference_image_refs": [],
            "chain_with_previous_end": false,
            "transition_in": "hard_cut",
            "transition_out": "hard_cut",
            "production_plan": [
                "primary_action": "The performer enters the yard.",
                "camera_movement": "static",
                "narrative_beat": "establish",
                "renderability": "green",
                "risks": [],
                "continuity_locks": [],
                "blocking_anchors": [],
            ],
        ]
        var generatedExecution = generatedExecutionShotInput()
        generatedExecution["storyboard_step_ids"] = storyboardSteps.compactMap { $0["id"] as? String }
        func rejectedShotlist(_ arguments: [String: Any], expectedVersion: Int? = nil) async throws -> ToolResult {
            h.executor.resetPipelineRepairAttempts()
            let result = await h.runRaw("write_shotlist", args: arguments)
            try #require(result.isError, "\(ToolHarness.textOf(result))")
            try #require(latestShotlistVersion(dataRoot: dataRoot) == expectedVersion)
            return result
        }
        var missingPlanShot = shot
        missingPlanShot.removeValue(forKey: "production_plan")
        let missingPlan = try await rejectedShotlist([
            "project_dir": dataRoot.path,
            "shots": [missingPlanShot],
            "execution_shots": [generatedExecution],
        ])
        #expect(missingPlan.isError)
        #expect(ToolHarness.textOf(missingPlan).contains("production_plan"))
        #expect(latestShotlistVersion(dataRoot: dataRoot) == nil)

        var oversizedShot = shot
        var oversizedPlan = try #require(
            oversizedShot["production_plan"] as? [String: Any]
        )
        oversizedPlan["primary_action"] = String(
            repeating: "x",
            count: ShotProductionPlan.singleDirectiveMaximumLength + 1
        )
        oversizedShot["production_plan"] = oversizedPlan
        let oversized = try await rejectedShotlist([
            "project_dir": dataRoot.path,
            "shots": [oversizedShot],
            "execution_shots": [generatedExecution],
        ])
        #expect(oversized.isError)
        #expect(
            ToolHarness.textOf(oversized).contains(
                "expected at most \(ShotProductionPlan.singleDirectiveMaximumLength) character(s)"
            )
        )

        var unanchoredShot = shot
        unanchoredShot["character_refs"] = ["performer"]
        unanchoredShot["character_blocking"] = [[
            "character_ref": "performer",
            "position": "near the doorway",
            "pose": "standing",
            "gaze": "toward the yard",
            "relation_to_set": "beside the doorway",
        ]]
        var unanchoredPlan = try #require(unanchoredShot["production_plan"] as? [String: Any])
        unanchoredPlan["blocking_anchors"] = [[
            "character_ref": "performer",
            "set_anchor": "   ",
        ]]
        unanchoredShot["production_plan"] = unanchoredPlan
        let unanchored = try await rejectedShotlist([
            "project_dir": dataRoot.path,
            "shots": [unanchoredShot],
            "execution_shots": [generatedExecution],
        ])
        #expect(unanchored.isError)
        #expect(ToolHarness.textOf(unanchored).contains("production_plan.blocking_anchors[0].set_anchor: expected pattern"))
        #expect(latestShotlistVersion(dataRoot: dataRoot) == nil)

        var directionOnlyShot = unanchoredShot
        directionOnlyShot["character_blocking"] = [[
            "character_ref": "performer",
            "position": "near the doorway",
            "pose": "standing",
            "gaze": "toward the yard",
            "relation_to_set": "beside the doorway",
        ]]
        var directionOnlyPlan = try #require(
            directionOnlyShot["production_plan"] as? [String: Any]
        )
        directionOnlyPlan["blocking_anchors"] = [[
            "character_ref": "performer",
            "set_anchor": "screen-right",
        ]]
        directionOnlyShot["production_plan"] = directionOnlyPlan
        let directionOnly = try await rejectedShotlist([
            "project_dir": dataRoot.path,
            "shots": [directionOnlyShot],
            "execution_shots": [generatedExecution],
        ])
        #expect(directionOnly.isError)
        #expect(ToolHarness.textOf(directionOnly).contains("production_plan.blocking_anchors[0].set_anchor: expected pattern"))
        #expect(latestShotlistVersion(dataRoot: dataRoot) == nil)

        var missingRelationShot = unanchoredShot
        missingRelationShot["character_blocking"] = [[
            "character_ref": "performer",
            "position": "near the doorway",
            "pose": "standing",
            "gaze": "toward the yard",
            "relation_to_set": "",
        ]]
        var missingRelationPlan = try #require(
            missingRelationShot["production_plan"] as? [String: Any]
        )
        missingRelationPlan["blocking_anchors"] = [[
            "character_ref": "performer",
            "set_anchor": "hall doorway",
        ]]
        missingRelationShot["production_plan"] = missingRelationPlan
        let missingRelation = try await rejectedShotlist([
            "project_dir": dataRoot.path,
            "shots": [missingRelationShot],
            "execution_shots": [generatedExecution],
        ])
        #expect(missingRelation.isError)
        #expect(ToolHarness.textOf(missingRelation).contains("expected at least 1 character"))

        h.executor.resetPipelineRepairAttempts()
        _ = try await h.runOK("write_shotlist", args: [
            "project_dir": dataRoot.path,
            "shots": [shot],
            "execution_shots": [generatedExecution],
        ])
        let shotlist = try #require(try loadShotlist(dataRoot: dataRoot))
        #expect(shotlist.project == "demo")
        #expect(shotlist.song.bpm == 120)
        #expect(shotlist.shots.map(\.id) == ["s001"])

        var importedShot = shot
        importedShot["source_mode"] = "imported"
        importedShot["keyframe_strategy"] = "none"
        let importedWithPlan = try await rejectedShotlist([
            "project_dir": dataRoot.path,
            "shots": [importedShot],
            "execution_shots": [importedExecutionShotInput()],
        ], expectedVersion: 1)
        #expect(importedWithPlan.isError)
        #expect(ToolHarness.textOf(importedWithPlan).contains("production_plan"))
        #expect(latestShotlistVersion(dataRoot: dataRoot) == 1)

        importedShot.removeValue(forKey: "production_plan")
        var importedExecution = importedExecutionShotInput()
        importedExecution["storyboard_step_ids"] = storyboardSteps.compactMap { $0["id"] as? String }
        h.executor.resetPipelineRepairAttempts()
        _ = try await h.runOK("write_shotlist", args: [
            "project_dir": dataRoot.path,
            "shots": [importedShot],
            "execution_shots": [importedExecution],
        ])
        let importedShotlist = try #require(try loadShotlist(dataRoot: dataRoot))
        #expect(importedShotlist.shots.first?.sourceMode == .imported)
        #expect(importedShotlist.shots.first?.productionPlan == nil)
    }

    @Test("bound production profiles reject missing narrative beats and false set anchors",
        arguments: ["missing_beat", "direction_anchor", "undeclared_anchor"])
    func boundProductionProfilesRejectInvalidShotPlans(_ defect: String) throws {
        let (_, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let binding = try activatePack("musicvideo", dataRoot: dataRoot)
        let brief = try Brief(project: "demo", generated: "2026-07-26T00:00:00Z", mission: .demo,
            targetPlatform: "YouTube", aspectRatio: .landscape16x9, projectMode: "section", budgetEur: 50,
            conceptType: .narrative, visualMedium: .animation2d,
            visualMediumNotes: "restrained hand-drawn animation", figures: .none, lyricsIntegration: .metaphorical)
        try YAMLArtifactStore(dataRoot: dataRoot).save(brief, to: PipelineLayout.briefFile)
        #expect(PackCatalog.registry(activePack: binding.id).activeProductionProfileIDs(
            metadata: ["concept_type": brief.conceptType.rawValue]) == [.generativeFilm, .narrativeStorytelling])

        let plan = try ShotProductionPlan(primaryAction: "The performer enters the yard.",
            cameraMovement: .static, narrativeBeat: .establish, renderability: .green,
            blockingAnchors: [.init(characterRef: "performer", setAnchor: "yard_main")])
        var shotlist = try minimalShotlist(productionPlan: plan)
        shotlist.shots[0].characterRefs = ["performer"]
        shotlist.shots[0].visibleZones = ["yard_main"]
        shotlist.shots[0].characterBlocking = [try CharacterBlocking(characterRef: "performer",
            position: "near the doorway", pose: "standing", gaze: "toward the yard", relationToSet: "beside the doorway")]
        try PipelineShotlistWriter.validate(shotlist, dataRoot: dataRoot,
            declaredPack: binding.id, declaredBinding: binding, declaredProductionContract: nil)

        var invalid = shotlist
        let expected: String
        switch defect {
        case "missing_beat":
            invalid.shots[0].productionPlan?.narrativeBeat = nil
            expected = "narrative_beat"
        case "direction_anchor":
            invalid.shots[0].visibleZones = ["screen-left edge"]
            invalid.shots[0].productionPlan?.blockingAnchors[0].setAnchor = "screen-left edge"
            expected = "prop_refs or visible_zones"
        case "undeclared_anchor":
            invalid.shots[0].productionPlan?.blockingAnchors[0].setAnchor = "unlisted_archway"
            expected = "prop_refs or visible_zones"
        default:
            Issue.record("Unknown production-profile defect: \(defect).")
            return
        }
        do {
            try PipelineShotlistWriter.validate(invalid, dataRoot: dataRoot,
                declaredPack: binding.id, declaredBinding: binding, declaredProductionContract: nil)
            Issue.record("Expected the active production profile to reject \(defect).")
        } catch let error as ToolError {
            #expect(error.localizedDescription.contains(expected), "\(error.localizedDescription)")
        }
        #expect(latestShotlistVersion(dataRoot: dataRoot) == nil)
        #expect(!FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(PipelineLayout.executionPlanFile).path))
    }

    private struct PublishedReferenceRoute {
        let offeringID: String
        let semanticJobID: String
        let inputSlotID: String
        let modality: String
        let modeID: String
        let resolution: VideoResolution
    }

    private struct ReferenceShotlistProject {
        let harness: ToolHarness
        let dataRoot: URL
        let cleanup: URL
        let binding: ProjectPackBinding?
        let activation: ProviderActivation
        let candidates: ProductionRouteCandidateProvider
        let route: PublishedReferenceRoute
    }

    /// Bible entity id → (image sheet view, project path).
    private static let referenceSheets: [String: (view: String, path: String)] = [
        "mouse": ("front", "bible/mouse-front.png"),
        "street": ("wide", "bible/street-wide.png"),
        "cheese": ("hero", "bible/cheese-hero.png"),
    ]

    private static let referenceShots: [(id: String, steps: [String], entities: [String])] = [
        ("s001", ["intro.01", "intro.02"], ["mouse", "street"]),
        ("s002", ["intro.03"], ["street", "cheese"]),
        ("s003", ["intro.04"], ["mouse", "cheese", "street"]),
    ]

    /// Contract anchor plus a published route that takes three anchors in a 4 s 16:9 shot.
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
        let anchorsPerShot = Self.referenceShots.map { $0.entities.count }.max() ?? 0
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
                  integer(CapabilityFieldIDV1.referenceImages) >= anchorsPerShot,
                  integer(CapabilityFieldIDV1.totalReferences) >= anchorsPerShot,
                  fitsDuration else {
                continue
            }
            choices.append((offeringID, mode, resolution))
        }
        let choice = try #require(
            choices.sorted { $0.offeringID < $1.offeringID }.first,
            "No published route takes \(anchorsPerShot) image anchors in a \(durationSeconds) s 16:9 shot."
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

    private func prepareReferenceShotlistProject() async throws -> CurrentReferenceShotlistProject {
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
                renderability: .green,
                acceptance: [.init(id: "composition", requirement: "Preserve the approved composition and reference.", severity: "error")],
                generationRequirement: .init(modalityID: "video", modeIDs: [route.modeID], visibleEntityCount: 0,
                    referenceDemandIDs: [demand.id], duration: .init(minimumSeconds: 6, maximumSeconds: 6),
                    resolution: route.resolution.rawValue, aspectRatio: "16:9"))
            return .init(execution: execution, nativeDurationTicks: 6 * board.timing.timebase.ticksPerSecond,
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

    /// Generic legacy writers retain their independent DTO and reference-routing coverage.
    private func prepareLegacyReferenceShotlistProject() async throws -> ReferenceShotlistProject {
        let routing = falRoutingDependencies()
        let (setup, savedRoot, cleanup) = try scaffold(
            providerActivation: { routing.activation },
            productionRouteCandidates: routing.candidates,
            catalogReadiness: { true },
            modelAvailability: ModelAvailabilityGate(),
            isModelEnabled: { _ in true }
        )
        let binding: ProjectPackBinding? = nil
        let harness = ToolHarness(
            enforceHardGates: true,
            providerActivation: { routing.activation },
            productionRouteCandidates: routing.candidates,
            catalogReadiness: { true },
            modelAvailability: ModelAvailabilityGate(),
            isModelEnabled: { _ in true }
        )
        var ready = false
        defer {
            if !ready {
                harness.editor.releaseWorkingCopy()
                try? FileManager.default.removeItem(at: cleanup)
            }
        }
        let dataRoot = try harness.openProject(dataRoot: savedRoot)
        let route = try await publishedReferenceRoute(harness, dataRoot: dataRoot)

        _ = try writeMeasuredAnalysis(dataRoot: dataRoot, readableTrack: true)
        _ = try await setup.runOK("write_analysis_interpretation", args: [
            "project_dir": dataRoot.path,
            "tempo_multiplier": 1.0,
            "section_labels": [
                ["index": 0, "label": "intro", "confidence": 0.9],
                ["index": 1, "label": "verse", "confidence": 0.9],
            ],
            "anomalies": [],
            "overall_character": "Measured pulse with a clear opening and development.",
        ])
        try recordAnalysisLineage(dataRoot: dataRoot)
        // The Bible gate requires Brief, Production Design and look.style to carry this verbatim.
        let style = "restrained hand-drawn animation"
        try YAMLArtifactStore(dataRoot: dataRoot).save(
            try Brief(
                project: "demo",
                generated: "2026-10-16T00:00:00Z",
                mission: .demo,
                targetPlatform: "YouTube",
                aspectRatio: .landscape16x9,
                projectMode: "section",
                budgetEur: 50,
                conceptType: .narrative,
                visualMedium: .animation2d,
                visualMediumNotes: style,
                figures: .othersOnly,
                lyricsIntegration: .metaphorical,
                finalResolution: route.resolution
            ),
            to: PipelineLayout.briefFile
        )
        try recordLegacyLineage("brief", dataRoot: dataRoot)

        _ = try await setup.runOK("write_production_design", args: [
            "project_dir": dataRoot.path,
            "visual_medium": "2d_animation",
            "visual_medium_notes": style,
            "refs": [],
            "color_script": [["section": "intro", "description": "Muted blue dawn."]],
        ])
        try recordLegacyLineage("production_design", dataRoot: dataRoot)

        _ = try await setup.runOK("write_treatment", args: [
            "project_dir": dataRoot.path,
            "origin": "agent_proposal",
            "summary_oneline": "A mouse crosses a quiet street at dawn.",
            "body_markdown": "The empty street holds until the mouse arrives for the cheese.",
            "causality_plan": [
                "mode": "narrative", "applicationReason": "A single establishing beat opens this section.",
                "beats": [["id": "arrival", "sceneID": "street", "excerpt": "The empty street holds until the mouse arrives for the cheese.", "elementIDs": []]],
                "chronology": ["arrival"], "edges": [], "elements": [], "stateChanges": [], "unresolvedDecisions": [],
                "changeReview": [
                    "reviewer": "test director", "upstreamCause": "The approved brief calls for a quiet opening.",
                    "downstreamConsequence": "The street establishes the later chase.", "affectedBeatIDs": ["arrival"],
                    "checks": StoryCausalityDraftV1.ReviewQuestion.allCases.map {
                        ["question": $0.rawValue, "verdict": "notApplicable", "explanation": "This initial single-beat section contains no subplot or revision dependency."]
                    },
                ],
            ],
        ])
        try recordLegacyLineage("treatment", dataRoot: dataRoot)

        let steps: [[String: Any]] = (1...4).map { index in
            [
                "id": "intro.\(String(format: "%02d", index))",
                "function": index == 1 ? "transition" : "story",
                "source_mode": "generated",
                "subject": "The mouse crosses the empty street toward the cheese.",
                "camera": "Wide static frame.",
                "setting_hint": "street",
                "location_view_request": "wide",
                "character_view_request": [],
                "prop_request": [],
                "framing": "wide",
                "visible_zones": ["street_main"],
                "zone_introduces": index == 1 ? ["street_main"] : [],
                "camera_setup": ["height": "eye_level", "angle": "frontal", "lens_hint": "wide"],
                "character_blocking": [],
            ]
        }
        _ = try await setup.runOK("write_storyboard", args: [
            "project_dir": dataRoot.path,
            "origin": "agent_proposal",
            "summary_oneline": "The street wakes.",
            "planned_location_ids": ["street"],
            "causality_bindings": steps.map {
                ["stepID": $0["id"]!, "beatIDs": ["arrival"], "reason": "Coverage of the approved arrival beat."]
            },
            "sections": [[
                "id": "intro", "label": "intro", "time_start": 0, "time_end": 12,
                "energy": "low", "function": "aufbau", "steps": steps,
            ]],
        ])
        try recordLegacyLineage("storyboard", dataRoot: dataRoot)

        var proofEntries: [String: PipelineAssetProofEntry] = [:]
        for (entity, sheet) in Self.referenceSheets {
            let url = dataRoot.appendingPathComponent(sheet.path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try FullflowAcceptanceFixture.writeReference(to: url)
            proofEntries[sheet.path] = PipelineAssetProofEntry(
                path: sheet.path,
                sha256: try FileDigest.sha256(of: url),
                providerPrompt: "Compiled provider prompt for \(entity)",
                generationModel: "image-model",
                sourceMediaId: "bible-\(entity)"
            )
        }
        try savePipelineAssetProof(
            PipelineAssetProof(project: "demo", scope: "bible", entries: proofEntries),
            dataRoot: dataRoot
        )
        for (entity, kind) in [("mouse", ImageVerdictV1.Kind.character), ("cheese", .prop), ("street", .location)] {
            let sheet = Self.referenceSheets[entity]!
            try ImageVerdictFixture.saveMatches(path: sheet.path,
                subjects: [.init(kind: kind, entityID: entity, name: entity, view: sheet.view)], dataRoot: dataRoot)
        }
        func entity(_ id: String, name: String, prompt: String) -> [String: Any] {
            let sheet = Self.referenceSheets[id]!
            return [
                "id": id,
                "name": name,
                "visual_prompt": prompt,
                "attributes": [],
                "reference_images": [],
                "sheets": [["view": sheet.view, "path": sheet.path]],
            ]
        }
        var location = entity("street", name: "Street", prompt: "A quiet hand-drawn street at blue hour.")
        location["view_purpose"] = [["view": "wide", "purpose": "establishing"]]
        location["floorplan"] = ""
        location["zones"] = [[
            "id": "street_main",
            "description": "Main street",
            "status": "clean",
            "bible_assets": [Self.referenceSheets["street"]!.path],
        ]]
        location["scene3d"] = ["panorama": "", "provider": "", "povs": []]
        _ = try await setup.runOK("write_bible", args: [
            "project_dir": dataRoot.path,
            "look": ["style": style],
            "characters": [entity("mouse", name: "Mouse", prompt: "A small grey hand-drawn mouse.")],
            "ensembles": [],
            "props": [entity("cheese", name: "Cheese", prompt: "A yellow wedge of cheese.")],
            "locations": [location],
        ])
        try recordLegacyLineage("bible", dataRoot: dataRoot)

        let store = YAMLArtifactStore(dataRoot: dataRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        for phase in ["project_init", "analysis", "brief", "production_design", "treatment", "storyboard"] {
            GatesOperations.approve(&gates, phase: phase)
        }
        try store.save(gates, to: PipelineLayout.gatesFile)
        _ = try await harness.runGateOK("approve_gate", args: [
            "project_dir": dataRoot.path, "phase": "bible",
        ])
        ready = true
        return ReferenceShotlistProject(
            harness: harness,
            dataRoot: dataRoot,
            cleanup: cleanup,
            binding: binding,
            activation: routing.activation,
            candidates: routing.candidates,
            route: route
        )
    }

    /// write_shotlist arguments whose reference demands copy only published contract and route values.
    private func referenceShotlistArguments(_ route: PublishedReferenceRoute) -> [String: Any] {
        var shots: [[String: Any]] = []
        var executions: [[String: Any]] = []
        for (index, planned) in Self.referenceShots.enumerated() {
            let start = Double(index) * 4
            let sheets = planned.entities.map { (entity: $0, sheet: Self.referenceSheets[$0]!) }
            shots.append([
                "id": planned.id,
                "section": "intro",
                "time_start": start,
                "time_end": start + 4,
                "duration_s": 4,
                "type": "performance",
                "source_mode": "generated",
                "description": "The mouse crosses the street toward the cheese.",
                "visual_prompt": "At t=0 the hand-drawn street waits in a wide blue-hour frame.",
                "mood": "restrained",
                "character_refs": planned.entities.contains("mouse") ? ["mouse"] : [],
                "character_views": [],
                "keyframe_strategy": "none",
                "visible_zones": ["street_main"],
                "zone_introduces": [],
                "character_blocking": [],
                "prop_refs": planned.entities.contains("cheese") ? ["cheese"] : [],
                "prop_views": [],
                "redo": false,
                "scene_video_provider": "fal",
                "seedance_input_mode": "reference",
                "reference_image_refs": sheets.map { $0.sheet.path },
                "chain_with_previous_end": false,
                "transition_in": "hard_cut",
                "transition_out": "hard_cut",
                "production_plan": [
                    "primary_action": "The mouse crosses the street.",
                    "camera_movement": "static",
                    "narrative_beat": "establish",
                    "renderability": "green",
                    "risks": [],
                    "continuity_locks": [],
                    "blocking_anchors": [],
                ],
            ])
            let demands: [[String: Any]] = sheets.map { item in
                [
                    "id": "\(planned.id)-\(item.entity)",
                    "asset_path": item.sheet.path,
                    "modality": route.modality,
                    "semantic_job_id": route.semanticJobID,
                    "is_required": true,
                    "priority": 0,
                    "preservation_scope_ids": [],
                    "exclusion_demand_ids": [],
                    "input_slot_id": route.inputSlotID,
                    "mode_id": route.modeID,
                    "identity_lock": false,
                    "entity_id": item.entity,
                    "canon_ids": [],
                    "view_id": item.sheet.view,
                ]
            }
            executions.append([
                "id": planned.id,
                "storyboard_step_ids": planned.steps,
                "source_mode": ExecutionSourceModeV1.generated.rawValue,
                "start_state": ["summary": "The street is empty.", "entity_state_ids": []],
                "end_state": ["summary": "The mouse has crossed.", "entity_state_ids": []],
                "blocking": [],
                "timed_action_beats": [],
                "acceptance": [[
                    "id": "accept-\(planned.id)",
                    "requirement": "Every anchored entity stays recognizable.",
                    "severity": "required",
                ]],
                "generation_requirement": [
                    "modality_id": CapabilityModalityV1.video.rawValue,
                    "mode_ids": [route.modeID],
                    "duration": ["minimum_seconds": 6, "maximum_seconds": 6, "allows_automatic": false],
                    "requires_output_audio": false,
                ],
                "core_inputs": [:],
                "reference_demands": demands,
                "conditioning": [
                    "strategy": ConditioningStrategyKindV1.referenceAnchor.rawValue,
                    "rationale": "Hold the Bible identities of every anchored entity.",
                    "mode_ids": [route.modeID],
                    "anchor_demand_ids": demands.compactMap { $0["id"] as? String },
                ],
            ])
        }
        return [
            "shots": shots,
            "execution_shots": executions,
        ]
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
        _ = try await project.harness.runOK("write_shotlist", args: [
            "origin": "agentProposal", "proposal": ProductionPlanningAcceptanceFixture.object(project.proposal),
        ])
        #expect(context.editor.agentService.pendingDialog == nil)
        let after = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        for phase in earlier {
            #expect(after.get(phase) == before.get(phase), "gate \(phase) changed")
        }
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: context.dataRoot)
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

    @Test("Legacy generic Bible to Shot List run retains DTO reference routing and recording")
    func legacyAutonomousBibleToShotlistRun() async throws {
        let project = try await prepareLegacyReferenceShotlistProject()
        defer {
            project.harness.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: project.cleanup)
        }
        let h = project.harness
        let dataRoot = project.dataRoot
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        let earlier = [
            "project_init", "analysis", "brief", "production_design",
            "treatment", "storyboard", "bible",
        ]
        let gatesBefore = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        #expect(earlier.allSatisfy { gatesBefore.get($0).approved })
        #expect(latestShotlistVersion(dataRoot: dataRoot) == nil)

        _ = try await h.runOK("write_shotlist", args: referenceShotlistArguments(project.route).merging(
            ["project_dir": dataRoot.path]
        ) { _, new in new })
        #expect(latestShotlistVersion(dataRoot: dataRoot) == 1)
        #expect(h.editor.agentService.pendingDialog == nil)
        let gatesAfter = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        for phase in earlier {
            #expect(gatesAfter.get(phase) == gatesBefore.get(phase), "gate \(phase) changed")
        }
        let shotlist = try #require(try loadShotlist(dataRoot: dataRoot))
        #expect(shotlist.shots.map(\.id) == Self.referenceShots.map { $0.id })
        try PipelineShotlistWriter.validate(shotlist, dataRoot: dataRoot,
            declaredPack: project.binding?.id, declaredBinding: project.binding, declaredProductionContract: nil)
        try PipelineExecutionPlanWriter.requireCurrentShotlistBinding(dataRoot: dataRoot)
        let readiness = await NativeGateWriter.controlReadiness(
            projectDir: FrameInventory.projectHome(of: dataRoot),
            phase: "shotlist",
            declaredPack: project.binding?.id,
            declaredBinding: project.binding,
            declaredProductionContract: nil,
            executionCoordinator: h.editor.pipelinePhaseRunCoordinator
        ).approval
        #expect(readiness.isReady, "\(readiness.blocker ?? "")")

        // Render tools belong to later phases; this harness only checks per-shot routability.
        let render = ToolHarness(
            providerActivation: { project.activation },
            productionRouteCandidates: project.candidates,
            catalogReadiness: { true },
            modelAvailability: ModelAvailabilityGate(),
            isModelEnabled: { _ in true }
        )
        for (entity, sheet) in Self.referenceSheets {
            render.editor.mediaAssets.append(MediaAsset(
                id: "bible-\(entity)",
                url: dataRoot.appendingPathComponent(sheet.path),
                type: .image,
                name: entity
            ))
        }
        let home = FrameInventory.projectHome(of: dataRoot)
        for planned in Self.referenceShots {
            let nextObject = try await render.runOK("next_render_shot", args: [
                "project_dir": dataRoot.path, "phase": "preview",
            ])
            let next = try #require(nextObject as? [String: Any])
            #expect(next["shot_id"] as? String == planned.id)
            #expect(next["production_route"] as? [String: Any] != nil)
            #expect(next["optional_reference_drops"] == nil)
            let bound = (next["reference_plan"] as? [[String: Any]] ?? []).compactMap {
                $0["demand_id"] as? String
            }
            #expect(Set(bound) == Set(planned.entities.map { "\(planned.id)-\($0)" }))
            let routing = try PipelineProductionRouting.requireCurrent(
                shotID: planned.id,
                dataRoot: dataRoot,
                activation: project.activation,
                candidateProvider: project.candidates
            )
            try addGeneratedVideo(
                "\(planned.id)-video",
                at: home.appendingPathComponent("\(planned.id).mp4"),
                to: render,
                dataRoot: dataRoot,
                shotId: planned.id,
                currentRouting: routing
            )
            _ = try await render.runOK("record_render", args: [
                "project_dir": dataRoot.path, "phase": "preview", "shot_id": planned.id,
                "output": "\(planned.id)-video", "cost_eur": 1.0,
            ])
        }
        let done = try await render.runOK("next_render_shot", args: [
            "project_dir": dataRoot.path, "phase": "preview",
        ]) as? [String: Any]
        #expect(done?["done"] as? Bool == true)
    }

    @Test("write_shotlist schema rejects invented roles; the writer rejects retired and unroutable slots")
    func writeShotlistRejectsGuessedReferenceIdentifiers() async throws {
        let project = try await prepareLegacyReferenceShotlistProject()
        defer {
            project.harness.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: project.cleanup)
        }
        let h = project.harness
        let dataRoot = project.dataRoot
        let valid = referenceShotlistArguments(project.route).merging(
            ["project_dir": dataRoot.path]
        ) { _, new in new }
        func firstDemandChanged(_ field: String, to value: String) throws -> [String: Any] {
            var arguments = valid
            var executions = try #require(arguments["execution_shots"] as? [[String: Any]])
            var demands = try #require(executions[0]["reference_demands"] as? [[String: Any]])
            demands[0][field] = value
            executions[0]["reference_demands"] = demands
            arguments["execution_shots"] = executions
            return arguments
        }
        func rejected(_ arguments: [String: Any]) async -> String {
            h.executor.resetPipelineRepairAttempts()
            let result = await h.runRaw("write_shotlist", args: arguments)
            #expect(result.isError)
            #expect(latestShotlistVersion(dataRoot: dataRoot) == nil)
            #expect(h.editor.agentService.pendingDialog == nil)
            return ToolHarness.textOf(result)
        }

        for role in ["location", "environment", "core.location", "foo.bar"] {
            let arguments = try firstDemandChanged("semantic_job_id", to: role)
            let text = await rejected(arguments)
            #expect(text.contains("execution_shots[0].reference_demands[0].semantic_job_id"), "\(text)")
            #expect(text.contains("expected one of"), "\(text)")
            #expect(text.contains(CoreReferenceSemanticJobIDV1.referenceAnchor), "\(text)")
        }

        let retiredSlot = try firstDemandChanged("input_slot_id", to: "reference.image.anchor")
        let retired = await rejected(retiredSlot)
        #expect(retired.contains("execution_shot[s001].reference_demands[0].input_slot_id"), "\(retired)")
        #expect(retired.contains("retired"), "\(retired)")
        #expect(retired.contains(CoreReferenceInputSlotIDV1.referenceImage), "\(retired)")

        let videoSlot = try firstDemandChanged("input_slot_id", to: CoreReferenceInputSlotIDV1.referenceVideo)
        let unroutable = await rejected(videoSlot)
        #expect(unroutable.contains("execution_shot[s001].reference_demands[0].input_slot_id"), "\(unroutable)")
        #expect(unroutable.contains("no activated video route offers"), "\(unroutable)")

        let undeclaredMode = try firstDemandChanged("mode_id", to: "fixture-unoffered")
        let foreignMode = await rejected(undeclaredMode)
        #expect(foreignMode.contains("execution_shot[s001].generation_requirement.mode_ids"), "\(foreignMode)")
        #expect(foreignMode.contains("fixture-unoffered"), "\(foreignMode)")

        h.executor.resetPipelineRepairAttempts()
        _ = try await h.runOK("write_shotlist", args: valid)
        #expect(latestShotlistVersion(dataRoot: dataRoot) == 1)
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

    @Test("native shot source edits use the canonical pipeline data root")
    func nativeShotSourceEditUsesPipelineDataRoot() async throws {
        let cleanup = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "shot-source-root-\(UUID().uuidString)",
                isDirectory: true
            )
        let package = cleanup.appendingPathComponent(
            "Project.ngv",
            isDirectory: true
        )
        try Fixtures.prepareProjectPackage(at: package)
        _ = try ProjectScaffold.initProject(
            home: package,
            name: "demo",
            mode: .beat
        )

        let harness = ToolHarness()
        harness.editor.projectURL = package
        defer {
            harness.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let workingHome = try #require(harness.editor.workingRoot)
        let workingDataRoot = try #require(
            DataRootResolver.dataRoot(of: workingHome)
        )
        let initialInputs = try prepareNativeSourceExecution(
            dataRoot: workingDataRoot
        )
        let store = YAMLArtifactStore(dataRoot: workingDataRoot)
        var gates = try store.load(
            Gates.self,
            at: PipelineLayout.gatesFile
        )
        for phase in coreGatePhases.prefix(while: { $0 != "shotlist" }) {
            GatesOperations.approve(&gates, phase: phase)
        }
        try store.save(gates, to: PipelineLayout.gatesFile)
        let unchangedInput = initialInputs[1]

        let changed = await harness.editor.setShotSourceMode(
            shotId: "s001",
            to: .imported
        )

        #expect(changed)
        #expect(FileManager.default.fileExists(
            atPath: workingHome.appendingPathComponent(".ngv-dirty").path
        ))
        let shotlist = try #require(
            try loadShotlist(dataRoot: workingDataRoot)
        )
        #expect(shotlist.shots.first?.sourceMode == .imported)
        #expect(shotlist.shots.first?.productionPlan == nil)
        #expect(shotlist.shots.first?.sourcePath == nil)
        #expect(
            !FileManager.default.fileExists(
                atPath: workingHome.appendingPathComponent(
                    "shotlist",
                    isDirectory: true
                ).path
            )
        )
        #expect(latestShotlistVersion(dataRoot: workingDataRoot) == 2)
        try PipelineExecutionPlanWriter.requireCurrentShotlistBinding(
            dataRoot: workingDataRoot
        )
        let (executionPlan, context) = try PipelineExecutionPlanWriter.load(
            dataRoot: workingDataRoot
        )
        #expect(executionPlan.shots.map(\.sourceMode) == [.imported, .generated])
        #expect(context.artifacts.contains {
            $0.role == PipelineExecutionShotInputStore.artifactRole
                && $0.path == PipelineLayout.executionShotInputsFile
        })
        let storedInputs = try PipelineExecutionShotInputStore.loadCurrent(
            dataRoot: workingDataRoot
        ).executionShots
        #expect(storedInputs[0].sourceMode == .imported)
        #expect(storedInputs[1] == unchangedInput)
        let productionInputs = try PipelineProductionInputsWriter.load(
            shotID: "s002",
            dataRoot: workingDataRoot
        )
        #expect(productionInputs.1.shotID == "s002")
        #expect(productionInputs.2.shotID == "s002")
        #expect(!FileManager.default.fileExists(
            atPath: PipelineLayout.url(
                PipelineLayout.referenceDemandSetFile(shotID: "s001"),
                in: workingDataRoot
            ).path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: PipelineLayout.url(
                PipelineLayout.productionInputTemplateFile(shotID: "s001"),
                in: workingDataRoot
            ).path
        ))

        let beforeFailure = try recursiveFileBytes(in: workingHome)
        let invalidEnhancement = await harness.editor.setShotSourceMode(
            shotId: "s001",
            to: .aiEnhanced
        )
        #expect(!invalidEnhancement)
        #expect(latestShotlistVersion(dataRoot: workingDataRoot) == 2)
        #expect(try recursiveFileBytes(in: workingHome) == beforeFailure)
    }

    @Test("native source edit preserves a successor's exact chain binding")
    func nativeShotSourceEditRejectsChainRetargeting() async throws {
        let cleanup = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "shot-source-chain-\(UUID().uuidString)",
                isDirectory: true
            )
        let package = cleanup.appendingPathComponent("Project.ngv", isDirectory: true)
        try Fixtures.prepareProjectPackage(at: package)
        let packageDataRoot = try ProjectScaffold.initProject(
            home: package,
            name: "demo",
            mode: .beat
        )
        _ = try prepareNativeSourceExecution(
            dataRoot: packageDataRoot,
            chainedSuccessor: true
        )

        let harness = ToolHarness()
        harness.editor.projectURL = package
        defer {
            harness.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let workingHome = try #require(harness.editor.workingRoot)
        let workingDataRoot = try #require(DataRootResolver.dataRoot(of: workingHome))
        let store = YAMLArtifactStore(dataRoot: workingDataRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        for phase in coreGatePhases.prefix(while: { $0 != "shotlist" }) {
            GatesOperations.approve(&gates, phase: phase)
        }
        try store.save(gates, to: PipelineLayout.gatesFile)
        let before = try recursiveFileBytes(in: workingHome)

        let changed = await harness.editor.setShotSourceMode(
            shotId: "s001",
            to: .imported
        )

        #expect(!changed)
        #expect(try recursiveFileBytes(in: workingHome) == before)
        try PipelineExecutionPlanWriter.requireCurrentShotlistBinding(
            dataRoot: workingDataRoot
        )
        let shotlist = try #require(try loadShotlist(dataRoot: workingDataRoot))
        #expect(ChainContinuity.chainPredecessor(shotlist, shotId: "s002") == "s001")
    }

    @Test("shotlist writes fail closed when declared pack state is unreadable")
    func shotlistWriteRejectsUnreadablePackState() throws {
        let (_, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let binding = try activatePack("musicvideo", dataRoot: dataRoot)
        let home = FrameInventory.projectHome(of: dataRoot)
        #expect(try ProjectPackGate.requireMutation(projectURL: home,
            declaredPack: "musicvideo", declaredBinding: binding, declaredProductionContract: nil) == "musicvideo")
        try Data("{broken".utf8).write(to: home.appendingPathComponent(ProjectPluginSettings.filename))
        #expect(ProjectPluginSettings.bindingResolution(projectURL: home) == .unreadable)

        do {
            _ = try PipelineShotlistWriter.write(
                try minimalShotlist(),
                dataRoot: dataRoot,
                declaredPack: "musicvideo",
                declaredBinding: binding,
                declaredProductionContract: nil
            )
            Issue.record("The writer accepted unreadable live format settings.")
        } catch let error as ToolError {
            #expect(error.message == "This project's format settings are unreadable, so it can't be saved.")
        }
        #expect(latestShotlistVersion(dataRoot: dataRoot) == nil)
    }

    @Test("shotlist writer rejects a same-ID version change before writing")
    func shotlistWriteRejectsSameIDPackVersionChange() throws {
        let (_, dataRoot, cleanup) = try scaffold()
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

        #expect(throws: ToolError.self) {
            _ = try PipelineShotlistWriter.write(
                try minimalShotlist(),
                dataRoot: dataRoot,
                declaredPack: trusted.id,
                declaredBinding: trusted,
                declaredProductionContract: nil
            )
        }
        #expect(latestShotlistVersion(dataRoot: dataRoot) == nil)
    }

    @Test("shotlist writes fail closed when the Brief is unreadable")
    func shotlistWriteRejectsUnreadableBrief() throws {
        let (_, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        try Data("{broken".utf8).write(
            to: PipelineLayout.url(PipelineLayout.briefFile, in: dataRoot)
        )

        #expect(throws: ToolError.self) {
            _ = try PipelineShotlistWriter.write(
                try minimalShotlist(),
                dataRoot: dataRoot,
                declaredPack: nil,
                declaredProductionContract: nil
            )
        }
        #expect(latestShotlistVersion(dataRoot: dataRoot) == nil)
    }

    @Test("native shot source edits cannot bypass the current pipeline phase")
    func nativeShotSourceEditRequiresCurrentPhase() async throws {
        let cleanup = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "shot-source-phase-\(UUID().uuidString)",
                isDirectory: true
            )
        let package = cleanup.appendingPathComponent(
            "Project.ngv",
            isDirectory: true
        )
        try Fixtures.prepareProjectPackage(at: package)
        let packageDataRoot = try ProjectScaffold.initProject(
            home: package,
            name: "demo",
            mode: .beat
        )
        try activatePack("musicvideo", dataRoot: packageDataRoot)
        _ = try saveShotlist(try minimalShotlist(), to: packageDataRoot)

        let harness = ToolHarness()
        harness.editor.projectURL = package
        defer {
            harness.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let workingDataRoot = try #require(
            harness.editor.workingRoot.flatMap {
                DataRootResolver.dataRoot(of: $0)
            }
        )

        let changed = await harness.editor.setShotSourceMode(
            shotId: "s001",
            to: .imported
        )

        #expect(!changed)
        #expect(latestShotlistVersion(dataRoot: workingDataRoot) == 1)
        let shotlist = try #require(
            try loadShotlist(dataRoot: workingDataRoot)
        )
        #expect(shotlist.shots.first?.sourceMode == .generated)
    }

    @Test("record_render then get_render_manifest / next_render_shot reflect the entry")
    func renderManifestRoundTrip() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(
            try minimalShotlist(keyframeStrategy: .none),
            to: dataRoot
        )
        let dir = dataRoot.path
        let video = FrameInventory.projectHome(of: dataRoot)
            .appendingPathComponent("s001.mp4")
        try addGeneratedVideo(
            "s001-video",
            at: video,
            to: h,
            dataRoot: dataRoot
        )

        let recorded = try await h.runOK("record_render", args: [
            "project_dir": dir, "phase": "preview", "shot_id": "s001",
            "output": "s001-video", "cost_eur": 1.5,
        ]) as? [String: Any]
        #expect(recorded?["shot_id"] as? String == "s001")
        #expect(recorded?["status"] as? String == "rendered")
        #expect(recorded?["reported_phase_cost_eur"] as? Double == 1.5)

        let manifest = try await h.runOK("get_render_manifest", args: ["project_dir": dir, "phase": "preview"]) as? [String: Any]
        #expect(manifest?["phase"] as? String == "preview")
        let entries = try #require(manifest?["entries"] as? [String: Any])
        #expect(entries["s001"] != nil)
        let summary = try #require(manifest?["summary"] as? [String: Any])
        #expect(summary["total"] as? Int == 1)
        #expect(summary["rendered"] as? Int == 1)
        #expect(summary["reported_phase_cost_eur"] as? Double == 1.5)
        let proof = try loadRenderProofManifest(
            dataRoot: dataRoot,
            phase: "preview"
        )
        let entryProof = try #require(proof.entries["s001"])
        #expect(entryProof.output == "s001.mp4")
        #expect(entryProof.generationModel == "video-model")
        #expect(
            entryProof.providerPrompt
                == "Compiled provider prompt for s001-video."
        )
        #expect(entryProof.outputSha256 == (try FileDigest.sha256(of: video)))

        // s001 rendered → next_render_shot reports done.
        let next = try await h.runOK("next_render_shot", args: ["project_dir": dir, "phase": "preview"]) as? [String: Any]
        #expect(next?["done"] as? Bool == true)

        try Data("replaced-outside-the-render-path".utf8).write(to: video)
        let stale = await h.runRaw(
            "next_render_shot",
            args: ["project_dir": dir, "phase": "preview"]
        )
        #expect(stale.isError)
        #expect(
            ToolHarness.textOf(stale).contains("publication is unreadable")
                || ToolHarness.textOf(stale).contains("does not match")
        )
        let staleManifest = await h.runRaw(
            "get_render_manifest",
            args: ["project_dir": dir, "phase": "preview"]
        )
        #expect(staleManifest.isError)
    }

    @Test("record_render preserves the submitted asset provenance when URLs collide")
    func renderManifestUsesSubmittedAssetProvenance() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(
            try minimalShotlist(keyframeStrategy: .none),
            to: dataRoot
        )
        let video = FrameInventory.projectHome(of: dataRoot)
            .appendingPathComponent("s001.mp4")
        try Data("current".utf8).write(to: video)
        h.editor.mediaAssets.append(
            MediaAsset(
                id: "stale-video",
                url: video,
                type: .video,
                name: "stale",
                generationInput: GenerationInput(
                    prompt: "Stale provider prompt.",
                    model: "stale-model",
                    duration: 4,
                    aspectRatio: "16:9"
                )
            )
        )
        try addGeneratedVideo(
            "current-video",
            at: video,
            to: h,
            dataRoot: dataRoot
        )

        _ = try await h.runOK("record_render", args: [
            "project_dir": dataRoot.path,
            "phase": "preview",
            "shot_id": "s001",
            "output": "current-video",
        ])

        let proof = try loadRenderProofManifest(
            dataRoot: dataRoot,
            phase: "preview"
        )
        #expect(
            proof.entries["s001"]?.providerPrompt
                == "Compiled provider prompt for current-video."
        )
        #expect(proof.entries["s001"]?.generationModel == "video-model")
    }

    @Test("record_render rejects media compiled for another shot")
    func renderManifestRejectsAnotherShotBinding() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(
            try minimalShotlist(keyframeStrategy: .none),
            to: dataRoot
        )
        let video = FrameInventory.projectHome(of: dataRoot)
            .appendingPathComponent("wrong-shot.mp4")
        try addGeneratedVideo(
            "wrong-shot",
            at: video,
            to: h,
            dataRoot: dataRoot
        )
        let asset = try #require(
            h.editor.mediaAssets.first { $0.id == "wrong-shot" }
        )
        var input = try #require(asset.generationInput)
        input.promptShotId = "s999"
        asset.generationInput = input

        let result = await h.runRaw("record_render", args: [
            "project_dir": dataRoot.path,
            "phase": "preview",
            "shot_id": "s001",
            "output": "wrong-shot",
        ])

        #expect(result.isError)
        #expect(
            ToolHarness.textOf(result)
                .contains("was not compiled for shot 's001'")
        )
    }

    @Test("record_render rejects media compiled before the shot plan changed")
    func renderManifestRejectsStalePlanBinding() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let firstPlan = try ShotProductionPlan(
            primaryAction: "The performer crosses the doorway.",
            cameraMovement: .static,
            renderability: .green
        )
        _ = try saveShotlist(
            try minimalShotlist(
                keyframeStrategy: .none,
                productionPlan: firstPlan
            ),
            to: dataRoot
        )
        let video = FrameInventory.projectHome(of: dataRoot)
            .appendingPathComponent("stale-plan.mp4")
        try addGeneratedVideo(
            "stale-plan",
            at: video,
            to: h,
            dataRoot: dataRoot
        )
        let revisedPlan = try ShotProductionPlan(
            primaryAction: "The performer stops inside the doorway.",
            cameraMovement: .dollyIn,
            renderability: .green
        )
        _ = try saveShotlist(
            try minimalShotlist(
                keyframeStrategy: .none,
                productionPlan: revisedPlan
            ),
            to: dataRoot
        )

        let result = await h.runRaw("record_render", args: [
            "project_dir": dataRoot.path,
            "phase": "preview",
            "shot_id": "s001",
            "output": "stale-plan",
        ])

        #expect(result.isError)
        #expect(
            ToolHarness.textOf(result)
                .contains("current shot production plan")
        )
    }

    @Test("next render shot hands a chained shot the predecessor's exact last frame")
    func nextRenderShotResolvesChainStart() async throws {
        let routing = falRoutingDependencies()
        let (h, dataRoot, cleanup) = try scaffold(
            providerActivation: { routing.activation },
            productionRouteCandidates: routing.candidates
        )
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try prepareNativeSourceExecution(
            dataRoot: dataRoot,
            chainedSuccessor: true,
            finalResolution: .res720p
        )
        let home = FrameInventory.projectHome(of: dataRoot)
        let firstVideo = home.appendingPathComponent("s001.mp4")
        let lastFrame = home.appendingPathComponent("s001-last.png")
        let first = try await h.runOK(
            "next_render_shot",
            args: [
                "project_dir": dataRoot.path,
                "phase": "preview",
            ]
        ) as? [String: Any]
        #expect(first?["shot_id"] as? String == "s001")
        let firstRouting = try PipelineProductionRouting.requireCurrent(
            shotID: "s001",
            dataRoot: dataRoot,
            activation: routing.activation,
            candidateProvider: routing.candidates
        )
        let currentShotlist = try #require(try loadShotlist(dataRoot: dataRoot))
        let discipline = PipelineProductionRouting.disciplineSidecar(
            shotlist: currentShotlist,
            dataRoot: dataRoot
        )
        #expect(
            discipline.route(for: "s001")
                == ProductionRouteDisciplineV1(
                    capabilityProfile: firstRouting.route.capabilitySnapshot
                        .capabilities.effective
                )
        )
        try addGeneratedVideo(
            "s001-video",
            at: firstVideo,
            to: h,
            dataRoot: dataRoot,
            currentRouting: firstRouting
        )
        try addGeneratedImage("s001-last", at: lastFrame, to: h)
        let generationInput = try #require(
            h.editor.mediaAssets.first { $0.id == "s001-video" }?.generationInput
        )
        let generationRouting = try #require(generationInput.productionRouting)
        let outputSHA256 = try FileDigest.sha256(of: firstVideo)
        var manifest = RenderManifest(project: "demo", phase: "preview")
        record(
            &manifest,
            shotId: "s001",
            output: "s001.mp4",
            costEur: 1,
            phase: "preview",
            lastFramePath: "s001-last.png"
        )
        let proof = RenderProofManifest(
            project: "demo",
            phase: "preview",
            entries: [
                "s001": RenderProofEntry(
                    shotId: "s001",
                    output: "s001.mp4",
                    outputSha256: outputSHA256,
                    providerPrompt: generationInput.prompt,
                    generationModel: generationInput.model
                ),
            ]
        )
        let routingProof = PipelineRenderRoutingProofManifestV1(
            project: "demo",
            phase: "preview",
            entries: [
                "s001": PipelineRenderRoutingProofEntryV1(
                    shotID: "s001",
                    output: "s001.mp4",
                    outputSHA256: outputSHA256,
                    generation: generationRouting
                ),
            ]
        )
        let lastFrameData = try Data(contentsOf: lastFrame)
        let lastFrameProof = RenderLastFrameProofV1(
            shotID: "s001",
            phase: "preview",
            path: "s001-last.png",
            sha256: FileDigest.sha256(of: lastFrameData),
            sourceOutput: "s001.mp4",
            sourceOutputSHA256: outputSHA256,
            extractedAt: "2026-08-31T00:00:00+00:00"
        )
        _ = try PipelineRenderRecordWriter.publish(
            manifest: manifest,
            proof: proof,
            routingProof: routingProof,
            framesManifest: nil,
            replacingShotID: "s001",
            preparedLastFrame: .init(
                proof: lastFrameProof,
                data: lastFrameData
            ),
            expectedPublicationTransactionID: nil,
            dataRoot: dataRoot,
            declaredProductionContract: nil
        )

        let next = try await h.runOK(
            "next_render_shot",
            args: [
                "project_dir": dataRoot.path,
                "phase": "preview",
            ]
        ) as? [String: Any]

        #expect(next?["shot_id"] as? String == "s002")
        #expect(next?["chain_with_previous_end"] as? Bool == true)
        #expect(
            next?["chain_start_frame_media_ref"] as? String
                == "s001-last"
        )
        #expect(
            next?["chain_start_frame_path"] as? String
                == "s001-last.png"
        )
    }

    @Test("get_frames_manifest exposes role-aware prompt and exact-file audit state")
    func framesManifestReadSurface() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let image = FrameInventory.projectHome(of: dataRoot)
            .appendingPathComponent("s001.png")
        try Data("frame-v1".utf8).write(to: image)
        try saveFramesManifest(
            FramesManifest(
                project: "demo",
                generated: "2026-07-26T00:00:00Z",
                shots: [
                    ShotFrames(
                        shotId: "s001",
                        keyframeStrategy: "start",
                        frames: [
                            FrameEntry(
                                role: "start",
                                path: "s001.png",
                                runwayModel: "image-model",
                                providerPrompt: "Compiled provider prompt"
                            ),
                        ]
                    ),
                ]
            ),
            dataRoot: dataRoot
        )
        let digest = SHA256.hash(data: try Data(contentsOf: image))
            .map { String(format: "%02x", $0) }
            .joined()
        let checks = Dictionary(uniqueKeysWithValues: standardAuditCheckKeys.map {
            ($0, AuditCheck(status: .clean))
        })
        try saveFrameAudit(
            try FrameAudit(
                shotId: "s001",
                renderPath: "s001.png",
                renderSha256: digest,
                generated: "2026-07-26T00:00:00Z",
                auditor: "test",
                checks: checks,
                overall: .clean
            ),
            dataRoot: dataRoot
        )

        let current = try #require(
            try await h.runOK(
                "get_frames_manifest",
                args: ["project_dir": dataRoot.path]
            ) as? [String: Any]
        )
        let shots = try #require(current["shots"] as? [[String: Any]])
        let frames = try #require(shots.first?["frames"] as? [[String: Any]])
        #expect(frames.first?["provider_prompt"] as? String == "Compiled provider prompt")
        let audit = try #require(frames.first?["audit"] as? [String: Any])
        #expect(audit["current_image"] as? Bool == true)

        try Data("frame-v2".utf8).write(to: image)
        let stale = try #require(
            try await h.runOK(
                "get_frames_manifest",
                args: ["project_dir": dataRoot.path]
            ) as? [String: Any]
        )
        let staleShots = try #require(stale["shots"] as? [[String: Any]])
        let staleFrames = try #require(staleShots.first?["frames"] as? [[String: Any]])
        let staleAudit = try #require(staleFrames.first?["audit"] as? [String: Any])
        #expect(staleAudit["current_image"] as? Bool == false)
    }

    @Test("Frames queue requires and records every start_end role")
    func framesQueueIsRoleAware() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let shot = try Shot(
            id: "s001",
            section: "verse",
            timeStart: 0,
            timeEnd: 4,
            durationS: 4,
            type: .performance,
            description: "d",
            visualPrompt: "p",
            mood: "m",
            keyframeStrategy: .startEnd
        )
        let song = try Song(
            title: "t",
            audioPath: "a.wav",
            analysisPath: "an.json",
            bpm: 120,
            durationS: 4
        )
        _ = try saveShotlist(
            try Shotlist(
                schema_: shotlistSchemaVersion,
                mode: .section,
                project: "demo",
                song: song,
                generated: "2026-07-26",
                generator: "test",
                shots: [shot]
            ),
            to: dataRoot
        )

        let first = try #require(
            try await h.runOK(
                "next_render_shot",
                args: ["project_dir": dataRoot.path, "phase": "frames"]
            ) as? [String: Any]
        )
        #expect(first["shot_id"] as? String == "s001")
        #expect(first["role"] as? String == "start")

        let home = FrameInventory.projectHome(of: dataRoot)
        func addGeneratedFrame(_ id: String) throws {
            let url = home.appendingPathComponent("\(id).png")
            try Data(id.utf8).write(to: url)
            var input = GenerationInput(
                prompt: "Compiled \(id)",
                model: "image-model",
                duration: 0,
                aspectRatio: "16:9"
            )
            input.intent = "Frame \(id)"
            input.promptShotId = "s001"
            input.promptProjectKey = dataRoot.standardizedFileURL
                .resolvingSymlinksInPath().path
            input.promptShotFingerprint = try PromptCompiler.shotFingerprint(shot)
            h.editor.mediaAssets.append(
                MediaAsset(
                    id: id,
                    url: url,
                    type: .image,
                    name: id,
                    generationInput: input
                )
            )
        }

        try addGeneratedFrame("start-frame")
        _ = try await h.runOK("record_render", args: [
            "project_dir": dataRoot.path,
            "phase": "frames",
            "shot_id": "s001",
            "role": "start",
            "output": "start-frame",
        ])
        let second = try #require(
            try await h.runOK(
                "next_render_shot",
                args: ["project_dir": dataRoot.path, "phase": "frames"]
            ) as? [String: Any]
        )
        #expect(second["shot_id"] as? String == "s001")
        #expect(second["role"] as? String == "end")

        try addGeneratedFrame("end-frame")
        _ = try await h.runOK("record_render", args: [
            "project_dir": dataRoot.path,
            "phase": "frames",
            "shot_id": "s001",
            "role": "end",
            "output": "end-frame",
        ])
        let done = try #require(
            try await h.runOK(
                "next_render_shot",
                args: ["project_dir": dataRoot.path, "phase": "frames"]
            ) as? [String: Any]
        )
        #expect(done["done"] as? Bool == true)
        let manifest = try loadFramesManifest(dataRoot: dataRoot)
        #expect(Set(manifest.shot("s001")?.frames.map(\.role) ?? []) == ["start", "end"])
    }

    @Test("Frames recording rejects images without generation provenance")
    func framesRecordRequiresGenerationProvenance() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(try minimalShotlist(), to: dataRoot)
        let image = FrameInventory.projectHome(of: dataRoot)
            .appendingPathComponent("manual.png")
        try Data("manual".utf8).write(to: image)
        h.editor.mediaAssets.append(
            MediaAsset(
                id: "manual-image",
                url: image,
                type: .image,
                name: "manual"
            )
        )

        let result = await h.runRaw("record_render", args: [
            "project_dir": dataRoot.path,
            "phase": "frames",
            "shot_id": "s001",
            "role": "start",
            "output": "manual.png",
        ])

        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("no generation provenance"))
        let framesURL = PipelineLayout.url(
            PipelineLayout.framesManifestFile,
            in: dataRoot
        )
        #expect(!FileManager.default.fileExists(atPath: framesURL.path))
    }

    @Test("video recording rejects files without generation provenance")
    func videoRecordRequiresGenerationProvenance() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(try minimalShotlist(), to: dataRoot)
        let video = FrameInventory.projectHome(of: dataRoot)
            .appendingPathComponent("manual.mp4")
        try Data("manual".utf8).write(to: video)
        h.editor.mediaAssets.append(
            MediaAsset(
                id: "manual-video",
                url: video,
                type: .video,
                name: "manual"
            )
        )

        let result = await h.runRaw("record_render", args: [
            "project_dir": dataRoot.path,
            "phase": "final",
            "shot_id": "s001",
            "output": "manual.mp4",
        ])

        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("no generation provenance"))
        let manifest = try loadRenderManifest(
            dataRoot: dataRoot,
            phase: "final"
        )
        #expect(manifest.entries.isEmpty)
    }

    @Test("record_render rejects media that is still rendering")
    func recordRenderRequiresCompletedMedia() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(
            try minimalShotlist(keyframeStrategy: .none),
            to: dataRoot
        )
        let video = FrameInventory.projectHome(of: dataRoot)
            .appendingPathComponent("s001.mp4")
        try addGeneratedVideo(
            "s001-video",
            at: video,
            to: h,
            dataRoot: dataRoot
        )
        let asset = try #require(
            h.editor.mediaAssets.first { $0.id == "s001-video" }
        )
        asset.generationStatus = .rendering

        let result = await h.runRaw("record_render", args: [
            "project_dir": dataRoot.path,
            "phase": "preview",
            "shot_id": "s001",
            "output": "s001-video",
        ])

        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("not completed media"))
        let manifest = try loadRenderManifest(
            dataRoot: dataRoot,
            phase: "preview"
        )
        #expect(manifest.entries.isEmpty)
    }

    @Test("render tools refuse and preserve a corrupt manifest")
    func corruptRenderManifestIsNotOverwritten() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(try minimalShotlist(), to: dataRoot)
        let manifestURL = PipelineLayout.url(
            PipelineLayout.renderManifestFile(phase: "preview"),
            in: dataRoot
        )
        try FileManager.default.createDirectory(
            at: manifestURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let corrupt = Data("{\"entries\":".utf8)
        try corrupt.write(to: manifestURL)
        try Data("render".utf8).write(
            to: FrameInventory.projectHome(of: dataRoot)
                .appendingPathComponent("s001.mp4")
        )

        let next = await h.runRaw("next_render_shot", args: [
            "project_dir": dataRoot.path,
            "phase": "preview",
        ])
        let record = await h.runRaw("record_render", args: [
            "project_dir": dataRoot.path,
            "phase": "preview",
            "shot_id": "s001",
            "output": "s001.mp4",
        ])

        #expect(next.isError)
        #expect(record.isError)
        #expect(try Data(contentsOf: manifestURL) == corrupt)
    }

    @Test("next_render_shot surfaces the first unrendered shot's prompt")
    func nextRenderShotPending() async throws {
        let routing = falRoutingDependencies()
        let (h, dataRoot, cleanup) = try scaffold(
            providerActivation: { routing.activation },
            productionRouteCandidates: routing.candidates
        )
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let plan = try ShotProductionPlan(
            primaryAction: "performer turns toward camera",
            cameraMovement: .static,
            narrativeBeat: .performance,
            renderability: .yellow,
            risks: [.identityDrift],
            rescueCut: "Cut to a profile reaction",
            continuityLocks: ["silver jacket"]
        )
        _ = try publishExecutionShotlist(
            try minimalShotlist(
                keyframeStrategy: .none,
                productionPlan: plan
            ),
            dataRoot: dataRoot,
            finalResolution: .res720p
        )
        let next = try await h.runOK("next_render_shot", args: ["project_dir": dataRoot.path, "phase": "preview"]) as? [String: Any]
        #expect(next?["done"] as? Bool == false)
        #expect(next?["shot_id"] as? String == "s001")
        #expect(next?["visual_prompt"] as? String == "p")
        #expect(next?["source_mode"] as? String == "generated")
        let renderedPlan = next?["production_plan"] as? [String: Any]
        #expect(renderedPlan?["primary_action"] as? String == "performer turns toward camera")
        #expect(renderedPlan?["camera_movement"] as? String == "static")
        #expect(renderedPlan?["rescue_cut"] as? String == "Cut to a profile reaction")
    }

    /// A 3-shot shotlist: s001 imported, s002 generated, s003 ai_enhanced.
    private func hybridShotlist() throws -> Shotlist {
        func shot(_ id: String, _ start: Double, _ mode: SourceMode) throws -> Shot {
            let productionPlan = mode == .imported
                ? nil
                : try ShotProductionPlan(
                    primaryAction: "Hold the composition.",
                    cameraMovement: .static,
                    renderability: .green
                )
            return try Shot(
                id: id, section: "verse", timeStart: start, timeEnd: start + 4.0, durationS: 4.0,
                type: .performance, sourceMode: mode, description: "d",
                visualPrompt: "p", mood: "m", keyframeStrategy: .none,
                sourcePath: mode == .aiEnhanced
                    ? "media/s003-source.mp4"
                    : nil,
                productionPlan: productionPlan
            )
        }
        let song = try Song(title: "t", audioPath: "a.wav", analysisPath: "an.json", bpm: 120.0, durationS: 12.0)
        return try Shotlist(
            schema_: shotlistSchemaVersion, mode: .section, project: "demo", song: song,
            generated: "2026-01-01", generator: "test",
            shots: [
                try shot("s001", 0.0, .imported),
                try shot("s002", 4.0, .generated),
                try shot("s003", 8.0, .aiEnhanced),
            ]
        )
    }

    @Test("next_render_shot skips imported shots and returns ai_enhanced with its source_mode")
    func nextRenderShotSkipsLiveAction() async throws {
        let routing = hybridRoutingDependencies()
        let (h, dataRoot, cleanup) = try scaffold(
            providerActivation: { routing.activation },
            productionRouteCandidates: routing.candidates
        )
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let dir = dataRoot.path
        let home = FrameInventory.projectHome(of: dataRoot)
        try addSourceVideo(
            "s003-source",
            at: home.appendingPathComponent("media/s003-source.mp4"),
            to: h
        )
        _ = try publishExecutionShotlist(
            try hybridShotlist(),
            dataRoot: dataRoot,
            finalResolution: .res720p
        )
        // s001 is imported → skipped; the first render shot is the generated s002.
        let first = try await h.runOK("next_render_shot", args: ["project_dir": dir, "phase": "preview"]) as? [String: Any]
        #expect(first?["shot_id"] as? String == "s002")
        #expect(first?["source_mode"] as? String == "generated")
        let firstRouting = try PipelineProductionRouting.requireCurrent(
            shotID: "s002",
            dataRoot: dataRoot,
            activation: routing.activation,
            candidateProvider: routing.candidates
        )
        try addGeneratedVideo(
            "s002-video",
            at: home.appendingPathComponent("s002.mp4"),
            to: h,
            dataRoot: dataRoot,
            shotId: "s002",
            currentRouting: firstRouting
        )

        // Record s002 → the enhanced s003 is next (enhanced shots ARE queued).
        _ = try await h.runOK("record_render", args: [
            "project_dir": dir, "phase": "preview", "shot_id": "s002",
            "output": "s002-video", "cost_eur": 1.0,
        ])
        let second = try await h.runOK("next_render_shot", args: ["project_dir": dir, "phase": "preview"]) as? [String: Any]
        #expect(second?["shot_id"] as? String == "s003")
        #expect(second?["source_mode"] as? String == "ai_enhanced")
        #expect(second?["source_video_media_ref"] as? String == "s003-source")
        #expect(second?["source_video_path"] as? String == "media/s003-source.mp4")
        let currentRouting = try PipelineProductionRouting.requireCurrent(
            shotID: "s003",
            dataRoot: dataRoot,
            activation: routing.activation,
            candidateProvider: routing.candidates
        )
        #expect(currentRouting.modelID == "fixture-video-edit")
        #expect(currentRouting.requirement.duration?.preferredSeconds == 6)
        try addGeneratedVideo(
            "s003-video",
            at: home.appendingPathComponent("s003.mp4"),
            to: h,
            dataRoot: dataRoot,
            shotId: "s003",
            currentRouting: currentRouting
        )

        // Record s003 → done. s001 (imported) never appears, so the queue is empty.
        _ = try await h.runOK("record_render", args: [
            "project_dir": dir, "phase": "preview", "shot_id": "s003",
            "output": "s003-video", "cost_eur": 1.0,
        ])
        let done = try await h.runOK("next_render_shot", args: ["project_dir": dir, "phase": "preview"]) as? [String: Any]
        #expect(done?["done"] as? Bool == true)
    }

    @Test("next_render_shot rejects an AI-enhanced source that escapes through a symlink")
    func nextRenderShotRejectsEnhancedSourceSymlinkEscape() async throws {
        let routing = falRoutingDependencies()
        let (h, dataRoot, cleanup) = try scaffold(
            providerActivation: { routing.activation },
            productionRouteCandidates: routing.candidates
        )
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let home = FrameInventory.projectHome(of: dataRoot)
        let outside = cleanup.appendingPathComponent("outside.mp4")
        try Data("outside".utf8).write(to: outside)
        let source = home.appendingPathComponent("media/s003-source.mp4")
        try addSourceVideo(
            "s003-source",
            at: source,
            to: h
        )
        _ = try publishExecutionShotlist(
            try hybridShotlist(),
            dataRoot: dataRoot
        )
        try addGeneratedVideo(
            "s002-video",
            at: home.appendingPathComponent("s002.mp4"),
            to: h,
            dataRoot: dataRoot,
            shotId: "s002"
        )
        _ = try await h.runOK("record_render", args: [
            "project_dir": dataRoot.path,
            "phase": "preview",
            "shot_id": "s002",
            "output": "s002-video",
        ])
        try FileManager.default.removeItem(at: source)
        try FileManager.default.createSymbolicLink(
            at: source,
            withDestinationURL: outside
        )

        let result = await h.runRaw("next_render_shot", args: [
            "project_dir": dataRoot.path,
            "phase": "preview",
        ])

        #expect(result.isError)
        #expect(
            ToolHarness.textOf(result).contains(
                "no current project-local source video"
            )
        )
    }

    @Test("write_shotlist rejects AI-enhanced shots without a durable source")
    func shotlistWriterRequiresEnhancedSource() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        try YAMLArtifactStore(dataRoot: dataRoot).save(
            try Brief(
                project: "demo",
                generated: "2026-07-26T00:00:00Z",
                mission: .demo,
                targetPlatform: "YouTube",
                aspectRatio: .landscape16x9,
                projectMode: "section",
                budgetEur: 50,
                conceptType: .narrative,
                visualMedium: .animation2d,
                visualMediumNotes: "restrained hand-drawn animation",
                tone: [.quiet],
                figures: .none,
                lyricsIntegration: .metaphorical
            ),
            to: PipelineLayout.briefFile
        )
        _ = try writeMeasuredAnalysis(dataRoot: dataRoot)
        let shot: [String: Any] = [
            "id": "s001",
            "section": "verse",
            "time_start": 0,
            "time_end": 12,
            "duration_s": 12,
            "type": "performance",
            "source_mode": "ai_enhanced",
            "description": "Enhance the imported performance.",
            "visual_prompt": "Preserve the performance and restyle the surface.",
            "mood": "restrained",
            "character_refs": [],
            "character_views": [],
            "keyframe_strategy": "none",
            "visible_zones": [],
            "zone_introduces": [],
            "character_blocking": [],
            "prop_refs": [],
            "prop_views": [],
            "redo": false,
            "scene_video_provider": "runway",
            "seedance_input_mode": "keyframe",
            "reference_image_refs": [],
            "chain_with_previous_end": false,
            "transition_in": "hard_cut",
            "transition_out": "hard_cut",
            "production_plan": [
                "primary_action": "Restyle the imported performance.",
                "camera_movement": "static",
                "narrative_beat": "action",
                "renderability": "green",
                "risks": [],
                "continuity_locks": [],
                "blocking_anchors": [],
            ],
        ]

        let result = await h.runRaw("write_shotlist", args: [
            "project_dir": dataRoot.path,
            "shots": [shot],
            "execution_shots": [generatedExecutionShotInput()],
        ])

        #expect(result.isError)
        #expect(
            ToolHarness.textOf(result).contains(
                "source_path"
            )
        )
        #expect(try loadShotlist(dataRoot: dataRoot) == nil)
    }

    @Test("record_render never admits imported shots into a provider manifest")
    func renderManifestRejectsImportedShots() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(try hybridShotlist(), to: dataRoot)

        let result = await h.runRaw("record_render", args: [
            "project_dir": dataRoot.path,
            "phase": "final",
            "shot_id": "s001",
            "status": "failed",
        ])

        #expect(result.isError)
        #expect(
            ToolHarness.textOf(result).contains(
                "does not belong in a provider render manifest"
            )
        )
        #expect(
            (try loadRenderManifest(
                dataRoot: dataRoot,
                phase: "final"
            )).entries.isEmpty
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
        try MusicvideoPipelineLineage.requireCurrent(phase: "analysis", dataRoot: dataRoot)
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
        try MusicvideoPipelineLineage.requireCurrent(phase: "analysis", dataRoot: dataRoot)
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
        try ProjectPluginSettings.setActivePlugin(
            "unavailable-pack",
            projectURL: FrameInventory.projectHome(of: dataRoot)
        )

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
        #expect(ToolHarness.textOf(result).contains("not pinned to an exact version"))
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

extension WorkflowToolsTests {
    private func legacyRouteChangeCatalog(defaults: UserDefaults) throws -> ModelCatalog {
        let evidence = CapabilityEvidenceV1(
            sourceTitle: "WorkflowToolsTests synthetic two-model route-change fixture",
            observedAt: "2026-10-21T00:00:00Z", kind: .providerSchema, confidence: 1
        )
        let entries = try [
            "bytedance/seedance-2.0/text-to-video",
            "bytedance/seedance-2.5/text-to-video",
        ].map { modelID -> CatalogEntry in
            var entry = try #require(FalModelRegistry.model(for: modelID)?.entry)
            let offer = try #require(entry.offers?.first { $0.provider == .fal && $0.transport == .api })
            let policy = try #require(offer.productionInputPolicy)
            let offering = CatalogOfferingIdentity.make(offer: offer, modelID: modelID, modality: .video)
            func fields(origin: ResolvedCapabilityOriginV1) -> ResolvedCapabilityFieldsV1 {
                func value<Value>(_ value: Value, semantics: CapabilityValueSemanticsV1 = .hardAPILimit)
                    -> ResolvedCapabilityValueV1<Value> where Value: Codable & Sendable & Equatable {
                    .init(value: value, semantics: semantics, origin: origin, evidence: [evidence])
                }
                return ResolvedCapabilityFieldsV1(
                    integers: [
                        CapabilityFieldIDV1.visibleCharacters: value(0),
                        CapabilityFieldIDV1.referenceImages: value(0),
                        CapabilityFieldIDV1.referenceVideos: value(0),
                        CapabilityFieldIDV1.referenceAudios: value(0),
                        CapabilityFieldIDV1.totalReferences: value(0),
                    ],
                    decimals: [
                        CapabilityFieldIDV1.durationMinimum: value(5.0),
                        CapabilityFieldIDV1.durationMaximum: value(5.0),
                    ],
                    booleans: [
                        CapabilityFieldIDV1.firstFrame: value(false),
                        CapabilityFieldIDV1.lastFrame: value(false),
                        CapabilityFieldIDV1.sourceVideo: value(false),
                        CapabilityFieldIDV1.sourceVideoRequired: value(policy.requiresSourceVideo),
                        CapabilityFieldIDV1.framesCountTowardImageReferenceLimit: value(policy.framesCountTowardImageReferenceLimit),
                        CapabilityFieldIDV1.framesCountTowardTotalReferenceLimit: value(policy.framesCountTowardTotalReferenceLimit),
                        CapabilityFieldIDV1.nativeAudio: value(false),
                    ],
                    strings: [
                        CapabilityFieldIDV1.modes: value(["text-to-video"], semantics: .supportedSet),
                        CapabilityFieldIDV1.inputKinds: value(["text"], semantics: .supportedSet),
                        CapabilityFieldIDV1.outputKinds: value(["video"], semantics: .supportedSet),
                        CapabilityFieldIDV1.aspectRatios: value(["16:9"], semantics: .supportedSet),
                        CapabilityFieldIDV1.resolutions: value(["720p"], semantics: .supportedSet),
                    ],
                    integerLists: [CapabilityFieldIDV1.durationValues: value([5], semantics: .supportedSet)]
                )
            }
            entry.offers = [offer]
            entry.resolvedOfferingCapabilities = [ResolvedOfferingCapabilityProfileV1(
                offering: offering,
                intrinsic: ResolvedCapabilityProfileV1(
                    requestedIdentity: nil, resolvedIdentity: nil, defensiveProfileID: nil,
                    researchNeeded: false,
                    fields: fields(origin: .init(kind: .exact, profileID: "fixture-route-change/\(modelID)"))
                ),
                effective: ResolvedCapabilityProfileV1(
                    requestedIdentity: nil, resolvedIdentity: nil, defensiveProfileID: nil,
                    researchNeeded: false,
                    fields: fields(origin: .init(kind: .endpointOverlay,
                        profileID: "fixture-route-change-endpoint/\(modelID)", endpointID: offering.endpointID))
                )
            )]
            return entry
        }
        let catalog = ModelCatalog(preferences: ModelPreferences(defaults: defaults))
        catalog.load(entries: entries)
        #expect(catalog.lastError == nil)
        return catalog
    }

    @Test("approved legacy route changes recompile against the newly selected model")
    func approvedLegacyRouteChangeRecompilesForCurrentModel() async throws {
        let defaultsDomain = "WorkflowRouteChange-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: defaultsDomain))
        defer { defaults.removePersistentDomain(forName: defaultsDomain) }
        let catalog = try legacyRouteChangeCatalog(defaults: defaults)
        let activation = ProviderActivation(active: [ProviderActivation.Key(provider: .fal, transport: .api)])
        let candidates: ProductionRouteCandidateProvider = { catalog.productionRouteCandidates(activation: $0) }
        let (h, originalRoot, cleanup) = try scaffold(providerActivation: { activation }, productionRouteCandidates: candidates)
        let home = FrameInventory.projectHome(of: originalRoot)
        defer {
            h.editor.releaseWorkingCopy()
            if let key = ProjectIdentity.existingKey(for: home) { ProjectWorkingCopy.discard(key: key) }
            try? FileManager.default.removeItem(at: cleanup)
        }
        let plan = try ShotProductionPlan(primaryAction: "Hold the empty stage.", cameraMovement: .static, renderability: .green)
        let shotlist = try minimalShotlist(keyframeStrategy: .none, productionPlan: plan, duration: 3)
        let shot = try #require(shotlist.shots.first)
        #expect(CutHandles.orderableGrossDuration(for: shot, forceAll: true) == 5)
        _ = try publishExecutionShotlist(shotlist,
            dataRoot: originalRoot, finalResolution: .res720p)
        try Fixtures.prepareProjectPackage(at: home)
        h.editor.projectURL = home
        h.editor.generationBatchCoordinator.modelCatalog = catalog
        h.editor.generationBatchCoordinator.providerActivation = { activation }
        let working = try #require(h.editor.workingRoot)
        let root = try #require(DataRootResolver.dataRoot(of: working))
        let options = try PipelineProductionRouting.resolveOptions(shotID: "s001", dataRoot: root,
            activation: activation, candidateProvider: candidates)
        #expect(Set(options.map(\.modelID)) == Set([
            "bytedance/seedance-2.0/text-to-video",
            "bytedance/seedance-2.5/text-to-video",
        ]))
        let first = try #require(options.first)
        let second = try #require(options.first(where: { $0.modelID != first.modelID }))
        _ = try PipelineProductionRouting.resolveAndWrite(shotID: "s001", dataRoot: root,
            target: first.target, activation: activation, candidateProvider: candidates, declaredProductionContract: nil)
        let compiled = try await PromptCompiler.compile(intent: "A quiet empty stage remains still.",
            modelId: first.modelID, modality: .video, editor: h.editor, shotId: "s001",
            shot: try PromptCompiler.currentShotProjection(editor: h.editor, shotId: "s001"), modelCatalog: catalog)
        let selected = try PipelineProductionRouting.resolveAndWrite(shotID: "s001", dataRoot: root,
            target: second.target, activation: activation, candidateProvider: candidates, declaredProductionContract: nil)
        await #expect(throws: (any Error).self) {
            _ = try await PromptCompiler.recompile(token: compiled.token, text: compiled.text,
                for: second.modelID, editor: h.editor, modelCatalog: catalog)
        }
        let adapted = try await PromptCompiler.recompile(token: compiled.token, text: compiled.text,
            for: second.modelID, editor: h.editor, allowCurrentRoutingChange: true, modelCatalog: catalog)
        #expect(adapted.binding.routeArtifactSHA256 == selected.routeArtifactSHA256)
        #expect(adapted.binding.shotFingerprint == compiled.binding.shotFingerprint)
        #expect(PromptCompiler.validate(token: adapted.token, text: adapted.text,
            modelId: second.modelID, binding: adapted.binding))
        #expect(!PromptCompiler.validate(token: compiled.token, text: compiled.text,
            modelId: second.modelID, binding: compiled.binding))
    }
}
