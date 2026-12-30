import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Brief resolution binding")
struct BriefResolutionBindingTests {
    @Test func projectSizeSelectsTheCoveringGenerationResolution() {
        #expect(BriefResolutionBinding.resolution(width: 1280, height: 720) == .res720p)
        #expect(BriefResolutionBinding.resolution(width: 720, height: 1280) == .res720p)
        #expect(BriefResolutionBinding.resolution(width: 320, height: 180) == .res720p)
        #expect(BriefResolutionBinding.resolution(width: 1920, height: 1080) == .res1080p)
        #expect(BriefResolutionBinding.resolution(width: 2560, height: 1440) == nil)
        #expect(BriefResolutionBinding.resolution(width: 3840, height: 2160) == nil)
    }

    @Test func projectSettingsOfferOnlyResolutionsTheProductionCanDeliver() {
        func offered(production: Bool = true, approved: Bool = false, model: [String]? = nil, _ width: Int = 1280, _ height: Int = 720) -> [QualityPreset] {
            QualityPreset.offered(production: production, briefApproved: approved, modelResolutions: model, width: width, height: height)
        }
        #expect(offered() == [.hd720, .fullHD])
        #expect(offered(model: ["480p", "720p"]) == [.hd720])
        #expect(offered(model: ["480p", "720p"], 1920, 1080) == [.hd720, .fullHD])
        #expect(offered(3840, 2160) == [.hd720, .fullHD, .fourK])
        #expect(offered(approved: true, model: ["720p"]) == [.hd720, .twoK, .fourK])
        #expect(offered(model: ["480p"]) == [.hd720, .fullHD])
        #expect(offered(production: false, model: ["720p"]) == QualityPreset.allCases)
    }

    @Test func aNewAspectRatioKeepsTheChosenResolution() {
        for aspect in AspectPreset.allCases {
            for quality in [QualityPreset.hd720, .fullHD, .fourK] {
                let current = quality.resolution(currentWidth: 1920, currentHeight: 1080)
                let next = aspect.resolution(currentWidth: current.width, currentHeight: current.height)
                #expect(quality.matches(width: next.width, height: next.height), "\(aspect) \(quality) \(next)")
                #expect(AspectPreset.allCases.filter { $0.matches(width: next.width, height: next.height) } == [aspect])
            }
        }
        let portrait = AspectPreset.nineSixteen.resolution(currentWidth: 1280, currentHeight: 720)
        #expect(portrait.width == 720 && portrait.height == 1280)
    }

