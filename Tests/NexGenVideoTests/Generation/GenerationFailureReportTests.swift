import AppKit
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Generation failure banner", .serialized)
@MainActor
struct GenerationFailureReportTests {
    private func item(_ name: String, _ type: ClipType = .image, loss: Int? = nil) -> GenerationFailureReport.Item {
        .init(assetID: name, name: name, type: type, loss: loss.map { MediaInspectorLoss(shotNumber: $0) })
    }

    private func message(_ items: [GenerationFailureReport.Item]) -> String {
        GenerationFailureReport(projectGeneration: nil, items: items).message
    }

    @Test func theMessageNamesTheItemTheLossOrTheCount() {
        #expect(message([item("Red lantern")]) == "Red lantern was not generated.")
        #expect(message([item("Red lantern", loss: 3)]) == "Red lantern is missing in Shot 3.")
        #expect(message([item("One", loss: 1), item("Two")]) == "2 images were not generated.")
        #expect(message([item("One", .video), item("Two", .video), item("Three", .video)]) == "3 videos were not generated.")
        #expect(message([item("One", .video), item("Two")]) == "2 items were not generated.")
        #expect(GenerationFailureReport(projectGeneration: nil, items: [item("One", loss: 1)]).hasLoss)
        #expect(!GenerationFailureReport(projectGeneration: nil, items: [item("One", loss: 1), item("Two")]).hasLoss)
    }

    private func asset(_ id: String, _ status: MediaAsset.GenerationStatus) -> MediaAsset {
        let asset = MediaAsset(id: id, url: URL(fileURLWithPath: "/tmp/\(id).png"), type: .image, name: id,
            generationInput: .init(prompt: "Fixture", model: "fixture", duration: 0, aspectRatio: "16:9"))
        asset.generationStatus = status
        return asset
    }

    @Test func showStepsThroughTheFailedOutputsOnly() async throws {
        let editor = EditorViewModel()
        let outputs = [asset("first", .failed("Refused")), asset("done", .none), asset("third", .failed("Refused")),
                       asset("stopped", .failed(MediaAsset.GenerationStatus.generationCanceledMessage))]
        editor.mediaAssets = outputs
        await editor.reportGenerationFailures(outputs)
        #expect(editor.currentGenerationFailure?.message == "2 images were not generated.")

        editor.mediaPanelToast = "Another message"
        editor.mediaPanelToast = nil
        #expect(editor.currentGenerationFailure != nil)

        editor.showGenerationFailure()
        #expect(editor.workspaceFocus == .media && editor.selectedMediaAssetIds == ["first"] && editor.requestedMediaDetailsID == "first")
        #expect(editor.currentGenerationFailure?.message == "third was not generated.")
        editor.showGenerationFailure()
        #expect(editor.selectedMediaAssetIds == ["third"])
        #expect(editor.currentGenerationFailure == nil)
    }

    @Test func cancellationReportsNothingAndADeletedItemTakesItsBannerAlong() async {
        let editor = EditorViewModel()
        let stopped = asset("stopped", .failed(MediaAsset.GenerationStatus.generationCanceledMessage)), failed = asset("failed", .failed("Refused"))
        editor.mediaAssets = [stopped, failed]
        await editor.reportGenerationFailures([stopped])
        #expect(editor.generationFailure == nil)
        await editor.reportGenerationFailures([failed])
        #expect(editor.currentGenerationFailure?.message == "failed was not generated.")
        editor.mediaAssets = [stopped]
        #expect(editor.currentGenerationFailure == nil)
    }

    @Test func aLaterResultForTheSameShotClearsTheLoss() {
        let editor = EditorViewModel()
        let failed = asset("Red lantern", .failed("Refused")), later = asset("later", .generating)
        failed.generationInput?.promptShotId = "shot"
        later.generationInput?.promptShotId = "shot"
        editor.mediaAssets = [failed, later]
        editor.generationFailure = GenerationFailureReport(projectGeneration: nil, items: [item("Red lantern", loss: 3)])
        #expect(editor.currentGenerationFailure?.message == "Red lantern is missing in Shot 3.")
        later.generationStatus = .none
        #expect(editor.currentGenerationFailure?.message == "Red lantern was not generated.")
    }

