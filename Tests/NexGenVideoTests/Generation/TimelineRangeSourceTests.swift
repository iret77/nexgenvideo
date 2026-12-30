import Foundation
import MCP
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Audio for a timeline range reaches the provider once")
@MainActor
struct TimelineRangeSourceTests {
    private struct Fixture {
        let directory: URL
        let root: URL
        let editor: EditorViewModel

        @MainActor
        func cleanup() {
            editor.releaseWorkingCopy()
            if let key = ProjectIdentity.existingKey(for: root) { ProjectWorkingCopy.discard(key: key) }
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func fixture() async throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("range-" + UUID().uuidString)
        let root = directory.appendingPathComponent("Range.ngv")
        try Fixtures.prepareProjectPackage(at: root)
        let editor = EditorViewModel(); editor.projectURL = root
        let video = try await ProductionPlanningAcceptanceFixture.makeSourceVideo()
        defer { try? FileManager.default.removeItem(at: video) }
        let sourceURL = try editor.prepareWorkingMediaDirectory().appendingPathComponent("Original.mov")
        try FileManager.default.copyItem(at: video, to: sourceURL)
        let source = MediaAsset(url: sourceURL, type: .video, name: "Shot", duration: 8)
        editor.importMediaAsset(source)
        editor.timeline = Fixtures.timeline(tracks: [Fixtures.videoTrack(clips: [
            Fixtures.clip(id: "shot-clip", mediaRef: source.id, start: 0, duration: 240),
        ])])
        return .init(directory: directory, root: root, editor: editor)
    }

    @Test func anApprovedRangeIsSubmittedExactlyOnceWithItsRenderedBytes() async throws {
        let fixture = try await fixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        let transport = ManualAudioGenerationTransport(output: try ManualAudioGenerationTransport.wave())
        editor.generationService.reconciliation.mcpClient = { $0 == .higgsfield ? transport : nil }
        editor.generationService.reconciliation.mcpReferenceUploader = { url, type in try await transport.upload(url, type: type) }
        let catalog = ModelCatalog(); catalog.load(entries: try ManualAudioGenerationTransport.entries())
        let suite = "Timeline range " + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let services = GenerationPanelServices(catalog: catalog, preferences: ModelPreferences(defaults: defaults),
            activation: { .init(active: [.init(provider: .higgsfield, transport: .mcp)]) },
            quoteLoader: { _, _ in GenerationPackageFixture.money() })
        editor.generationPanelServicesOverride = services
        let model = try #require(catalog.audio.first { $0.id == "native-acceptance-video-sfx" })

        let library = editor.mediaAssets.map(\.id)
        let range = try await TimelineRangeSource.render(startFrame: 30, endFrame: 90, seconds: 2, editor: editor)
        defer { range.discard() }
        // Nothing enters the library while the user decides.
        #expect(editor.mediaAssets.map(\.id) == library)
        let reference = try await range.importToLibrary(editor: editor)
        #expect(editor.mediaManifest.entries.contains { $0.id == reference.id })

        let request = GenerationRequest(modality: .audio, modelId: model.id, intent: "A brief soft mechanical click", durationSeconds: 2,
            placement: .timelineAt(startFrame: 30, spanSeconds: 2, actionName: "Add Sound Effects"), origin: .panel,
            target: services.target(model.id),
            submission: .audio { prompt in
                var input = GenerationInput(prompt: prompt, model: model.id, duration: 2, aspectRatio: "")
                input.referenceVideoAssetIds = [reference.id]
                return .make(genInput: input, model: model,
                    params: .init(prompt: prompt, voice: nil, lyrics: nil, styleInstructions: nil,
                        instrumental: false, durationSeconds: 2), references: [reference])
            })
        let prepared = try await GenerationController.prepare(request, editor: editor).get()
        let outcome = try await GenerationController.submitPrepared(prepared, editor: editor, quoteLoader: services.quoteLoader).get()
        await editor.generationService.waitForGeneration(placeholderId: outcome.placeholderId)

        let calls = await transport.calls, uploads = await transport.uploads
        #expect(calls.count == 1)
        #expect(uploads.map { FileDigest.sha256(of: $0.bytes) } == [range.sha256])
        #expect(prepared.references?.receipts.map(\.assetID) == [reference.id])
        #expect(prepared.references?.receipts.map(\.sourceSHA256) == [range.sha256])
    }

    @Test func aRangeChangedAfterApprovalIsRefusedAndNotImported() async throws {
        let fixture = try await fixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        let range = try await TimelineRangeSource.render(startFrame: 0, endFrame: 60, seconds: 2, editor: editor)
        defer { range.discard() }
        let library = editor.mediaAssets.map(\.id)
        let files = try FileManager.default.contentsOfDirectory(atPath: editor.prepareWorkingMediaDirectory().path).sorted()
        let handle = try FileHandle(forWritingTo: range.url)
        try handle.seekToEnd(); try handle.write(contentsOf: Data([0])); try handle.close()
        await #expect(throws: GenerationRequestError.self) { try await range.importToLibrary(editor: editor) }
        range.discard()
        await #expect(throws: GenerationRequestError.self) { try await range.importToLibrary(editor: editor) }
        #expect(editor.mediaAssets.map(\.id) == library)
        #expect(try FileManager.default.contentsOfDirectory(atPath: editor.prepareWorkingMediaDirectory().path).sorted() == files)
        #expect(editor.generationLog.spendEvents.isEmpty)
    }
}
