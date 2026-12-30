import AppKit
import NexGenEngine
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Media inspector")
@MainActor
struct MediaInspectorTests {
    typealias State = MediaInspectorState

    @Test("each state has its own line and only the actions that apply")
    func states() {
        let failed = MediaAsset.GenerationStatus.failed("The provider refused the request.")
        func state(_ change: (inout State.Facts) -> Void) -> State {
            var facts = State.Facts()
            change(&facts)
            return .resolve(facts)
        }
        let cases: [(State, String?, [State.Action], problem: Bool)] = [
            (state { _ in }, nil, [.reveal, .revise], false),
            (state { $0.status = .generating }, "Generating...", [], false),
            (state { $0.status = .downloading; $0.workingLabel = "Downloading..." }, "Downloading...", [], false),
            (state { $0.status = failed; $0.isRequest = true }, "Not generated", [], true),
            (state { $0.status = failed; $0.isRequest = true; $0.canRetryDownload = true }, "Download failed", [.retryDownload], true),
            (state { $0.status = failed }, "Not rendered", [], true),
            (state { $0.status = .failed(MediaAsset.GenerationStatus.generationCanceledMessage); $0.isRequest = true }, "Canceled", [], false),
            (state { $0.status = .failed(MediaAsset.GenerationStatus.renderCanceledMessage) }, "Canceled", [], false),
            (state { $0.fileMissing = true }, "File not found", [.relink], false),
            (state { $0.fileMissing = true; $0.isRequest = true }, "File not found", [.relink], false),
            (state { $0.unreadableReason = "Damaged" }, "Cannot be displayed", [.reveal], true),
        ]
        for (state, line, actions, problem) in cases {
            #expect(state.line(loss: nil) == line)
            #expect(state.actions == actions, "\(state)")
            #expect(state.isProblem == problem, "\(state)")
        }
        #expect(state { $0.status = failed; $0.isRequest = true }.reason == "The provider refused the request.")
    }

    @Test("a known loss replaces the line of a problem and of nothing else")
    func lossLine() {
        let loss = MediaInspectorLoss(shotNumber: 3, place: .init(shotID: "c", type: .image, frameRole: "start", planFingerprint: "plan"))
        #expect(State.notGenerated(reason: "").line(loss: loss) == "Missing in Shot 3.")
        #expect(State.canceled.line(loss: loss) == "Canceled")
        #expect(State.working("Generating...").line(loss: loss) == "Generating...")
        #expect(State.offline.line(loss: loss) == "File not found")
    }

    @Test("after reopening, a request without a verified output takes its state from the batch journal and the verified output")
    func reopenedBatch() {
        func state(_ execution: GenerationBatchJournal.State, output: Bool = false, missing: Bool = true) -> State {
            .resolve(.init(isRequest: true, fileMissing: missing,
                execution: .init(state: execution, detail: "Refused", hasVerifiedOutput: output)))
        }
        #expect(state(.running) == .working("Generating..."))
        #expect(state(.queued) == .working("Generating..."))
        #expect(state(.canceled) == .canceled)
        #expect(state(.failed) == .notGenerated(reason: "Refused"))
        #expect(state(.complete, output: true) == .offline)
        #expect(state(.complete) == .notGenerated(reason: "Refused"))
        #expect(state(.running, missing: false) == .working("Generating..."))
        #expect(state(.failed, missing: false) == .notGenerated(reason: "Refused"))
        #expect(state(.complete, output: true, missing: false) == .ready)

        func resumed(_ execution: GenerationBatchJournal.State) -> State {
            .resolve(.init(status: .generating, isRequest: true, fileMissing: true,
                execution: .init(state: execution, detail: "Restore the key.", hasVerifiedOutput: false)))
        }
        #expect(resumed(.blocked) == .notGenerated(reason: "Restore the key."))
        #expect(resumed(.running) == .working("Generating..."))
    }