    @Test func aStartFrameDoesNotClearTheLossOfAnEndFrame() {
        let editor = EditorViewModel()
        let failed = asset("Closing frame", .failed("Refused")), later = asset("later", .none)
        for item in [failed, later] { item.generationInput?.promptShotId = "shot" }
        failed.generationInput?.frameRole = "end"
        later.generationInput?.frameRole = "start"
        editor.mediaAssets = [failed, later]
        editor.generationFailure = GenerationFailureReport(projectGeneration: nil, items: [item("Closing frame", loss: 3)])
        #expect(editor.currentGenerationFailure?.message == "Closing frame is missing in Shot 3.")
        later.generationInput?.frameRole = "end"
        #expect(editor.currentGenerationFailure?.message == "Closing frame was not generated.")
    }

    @Test func anotherProjectDoesNotInheritTheReport() {
        let report = GenerationFailureReport(projectGeneration: UUID(), items: [item("Red lantern")])
        #expect(report.current(projectGeneration: UUID(), failedIDs: ["Red lantern"]) == nil)
        #expect(report.current(projectGeneration: report.projectGeneration, failedIDs: ["Red lantern"]) == report)
    }

    @Test func onlyTheUsersOwnLibraryRequestsReport() {
        func reports(_ placement: GenerationRequest.Placement, _ origin: GenerationRequest.Origin) -> Bool {
            GenerationController.reportsFailures(.init(modality: .upscale, modelId: "fixture", intent: "", placement: placement,
                origin: origin, submission: .upscale { _, _, _, _, _, _ in "not-executed" }))
        }
        #expect(reports(.mediaLibrary(folderId: nil), .panel))
        #expect(reports(.mediaLibrary(folderId: nil), .rerun))
        #expect(!reports(.mediaLibrary(folderId: nil), .agentTool))
        #expect(!reports(.replaceClip(id: "clip", resetTrim: false), .panel))
        #expect(!reports(.timelineAt(startFrame: 0, spanSeconds: 1, actionName: nil), .panel))
    }

    @Test("a refused single request reports its outputs; a batch item reports none", arguments: [false, true])
    func aRefusedRequest(inBatch: Bool) async throws {
        struct Refused: Error {}
        let editor = EditorViewModel()
        let source = MediaAsset(id: "source", url: URL(fileURLWithPath: "/tmp/source.png"), type: .image, name: "Source")
        editor.mediaAssets = [source]
        var authorization = GenerationAuthorization(transactionId: nil,
            target: .init(modelId: "fixture-image", provider: .fal, endpoint: "fixture-image", binding: nil), estimate: nil,
            batchItem: inBatch ? GenerationBatchAuthorization(batchID: "batch", itemID: "item") : nil)
        authorization.reportsFailures = true
        let placeholder = editor.generationService.generate(
            genInput: .init(prompt: "Fixture", model: "fixture-image", duration: 0, aspectRatio: "1:1"), assetType: .image,
            placeholderDuration: 1, references: [source], name: "Red lantern", numImages: 2,
            buildParams: { slots in
                .image(.init(prompt: "Fixture", aspectRatio: "1:1", resolution: nil, quality: nil, imageURLs: slots, numImages: 2))
            },
            preprocessRef: { _, _ in throw Refused() }, fileExtension: "png", projectURL: nil, editor: editor, authorization: authorization)
        await editor.generationService.waitForGeneration(placeholderId: placeholder)
        #expect(editor.mediaAssets.filter { $0.generationStatus.isFailed }.count == 2)
        let expected: String? = inBatch ? nil : "2 images were not generated."
        #expect(editor.generationFailure?.message == expected)
    }

    @Test func showAndDismissAreSeparateControls() throws {
        let editor = EditorViewModel()
        let failed = asset("Red lantern", .failed("Refused"))
        editor.mediaAssets = [failed]
        let report = GenerationFailureReport(projectGeneration: nil, items: [item("Red lantern", loss: 3)])
        let host = NSHostingView(rootView: GenerationFailureBanner(report: report).environment(editor)
            .environment(\.pipelineAcceptanceProbes, true))
        host.setFrameSize(NSSize(width: AppTheme.Window.projectMin.width, height: 80))
        host.layoutSubtreeIfNeeded()
        let text = try #require(AgentActivityColumnAcceptance.shown(in: host, id: "generation.failure").first)
        #expect(text.acceptanceText == "Red lantern is missing in Shot 3.")
        let show = try #require(AgentActivityColumnAcceptance.shown(in: host, id: "generation.failure.show").first)
        let dismiss = try #require(AgentActivityColumnAcceptance.shown(in: host, id: "generation.failure.dismiss").first)
        #expect(!show.convert(show.bounds, to: host).intersects(dismiss.convert(dismiss.bounds, to: host)))
    }
}
