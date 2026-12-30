import Foundation
import MCP
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Audio for a timeline range reaches the provider once", .serialized)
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

    enum Change: CaseIterable, Sendable { case none, outsideTheRange, inTheRange, sourceFile, whilePricing, whileUploading }

    /// Runs the agent's tool, approves its card and waits for the run; `change` happens after the range was rendered.
    private func score(prompt intent: String?, change: Change) async throws
        -> (calls: [[String: Value]], uploads: [Data], prompt: String?, imported: [Data], spend: [GenerationSpendEvent]) {
        let fixture = try await fixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor, service = editor.agentService
        let transport = ManualAudioGenerationTransport(output: try ManualAudioGenerationTransport.wave())
        editor.generationService.reconciliation.mcpClient = { $0 == .ace ? transport : nil }
        editor.generationService.reconciliation.mcpReferenceUploader = { url, type in
            let link = try await transport.upload(url, type: type)
            if change == .whileUploading { await MainActor.run { editor.timeline.tracks[0].clips[0].trimStartFrame = 12 } }
            return link
        }
        defer { editor.generationService.reconciliation.mcpReferenceUploader = nil }
        // A local app is active through its address alone, so the route needs no key or account.
        let endpoint = ProviderMCP.configuredEndpoint(.ace)?.absoluteString
        ProviderMCP.setEndpoint("http://127.0.0.1:9/mcp", for: .ace)
        ModelCatalog.shared.applyDiscovered(try ManualAudioGenerationTransport.entries(provider: .ace), for: .ace)
        ModelCatalog.shared.setProviderDiscoveryState(.ready(modelCount: 2), for: .ace)
        let suite = "Timeline range " + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            ModelCatalog.shared.applyDiscovered([], for: .ace)
            ModelCatalog.shared.setProviderDiscoveryState(.inactive, for: .ace)
            ProviderMCP.setEndpoint(endpoint, for: .ace)
        }
        let executor = ToolExecutor(editor: editor, enforceHardGates: false, catalogReadiness: { true }, modelAvailability: ModelAvailabilityGate(),
            generationQuoteLoader: { [weak editor] _, _ in
                if change == .whilePricing { editor?.timeline.tracks[0].clips[0].trimStartFrame = 12 }
                return GenerationPackageFixture.money()
            }, spendApprovalDefaults: defaults)
        let model = "native-acceptance-video-sfx"
        var args: [String: Any] = ["shotId": "none", "model": model, "videoSourceStartFrame": 30, "videoSourceEndFrame": 90]
        var prompt: String?
        if let intent {
            let compiled = await executor.execute(name: "compile_prompt", args: ["intent": intent, "shotId": "none", "model": model,
                "videoSourceStartFrame": 30, "videoSourceEndFrame": 90])
            let text = ToolHarness.textOf(compiled)
            try #require(!compiled.isError, "\(text)")
            let body = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            prompt = body["compiledPrompt"] as? String
            args["prompt"] = try #require(prompt)
            args["compileToken"] = try #require(body["compileToken"] as? String)
        }
        let library = Set(editor.mediaAssets.map(\.id))
        let card = await executor.execute(name: "generate_audio", args: args)
        try #require(!card.isError, "\(ToolHarness.textOf(card))")
        #expect(card.turnDisposition == .suspendTurn)
        // Nothing enters the library while the user decides.
        #expect(Set(editor.mediaAssets.map(\.id)) == library)
        switch change {
        case .none, .whilePricing, .whileUploading: break
        case .outsideTheRange: editor.timeline.tracks[0].clips.append(Fixtures.clip(id: "later", mediaRef: "missing", start: 300, duration: 30))
        case .inTheRange: editor.timeline.tracks[0].clips[0].trimStartFrame = 12
        case .sourceFile:
            let source = try #require(editor.mediaResolver.resolveURL(for: editor.timeline.tracks[0].clips[0].mediaRef))
            let handle = try FileHandle(forWritingTo: source)
            try handle.seekToEnd(); try handle.write(contentsOf: Data([0])); try handle.close()
        }
        let option = try #require(service.pendingSpendApproval?.options.first { $0.target.provider == .ace })
        await service.approveSpend(option, recordSelection: false)
        #expect(service.spendApprovalError == nil)
        for _ in 0..<3_000 where service.spendApprovalIsRunning { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!service.spendApprovalIsRunning)
        let imported = try editor.mediaAssets.filter { !library.contains($0.id) && $0.type == .video }.map { try Data(contentsOf: $0.url) }
        return (await transport.calls, await transport.uploads.map(\.bytes), prompt, imported, editor.generationLog.spendEvents)
    }

    @Test(arguments: [nil, "A brief soft mechanical click"] as [String?])
    func anApprovedRangeIsSubmittedExactlyOnceWithItsRenderedBytes(intent: String?) async throws {
        let run = try await score(prompt: intent, change: .none)
        #expect(run.calls.count == 1)
        #expect(run.calls.first?["prompt"] == .string(run.prompt ?? ""))
        #expect(run.imported.count == 1)
        #expect(run.uploads == run.imported)
    }

    @Test func onlyAChangeInTheRangeRefusesTheApprovedRequest() async throws {
        #expect(try await score(prompt: nil, change: .outsideTheRange).calls.count == 1)
        for change in [Change.inTheRange, .sourceFile] {
            let run = try await score(prompt: nil, change: change)
            #expect(run.calls.isEmpty && run.uploads.isEmpty && run.imported.isEmpty && run.spend.isEmpty)
        }
        for (change, uploads) in [(Change.whilePricing, 0), (Change.whileUploading, 1)] {
            let late = try await score(prompt: nil, change: change)
            #expect(late.calls.isEmpty && late.uploads.count == uploads)
            #expect(late.spend.last?.kind == .released && late.spend.last?.note?.contains("timeline range changed") == true)
        }
    }

    @Test func onlyWhatTheRangeShowsMakesItStale() async throws {
        let fixture = try await fixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        let range = try await TimelineRangeSource.render(startFrame: 0, endFrame: 60, seconds: 2, editor: editor)
        defer { range.discard() }
        let rendered = editor.timeline.tracks[0].clips[0]
        func check(stale: Bool, sourceLocation: SourceLocation = #_sourceLocation, _ change: (inout Clip) -> Void) {
            var clip = rendered
            change(&clip)
            editor.timeline.tracks[0].clips[0] = clip
            let reason = range.staleReason(editor: editor)
            #expect((reason != nil) == stale, sourceLocation: sourceLocation)
        }
        check(stale: false) { _ in }
        check(stale: false) { $0.setDuration(200) }
        check(stale: false) { $0.fadeOutFrames = 30 }
        check(stale: false) { $0.opacityTrack = KeyframeTrack(keyframes: [Keyframe(frame: 100, value: 1), Keyframe(frame: 150, value: 0)]) }
        check(stale: true) { $0.setDuration(50) }
        check(stale: true) { $0.trimStartFrame = 1 }
        check(stale: true) { $0.fadeInFrames = 10 }
        check(stale: true) { $0.fadeOutFrames = 200 }
        check(stale: true) { $0.opacityTrack = KeyframeTrack(keyframes: [Keyframe(frame: 20, value: 1), Keyframe(frame: 150, value: 0)]) }
        check(stale: true) { $0.crop.left = 0.1 }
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