    @Test("an open request that nothing works on is paused, not generating")
    func unattendedRequest() {
        for status in [MediaAsset.GenerationStatus.none, .generating] {
            for execution in [GenerationBatchJournal.State.queued, .submitting, .running] {
                #expect(State.resolve(.init(status: status, isRequest: true, fileMissing: true,
                    execution: .init(state: execution, detail: nil, hasVerifiedOutput: false, isAttended: false))) == .paused)
            }
        }
        #expect(!State.paused.isWorking && !State.paused.isProblem && !State.paused.hasMeasuredFile)
        #expect(State.paused.line(loss: nil) == "Paused" && State.paused.actions.isEmpty)
    }

    @Test("chips name the size or duration and the model, never an ID")
    func chips() {
        func values(_ type: ClipType, _ state: State, _ origin: MediaInspectorOrigin?) -> [String] {
            MediaInspectorChip.chips(type: type, width: 1072, height: 1920, duration: 75, state: state, origin: origin,
                modelName: { $0 == "known" ? "Known Model" : $0 }).map(\.value)
        }
        let known = MediaInspectorOrigin.generated(modelID: "known", verified: true)
        #expect(values(.image, .ready, known) == ["1072 × 1920", "Known Model"])
        #expect(values(.video, .ready, known) == ["1:15", "Known Model"])
        #expect(values(.image, .working("Generating..."), known) == ["Known Model"])
        #expect(values(.image, .notGenerated(reason: ""), .generated(modelID: "vendor/retired", verified: true)) == ["Unknown model"])
        #expect(values(.image, .ready, .generated(modelID: "known", verified: false)) == ["1072 × 1920", "Known Model", "Origin unavailable"])
        #expect(values(.audio, .ready, .imported) == ["1:15", "Imported"])
        #expect(values(.audio, .ready, .loading) == ["1:15", "Reading origin…"])
        #expect(values(.audio, .ready, .unavailable) == ["1:15", "Origin unavailable"])
        #expect(values(.audio, .ready, nil) == ["1:15"])
    }

    // MARK: - Inputs

    private func receipt(_ id: String, type: String = "image", sha256: String = String(repeating: "a", count: 64)) -> GenerationReferenceReceipt {
        .init(assetID: id, displayName: nil, type: type, sourceSHA256: sha256, submittedSHA256: sha256)
    }

    private func resolve(_ input: GenerationInput?) -> MediaInspectorInputs {
        .resolve(input: input, package: nil, library: [:], subjects: [:])
    }

    @Test("inputs keep their order, repeats and mixed media")
    func inputOrder() throws {
        var input = GenerationInput(prompt: "Fixture", model: "fixture", duration: 0, aspectRatio: "16:9")
        #expect(resolve(nil) == MediaInspectorInputs.none)
        #expect(resolve(input) == .notRecorded)
        input.referenceReceipts = []
        #expect(resolve(input) == MediaInspectorInputs.none)

        input.referenceReceipts = [receipt("one"), receipt("mask"), receipt("one"), receipt("clip", type: "video"), receipt("song", type: "audio")]
        input.imageMaskAssetId = "mask"
        guard case .recorded(let recorded) = resolve(input) else { Issue.record("no inputs"); return }
        #expect(recorded.map(\.label) == ["Reference 1", "Mask", "Reference 2", "Reference 3", "Reference 4"])
        #expect(recorded.map(\.assetID) == ["one", "mask", "one", "clip", "song"])
        #expect(recorded.map(\.type) == [.image, .image, .image, .video, .audio])
        #expect(Set(recorded.map(\.id)).count == 5)

        input.referenceReceipts = (0..<50).map { receipt("input-\($0)") }
        guard case .recorded(let many) = resolve(input) else { Issue.record("no inputs"); return }
        #expect(many.count == 50 && many.last?.label == "Reference 50")
    }

    @Test("a subject name comes before the role, and a role before the number")
    func inputLabels() {
        #expect(MediaInspectorInputs.labels(subjects: ["Mara", nil, nil, "", nil],
            roles: ["image_reference", "start_frame", "end_frame", "image_reference", "image_mask"])
            == ["Mara", "First frame", "Last frame", "Reference 1", "Mask"])
    }

    @Test("an input is named only after the subject it was used for, while its sheet is unchanged")
    func inputSubject() {
        let file = GenerationPackageInputs.ProjectReference(id: "pipeline-reference:bible/front.png", path: "bible/front.png",
            url: URL(fileURLWithPath: "/fixture/front.png"), name: "front.png", type: .image, sha256: "used")
        let current = [MediaInspectorInputs.Subject(id: "ben", name: "Ben"), .init(id: "mara", name: "Mara")]
        #expect(MediaInspectorInputs.subject(of: current, status: .verified(file), recordedID: "mara") == "Mara")
        #expect(MediaInspectorInputs.subject(of: current, status: .verified(file), recordedID: nil) == nil)
        #expect(MediaInspectorInputs.subject(of: current, status: .verified(file), recordedID: "removed") == nil)
        #expect(MediaInspectorInputs.subject(of: current, status: .changed, recordedID: "mara") == nil)
        #expect(MediaInspectorInputs.subject(of: current, status: nil, recordedID: nil) == nil)
    }

    @Test("an input is shown only in the revision that was used")
    func inputRevision() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("media-input-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("input.png")
        try ProductionPlanningAcceptanceFixture.imageBytes(index: 0).write(to: file)
        let used = try FileDigest.sha256(of: file)
        func status(_ url: URL?, _ sha256: String, home: URL? = home) async -> String {
            await MediaInspectorInputRevision.verify(.init(id: 0, label: "Reference 1", type: .image, assetID: "input",
                source: .library(url: url, sha256: sha256)), home: home).statusText
        }
        #expect(await status(file, used) == "Verified")
        #expect(await status(file, used, home: nil) == "Not verified")
        #expect(await status(nil, used) == "Missing")
        try ProductionPlanningAcceptanceFixture.imageBytes(index: 1).write(to: file)
        #expect(await status(file, used) == "Changed")
        try FileManager.default.removeItem(at: file)
        #expect(await status(file, used) == "Missing")
    }

    // MARK: - Every workspace

    @MainActor
    private struct Project {
        let harness: ToolHarness
        let directory: URL
        let home: URL
        var editor: EditorViewModel { harness.editor }

        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("media-inspector-\(UUID().uuidString)", isDirectory: true)
            harness = ToolHarness()
            _ = try harness.openProject(dataRoot: try ProjectScaffold.initProject(
                home: directory.appendingPathComponent("proj", isDirectory: true), name: "Media inspector", mode: .beat))
            home = try #require(harness.editor.workingRoot)
        }

        func image(_ id: String, name: String, index: Int = 0) throws -> MediaAsset {
            let url = home.appendingPathComponent("media/\(id).png")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ProductionPlanningAcceptanceFixture.imageBytes(index: index).write(to: url)
            let asset = MediaAsset(id: id, url: url, type: .image, name: name)
            asset.sourceWidth = 320; asset.sourceHeight = 180
            editor.mediaAssets.append(asset)
            return asset
        }

        func close() {
            harness.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func probes(_ view: NSView) -> [(id: String, text: String?)] {
        var found: [(id: String, text: String?)] = []
        if let probe = view as? AppRelaunchClickProbeView, !probe.isHiddenOrHasHiddenAncestor, !probe.bounds.isEmpty,
           let id = probe.identifier?.rawValue { found.append((id: id, text: probe.acceptanceText)) }
        return found + view.subviews.flatMap { probes($0) }
    }

    private func inspect(_ asset: MediaAsset, in workspace: EditorViewModel.WorkspaceFocus, editor: EditorViewModel,
                         width: CGFloat = AppTheme.Layout.productionInspectorMin,
                         until ready: ([(id: String, text: String?)]) -> Bool) async throws -> [(id: String, text: String?)] {
        editor.setWorkspaceFocus(workspace)
        editor.selectMediaAsset(asset)
        editor.inspectedObject = .mediaAsset(asset.id)
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: InspectorView().environment(editor).environment(\.pipelineAcceptanceProbes, true)
            .frame(width: width, height: 900))
        window.contentView = host
        window.orderFront(nil)
        for _ in 0..<500 {
            host.layoutSubtreeIfNeeded()
            if ready(probes(host)) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        return probes(host)
    }

    @Test("a generated image shows the same name, chips, inputs and actions in every workspace",
          arguments: EditorViewModel.WorkspaceFocus.allCases)
    func generatedImage(workspace: EditorViewModel.WorkspaceFocus) async throws {
        let project = try Project()
        defer { project.close() }
        let first = try project.image("source-one", name: "Paper lantern")
        let second = try project.image("source-two", name: "Night street", index: 1)
        let asset = try project.image("result", name: "Red lantern")
        var input = GenerationInput(prompt: "A red lantern over a wet street.", model: "vendor/retired-model", duration: 0, aspectRatio: "16:9")
        input.referenceReceipts = [receipt(first.id, sha256: try FileDigest.sha256(of: first.url)),
                                   receipt(second.id, sha256: String(repeating: "b", count: 64))]
        input.spendTransactionId = "transaction-fixture"
        asset.generationInput = input

        let shown = try await inspect(asset, in: workspace, editor: project.editor) { probes in
            probes.contains { $0.id == "media.image.preview" } && probes.contains { $0.id == "media.asset.input.0" && $0.text == "Reference 1 · Verified" }
                && probes.contains { $0.id == "media.asset.input.1" && $0.text == "Reference 2 · Changed" }
        }
        func texts(_ id: String) -> [String?] { shown.filter { $0.id == id }.map(\.text) }
        #expect(texts("asset.result.identity") == ["Red lantern"])
        #expect(texts("media.asset.chips") == ["Size: 320 × 180\nModel: Unknown model"])
        #expect(texts("media.image.preview") == ["result"])
        #expect(texts("media.image.enlarge").count == 1)
        #expect(texts("media.asset.input.0") == ["Reference 1 · Verified"])
        #expect(texts("media.asset.input.1") == ["Reference 2 · Changed"])
        #expect(texts("media.asset.input.1.relink").count == 1)
        #expect(texts("asset.result.reveal") == ["Reveal in Finder"])
        #expect(texts("inspector.task.stage").count == 1)
        #expect(texts("inspector.task.stage").first??.hasPrefix("Revise: Source “Red lantern”") == true)
        #expect(texts("asset.result.relink").isEmpty)
        #expect(texts("media.asset.prompt.expand") == ["collapsed"])
        #expect(texts("media.asset.technical") == ["collapsed"])
        #expect(texts("inspector.breadcrumb").isEmpty)
        #expect(texts("source.insert.result").count == (workspace == .edit ? 1 : 0))
        let visible = shown.compactMap(\.text).joined(separator: "\n")
        for hidden in ["vendor/retired-model", "transaction-fixture", String(repeating: "b", count: 64), "A red lantern over", project.home.path] {
            #expect(!visible.contains(hidden), "\(hidden) is visible while its section is closed")
        }
    }

    @Test("a failed request keeps its reason closed and offers no action that cannot apply",
          arguments: EditorViewModel.WorkspaceFocus.allCases)
    func failedImage(workspace: EditorViewModel.WorkspaceFocus) async throws {
        let project = try Project()
        defer { project.close() }
        let asset = MediaAsset(id: "result", url: project.home.appendingPathComponent("media/result.png"), type: .image, name: "Red lantern",
            generationInput: .init(prompt: "Fixture", model: "vendor/retired-model", duration: 0, aspectRatio: "16:9"))
        asset.generationStatus = .failed("vendor/retired-model refused the request.")
        project.editor.mediaAssets.append(asset)

        let shown = try await inspect(asset, in: workspace, editor: project.editor) { probes in
            probes.contains { $0.id == "media.asset.inputs" }
        }
        func texts(_ id: String) -> [String?] { shown.filter { $0.id == id }.map(\.text) }
        #expect(texts("media.asset.state") == ["Not generated"])
        #expect(texts("media.asset.chips") == ["Model: Unknown model"])
        #expect(texts("media.asset.inputs") == ["Inputs not recorded"])
        #expect(texts("media.asset.reason") == ["collapsed"])
        #expect(texts("asset.result.reveal").isEmpty && texts("inspector.task.stage").isEmpty && texts("asset.result.relink").isEmpty)
        #expect(!shown.compactMap(\.text).joined().contains("vendor/retired-model"))
    }

    @Test("the picture appears when the item completes at the same path, and a damaged or missing file says so")
    func completionAtTheSamePath() async throws {
        let project = try Project()
        defer { project.close() }
        let asset = try project.image("result", name: "Red lantern")
        asset.generationInput = .init(prompt: "Fixture", model: "fixture", duration: 0, aspectRatio: "16:9")
        asset.generationStatus = .generating
        let bytes = try Data(contentsOf: asset.url)
        try FileManager.default.removeItem(at: asset.url)
        project.editor.selectMediaAsset(asset)

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: ScrollView { MediaInspectorContent(asset: asset) }
            .environment(project.editor).environment(\.pipelineAcceptanceProbes, true).frame(width: 320, height: 900))
        window.contentView = host
        window.orderFront(nil)
        func settle(_ id: String, _ text: String) async throws -> Bool {
            for _ in 0..<500 {
                host.layoutSubtreeIfNeeded()
                if probes(host).contains(where: { $0.id == id && $0.text == text }) { return true }
                try await Task.sleep(for: .milliseconds(10))
            }
            return false
        }
        #expect(try await settle("media.asset.state", "Generating..."))
        try bytes.write(to: asset.url)
        asset.generationStatus = .none
        #expect(try await settle("media.image.preview", "result"))
        #expect(!probes(host).contains { $0.id == "media.asset.state" })
        func decoded() -> Bool {
            AgentActivityColumnAcceptance.shown(in: host, id: "preview.reference.image").contains { $0.acceptanceState == true }
        }
        for _ in 0..<500 where !decoded() {
            try await Task.sleep(for: .milliseconds(10))
            host.layoutSubtreeIfNeeded()
        }
        #expect(decoded(), "The completed picture was never decoded.")

        asset.generationStatus = .downloading
        #expect(try await settle("media.asset.state", "Downloading..."))
        try Data("not an image".utf8).write(to: asset.url)
        asset.generationStatus = .none
        #expect(try await settle("media.asset.state", "Cannot be displayed"))

        asset.generationStatus = .downloading
        #expect(try await settle("media.asset.state", "Downloading..."))
        try FileManager.default.removeItem(at: asset.url)
        asset.generationStatus = .none
        #expect(try await settle("media.asset.state", "File not found"))
    }

    @Test("in Production a selected media item replaces the shot's inspector until a shot is selected",
          arguments: [CockpitTab.storyboard, .shotlist, .bible])
    func productionPresentsMedia(tab: CockpitTab) throws {
        let project = try Project()
        defer { project.close() }
        let editor = project.editor
        let asset = try project.image("result", name: "Red lantern")
        editor.setWorkspaceFocus(.production)
        editor.cockpitTab = tab
        editor.selectMediaAsset(asset)
        #expect(editor.productionInspectsMedia)
        #expect(editor.productionInspectorPresents(.mediaAsset(asset.id)))

        _ = NSApplication.shared
        let host = NSHostingView(rootView: ProductionInspectorView().environment(editor).environment(\.pipelineAcceptanceProbes, true)
            .frame(width: AppTheme.Layout.productionInspectorMin, height: 900))
        host.setFrameSize(NSSize(width: AppTheme.Layout.productionInspectorMin, height: 900))
        host.layoutSubtreeIfNeeded()
        #expect(probes(host).contains { $0.id == "asset.result.identity" && $0.text == "Red lantern" })

        editor.inspectProductionShot()
        #expect(!editor.productionInspectsMedia)
    }

    @Test("closing the viewer keeps an item selected beside it, and leaves a paged image for the opening one")
    func closingTheViewer() {
        let a = InspectedObject.mediaAsset("a"), b = InspectedObject.mediaAsset("b")
        #expect(ProductionImagePresentation.keepsInspection(opening: a, selected: b, inspected: b))
        #expect(!ProductionImagePresentation.keepsInspection(opening: a, selected: a, inspected: b))
        #expect(!ProductionImagePresentation.keepsInspection(opening: a, selected: a, inspected: a))
    }

    @Test("an open gallery follows a replaced reference and closes when a reference is gone")
    func openGalleryFollowsReload() {
        let home = URL(fileURLWithPath: "/tmp/gallery")
        func image(_ index: Int, _ sha: String, title: String? = nil, group: String = "production_design") -> ProductionImage {
            .init(id: "production-design.\(index)", home: home, root: home, path: "ref-\(index).png",
                  title: title ?? "Reference \(index + 1)", group: group, sha256: sha)
        }
        let open = ProductionImagePresentation(home: home, generation: nil, phase: "production_design", backLabel: "References",
            images: [image(0, "a"), image(1, "b")], selectedID: "production-design.1")
        #expect(open.following(open.images, group: "production_design") == open)
        let replaced = open.following([image(0, "a"), image(1, "c")], group: "production_design")
        #expect(replaced?.id == open.id && replaced?.images.last?.sha256 == "c")
        #expect(open.following([image(0, "a")], group: "production_design") == nil)
        #expect(open.following([image(0, "b"), image(1, "a", title: "Lighting anchor")], group: "production_design") == nil)
        let other = ProductionImagePresentation(home: home, generation: nil, phase: "bible", backLabel: "Bible",
            images: [image(0, "a", group: "bible")], selectedID: "production-design.0")
        #expect(other.following([], group: "production_design") == other)
    }

    @Test("a relinked or replaced output is no longer the generated one")
    func relinkedOutput() async throws {
        let project = try Project()
        defer { project.close() }
        let asset = try project.image("result", name: "Red lantern")
        var input = GenerationInput(prompt: "Fixture", model: "fixture", duration: 0, aspectRatio: "16:9")
        input.spendTransactionId = "transaction"
        asset.generationInput = input
        let output = CanonicalArtifactReferenceV1(id: asset.id, role: "host.generated-output", path: "media/result.png",
            sha256: try FileDigest.sha256(of: asset.url))
        let receipt = GenerationOutputReceipt(schema: "generation-output-receipt/v1", projectKey: "fixture", assetID: asset.id,
            modality: "image", output: output, package: output, input: input,
            activity: .init(model: "fixture", costCredits: nil, createdAt: nil, spendTransactionId: "transaction"), spendEvents: [])
        let path = project.home.appendingPathComponent(GenerationOutputReceipt.path(assetID: asset.id))
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(receipt).write(to: path)

        func origin() async -> MediaInspectorOrigin {
            await MediaOriginRecord.load(.init(asset, editor: project.editor)).origin
        }
        #expect(await origin() == .generated(modelID: "fixture", verified: true))
        let original = try Data(contentsOf: asset.url)
        try ProductionPlanningAcceptanceFixture.imageBytes(index: 1).write(to: asset.url)
        #expect(await origin() == .generated(modelID: "fixture", verified: false))
        try original.write(to: asset.url)
        #expect(await origin() == .generated(modelID: "fixture", verified: true))
        let copy = project.home.appendingPathComponent("media/copy.png")
        try FileManager.default.copyItem(at: asset.url, to: copy)
        asset.url = copy
        #expect(await origin() == .generated(modelID: "fixture", verified: true))
        try ProductionPlanningAcceptanceFixture.imageBytes(index: 1).write(to: copy)
        #expect(await origin() == .generated(modelID: "fixture", verified: false))
    }

    @Test("a retried download keeps one library entry")
    func oneEntryPerAsset() throws {
        let project = try Project()
        defer { project.close() }
        let asset = try project.image("result", name: "Red lantern")
        project.editor.importMediaAsset(asset, skipAppend: true)
        asset.name = "Blue lantern"
        project.editor.importMediaAsset(asset, skipAppend: true)
        #expect(project.editor.mediaManifest.entries.filter { $0.id == "result" }.map(\.name) == ["Blue lantern"])
    }

    @Test("Revise Selection targets the displayed item whatever else is selected")
    func revisionTarget() throws {
        let editor = EditorViewModel()
        let shown = MediaAsset(id: "shown", url: URL(fileURLWithPath: "/tmp/shown.png"), type: .image, name: "Shown")
        let other = MediaAsset(id: "other", url: URL(fileURLWithPath: "/tmp/other.png"), type: .image, name: "Other")
        editor.mediaAssets = [shown, other]
        for workspace in EditorViewModel.WorkspaceFocus.allCases {
            editor.setWorkspaceFocus(workspace)
            editor.selectMediaAsset(other)
            let task = try #require(editor.revisionTask(for: shown))
            #expect(task.prompt.contains("media asset ID shown") && !task.prompt.contains("other"), "\(workspace)")
        }
    }
}
