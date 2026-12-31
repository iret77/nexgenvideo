import Foundation
import Testing
@testable import NexGenVideo
import NexGenEngine

/// #247 — the `write_brief` tool wraps the engine `Brief` type. These guard the two invariants that
/// make the tool a single source of truth: (1) the agent-facing field set stays exactly the `Brief`
/// wire keys minus the server-owned ones (drift guard), and (2) every enum field's schema options are
/// literally `EnumType.allCases.map(\.rawValue)`. Plus a round-trip through the executor.
@MainActor
@Suite("write_brief contract")
struct BriefWriteContractTests {

    private let serverOwned: Set<String> = ["schema", "project", "generated", "generator"]

    /// A `Brief` with EVERY optional field populated, so the synthesized encoder emits all wire keys
    /// (nil optionals are omitted). If a field is added to `Brief` without a matching contract entry,
    /// the drift test below sees an extra encoded key and fails.
    private func fullyPopulated() throws -> Brief {
        try Brief(
            schema: briefSchemaVersion, project: "p", generated: "g", generator: "gen",
            mission: .singleRelease, missionOther: "x", targetPlatform: "YouTube", targetAudience: "fans",
            aspectRatio: .landscape16x9, aspectRatioOther: "x",
            projectMode: "section",
            frameImageModel: .googleGemini3Pro, frameImageModelOther: "x",
            bibleImageModel: .falNanoBanana, budgetEur: 50,
            conceptType: .narrative, conceptTypeOther: "x",
            visualMedium: .liveActionStylized, visualMediumOther: "x", visualMediumNotes: "gritty grade",
            tone: [.dark, .poetic], toneOther: "x", styleReferences: ["ref"],
            figures: .artistOnly, figuresOther: "x", figureCountHint: "1",
            lyricsIntegration: .literal, lyricsIntegrationOther: "x",
            finalResolution: .res720p,
            cutHandlesMode: .backToBack, directorPattern: "pat",
            allowTextOverlays: true, notes: "n")
    }

    @Test("drift guard: encoded Brief wire keys minus server-owned equal the contract's agent-facing keys")
    func driftGuard() throws {
        let data = try JSONEncoder().encode(try fullyPopulated())
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let wireKeys = Set(object.keys)
        let agentFacing = Set(BriefWriteContract.fields.map(\.key))
        // The engine's Brief layout is fixed for the packs, so the host keeps exactly one key beside it.
        #expect(wireKeys.subtracting(serverOwned).union([BriefBibleImageModel.key]) == agentFacing)
        #expect(!wireKeys.contains(BriefBibleImageModel.key))
        // The server-owned fields must NOT appear in the agent-facing contract.
        #expect(agentFacing.isDisjoint(with: serverOwned))
    }

    @Test("every enum field's schema options equal EnumType.allCases.map(\\.rawValue)")
    func enumOptionsFromAllCases() throws {
        let expected: [String: [String]] = [
            "mission": Mission.allCases.map(\.rawValue),
            "aspect_ratio": AspectRatio.allCases.map(\.rawValue),
            "frame_image_model": FrameImageModel.allCases.map(\.rawValue),
            "bible_image_model": FrameImageModel.allCases.map(\.rawValue),
            "concept_type": ConceptType.allCases.map(\.rawValue),
            "visual_medium": VisualMedium.allCases.map(\.rawValue),
            "figures": FigurePresence.allCases.map(\.rawValue),
            "lyrics_integration": LyricsIntegration.allCases.map(\.rawValue),
            "final_resolution": VideoResolution.allCases.map(\.rawValue),
            "cut_handles_mode": CutHandlesMode.allCases.map(\.rawValue),
            "tone": ToneTag.allCases.map(\.rawValue),
            "project_mode": ["beat", "section", "multicam"],
        ]
        // Every enum/enum-array field in the contract must be covered here, and match exactly.
        for field in BriefWriteContract.fields {
            guard let options = field.enumOptions else { continue }
            let want = try #require(expected[field.key])
            if options != want {
                Issue.record("field \(field.key) options \(options) != allCases \(want)")
            }
        }
        // No enum field slipped past the expected map.
        let enumKeys = Set(BriefWriteContract.fields.filter { $0.enumOptions != nil }.map(\.key))
        #expect(enumKeys == Set(expected.keys))
    }