    @Test func writeBriefTakesTheProjectResolution() throws {
        let omitted = try BriefResolutionBinding.bind(["mission": "demo"], width: 1280, height: 720)
        #expect(omitted["final_resolution"] as? String == "720p")
        #expect(omitted["mission"] as? String == "demo")
        let same = try BriefResolutionBinding.bind(["final_resolution": "720p"], width: 1280, height: 720)
        #expect(same["final_resolution"] as? String == "720p")
        #expect(throws: ToolError.self) {
            try BriefResolutionBinding.bind(["final_resolution": "1080p"], width: 1280, height: 720)
        }
        #expect(throws: ToolError.self) { try BriefResolutionBinding.bind([:], width: 3840, height: 2160) }
    }

    @Test func changedProjectResolutionIsReportedUntilTheBriefAgrees() {
        #expect(BriefResolutionBinding.mismatch(brief: .res720p, briefIsOpen: true, width: 1280, height: 720) == nil)
        #expect(BriefResolutionBinding.mismatch(brief: .res720p, briefIsOpen: true, width: 1920, height: 1080)?.contains("Update the Brief") == true)
        #expect(BriefResolutionBinding.mismatch(brief: .res1080p, briefIsOpen: false, width: 1280, height: 720)?.contains("reopen the Brief") == true)
        #expect(BriefResolutionBinding.mismatch(brief: .res1080p, briefIsOpen: true, width: 3840, height: 2160) != nil)
        #expect(BriefResolutionBinding.mismatch(brief: .res1080p, briefIsOpen: false, width: 3840, height: 2160) == nil)
    }

    @Test func resolutionChangeAfterTheBriefBlocksItsApproval() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brief-size-\(UUID().uuidString)", isDirectory: true)
        let harness = ToolHarness()
        let editor = harness.editor
        let root = try editor.openCoreBrief(at: home)
        defer { editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: home) }
        editor.timeline.width = 1280
        editor.timeline.height = 720
        _ = try await harness.runOK("write_brief", args: ["project_dir": root.path, "mission": "single_release",
            "target_platform": "YouTube", "aspect_ratio": "16:9", "project_mode": "section", "concept_type": "narrative",
            "visual_medium": "live_action_realistic", "figures": "artist_only", "lyrics_integration": "literal"])
        #expect(try BriefResolutionBinding.currentBlock(phase: "brief", dataRoot: root, editor: editor) == nil)
        editor.timeline.width = 1920
        editor.timeline.height = 1080
        let block = try #require(try BriefResolutionBinding.currentBlock(phase: "brief", dataRoot: root, editor: editor))
        let readiness = await NativeGateWriter.controlReadiness(projectDir: try #require(editor.workingRoot), phase: "brief",
            declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract, editor: editor,
            executionCoordinator: editor.pipelinePhaseRunCoordinator)
        #expect(readiness.approval.blocker == block)
    }

    @Test func aBriefWhoseImageModelRecordCannotBeSavedIsNotWritten() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brief-record-\(UUID().uuidString)", isDirectory: true)
        let harness = ToolHarness()
        let editor = harness.editor
        let root = try editor.openCoreBrief(at: home)
        defer { editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: home) }
        editor.timeline.width = 1280
        editor.timeline.height = 720
        let folder = root.appendingPathComponent("brief")
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        try Data("not a folder".utf8).write(to: folder)
        let briefURL = root.appendingPathComponent(PipelineLayout.briefFile)
        let before = try? Data(contentsOf: briefURL)
        let result = await harness.runRaw("write_brief", args: ["project_dir": root.path, "mission": "single_release",
            "target_platform": "YouTube", "aspect_ratio": "16:9", "project_mode": "section", "concept_type": "narrative",
            "visual_medium": "live_action_realistic", "figures": "artist_only", "lyrics_integration": "literal"])
        #expect(result.isError)
        #expect((try? Data(contentsOf: briefURL)) == before)
    }

    @Test func aPlannedVideoOrdersTheResolutionOfTheBriefAndRefusesAnother() throws {
        let catalog = ModelCatalog()
        catalog.load(entries: FalModelRegistry.models.map(\.entry))
        let veo = try #require(catalog.video.first { $0.id == "fal-ai/veo3" })
        #expect(veo.resolutions?.first == "720p")
        #expect(try BriefResolutionBinding.ordering(nil, brief: .res1080p, offered: veo.resolutions) == "1080p")
        #expect(try BriefResolutionBinding.ordering("1080p", brief: .res1080p, offered: veo.resolutions) == "1080p")
        #expect(try BriefResolutionBinding.ordering(nil, brief: .res720p, offered: veo.resolutions) == "720p")
        for (requested, brief) in [("720p", VideoResolution.res1080p), ("1080p", VideoResolution.res720p)] {
            #expect(throws: GateBlocked.self) { try BriefResolutionBinding.ordering(requested, brief: brief, offered: veo.resolutions) }
        }
        #expect(try BriefResolutionBinding.ordering(nil, brief: .res1080p, offered: ["4k", "2k", "720p"]) == "2k")
        #expect(try BriefResolutionBinding.ordering(nil, brief: .res1080p, offered: ["480p", "720p"]) == "720p")
        #expect(try BriefResolutionBinding.ordering(nil, brief: .res1080p, offered: nil) == nil)
        #expect(try BriefResolutionBinding.ordering(nil, brief: .res1080p, offered: ["standard", "720p"]) == nil)
    }

    @Test func aPreferredModelBelowTheProjectResolutionIsNamedAndTheBriefIsWritten() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brief-model-\(UUID().uuidString)", isDirectory: true)
        let harness = ToolHarness()
        let editor = harness.editor
        let root = try editor.openCoreBrief(at: home)
        defer { editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: home) }
        let catalog = ModelCatalog()
        catalog.load(entries: FalModelRegistry.models.map(\.entry))
        let capped = try #require(catalog.video.first { $0.resolutions == ["480p", "720p"] })
        #expect(BriefResolutionBinding.preferenceNote(.res1080p, model: capped)?.contains("up to 720p") == true)
        #expect(BriefResolutionBinding.preferenceNote(.res720p, model: capped) == nil)
        #expect(BriefResolutionBinding.preferenceNote(.res1080p, model: nil) == nil)

        editor.projectModelPreferences = ProjectModelPreferences([.videoFromText: capped.id])
        let executor = ToolExecutor(editor: editor, enforceHardGates: false, modelCatalog: catalog)
        let result = await executor.execute(name: "write_brief", args: ["project_dir": root.path, "mission": "single_release",
            "target_platform": "YouTube", "aspect_ratio": "16:9", "project_mode": "section", "concept_type": "narrative",
            "visual_medium": "live_action_realistic", "figures": "artist_only", "lyrics_integration": "literal"])
        #expect(!result.isError, "\(ToolHarness.textOf(result))")
        let note = try #require(BriefResolutionBinding.preferenceNote(.res1080p, model: capped))
        #expect(result.content.last == .text(note))
        #expect(try BriefResolutionBinding.currentBlock(phase: "brief", dataRoot: root, editor: editor) == nil)
        #expect(try YAMLArtifactStore(dataRoot: root).load(Brief.self, at: PipelineLayout.briefFile).finalResolution == .res1080p)
    }

    /// A request prepared before the project size changed is not sent, also when a paused batch continues.
    @Test func aPreparedPlannedVideoIsRefusedAfterTheProjectSizeChanged() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brief-order-\(UUID().uuidString)", isDirectory: true)
        let harness = ToolHarness()
        let editor = harness.editor
        let root = try editor.openCoreBrief(at: home)
        defer { editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: home) }
        _ = try await harness.runOK("write_brief", args: ["project_dir": root.path, "mission": "single_release",
            "target_platform": "YouTube", "aspect_ratio": "16:9", "project_mode": "section", "concept_type": "narrative",
            "visual_medium": "live_action_realistic", "figures": "artist_only", "lyrics_integration": "literal"])
        let made = try await GenerationPackageFixture.unreviewed(editor: EditorViewModel())
        func send(shotID: String) async -> String? {
            let request = GenerationRequest(modality: .video, modelId: made.request.modelId, intent: "",
                placement: made.request.placement, origin: .agentTool, target: made.target, submission: made.request.submission)
            let prepared = GenerationController.PreparedGeneration(request: request, submission: made.submission, target: made.target,
                compiledPrompt: made.compiledPrompt, notes: [], home: editor.workingRoot, scope: nil,
                binding: PromptBinding(projectKey: "fixture", shotId: shotID, shotFingerprint: "fixture"),
                compilerInputsSHA256: made.compilerInputsSHA256, destination: made.destination, recipe: nil, repairPlanID: nil,
                references: nil, preflight: nil)
            guard case .failure(let error) = await GenerationController.submitPrepared(prepared, editor: editor,
                quoteLoader: { _, _ in throw NSError(domain: "not-priced", code: 1) }) else { return nil }
            return error.localizedDescription
        }
        let agreeing = try #require(await send(shotID: "shot-1"))
        #expect(!agreeing.contains("The project is now"))
        editor.timeline.width = 1280
        editor.timeline.height = 720
        let changed = try #require(await send(shotID: "shot-1"))
        #expect(changed.contains("The project is now 720p, but the approved Brief says 1080p."))
        let free = try #require(await send(shotID: "none"))
        #expect(!free.contains("The project is now"))
    }

    @Test func resolutionQuestionsAreRecognizedWithoutCatchingOtherChoices() throws {
        let resolution = try AgentDialog.parse(["title": "Figures, budget and resolution", "sections": [
            ["id": "figures", "label": "Figures", "type": "choices", "options": [["id": "none", "label": "None"], ["id": "artist", "label": "Artist only"]]],
            ["id": "output", "label": "Output", "type": "choices", "options": [["id": "a", "label": "720p"], ["id": "b", "label": "1080p"]]],
        ]])
        let byID = try AgentDialog.parse(["title": "Output", "sections": [
            ["id": "final_resolution", "label": "Qualität", "type": "choices", "options": [["id": "low", "label": "Niedrig"], ["id": "high", "label": "Hoch"]]],
        ]])
        let budget = try AgentDialog.parse(["title": "Budget", "sections": [
            ["id": "budget", "label": "Budget", "type": "choices", "options": [["id": "low", "label": "€50"], ["id": "high", "label": "€150"]]],
        ]])
        #expect(BriefResolutionBinding.asksForResolution(resolution))
        #expect(BriefResolutionBinding.asksForResolution(byID))
        #expect(!BriefResolutionBinding.asksForResolution(budget))
    }
}
