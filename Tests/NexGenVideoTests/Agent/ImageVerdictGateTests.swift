import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Generated images need a matching visual verdict before they become Bible anchors")
@MainActor
struct ImageVerdictGateTests {
    private let sheet = "bible/anna-front.png", reference = "bible/anna-reference.png"
    private let front = ImageVerdictV1.Subject(kind: .character, entityID: "anna", name: "Anna", view: "front")
    private let scar = ShotPlanningDraftV1.Obligation(id: "anna-look", kind: .characterIdentity, subject: "Anna",
        requirement: "A scar on her left cheek.", required: true)

    private func project(_ body: @MainActor (URL) async throws -> Void) async throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let root = home.appendingPathComponent(DataRootResolver.pipelineDirname)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try YAMLArtifactStore(dataRoot: root).save(ProjectMeta(project: "fixture", mode: .generic), to: PipelineLayout.projectFile)
        try FullflowAcceptanceFixture.writeReference(to: root.appendingPathComponent(sheet))
        let bytes = try OwnerFlowData.distinctImage(from: Data(contentsOf: root.appendingPathComponent(sheet)))
        try bytes.write(to: root.appendingPathComponent(reference))
        try stage([sheet, reference], root)
        try await body(root)
    }

    /// The provenance copy_project_file writes for a generated image.
    private func stage(_ paths: [String], _ root: URL) throws {
        try JSONArtifactStore(dataRoot: root).save(PipelineAssetProof(project: "fixture", scope: "bible", entries: Dictionary(uniqueKeysWithValues: try paths.map { path in
            (path, PipelineAssetProofEntry(path: path, sha256: try hash(path, root), providerPrompt: "Compiled prompt.",
                generationModel: "image-model", sourceMediaId: "media-" + path))
        })), to: PipelineLayout.assetProofFile(scope: "bible"))
    }

    private func hash(_ path: String, _ root: URL) throws -> String { try FileDigest.sha256(of: root.appendingPathComponent(path)) }

    private func bible(sheets: [String: String] = [:], references: [String] = []) throws -> Bible {
        try Bible(project: "fixture", generated: "2026-12-25", generator: "test", characters: [
            try Character(id: "anna", name: "Anna", visualPrompt: "A woman in a grey coat.", referenceImages: references, sheets: sheets)])
    }

    private func check(_ bible: Bible, _ root: URL) throws {
        try PipelineProductionAssetEvidence.requireBible(bible, dataRoot: root, validateVariants: false)
    }

    private func refusal(_ bible: Bible, _ root: URL) -> String? {
        do { try check(bible, root); return nil } catch { return error.localizedDescription }
    }

    private func record(_ verdict: ImageVerdictV1, _ root: URL) throws {
        var document = try ImageVerdictDocument.load(dataRoot: root)
        try document.record(verdict)
        try document.save(dataRoot: root)
    }

    private func plan(_ obligations: [ShotPlanningDraftV1.Obligation], _ root: URL) throws {
        let framing = StoryboardTimingV1.FramingIntent(scale: "medium", composition: "centered", cameraView: "frontal")
        let draft = ShotPlanningDraftV1(header: .init(projectID: "fixture", revision: 1, origin: .agentProposal, inputs: []), storyboardRevision: 1,
            shots: [.init(shotID: "s001", sourceMode: .generated, camera: .init(framing: framing, movement: .static), obligations: obligations)])
        let url = root.appendingPathComponent(ShotPlanningDraftV1.currentPath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PlanningWriterIO.json(draft).write(to: url)
    }

    @Test func aSheetAndAReferenceImageBothNeedTheirOwnMatch() async throws {
        try await project { root in
            let bound = try bible(sheets: ["front": sheet], references: [reference])
            let missing = try #require(refusal(bound, root))
            #expect(missing.contains("media-" + sheet) && missing.contains("media-" + reference))
            try record(ImageVerdictFixture.verdict(sha256: hash(sheet, root), subject: front), root)
            let open = try #require(refusal(bound, root))
            #expect(!open.contains("media-" + sheet) && open.contains("media-" + reference + ", character anna) has no recorded visual check"))
            try record(ImageVerdictFixture.verdict(sha256: hash(reference, root), subject: front), root)
            try check(bound, root)
        }
    }

    /// A distinct image in the project's media folder; `generated` adds the receipt the host writes for a completed generation.
    private func media(_ name: String, generated: Bool, _ root: URL) async throws -> String {
        let path = "media/" + name + ".png", home = FrameInventory.projectHome(of: root), url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = try Data(contentsOf: root.appendingPathComponent(reference)) + Data(name.utf8)
        try bytes.write(to: url)
        guard generated else { return path }
        let (_, package) = try await GenerationPackageFixture.prepare(editor: EditorViewModel(agentService: AgentService(refreshBackendStatusOnInit: false)))
        let receipt = GenerationOutputReceipt(schema: "generation-output-receipt/v1", projectKey: "fixture", assetID: name, modality: "image",
            output: .init(id: name, role: "host.generated-output", path: path, sha256: FileDigest.sha256(of: bytes)),
            package: .init(id: package.id, role: "host.generation-package", path: "generation-packages/\(package.id).json", sha256: package.id),
            input: package.payload.generationInput, activity: .init(model: package.payload.target.modelId, costCredits: nil, createdAt: nil), spendEvents: [])
        let target = home.appendingPathComponent(GenerationOutputReceipt.path(assetID: name))
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try GenerationPackageV1.canonicalData(receipt).write(to: target)
        return path
    }

    @Test func aRecommendationNeverBlocksItsImageAndStaysDeclined() async throws {
        try await project { root in
            let digest = try hash(sheet, root)
            var advised = try ImageVerdictFixture.verdict(sha256: digest, subject: front)
            advised.recommendation = .init(reason: "Horizon tilts.")
            try record(advised, root)
            try check(try bible(sheets: ["front": sheet]), root)
            let home = FrameInventory.projectHome(of: root)
            let output = GeneratedImageQuestion.Output(image: .init(id: advised.mediaID, home: home, root: root, path: sheet, title: "Anna", group: "Anna",
                sha256: digest, object: .mediaAsset(advised.mediaID)), subject: nil, verdict: .match, recommendation: advised.recommendation)
            try GeneratedImageQuestion(batchID: "batch", projectKey: "project", phase: "bible", outputs: [output]).recordAnswered(dataRoot: root)
            try record(advised, root)
            let stored = try ImageVerdictDocument.load(dataRoot: root).verdicts
            #expect(stored.map(\.recommendation) == [.init(reason: "Horizon tilts.", answered: true)])
            try check(try bible(sheets: ["front": sheet]), root)
        }
    }

    @Test func anAnswerDeclinesOnlyTheRecommendationForItsElementAndView() async throws {
        try await project { root in
            let digest = try hash(sheet, root)
            for subject in [front, ImageVerdictV1.Subject(kind: front.kind, entityID: front.entityID, name: front.name, view: "profile"),
                            ImageVerdictV1.Subject(kind: front.kind, entityID: "other", name: "Other", view: front.view)] {
                var advised = try ImageVerdictFixture.verdict(sha256: digest, subject: subject)
                advised.recommendation = .init(reason: "Horizon tilts.")
                try record(advised, root)
            }
            let output = GeneratedImageQuestion.Output(image: .init(id: "fixture-media", home: root, root: root, path: sheet, title: "Anna", group: "Anna",
                sha256: digest, object: .mediaAsset("fixture-media")),
                subject: .init(kind: .character, name: front.name, view: try #require(front.view)), verdict: .match,
                recommendation: .init(reason: "Horizon tilts."))
            try GeneratedImageQuestion(batchID: "batch", projectKey: "project", phase: "bible", outputs: [output]).recordAnswered(dataRoot: root)
            #expect(try ImageVerdictDocument.load(dataRoot: root).verdicts.map { $0.recommendation?.answered } == [true, false, false])
        }
    }

    @Test func theCurrentLooksReplaceOldMarksAndKeepTheUsersOtherChoices() async throws {
        try await project { root in
            let home = root.deletingLastPathComponent(), digest = String(repeating: "a", count: 64)
            func output(_ id: String) -> GeneratedImageQuestion.Output {
                .init(image: .init(id: id, home: home, root: home, path: "media/\(id).png", title: "Anna · front", group: "Anna",
                    sha256: digest, object: .mediaAsset(id)), subject: .init(kind: .character, name: "Anna", view: "front"), verdict: .match)
            }
            try record(ImageVerdictFixture.verdict(media: "judged", sha256: digest, subject: front, mismatch: "Wrong cheek."), root)
            let shown = GeneratedImageQuestion(batchID: "batch", projectKey: "project", phase: "bible", outputs: [output("judged"), output("unseen")])
            let current = try shown.rejudged()
            #expect(current.outputs.map(\.verdict) == [.mismatch(line: "Wrong cheek.", answered: false), .missing])
            #expect(current.unchecked.map(\.id) == ["unseen"])
            #expect(current.carrying([], from: shown) == ["judged"])
        }
    }

    @Test func aReopenedImageQuestionThatCannotBeCheckedShowsNoImagesAndKeepsItsNextStep() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("reopened-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = directory.appendingPathComponent("Reopened.ngv")
        try Fixtures.prepareProjectPackage(at: package)
        var offline: AgentStreamError? = .upstream("The AI is not connected.")
        let service = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeReadinessOverride: { offline },
            runtimeHostContextOverride: { throw ToolError("This test starts no agent runtime.") })
        let editor = EditorViewModel(agentService: service)
        editor.projectURL = package
        defer {
            editor.releaseWorkingCopy()
            if let key = ProjectIdentity.existingKey(for: package) { ProjectWorkingCopy.discard(key: key) }
        }
        let home = try #require(editor.workingRoot)
        let output = GeneratedImageQuestion.Output(image: .init(id: "sheet", home: home, root: home, path: "media/sheet.png", title: "Anna · front",
            group: "Anna", sha256: String(repeating: "a", count: 64), object: .mediaAsset("sheet")),
            subject: .init(kind: .character, name: "Anna", view: "front"), verdict: .match)
        var dialog = AgentDialog(id: "images", title: "Review sheets", symbol: "photo", intro: nil, costHint: nil, confirmLabel: "Continue",
            textField: nil, sections: [], imageBatchID: "batch")
        dialog.generatedImageQuestion = .init(batchID: "batch", projectKey: "project", phase: "bible", outputs: [output])
        var session = ChatSession(title: "Sheets")
        session.decision = .init(dialog: dialog, origin: .inAppChat(sessionID: session.id), draft: AgentDialogDraft(), selections: [:])
        let chat = home.appendingPathComponent(ChatSessionStore.dirName)
        try FileManager.default.createDirectory(at: chat, withIntermediateDirectories: true)
        try #require(ChatSessionStore.encodeSession(session)).write(to: chat.appendingPathComponent("\(session.id.uuidString).json"))

        service.loadSessions(from: home)
        #expect(service.pendingDialog?.showsImages == false && editor.generatedImageQuestion == nil)
        for _ in 0..<1_000 where service.submittingDialogID != nil { try await Task.sleep(for: .milliseconds(10)) }
        let card = try #require(service.pendingDialog)
        #expect(card.id == "images" && !card.showsImages && card.confirmLabel == "Let AI Check")
        #expect(card.permitsSubmission(hasFiles: false, direction: "", isSubmitting: service.submittingDialogID != nil))
        #expect(service.dialogSubmissionError == "The image question belongs to an earlier project or phase. Reopen its current images.")
        #expect(service.sessions.first { $0.id == session.id }?.decision?.dialog.generatedImageQuestion?.outputs.map(\.id) == ["sheet"])
        #expect(dialog.lookHandover("Look first.").contains("batch batch is still open"))

        // Without the AI the card stays, so the step is not lost.
        service.submitDialog(card, result: .init(selectedLabels: [:], toggles: [:], direction: ""))
        #expect(service.pendingDialog?.id == "images")
        #expect(service.dialogSubmissionError?.contains("The AI is not connected.") == true)

        offline = nil
        service.submitDialog(card, result: .init(selectedLabels: [:], toggles: [:], direction: ""))
        #expect(service.pendingDialog == nil)
        let handover = try #require(service.messages.last)
        #expect(handover.hidden && handover.blocks.contains {
            guard case .text(let text) = $0 else { return false }
            return text.contains("batch batch is still open") && text.contains("belongs to an earlier project or phase")
        })
        service.cancel()
    }

    @Test func aNewLookJudgesWhatItsRequestOrders() {
        func ordered(_ request: StoryImageRequestV1, _ kind: ImageVerdictV1.Kind) -> [ImageVerdictV1.Check] {
            ImageVerdictV1.Check.allCases.filter { $0.isOrdered(by: request, for: kind) }
        }
        var sign = StoryImageRequestV1(expected: "The shop sign from the front.", referenceShotID: "s001", obligationID: "sign", kind: "prop")
        #expect(ordered(sign, .prop) == [.background])
        sign.depicts = "The board reads \"SALOON\""
        #expect(ordered(sign, .prop) == [.depictedContent, .background])
        #expect(ordered(sign, .location) == [.depictedContent])
        #expect(ordered(StoryImageRequestV1(expected: "A wet street."), .character).isEmpty)
    }

    @Test func aSketchIsJudgedForItsPlannedLetteringUnlessItsPlaceIsNotInView() throws {
        let sketch = StoryImageRequestV1.planned("Cleo waits.", showing: StoryContext.Lettering(texts: ["SALOON", "SHERIFF"],
            answers: ["“Poster”, where in view: Cleo."], described: ["Cleo"]))
        #expect(sketch.lettering == ["SALOON", "SHERIFF", "Cleo"] && sketch.expected.contains("“SALOON”"))
        func isOrdered(_ request: StoryImageRequestV1, hiding hidden: [String] = []) -> Bool {
            ImageVerdictV1.Check.depictedContent.isOrdered(by: request, for: .sketch, hiding: hidden)
        }
        #expect(isOrdered(sketch) && isOrdered(sketch, hiding: ["SALOON", "SHERIFF"]))
        #expect(!isOrdered(sketch, hiding: ["SALOON", "SHERIFF", "Cleo"]))
        #expect(StoryImageRequestV1.planned("Cleo waits.", showing: StoryContext.Lettering()).lettering == nil)
        // A request saved before lettering was stored asks for nothing new.
        let stored = #"{"schema":"story-image-request/v1","expected":"Cleo waits. Lettering, where in view: “SALOON”."}"#
        let old = try JSONDecoder().decode(StoryImageRequestV1.self, from: Data(stored.utf8))
        #expect(!isOrdered(old))
    }

    @Test func aLookRecordedBeforeTheBackgroundCheckStillCounts() async throws {
        try await project { root in
            var old = try ImageVerdictFixture.verdict(sha256: hash(sheet, root), subject: front)
            old.checks[ImageVerdictV1.Check.background.rawValue] = nil
            try record(old, root)
            let file = root.appendingPathComponent(ImageVerdictDocument.path)
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains("recommendation") && !text.contains("background"))
            try check(try bible(sheets: ["front": sheet]), root)
            old.checks[ImageVerdictV1.Check.background.rawValue] = .mismatch
            #expect(!old.matches)
        }
    }

    @Test func aGeneratedImageBoundFromTheMediaFolderNeedsItsLook() async throws {
        try await project { root in
            let generated = try await media("generated", generated: true, root), own = try await media("own", generated: false, root)
            let digest = try FileDigest.sha256(of: ProjectLocalFile.resolve(generated, dataRoot: root))
            try record(ImageVerdictFixture.verdict(sha256: hash(sheet, root), subject: front), root)
            try check(try bible(sheets: ["front": sheet], references: [own]), root)
            let bound = try bible(sheets: ["front": sheet], references: [generated, own])
            #expect(refusal(bound, root)?.contains(generated + " (media generated, character anna) has no recorded visual check") == true)
            try record(ImageVerdictFixture.verdict(sha256: digest, subject: front, mismatch: "The scar is on the right cheek."), root)
            let mismatch = try #require(refusal(bound, root))
            #expect(mismatch.contains(generated) && mismatch.contains("does not match: The scar is on the right cheek.") && !mismatch.contains(own))
        }
    }

    private func openPhase(_ phase: String, _ root: URL) throws {
        let order = try PhaseContractRuntime.order(workflow: .core(.current)), current = try #require(order.firstIndex(of: phase))
        let gates = order.enumerated().map { ($0.element, Gate(approved: $0.offset < current, state: $0.offset < current ? .approved : .pending)) }
        try YAMLArtifactStore(dataRoot: root).save(Gates(project: "fixture", gates: Dictionary(uniqueKeysWithValues: gates)),
            to: PipelineLayout.gatesFile)
    }

    /// Why an order that sends these images as references is refused.
    private func orderRefusal(_ paths: [String], _ root: URL) throws -> String? {
        let references = try paths.map { path in
            let url = try ProjectLocalFile.resolve(path, dataRoot: root)
            return GeneratedImageGate.OrderReference(name: path, url: url, sha256: try FileDigest.sha256(of: url))
        }
        do { try GeneratedImageGate.requireOrder(references, edit: nil, dataRoot: root); return nil }
        catch { return error.localizedDescription }
    }

    @Test func anOrderSendsAGeneratedReferenceOnlyWithAMatch() async throws {
        try await project { root in
            let generated = try await media("generated", generated: true, root), own = try await media("own", generated: false, root)
            let digest = try FileDigest.sha256(of: ProjectLocalFile.resolve(generated, dataRoot: root))
            // The image decides, not the phase.
            for phase in ["bible", "frames", "render"] {
                try openPhase(phase, root)
                #expect(try orderRefusal([own], root) == nil)
                let unseen = try #require(try orderRefusal([generated, own], root), "\(phase)")
                #expect(unseen.contains(generated + " (media generated) has no recorded visual check") && !unseen.contains(own))
            }
            try record(ImageVerdictFixture.verdict(sha256: digest, subject: front, mismatch: "The scar is on the right cheek."), root)
            for phase in ["bible", "frames"] {
                try openPhase(phase, root)
                #expect(try orderRefusal([generated], root)?.contains("does not match: The scar is on the right cheek.") == true, "\(phase)")
            }
            let supplied = root.appendingPathComponent("import/own.png")
            try FileManager.default.createDirectory(at: supplied.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: ProjectLocalFile.resolve(generated, dataRoot: root), to: supplied)
            #expect(try orderRefusal([generated], root) == nil)
            try FileManager.default.removeItem(at: supplied)
            let other = ImageVerdictV1.Subject(kind: .character, entityID: "berta", name: "Berta", view: "front")
            try record(ImageVerdictFixture.verdict(sha256: digest, subject: other), root)
            #expect(try orderRefusal([generated], root) == nil)
        }
    }

    @Test func aLookAtTheImageItselfClearsAnOrderButNoBibleReference() async throws {
        try await project { root in
            let generated = try await media("generated", generated: true, root)
            let digest = try FileDigest.sha256(of: ProjectLocalFile.resolve(generated, dataRoot: root))
            let itself = ImageVerdictV1.Subject(kind: .image, entityID: "generated", name: "Test card")
            try record(ImageVerdictFixture.verdict(media: "generated", sha256: digest, subject: itself, mismatch: "The card is blue."), root)
            #expect(try orderRefusal([generated], root)?.contains("does not match: The card is blue.") == true)
            try record(ImageVerdictFixture.verdict(media: "generated", sha256: digest, subject: itself), root)
            #expect(try orderRefusal([generated], root) == nil)
            #expect(refusal(try bible(references: [generated]), root)?.contains("has no recorded visual check") == true)
        }
    }

    @Test func aFrameAuditIsTheLookAtThatFrame() async throws {
        try await project { root in
            let frame = try await media("frame", generated: true, root), url = try ProjectLocalFile.resolve(frame, dataRoot: root)
            let digest = try FileDigest.sha256(of: url), path = "frames/s001-start.png"
            try FileManager.default.createDirectory(at: root.appendingPathComponent("frames"), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: root.appendingPathComponent(path))
            func audit(_ status: AuditStatus, of file: String? = nil) throws -> FrameAudit {
                try FrameAudit(shotId: "s001", renderPath: file ?? path, renderSha256: digest, generated: "2026-12-25", auditor: "test",
                    checks: ["identity": AuditCheck(status: status, observed: "One plain shape.")], overall: status)
            }
            #expect(try orderRefusal([frame], root)?.contains("has no recorded visual check") == true)
            try saveFrameAudit(audit(.clean), dataRoot: root)
            #expect(try orderRefusal([frame], root) == nil)
            let blocking = try audit(.blocking)
            try saveFrameAudit(blocking, dataRoot: root)
            #expect(try orderRefusal([frame], root)?.contains("(media frame) has a blocking finding in its frame audit") == true)
            try FrameAuditAcceptanceStoreV1.accept(audit: blocking, expectedSnapshot: FrameAuditAcceptanceStoreV1.snapshot(audit: blocking, dataRoot: root),
                reason: "Kept on purpose.", dataRoot: root)
            #expect(try orderRefusal([frame], root) == nil)
            // The same picture checked in its media file takes nothing from the accepted frame.
            try saveFrameAudit(audit(.blocking, of: frame), dataRoot: root)
            #expect(try orderRefusal([frame], root) == nil)
        }
    }

    @Test func aRejectedLookDropsOutOfTheDesignDraftsReferences() async throws {
        try await project { root in
            #expect(try GeneratedImageGate.designReferences(dataRoot: root).isEmpty)
            try YAMLArtifactStore(dataRoot: root).save(ProductionDesign(project: "fixture", generated: "2026-12-25", generator: "test",
                visualMedium: .liveActionRealistic, refs: [.init(path: sheet), .init(path: reference)]), to: PipelineLayout.productionDesignFile)
            #expect(try GeneratedImageGate.designReferences(dataRoot: root) == [sheet, reference])
            let dusk = ImageVerdictV1.Subject(kind: .look, entityID: "Dusk", name: "Dusk")
            try record(ImageVerdictFixture.verdict(sha256: hash(reference, root), subject: dusk, mismatch: "The light is wrong."), root)
            #expect(try GeneratedImageGate.designReferences(dataRoot: root) == [sheet])
        }
    }

    @Test func everyImageALocationAndTheLookBindIsAsked() async throws {
        try await project { root in
            let zone = try await media("zone", generated: true, root), anchor = try await media("anchor", generated: true, root)
            let own = try await media("own", generated: false, root)
            let harbor = try Location(id: "harbor", name: "Harbor", visualPrompt: "A quiet harbor.", referenceImages: [own],
                zones: [Zone(id: "pier", description: "The pier.", status: .safe, bibleAssets: [zone])])
            let bound = try Bible(project: "fixture", generated: "2026-12-25", generator: "test",
                look: LookGuide(lightingAnchor: anchor), locations: [harbor])
            let open = try #require(refusal(bound, root))
            #expect(open.contains(zone + " (media zone, location harbor)") && open.contains(anchor + " (media anchor, look)"))
            #expect(!open.contains(own))
        }
    }

    @Test func aGeneratedLookReferenceNeedsAMatchingLookAndAnUploadNone() async throws {
        try await project { root in
            let generated = try await media("look", generated: true, root), own = try await media("own", generated: false, root)
            let digest = try FileDigest.sha256(of: ProjectLocalFile.resolve(generated, dataRoot: root))
            func refusal(refs: [String], anchor: String = "") throws -> String? {
                let uses = (refs + [anchor]).filter { !$0.isEmpty }.map { GeneratedImageGate.Use(path: $0, kind: .look) }
                do { try GeneratedImageGate.require(uses, as: .look, dataRoot: root); return nil } catch { return error.localizedDescription }
            }
            #expect(try refusal(refs: [own]) == nil)
            #expect(try refusal(refs: [own], anchor: generated)?.contains(generated + " (media look, look) has no recorded visual check") == true)
            let dusk = ImageVerdictV1.Subject(kind: .look, entityID: "Dusk", name: "Dusk")
            try record(ImageVerdictFixture.verdict(sha256: digest, subject: front), root)
            #expect(try refusal(refs: [generated]) != nil)
            try record(ImageVerdictFixture.verdict(sha256: digest, subject: dusk), root)
            #expect(try refusal(refs: [generated]) == nil)
        }
    }

    @Test func aVerdictCountsOnlyForItsEntityAndView() async throws {
        try await project { root in
            for subject in [ImageVerdictV1.Subject(kind: .character, entityID: "anna", name: "Anna", view: "back"),
                            .init(kind: .character, entityID: "berta", name: "Berta", view: "front"),
                            .init(kind: .ensemble, entityID: "anna", name: "Anna", view: "front")] {
                try record(ImageVerdictFixture.verdict(sha256: hash(sheet, root), subject: subject), root)
            }
            #expect(refusal(try bible(sheets: ["front": sheet]), root)?.contains("has no recorded visual check") == true)
        }
    }

    @Test func aMismatchNamesTheDifferenceAndTheWayToKeepTheImage() async throws {
        try await project { root in
            try record(ImageVerdictFixture.verdict(sha256: hash(sheet, root), subject: front, mismatch: "The scar is on the right cheek."), root)
            let reason = try #require(refusal(try bible(sheets: ["front": sheet]), root))
            #expect(reason.contains("does not match: The scar is on the right cheek."))
            #expect(reason.contains("confirm it as their own reference in the Brief"))
        }
    }

    @Test func aFaultOfThePictureStandsWhateverViewItIsUsedAs() async throws {
        try await project { root in
            let image = try hash(reference, root)
            let back = ImageVerdictV1.Subject(kind: .character, entityID: "anna", name: "Anna", view: "back")
            try record(ImageVerdictFixture.verdict(sha256: image, subject: back, mismatch: "The scar is on the right cheek."), root)
            try record(ImageVerdictFixture.verdict(sha256: image, subject: front), root)
            #expect(refusal(try bible(references: [reference]), root)?.contains("does not match: The scar is on the right cheek.") == true)
        }
    }

    @Test func theNameInTheBibleDecidesWhichObligationApplies() async throws {
        try await project { root in
            try plan([.init(id: "look", kind: .characterIdentity, subject: "Anna", requirement: "A scar on her left cheek.", required: true)], root)
            let renamed = ImageVerdictV1.Subject(kind: .character, entityID: "anna_1", name: "Person", view: "front")
            try record(ImageVerdictFixture.verdict(sha256: hash(sheet, root), subject: renamed), root)
            let bound = try Bible(project: "fixture", generated: "2026-12-25", generator: "test", characters: [
                try Character(id: "anna_1", name: "Anna", visualPrompt: "A woman in a grey coat.", sheets: ["front": sheet])])
            #expect(refusal(bound, root)?.contains("was checked against an earlier request or obligation") == true)
        }
    }

    @Test func onlyAChangedOwnObligationNeedsANewLook() async throws {
        try await project { root in
            let bound = try bible(sheets: ["front": sheet])
            let lamp = ShotPlanningDraftV1.Obligation(id: "lamp", kind: .prop, subject: "Lamp", requirement: "A brass lamp.", required: true)
            try plan([scar, lamp], root)
            try record(ImageVerdictFixture.verdict(sha256: hash(sheet, root), subject: front, serving: (shotID: "s001", obligation: scar)), root)
            try check(bound, root)
            try plan([scar, .init(id: "lamp", kind: .prop, subject: "Lamp", requirement: "An iron lamp.", required: true)], root)
            try check(bound, root)
            try plan([.init(id: scar.id, kind: scar.kind, subject: scar.subject, requirement: "A scar on her right cheek.", required: true), lamp], root)
            #expect(refusal(bound, root)?.contains("was checked against an earlier request or obligation") == true)
        }
    }

    @Test func aChangedStateDescriptionNeedsANewLookAtThatEntityOnly() async throws {
        try await project { root in
            let bound = try Bible(project: "fixture", generated: "2026-12-25", generator: "test", props: [
                try Prop(id: "lamp", name: "Lamp", visualPrompt: "A brass lamp.", sheets: ["front": sheet]),
                try Prop(id: "cup", name: "Cup", visualPrompt: "A tin cup.", sheets: ["front": reference])])
            func write(lamp: String) throws {
                let states = [("lamp", lamp), ("cup", "Dented.")].map {
                    BibleEntityStateV1(stateID: $0.0, entityID: $0.0, description: $0.1, condition: "worn")
                }
                try PipelineBibleWriter.write(bound, variants: .init(project: "fixture", revision: 1, variants: []),
                    states: .init(project: "fixture", revision: 1, states: states), dataRoot: root)
            }
            let lamp = ImageVerdictV1.Subject(kind: .prop, entityID: "lamp", name: "Lamp", view: "front")
            try record(ImageVerdictFixture.verdict(sha256: hash(sheet, root), subject: lamp), root)
            try record(ImageVerdictFixture.verdict(sha256: hash(reference, root),
                subject: .init(kind: .prop, entityID: "cup", name: "Cup", view: "front")), root)
            try write(lamp: "Cracked.")
            try check(bound, root)
            try write(lamp: "Cracked, handle missing.")
            let open = try #require(refusal(bound, root))
            #expect(open.contains("prop lamp, view front) was checked against an earlier description of its state") && !open.contains("prop cup"))
            var again = try ImageVerdictFixture.verdict(sha256: hash(sheet, root), subject: lamp)
            again.descriptionSHA256 = try ImageVerdictDescriptions.saved(dataRoot: root).digest(ofImage: again.sha256, for: lamp)
            try record(again, root)
            try check(bound, root)
        }
    }

    @Test func aChangedRequestNeedsANewLook() async throws {
        try await project { root in
            let bound = try bible(sheets: ["front": sheet])
            let origin = ImageVerdictV1.Origin(packageID: "package", batchID: "batch", itemID: "item")
            try record(ImageVerdictFixture.verdict(sha256: hash(sheet, root), subject: front, origin: origin), root)
            try StoryEvidenceStore.save(StoryImageRequestV1(expected: "A plain shape."), id: "item", dataRoot: root)
            try check(bound, root)
            try StoryEvidenceStore.save(StoryImageRequestV1(expected: "A round shape."), id: "item", dataRoot: root)
            #expect(refusal(bound, root)?.contains("was checked against an earlier request or obligation") == true)
        }
    }

    @Test func aVerdictWithoutObligationEndsWhenOneNamesTheEntity() async throws {
        try await project { root in
            try plan([], root)
            try record(ImageVerdictFixture.verdict(sha256: hash(sheet, root), subject: front), root)
            try check(try bible(sheets: ["front": sheet]), root)
            try plan([scar], root)
            #expect(refusal(try bible(sheets: ["front": sheet]), root) != nil)
        }
    }

    @Test func replacedBytesNeedTheirOwnLook() async throws {
        try await project { root in
            let bound = try bible(references: [reference])
            try record(ImageVerdictFixture.verdict(sha256: hash(reference, root), subject: front), root)
            try check(bound, root)
            try Data("other bytes".utf8).write(to: root.appendingPathComponent(reference))
            #expect(refusal(bound, root)?.contains("changed after it was staged") == true)
            try stage([sheet, reference], root)
            #expect(refusal(bound, root)?.contains("has no recorded visual check") == true)
        }
    }

    @Test func theUsersOwnReferenceNeedsNoVerdict() async throws {
        try await project { root in
            let bound = try bible(references: [reference])
            for (folder, accepted) in [("import/filmflow/snapshot", false), ("import", true)] {
                let copy = root.appendingPathComponent(folder + "/own.png")
                try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: root.appendingPathComponent(reference), to: copy)
                #expect((refusal(bound, root) == nil) == accepted)
            }
        }
    }

    @Test func aSketchNeedsAMatchForItsOwnUnchangedMoment() async throws {
        try await project { root in
            let image = try hash(sheet, root)
            func sketch(_ moment: String, shot: String = "s001", mismatch: String? = nil) throws -> ImageVerdictV1 {
                try ImageVerdictFixture.verdict(sha256: image, subject: .init(kind: .sketch, entityID: moment, name: moment),
                    moment: (shotID: shot, intentSHA256: "intent"), mismatch: mismatch)
            }
            func refusal(_ verdicts: [ImageVerdictV1], intent: String = "intent") throws -> String? {
                var document = try ImageVerdictDocument.load(dataRoot: root)
                document.verdicts = verdicts
                let review = ImageVerdictReview(document: document, draft: nil, moments: ["m1": intent, "m2": intent], dataRoot: root)
                do { try review.requireSketch(sha256: image, mediaID: "media", shotID: "s001", momentID: "m1"); return nil }
                catch { return error.localizedDescription }
            }
            #expect(try refusal([sketch("m1")]) == nil)
            for other in [try sketch("m2"), try sketch("m1", shot: "s002")] {
                #expect(try refusal([other])?.contains("has no recorded visual check") == true)
            }
            #expect(try refusal([sketch("m1")], intent: "revised")?.contains("was checked against an earlier request or obligation") == true)
            #expect(try refusal([sketch("m1", mismatch: "The door is shut.")])?.contains("does not match: The door is shut.") == true)
        }
    }

    @Test func anAnsweredMismatchCannotBecomeAMatchForTheSameFacts() async throws {
        try await project { root in
            let image = try hash(sheet, root)
            try plan([scar], root)
            try record(ImageVerdictFixture.verdict(sha256: image, subject: front, serving: (shotID: "s001", obligation: scar), mismatch: "Wrong cheek."), root)
            let output = GeneratedImageQuestion.Output(image: .init(id: "fixture-media", home: root, root: root, path: sheet, title: "Anna", group: "Anna",
                sha256: image, object: .mediaAsset("fixture-media")), subject: nil, verdict: .mismatch(line: "Wrong cheek.", answered: false))
            try GeneratedImageQuestion(batchID: "batch", projectKey: "project", phase: "bible", outputs: [output]).recordAnswered(dataRoot: root)
            #expect(throws: ToolError.self) {
                try record(ImageVerdictFixture.verdict(sha256: image, subject: front, serving: (shotID: "s001", obligation: scar)), root)
            }
            var viewOnly = try ImageVerdictFixture.verdict(sha256: image, subject: front, serving: (shotID: "s001", obligation: scar), mismatch: "Seen from the side.")
            viewOnly.checks[ImageVerdictV1.Check.oneSidedDetails.rawValue] = .match
            viewOnly.checks[ImageVerdictV1.Check.view.rawValue] = .mismatch
            #expect(throws: ToolError.self) { try record(viewOnly, root) }
            let changed = ShotPlanningDraftV1.Obligation(id: scar.id, kind: scar.kind, subject: scar.subject, requirement: "Any cheek.", required: true)
            try record(ImageVerdictFixture.verdict(sha256: image, subject: front, serving: (shotID: "s001", obligation: changed)), root)
        }
    }
}