    // MARK: - Executor round-trip

    private func scaffold(catalog: ModelCatalog = .shared) throws -> (ToolHarness, URL, URL) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("write-brief-\(UUID().uuidString)", isDirectory: true)
        let home = tmp.appendingPathComponent("proj", isDirectory: true)
        let harness = ToolHarness(modelCatalog: catalog)
        return (harness, try harness.editor.openCoreBrief(at: home), tmp)
    }

    private func validArgs(dataRoot: URL) -> [String: Any] {
        [
            "project_dir": dataRoot.path,
            "mission": "single_release", "target_platform": "YouTube", "aspect_ratio": "16:9",
            "project_mode": "section", "concept_type": "narrative",
            "visual_medium": "live_action_realistic", "figures": "artist_only",
            "lyrics_integration": "literal",
        ]
    }

    @Test("a valid payload passes through the executor and reloads as a valid Brief")
    func validRoundTrip() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }

        let res = try await h.runOK("write_brief", args: validArgs(dataRoot: dataRoot)) as? [String: Any]
        #expect(res?["written"] as? Bool == true)
        #expect(res?["project"] as? String == "demo")

        let brief = try YAMLArtifactStore(dataRoot: dataRoot).load(Brief.self, at: PipelineLayout.briefFile)
        #expect(brief.mission == .singleRelease)
        #expect(brief.visualMedium == .liveActionRealistic)
        #expect(brief.project == "demo")
        #expect(brief.schema == briefSchemaVersion)
        #expect(brief.generator == "brief-agent@write_brief")
        let project = try YAMLArtifactStore(dataRoot: dataRoot).load(
            ProjectMeta.self,
            at: PipelineLayout.projectFile
        )
        #expect(project.mode == .section)
        #expect(project.budgetEur == brief.budgetEur)
    }

    @Test("An other frame choice requires a live image ID and pins the exact catalog entry")
    func catalogFrameModel() async throws {
        let catalog = ModelCatalog()
        catalog.load(entries: RunwayModelRegistry.discoveredEntries(availableModelIds: ["gen4_image_turbo"]))
        let (h, root, cleanup) = try scaffold(catalog: catalog)
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        var args = validArgs(dataRoot: root)
        args["frame_image_model"] = "other"
        for value in [nil, "unknown-image"] as [String?] {
            args["frame_image_model_other"] = value
            let result = await h.runRaw("write_brief", args: args)
            #expect(result.isError)
            #expect(ToolHarness.textOf(result).contains("frame_image_model_other"))
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(PipelineLayout.briefFile).path))
        }
        args["frame_image_model_other"] = "gen4_image_turbo"
        _ = try await h.runOK("write_brief", args: args)
        let stored = try YAMLArtifactStore(dataRoot: root).load(Brief.self, at: PipelineLayout.briefFile)
        #expect(stored.frameImageModelOther == "runway/gen4_image_turbo")
        #expect(ModelRouteProtection.projectModelIDs(dataRoot: root, models: catalog.image).contains("runway/gen4_image_turbo"))
    }

    @Test("A blank second model name beside a listed model counts as absent; a real one is refused")
    func blankOtherFrameModel() async throws {
        let (h, root, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        var args = validArgs(dataRoot: root)
        args["frame_image_model"] = FrameImageModel.falNanoBanana.rawValue
        args["frame_image_model_other"] = "gen4_image_turbo"
        let refused = await h.runRaw("write_brief", args: args)
        #expect(refused.isError && ToolHarness.textOf(refused).contains("Nothing was written."))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(PipelineLayout.briefFile).path))
        args["frame_image_model_other"] = " "
        args["bible_image_model_other"] = ""
        _ = try await h.runOK("write_brief", args: args)
        let stored = try YAMLArtifactStore(dataRoot: root).load(Brief.self, at: PipelineLayout.briefFile)
        #expect(stored.frameImageModel == .falNanoBanana && stored.frameImageModelOther == nil)
    }

    @Test("An other Bible choice keeps its own catalog ID through save, reread and a later rewrite")
    func catalogBibleModel() async throws {
        let catalog = ModelCatalog()
        catalog.load(entries: RunwayModelRegistry.discoveredEntries(availableModelIds: ["gen4_image", "gen4_image_turbo"]))
        let (h, root, cleanup) = try scaffold(catalog: catalog)
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        var args = validArgs(dataRoot: root)
        args["frame_image_model"] = "other"
        args["frame_image_model_other"] = "gen4_image_turbo"
        args["bible_image_model"] = "other"
        for value in [nil, "unknown-image"] as [String?] {
            args["bible_image_model_other"] = value
            let result = await h.runRaw("write_brief", args: args)
            #expect(result.isError)
            #expect(ToolHarness.textOf(result).contains("bible_image_model_other"))
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(PipelineLayout.briefFile).path))
        }
        args["bible_image_model_other"] = "gen4_image"
        _ = try await h.runOK("write_brief", args: args)
        #expect(try BriefBibleImageModel.read(dataRoot: root) == "runway/gen4_image")
        let binding = try BriefImageModelBinding.productionDesign(dataRoot: root, models: catalog.image)
        #expect(binding.briefField == "bible_image_model" && binding.catalogModelID == "runway/gen4_image")
        let protected = ModelRouteProtection.projectModelIDs(dataRoot: root, models: catalog.image)
        #expect(protected.isSuperset(of: ["runway/gen4_image", "runway/gen4_image_turbo"]))
        let shown = try JSONDecoder().decode(BriefData.self, from: NativeCockpitReader.briefJSON(dataRoot: root))
        #expect(shown.bibleImageModelOther == "runway/gen4_image")
        #expect(shown.frameImageModelOther == "runway/gen4_image_turbo")

        var brief = try YAMLArtifactStore(dataRoot: root).load(Brief.self, at: PipelineLayout.briefFile)
        brief.notes = "Keep the grain."
        try PipelineBriefArtifactWriter.write(brief, dataRoot: root)
        #expect(try BriefBibleImageModel.read(dataRoot: root) == "runway/gen4_image")
        brief.bibleImageModel = nil
        try PipelineBriefArtifactWriter.write(brief, dataRoot: root)
        #expect(try BriefBibleImageModel.read(dataRoot: root) == nil)
        #expect(try BriefImageModelBinding.productionDesign(dataRoot: root, models: catalog.image).catalogModelID == "runway/gen4_image_turbo")

        args["bible_image_model"] = nil
        let stray = await h.runRaw("write_brief", args: args)
        #expect(stray.isError && ToolHarness.textOf(stray).contains("bible_image_model_other needs bible_image_model 'other'"))
    }

    @Test("a pattern change keeps the image model the user named", arguments: [true, false])
    func patternChangeKeepsTheNamedImageModel(named: Bool) async throws {
        let (h, root, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        var args = validArgs(dataRoot: root)
        args["frame_image_model"] = named ? FrameImageModel.googleGemini3Pro.rawValue : nil
        _ = try await h.runOK("write_brief", args: args)
        #expect(PipelineStoryboardSketchModel.briefNamesModel(dataRoot: root) == named)

        var brief = try YAMLArtifactStore(dataRoot: root).load(Brief.self, at: PipelineLayout.briefFile)
        brief.directorPattern = "another-pattern"
        try PipelineStoryboardSketchModel.keepingBriefChoice(dataRoot: root) {
            try PipelineBriefArtifactWriter.write(brief, dataRoot: root, replacingNativePatternChoice: true)
        }
        #expect(PipelineStoryboardSketchModel.briefNamesModel(dataRoot: root) == named)
    }

    @Test("a successful writer records draft then exact persisted host state")
    func successfulWriterRecordsHostState() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        h.editor.agentService.newChat()
        let sessionID = try #require(h.editor.agentService.currentSessionId)
        h.editor.agentService.messages = [AgentMessage(
            role: .assistant,
            blocks: [.toolUse(id: "writer", name: "write_brief", inputJSON: "{}")]
        )]

        let result = await h.executor.execute(
            name: "write_brief",
            args: validArgs(dataRoot: dataRoot),
            origin: .inAppChat(sessionID: sessionID),
            toolUseID: "writer"
        )

        #expect(!result.isError)
        let states = h.editor.agentService.messages.flatMap(\.hostStateRecords)
        #expect(states.map(\.state) == [.persisted])
        #expect(states.last?.artifactPath == PipelineLayout.briefFile)
        #expect(states.last?.byteComparison == .created)
        #expect(states.last?.currentSHA256?.count == 64)
        #expect(!h.editor.agentService.messages.contains {
            $0.role == .user && $0.blocks.isEmpty
        })
    }

    @Test("a writer validation failure keeps the stored-byte result separate")
    func writerValidationFailureRecordsUnchangedAttempt() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        h.editor.agentService.newChat()
        let sessionID = try #require(h.editor.agentService.currentSessionId)
        h.editor.agentService.messages = [AgentMessage(
            role: .assistant,
            blocks: [.toolUse(id: "writer", name: "write_brief", inputJSON: "{}")]
        )]
        var args = validArgs(dataRoot: dataRoot)
        args["visual_medium"] = "2d_animation"

        let result = await h.executor.execute(
            name: "write_brief",
            args: args,
            origin: .inAppChat(sessionID: sessionID),
            toolUseID: "writer"
        )

        #expect(result.isError)
        let state = try #require(
            h.editor.agentService.messages.flatMap(\.hostStateRecords).last
        )
        #expect(state.state == .writeRejected)
        #expect(state.byteComparison == .unchanged)
        #expect(state.action == .agentCorrection)
    }

    @Test("rejected writes pause per phase even when the agent switches chat sessions")
    func repeatedRejectionsPauseAcrossSessions() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        var invalid = validArgs(dataRoot: dataRoot)
        invalid["visual_medium"] = "2d_animation"
        h.editor.agentService.newChat()
        let first = try #require(h.editor.agentService.currentSessionId)
        for attempt in 0..<2 {
            let result = await h.executor.execute(name: "write_brief", args: invalid,
                origin: .inAppChat(sessionID: first), toolUseID: "first-\(attempt)")
            #expect(result.isError)
            #expect(result.turnDisposition == .continueTurn)
        }
        #expect(h.editor.agentService.currentPipelineRepairFailure == nil)
        h.editor.agentService.newChat()
        let second = try #require(h.editor.agentService.currentSessionId)
        #expect(second != first)
        let third = await h.executor.execute(name: "write_brief", args: invalid,
            origin: .inAppChat(sessionID: second), toolUseID: "second")
        #expect(third.isError)
        #expect(third.turnDisposition == .suspendTurn)
        #expect(h.editor.agentService.currentPipelineRepairFailure?.kind == .repeatedAttempts)
        #expect(!FileManager.default.fileExists(
            atPath: PipelineLayout.url(PipelineLayout.briefFile, in: dataRoot).path))
    }

    @Test("resume recovery chain keeps truthful host states and resets the limit on real progress")
    func resumeRecoveryChain() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        let service = h.editor.agentService
        service.newChat()
        let session = try #require(service.currentSessionId)
        let origin = ToolCallOrigin.inAppChat(sessionID: session)
        var invalid = validArgs(dataRoot: dataRoot)
        invalid["visual_medium"] = "2d_animation"
        service.messages = [
            AgentMessage(role: .user, blocks: [.text("Resume the brief.")], hidden: true),
            AgentMessage(role: .assistant, blocks: [
                .toolUse(id: "rejected-1", name: "write_brief", inputJSON: "{}"),
                .toolUse(id: "rejected-2", name: "write_brief", inputJSON: "{}"),
                .toolUse(id: "written", name: "write_brief", inputJSON: "{}"),
                .toolUse(id: "rejected-3", name: "write_brief", inputJSON: "{}"),
                .toolUse(id: "rejected-4", name: "write_brief", inputJSON: "{}"),
            ]),
        ]
        for id in ["rejected-1", "rejected-2"] {
            let result = await h.executor.execute(name: "write_brief", args: invalid, origin: origin, toolUseID: id)
            #expect(result.isError)
        }
        let written = await h.executor.execute(name: "write_brief", args: validArgs(dataRoot: dataRoot),
            origin: origin, toolUseID: "written")
        #expect(!written.isError)
        for id in ["rejected-3", "rejected-4"] {
            let result = await h.executor.execute(name: "write_brief", args: invalid, origin: origin, toolUseID: id)
            #expect(result.isError)
            #expect(result.turnDisposition == .continueTurn)
        }
        #expect(service.currentPipelineRepairFailure == nil)

        let records = service.messages.flatMap(\.hostStateRecords)
        let persisted = try #require(records.first { $0.state == .persisted })
        #expect(persisted.byteComparison == .created)
        #expect(records.filter { $0.state == .writeRejected }.allSatisfy {
            $0.byteComparison == .unchanged && $0.action == .agentCorrection
        })
        let states = AgentTranscriptProjection.turns(messages: service.messages, isStreaming: false)
            .flatMap(\.items)
            .compactMap { item -> AgentHostState? in
                guard case .hostState(let state) = item else { return nil }
                return state
            }
        #expect(states.map(\.record.state).contains(.persisted))
        #expect(!states.contains { $0.record.state == .writeOutcomeUnavailable })
        #expect((service.currentWorkTime?.failedAttempts ?? 0) == 4)
    }

    @Test("the first shot list write has a host snapshot instead of an unverifiable outcome")
    func firstShotlistSnapshotIsAbsentNotUnknown() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        let snapshot = try #require(await h.executor.hostArtifactSnapshot(phase: "shotlist", dataRoot: dataRoot))
        #expect(snapshot.path == ProductionPlanProjectionV1.versionPath(1))
        #expect(!snapshot.exists)
    }

    @Test("artifact snapshots reject project-local symlink escapes")
    func artifactSnapshotRejectsSymlinkEscape() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        let outside = cleanup.appendingPathComponent("outside-brief.yaml")
        try Data("outside".utf8).write(to: outside)
        let artifact = PipelineLayout.url(PipelineLayout.briefFile, in: dataRoot)
        try FileManager.default.createDirectory(
            at: artifact.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: artifact,
            withDestinationURL: outside
        )

        let snapshot = await h.executor.hostArtifactSnapshot(
            phase: "brief",
            dataRoot: dataRoot
        )

        #expect(snapshot?.path == nil)
    }

    @Test("GPT Image 2.5 routes are schema-valid and round-trip through write_brief")
    func gptImage25RoutesRoundTrip() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        var args = validArgs(dataRoot: dataRoot)
        args["frame_image_model"] = FrameImageModel.falGptImage25FlareEdit.rawValue
        args["bible_image_model"] = FrameImageModel.falGptImage25SunburstEdit.rawValue

        _ = try await h.runOK("write_brief", args: args)
        let brief = try YAMLArtifactStore(dataRoot: dataRoot).load(
            Brief.self,
            at: PipelineLayout.briefFile
        )
        #expect(brief.frameImageModel == .falGptImage25FlareEdit)
        #expect(brief.bibleImageModel == .falGptImage25SunburstEdit)
    }

    @Test("an image model named in write_brief is the user's choice for Storyboard sketches, also Gemini 3 Pro")
    func namedImageModelIsTheSketchChoice() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        let editor = EditorViewModel(agentService: AgentService(refreshBackendStatusOnInit: false))
        func standing() -> PipelineStoryboardSketchModel.Choice? {
            PipelineStoryboardSketchModel.standing(editor: editor, dataRoot: dataRoot, references: true, catalog: ModelCatalog())
        }
        _ = try await h.runOK("write_brief", args: validArgs(dataRoot: dataRoot))
        #expect(standing() == nil)
        var named = validArgs(dataRoot: dataRoot)
        named["frame_image_model"] = FrameImageModel.googleGemini3Pro.rawValue
        _ = try await h.runOK("write_brief", args: named)
        #expect(standing() == PipelineStoryboardSketchModel.Choice(modelID: "google/gemini-3-pro-image", source: .brief))
        _ = try await h.runOK("write_brief", args: validArgs(dataRoot: dataRoot))
        #expect(standing() == nil)
    }

    @Test("an invalid enum value is rejected and names the field")
    func invalidEnumRejected() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        var args = validArgs(dataRoot: dataRoot)
        args["visual_medium"] = "hologram"

        let raw = await h.runRaw("write_brief", args: args)
        #expect(raw.isError)
        let text = ToolHarness.textOf(raw)
        #expect(text.contains("visual_medium"))
        #expect(text.contains("hologram"))
    }

    @Test("a missing required field is rejected and names the field")
    func missingRequiredRejected() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        var args = validArgs(dataRoot: dataRoot)
        args.removeValue(forKey: "mission")

        let raw = await h.runRaw("write_brief", args: args)
        #expect(raw.isError)
        #expect(ToolHarness.textOf(raw).contains("mission"))
    }

    @Test("visual_medium_notes required for a stylized medium — validation error names it")
    func stylizedMediumNeedsNotes() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        var args = validArgs(dataRoot: dataRoot)
        args["visual_medium"] = "2d_animation"  // no visual_medium_notes

        let raw = await h.runRaw("write_brief", args: args)
        #expect(raw.isError)
        #expect(ToolHarness.textOf(raw).contains("visual_medium_notes"))
    }

    @Test("a production without a format pack takes the generic mode, but no free text")
    func coreProjectMode() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        var args = validArgs(dataRoot: dataRoot)
        args["project_mode"] = "sektion"
        let typo = await h.runRaw("write_brief", args: args)
        #expect(typo.isError)
        #expect(ToolHarness.textOf(typo).contains("project_mode"))

        args["project_mode"] = "generic"
        _ = try await h.runOK("write_brief", args: args)
        #expect(try YAMLArtifactStore(dataRoot: dataRoot).load(Brief.self, at: PipelineLayout.briefFile).projectMode == "generic")
    }

    @Test("a music video needs a cut mode: the generic mode is refused and nothing is written")
    func musicVideoRefusesGenericMode() async throws {
        let context = try await CurrentMusicvideoFixture.makeScript(stopBeforeBrief: true)
        defer {
            context.document.close()
            context.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: context.packageURL)
        }
        var args = validArgs(dataRoot: context.dataRoot)
        args["project_mode"] = "generic"
        let refused = await context.executor.execute(name: "write_brief", args: args)
        #expect(refused.isError)
        #expect(ToolHarness.textOf(refused).contains("project_mode"), "\(ToolHarness.textOf(refused))")
        let brief = context.dataRoot.appendingPathComponent(PipelineLayout.briefFile)
        #expect(!FileManager.default.fileExists(atPath: brief.path))
    }

    @Test("a server-owned field supplied by the agent is rejected as an unknown key")
    func serverOwnedFieldRejected() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        var args = validArgs(dataRoot: dataRoot)
        args["generator"] = "agent-tried-to-set-this"

        let raw = await h.runRaw("write_brief", args: args)
        #expect(raw.isError)
        #expect(ToolHarness.textOf(raw).contains("generator"))
    }

    @Test("new image models are refused for packs built before engine contract 10")
    func newImageModelsRequireTheirEngineContract() {
        let flare = FrameImageModel.falGptImage25Flare.rawValue
        for key in ["frame_image_model", "bible_image_model"] {
            #expect(ToolExecutor.briefModelContractViolation(key: key, value: flare, packContract: 9) != nil)
            #expect(ToolExecutor.briefModelContractViolation(key: key, value: flare, packContract: 10) == nil)
        }
        #expect(ToolExecutor.briefModelContractViolation(
            key: "frame_image_model",
            value: FrameImageModel.falFluxPro11.rawValue,
            packContract: 9
        ) == nil)
        #expect(EngineContract.current >= FrameImageModel.falGptImage25SunburstEdit.minimumEngineContract)
    }
}
