import Foundation
import NexGenEngine
import Testing

@testable import NexGenVideo

/// The one canonical generation path (#114): PREFLIGHT → COMPILE → SUBMIT → FEEDBACK. These exercise
/// the controller's shared sequence with a stubbed editor and on-disk ledger fixtures, following the
/// app-test pattern (a bare `EditorViewModel()` plus a temp project dir).
@Suite("GenerationController")
@MainActor
struct GenerationControllerTests {

    // MARK: Fixtures

    private static let model = "fal-ai/kling-video/v2.5-turbo/pro/text-to-video"

    /// A temp project with a recorded prompt technique and the given ledger YAML.
    private static func makeProject(ledgerYAML: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ngv-controller-\(UUID().uuidString)")
        let studio = try ProjectScaffold.initProject(home: root, name: "t", mode: .beat)
        try ProductionTechniqueStoreV1.record(technique: .blockStructure, status: .assumed, recommended: .blockStructure,
            reason: "Each block keeps one job.", phase: "treatment", dataRoot: studio)
        try ledgerYAML.write(
            to: studio.appendingPathComponent("ledger.yaml"), atomically: true, encoding: .utf8)
        try Fixtures.prepareProjectPackage(at: root)
        return root
    }

    private static let cleanLockedLedger = """
        schema: ledger/v1
        objects:
          look:
            palette:
              tag: warm amber and teal
              directive: warm amber and teal grade
              locked: true
        """

    /// A locked directive containing a meta-instruction ("please …"): the builder appends ledger
    /// directives verbatim (no slop-strip), so this survives into the final prompt and the engine
    /// PromptLinter flags it as a META_INSTRUCTION_SURVIVED *error* — the compile must block.
    private static let metaInstructionLedger = """
        schema: ledger/v1
        objects:
          look:
            note:
              tag: please keep the red jacket in every shot
              directive: please keep the red jacket in every shot
              locked: true
        """

    private static var videoCapabilities: ResolvedVideoOfferingCapabilitiesV1 {
        guard let capabilities = FalModelRegistry.entries.first(where: {
            $0.id == Self.model
        })?.offers?.first?.resolvedVideoCapabilities else {
            preconditionFailure("Missing exact video capability fixture")
        }
        return capabilities
    }

    private func stubEditor(projectURL: URL?) -> EditorViewModel {
        let editor = EditorViewModel()
        editor.projectURL = projectURL
        return editor
    }

    private func videoRequest(intent: String, editor: EditorViewModel) -> GenerationRequest {
        GenerationRequest(
            modality: .video, modelId: Self.model, intent: intent,
            aspectRatio: "16:9", durationSeconds: 5,
            placement: .mediaLibrary(folderId: nil), origin: .panel,
            submission: .video(make: { compiled in
                let genInput = GenerationInput(
                    prompt: compiled, model: Self.model, duration: 5, aspectRatio: "16:9")
                return VideoGenerationSubmission(
                    genInput: genInput, placeholderDuration: 5, references: [],
                    trimmedSourceOverride: nil, name: nil, folderId: nil,
                    buildParams: { _ in .video(VideoGenerationParams(
                        prompt: compiled, duration: 5, aspectRatio: "16:9", resolution: nil,
                        sourceVideoURL: nil, startFrameURL: nil, endFrameURL: nil,
                        referenceImageURLs: [], generateAudio: false)) },
                    snapshotRefs: nil, preprocessRef: nil,
                    resolvedVideoCapabilities: Self.videoCapabilities)
            }))
    }

    // MARK: (a) PREFLIGHT

    @Test func preflightMessageBlocksBeforeCompileOrSubmit() async {
        let editor = stubEditor(projectURL: nil)
        let before = editor.mediaAssets.count
        let result = await GenerationController.submit(
            videoRequest(intent: "a red car on a wet street", editor: editor),
            editor: editor,
            preflight: { "duration invalid" })
        guard case .failure(.optionsInvalid(let message)) = result else {
            Issue.record("expected .optionsInvalid, got \(result)")
            return
        }
        #expect(message == "duration invalid")
        // Nothing was submitted — no placeholder created.
        #expect(editor.mediaAssets.count == before)
    }

    // MARK: (b) COMPILE

    @Test func aChangedLedgerInvalidatesAReviewedPackageBeforePricingOrDispatch() async throws {
        let project = try Self.makeProject(ledgerYAML: Self.cleanLockedLedger)
        defer {
            ProjectIdentity.existingKey(for: project).map { ProjectWorkingCopy.discard(key: $0) }
            try? FileManager.default.removeItem(at: project)
        }
        let editor = stubEditor(projectURL: project)
        let generation = try await GenerationController.prepare(
            videoRequest(intent: "a red car on a wet street", editor: editor), editor: editor).get()
        let package = try await GenerationController.prepareReviewPackage(generation, editor: editor,
            quoteLoader: { _, _ in GenerationPackageFixture.money() })
        let home = try #require(editor.workingRoot)
        let root = try #require(DataRootResolver.dataRoot(of: home))
        try Self.cleanLockedLedger.replacingOccurrences(of: "warm amber and teal", with: "cold blue and silver")
            .write(to: root.appendingPathComponent(PipelineLayout.ledgerFile), atomically: true, encoding: .utf8)
        await #expect(throws: (any Error).self) { try await package.requireCurrentContext(editor: editor) }
        var quotes = 0
        let result = await GenerationController.submitPrepared(generation, editor: editor, quoteLoader: { _, _ in
            quotes += 1
            return GenerationPackageFixture.money()
        })
        guard case .failure(.gate) = result else { Issue.record("Changed canon must stop before spend"); return }
        #expect(quotes == 0)
        #expect(editor.mediaAssets.isEmpty)
        #expect(editor.generationLog.spendEvents.isEmpty)
    }

    @Test func compileBlocksOnLintError() async throws {
        let project = try Self.makeProject(ledgerYAML: Self.metaInstructionLedger)
        defer {
            ProjectIdentity.existingKey(for: project).map {
                ProjectWorkingCopy.discard(key: $0)
            }
            try? FileManager.default.removeItem(at: project)
        }
        let editor = stubEditor(projectURL: project)
        let before = editor.mediaAssets.count

        let result = await GenerationController.submit(
            videoRequest(intent: "a red car on a wet street", editor: editor), editor: editor)
        guard case .failure(.compile(let message)) = result else {
            Issue.record("expected .compile failure, got \(result)")
            return
        }
        #expect(message.contains("lint") || message.lowercased().contains("meta"))
        #expect(editor.mediaAssets.count == before)
    }

    @Test func compilePassesWithACleanLockedDirectiveAndSubmits() async throws {
        let project = try Self.makeProject(ledgerYAML: Self.cleanLockedLedger)
        defer {
            ProjectIdentity.existingKey(for: project).map {
                ProjectWorkingCopy.discard(key: $0)
            }
            try? FileManager.default.removeItem(at: project)
        }
        let editor = stubEditor(projectURL: project)
        let before = editor.mediaAssets.count

        let result = await GenerationController.submit(
            videoRequest(intent: "a red car on a wet street at dusk", editor: editor), editor: editor)
        guard case .success(let outcome) = result else {
            Issue.record("expected .success, got \(result)")
            return
        }
        #expect(!outcome.placeholderId.isEmpty)
        // FEEDBACK: a media-library submission created a placeholder asset.
        #expect(editor.mediaAssets.count == before + 1)
        let key = try #require(ProjectIdentity.existingKey(for: project))
        #expect(try ProjectWorkingCopy.open(
            key: key,
            packageURL: project
        ).recoveredUnsaved)
    }

    @Test func compileSkippedForEmptyIntentStillSubmits() async {
        let editor = stubEditor(projectURL: nil)
        let before = editor.mediaAssets.count
        var preparations = 0
        // Empty intent (e.g. audio scored from video) → nothing to compose; the request still submits.
        let request = GenerationRequest(
            modality: .video, modelId: Self.model, intent: "",
            placement: .mediaLibrary(folderId: nil), origin: .panel,
            submission: .video(make: { compiled in
                preparations += 1
                #expect(compiled.isEmpty)
                let duration = preparations == 1 ? 5 : 10
                let genInput = GenerationInput(prompt: compiled, model: Self.model, duration: duration, aspectRatio: "16:9")
                return VideoGenerationSubmission(
                    genInput: genInput, placeholderDuration: Double(duration), references: [],
                    trimmedSourceOverride: nil, name: nil, folderId: nil,
                    buildParams: { _ in .video(VideoGenerationParams(
                        prompt: compiled, duration: duration, aspectRatio: "16:9", resolution: nil,
                        sourceVideoURL: nil, startFrameURL: nil, endFrameURL: nil,
                        referenceImageURLs: [], generateAudio: false)) },
                    snapshotRefs: nil, preprocessRef: nil,
                    resolvedVideoCapabilities: Self.videoCapabilities)
            }))
        let result = await GenerationController.submit(request, editor: editor)
        guard case .success = result else {
            Issue.record("expected .success, got \(result)")
            return
        }
        #expect(editor.mediaAssets.count == before + 1)
        #expect(preparations == 1)
        #expect(editor.mediaAssets.last?.generationInput?.duration == 5)
        #expect(editor.mediaAssets.last?.duration == 5)
    }

    // MARK: Gate (agentTool origin)

    @Test func agentToolWithoutTokenIsGateBlocked() async {
        let editor = stubEditor(projectURL: nil)
        // origin .agentTool with a non-empty intent but no compile result → gate rejects.
        let request = GenerationRequest(
            modality: .video, modelId: Self.model, intent: "a red car",
            placement: .mediaLibrary(folderId: nil), origin: .agentTool,
            submission: .video(make: { compiled in
                let genInput = GenerationInput(prompt: compiled, model: Self.model, duration: 5, aspectRatio: "16:9")
                return VideoGenerationSubmission(
                    genInput: genInput, placeholderDuration: 5, references: [],
                    trimmedSourceOverride: nil, name: nil, folderId: nil,
                    buildParams: { _ in .video(VideoGenerationParams(
                        prompt: compiled, duration: 5, aspectRatio: "16:9", resolution: nil,
                        sourceVideoURL: nil, startFrameURL: nil, endFrameURL: nil,
                        referenceImageURLs: [], generateAudio: false)) },
                    snapshotRefs: nil, preprocessRef: nil,
                    resolvedVideoCapabilities: Self.videoCapabilities)
            }))
        let result = await GenerationController.submit(request, editor: editor)
        guard case .failure(.gate) = result else {
            Issue.record("expected .gate failure, got \(result)")
            return
        }
    }
}
