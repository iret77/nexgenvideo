import CoreGraphics
import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

/// Skill 3.8.2 "Still sign-off": the further checks of a still, the complete inspection behind its audit,
/// and one full audit per exact image.
@MainActor
@Suite("Still sign-off")
struct FrameStillSignOffTests {
    // MARK: - Checks from the approved data

    private let shotID = "shot-00000000-0000-0000-0000-000000000002"

    private func shot() -> ExecutionShotV1 {
        .init(id: shotID, sourceMode: .generated, startState: .init(summary: "Ari holds the rope over the ladder"),
              endState: .init(summary: "Ari has let go of the rope"), primaryAction: "Ari lets go of the rope",
              camera: .init(movementID: "static"),
              blocking: [.init(entityID: "ari", relation: "on the ladder"), .init(entityID: "ari", relation: "above the deck"),
                         .init(entityID: "rope", relation: "over the ladder")],
              renderability: .green)
    }

    private func bible() throws -> Bible {
        let ari = try Character(id: "ari", name: "Ari", visualPrompt: "a rigger", attributes: ["left_hand": "two fingers taped"],
                                hardRecognitionTrait: "grey braid", sheets: ["front": "bible/ari-front.png"])
        return try Bible(project: "fixture", generated: "fixture", generator: "fixture", characters: [ari],
                         props: [Prop(id: "rope", name: "Rope", visualPrompt: "a hemp rope")])
    }

    private func scene(extras: [SceneExtrasV1], sides: [SceneFixedSideV1]) -> SceneContinuityV1 {
        .init(sceneID: "deck", groundPlan: "The mast stands at the centre of the deck.", timeAndLight: "Dusk, low sun from the west",
              shots: [.init(shotID: shotID, framingSize: .medium, cameraPosition: "At the rail", background: "The mast and the sea",
                            extras: extras, fixedSides: sides)])
    }

    private func correction(note: String) -> PipelineProductionFrameCandidates.Iteration {
        let source = CanonicalArtifactReferenceV1(id: "first", role: "host.frame-candidate", path: "frames/candidates/first.json", sha256: "a")
        let image = CanonicalArtifactReferenceV1(id: "first", role: "host.frame-candidate-image", path: "frames/first.png", sha256: "b")
        return .init(schema: "production-frame-iteration/v1", kind: .redo, project: "fixture", shotID: shotID, role: "start",
                     projectionSHA256: "c", sources: [.init(candidate: source, image: image, aspects: [.composition, .lighting])],
                     reason: .performance, note: note, recordedAt: "2026-12-21T00:00:00Z")
    }

    private func evidence(_ role: String = "start", scene: SceneContinuityV1? = nil, neighbours: [String] = [],
                          correction: PipelineProductionFrameCandidates.Iteration? = nil) throws -> [String: String] {
        FrameAuditExpectations.makeEvidence(shot: shot(), role: role, picture: "Ari left of the mast", bible: try bible(),
                                            scene: scene, neighbours: neighbours, correction: correction)
    }

    @Test("every further check states the approved data it is judged against")
    func concreteExpectations() throws {
        let expected = try evidence(
            scene: scene(extras: [.init(count: 2, place: "at the wheel", activity: "steering")],
                         sides: [.init(subjectID: "ari", detail: "Knife sheath", side: .left)]),
            neighbours: ["The shot before ends: Ari climbs the ladder"], correction: correction(note: "Both hands stay on the rope."))
        #expect(expected["whole_picture"]?.contains("Ari left of the mast; Behind the subject: The mast and the sea; Time and light: Dusk") == true)
        #expect(expected["physical_plausibility"]?.contains("(Ari, the planned background people)") == true)
        #expect(expected["physical_plausibility"]?.hasSuffix("Ari holds the rope over the ladder") == true)
        #expect(expected["identity_details"]?.contains("Ari: grey braid; left hand two fingers taped; sheets bible/ari-front.png.") == true)
        #expect(expected["background_figures"] == "Exactly these background people: 2, at the wheel, steering")
        #expect(expected["scene_neighbours"]?.hasSuffix("The shot before ends: Ari climbs the ladder") == true)
        #expect(expected["fixed_side.ari.knife-sheath"]?.hasPrefix("Knife sheath: on the left side of Ari's own body") == true)
        #expect(expected["preserved_from_source"] == "Unchanged from the source still: composition, lighting of frames/first.png")
        #expect(expected["requested_change"] == "The requested correction is visible (performance): Both hands stay on the rope.")
        #expect(expected.keys.allSatisfy { !$0.hasPrefix("style.") && !standardAuditCheckKeys.contains($0) })
        #expect(try evidence("end")["physical_plausibility"]?.hasSuffix("Ari has let go of the rope") == true)
    }

    @Test("a check without approved data behind it is left out, and a planned empty background is a check")
    func missingDataAddsNoCheck() throws {
        #expect(Set(try evidence().keys) == ["whole_picture", "physical_plausibility", "identity_details"])
        let empty = try evidence(scene: scene(extras: [], sides: []))
        #expect(empty["background_figures"] == "No background people.")
        #expect(!empty.keys.contains { $0.hasPrefix("fixed_side.") })
    }

    @Test("the whole picture is judged first and the requested change last")
    func reviewOrder() throws {
        let expected = try evidence(scene: scene(extras: [], sides: [.init(subjectID: "ari", detail: "sling", side: .right)]),
                                    correction: correction(note: ""))
        let order = FrameAuditExpectations.reviewOrder(standardAuditCheckKeys + expected.keys)
        #expect(Array(order.prefix(2)) == ["whole_picture", "physical_plausibility"])
        #expect(Array(order.suffix(2)) == ["preserved_from_source", "requested_change"])
        #expect(Set(order) == Set(standardAuditCheckKeys).union(expected.keys))
        #expect(order.count == Set(order).count)
        for key in expected.keys { #expect(FrameAuditExpectations.title(of: key) != nil, "\(key)") }
        #expect(FrameAuditExpectations.title(of: "framing") == nil)
    }

    // MARK: - Complete inspection

    @Test("tiles reach both edges, overlap, and stay within their limit")
    func tileLayout() {
        #expect(FrameInspectionCoverageV1.origins(1092) == [0])
        for length in [1093, 2048, 3840, 5504] {
            let origins = FrameInspectionCoverageV1.origins(length)
            #expect(origins.first == 0)
            #expect(origins.last == length - FrameInspectionCoverageV1.tileEdge)
            for (left, right) in zip(origins, origins.dropFirst()) {
                #expect(left + FrameInspectionCoverageV1.tileEdge - right >= FrameInspectionCoverageV1.tileOverlap)
            }
        }
        #expect(FrameInspectionCoverageV1.readableScale(width: 3840, height: 2160) == 1)
        #expect(FrameInspectionCoverageV1.readableScale(width: 5504, height: 3072) < 1)
    }

    @Test("a large still is covered at source resolution, a small one needs no tiles")
    func coverageOfRealImages() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("still-coverage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let large = directory.appendingPathComponent("large.png"), small = directory.appendingPathComponent("small.png")
        try png(width: 2048, height: 1152).write(to: large)
        try png(width: 640, height: 360).write(to: small)

        let inspected = try inspection(of: large)
        #expect(inspected.coverage.scale == 1)
        #expect(inspected.coverage.tiles.map { [$0.x, $0.y, $0.width, $0.height] }
            == [[0, 0, 1092, 1092], [956, 0, 1092, 1092], [0, 60, 1092, 1092], [956, 60, 1092, 1092]])
        #expect(inspected.tiles.count == 4)
        #expect(inspected.coverage.statement == "The whole picture, and 4 tiles that cover it at source resolution (2048 × 1152).")
        #expect(try inspection(of: small).coverage.statement == "The whole picture at source resolution (640 × 360).")
    }

    @Test("inspect_media adds the source-resolution tiles only for a generated still of a 3.8.2 project",
          arguments: [ProductionKnowledgeRevisionV1.v3_6_0, .v3_8_2])
    func inspectMediaTiles(revision: ProductionKnowledgeRevisionV1) async throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("still-inspect-\(UUID().uuidString)", isDirectory: true)
        let harness = ToolHarness()
        defer {
            harness.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: temporary)
        }
        let saved = try ProjectScaffold.initProject(home: temporary.appendingPathComponent("proj", isDirectory: true), name: "demo", mode: .beat)
        try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: saved, revision: revision)
        _ = try harness.openProject(dataRoot: saved)
        let url = temporary.appendingPathComponent("still.png")
        try png(width: 2048, height: 1152).write(to: url)
        let input = GenerationInput(prompt: "A rigger on a ladder", model: "fixture", duration: 0, aspectRatio: "16:9")
        harness.editor.mediaAssets.append(MediaAsset(id: "generated", url: url, type: .image, name: "Still", duration: 0, generationInput: input))
        harness.editor.mediaAssets.append(MediaAsset(id: "imported", url: url, type: .image, name: "Photo", duration: 0))

        let evidence = revision.appliesEvidenceDoctrine
        let generated = await harness.runRaw("inspect_media", args: ["mediaRef": "generated"])
        #expect(images(generated) == (evidence ? 5 : 1), "\(ToolHarness.textOf(generated))")
        let gridded = await harness.runRaw("inspect_media", args: ["mediaRef": "generated", "coordinateGrid": true])
        #expect(images(gridded) == 1)
        let imported = await harness.runRaw("inspect_media", args: ["mediaRef": "imported"])
        #expect(images(imported) == 1)
    }

    // MARK: - Audits

    private struct Project {
        let harness: ToolHarness
        let root: URL
        let temporary: URL
        let still: URL
    }

    private func project(_ revision: ProductionKnowledgeRevisionV1) throws -> Project {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("still-audit-\(UUID().uuidString)", isDirectory: true)
        let home = temporary.appendingPathComponent("proj", isDirectory: true)
        let root = try ProjectScaffold.initProject(home: home, name: "demo", mode: .beat)
        try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: root, revision: revision)
        let shot = try Shot(id: "s001", section: "verse", timeStart: 0.0, timeEnd: 4.0, durationS: 4.0,
                            type: .performance, description: "d", visualPrompt: "p", mood: "m")
        let song = try Song(title: "t", audioPath: "a.wav", analysisPath: "an.json", bpm: 120.0, durationS: 4.0)
        _ = try saveShotlist(Shotlist(schema_: shotlistSchemaVersion, mode: .section, project: "demo", song: song,
                                      generated: "2026-01-01", generator: "test", shots: [shot]), to: root)
        let media = home.appendingPathComponent("media", isDirectory: true)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        let still = media.appendingPathComponent("s001-start.png")
        try png(width: 640, height: 360).write(to: still)
        return Project(harness: ToolHarness(), root: root, temporary: temporary, still: still)
    }

    /// The receipt of an inspection of the current still; `covered` false stands for one behind a grid.
    private func receipt(_ project: Project, covered: Bool = true) throws -> String {
        let source = try FileDigest.sha256(of: project.still)
        let whole = try #require(ImageEncoder.encode(url: project.still)).data
        return try project.harness.executor.imageObservations.observe(
            project: FrameInventory.projectHome(of: project.root), sourceSHA256: source, image: whole, mediaID: "still",
            coverage: covered ? inspection(of: project.still).coverage : nil).id
    }

    private func audit(_ project: Project, receipt: String?) async -> ToolResult {
        var checks: [String: Any] = [:]
        for key in standardAuditCheckKeys { checks[key] = ["status": "clean", "observed": "Seen: " + key, "note": ""] }
        var args: [String: Any] = ["project_dir": project.root.path, "shot_id": "s001", "auditor": "fixture",
                                   "overall": "clean", "path": project.still.path, "checks": checks]
        if let receipt { args["observation_receipt"] = receipt }
        return await project.harness.runRaw("save_frame_audit", args: args)
    }

    @Test("a 3.8.2 still needs a complete inspection of exactly its image, also without a production style")
    func auditNeedsACompleteInspection() async throws {
        let project = try project(.v3_8_2)
        defer { try? FileManager.default.removeItem(at: project.temporary) }
        let withoutReceipt = await audit(project, receipt: nil)
        #expect(withoutReceipt.isError)
        let uncovered = try receipt(project, covered: false)
        let behindGrid = await audit(project, receipt: uncovered)
        #expect(behindGrid.isError)

        let first = try receipt(project)
        let saved = await audit(project, receipt: first)
        #expect(!saved.isError, "\(ToolHarness.textOf(saved))")
        let stored = try #require(try loadFrameAudit(dataRoot: project.root, shotId: "s001"))
        #expect(stored.checks["inspection_coverage"]?.observed == "The whole picture at source resolution (640 × 360).")
        try FrameAuditExpectations.requireCurrent(stored, dataRoot: project.root)

        // A corrected still is a new file: neither the old receipt nor the old inspection carries over.
        try png(width: 640, height: 360, shade: 0.8).write(to: project.still)
        let carriedOver = await audit(project, receipt: first)
        #expect(carriedOver.isError)
        let second = try receipt(project)
        let renewed = await audit(project, receipt: second)
        #expect(!renewed.isError, "\(ToolHarness.textOf(renewed))")

        let coverage = project.root.appendingPathComponent(FrameInspectionCoverageV1.path(receiptID: first))
        #expect(FileManager.default.fileExists(atPath: coverage.path))
        try FileManager.default.removeItem(at: coverage)
        #expect(throws: (any Error).self) { try FrameAuditExpectations.requireCurrent(stored, dataRoot: project.root) }
    }

    @Test("a 3.6.0 still is audited as before: no receipt, no further record")
    func earlierProjectsKeepTheirAudit() async throws {
        let project = try project(.v3_6_0)
        defer { try? FileManager.default.removeItem(at: project.temporary) }
        let saved = await audit(project, receipt: nil)
        #expect(!saved.isError, "\(ToolHarness.textOf(saved))")
        let stored = try #require(try loadFrameAudit(dataRoot: project.root, shotId: "s001"))
        #expect(Set(stored.checks.keys) == Set(standardAuditCheckKeys))
        try FrameAuditExpectations.requireCurrent(stored, dataRoot: project.root)
        #expect(!FileManager.default.fileExists(atPath: project.root.appendingPathComponent("frames/observations").path))
        #expect(!FileManager.default.fileExists(atPath: project.root.appendingPathComponent("frames/audits").path))
    }

    // MARK: - Candidates

    private func candidate(_ shotID: String = "s001", role: String = "start", path: String,
                           sha256: String) -> PipelineProductionFrameCandidates.Candidate {
        let reference = CanonicalArtifactReferenceV1(id: "fixture", role: "fixture", path: "fixture.json", sha256: sha256)
        let generation = GenerationOutputReceipt(schema: "generation-output-receipt/v1", projectKey: "fixture", assetID: path,
            modality: "image", output: .init(id: path, role: "fixture", path: path, sha256: sha256), package: reference,
            input: GenerationInput(prompt: "A rigger on a ladder", model: "fixture", duration: 0, aspectRatio: "16:9"),
            activity: .init(id: "fixture", model: "fixture", costCredits: nil, createdAt: nil), spendEvents: [])
        let receipt = PipelineProductionFramesWriter.Receipt(schema: "production-frame-receipt/v1", shotID: shotID, role: role,
            projection: reference, compilation: reference, generation: generation, inputs: [], frame: FrameEntry(role: role, path: path))
        let usage = FrameReferenceUsageV1(shotID: shotID, role: role, outputPath: path, outputSHA256: sha256, modelID: "fixture",
            generationPackageID: "fixture", plan: FrameReferencePlanV1(shotID: shotID, maxReferenceImages: 0, bindings: []))
        return PipelineProductionFrameCandidates.Candidate(receipt: receipt, usage: usage)
    }

    private func record(_ candidate: PipelineProductionFrameCandidates.Candidate, _ status: AuditStatus,
                        attempt: Int = 0) throws -> FrameAudit {
        try FrameAudit(shotId: candidate.receipt.shotID, role: candidate.receipt.role, renderPath: candidate.receipt.frame.path,
                       renderSha256: candidate.usage.outputSHA256, generated: "2026-12-21", auditor: "fixture",
                       checks: ["framing": AuditCheck(status: status, observed: "Seen")], overall: status, autoRerenderAttempt: attempt)
    }

    private func hash(_ digit: Int) -> String { String(repeating: String(digit), count: 64) }

    @Test("blocking candidates spend the two automatic corrections, although the first one stays selected")
    func correctionLimitCountsTheHistory() throws {
        let project = try project(.v3_8_2)
        defer { try? FileManager.default.removeItem(at: project.temporary) }
        let history = (0..<4).map { candidate(path: "frames/s001-start-\($0).png", sha256: hash($0)) }
        try saveFrameAudit(record(history[0], .blocking), dataRoot: project.root)
        var verdicts: [AuditVerdict] = []
        for still in history {
            let attempt = try PipelineFrameCandidateAudit.correctionAttempts(before: still, in: history, dataRoot: project.root)
            let audit = try record(still, .blocking, attempt: attempt)
            verdicts.append(audit.verdict)
            try PipelineFrameCandidateAudit.save(audit, for: still, dataRoot: project.root)
        }
        #expect(verdicts == [.rerender, .rerender, .userDecides, .userDecides])
        // Auditing an earlier candidate again spends nothing.
        #expect(try PipelineFrameCandidateAudit.correctionAttempts(before: history[1], in: history, dataRoot: project.root) == 1)
    }

    @Test("usable, unchecked and identical earlier images are no spent correction")
    func onlyRejectedDifferentImagesCount() throws {
        let project = try project(.v3_8_2)
        defer { try? FileManager.default.removeItem(at: project.temporary) }
        let rejected = candidate(path: "frames/a.png", sha256: hash(1)), usable = candidate(path: "frames/b.png", sha256: hash(2))
        let unchecked = candidate(path: "frames/c.png", sha256: hash(3)), same = candidate(path: "frames/d.png", sha256: hash(4))
        let current = candidate(path: "frames/e.png", sha256: hash(4))
        for (still, status) in [(rejected, AuditStatus.blocking), (usable, AuditStatus.minor), (same, AuditStatus.blocking)] {
            try PipelineFrameCandidateAudit.save(record(still, status), for: still, dataRoot: project.root)
        }
        let history = [rejected, usable, unchecked, same, current]
        #expect(try PipelineFrameCandidateAudit.correctionAttempts(before: current, in: history, dataRoot: project.root) == 1)
        #expect(try PipelineFrameCandidateAudit.correctionAttempts(before: rejected, in: history, dataRoot: project.root) == 0)
    }

    @Test("identical bytes in another shot, role or candidate have no audit until they get their own")
    func candidateAuditsAreNeverShared() throws {
        let project = try project(.v3_8_2)
        defer { try? FileManager.default.removeItem(at: project.temporary) }
        let first = candidate(path: "frames/a.png", sha256: hash(1))
        let twins = [candidate(path: "frames/b.png", sha256: hash(1)), candidate(role: "end", path: "frames/c.png", sha256: hash(1)),
                     candidate("s002", path: "frames/d.png", sha256: hash(1))]
        let audit = try record(first, .clean)
        try PipelineFrameCandidateAudit.save(audit, for: first, dataRoot: project.root)
        for twin in twins {
            #expect(try !PipelineFrameCandidateAudit.isRecorded(twin, dataRoot: project.root))
            #expect(try PipelineFrameCandidateAudit.load(twin, dataRoot: project.root) == nil)
            try PipelineFrameCandidateAudit.save(record(twin, .minor), for: twin, dataRoot: project.root)
        }
        #expect(try PipelineFrameCandidateAudit.isRecorded(first, dataRoot: project.root))
        #expect(try PipelineFrameCandidateAudit.load(first, dataRoot: project.root) == audit)

        // Neither another frame nor a corrected image takes the audit over.
        for other in [twins[1], twins[2], candidate(path: "frames/a.png", sha256: hash(2))] {
            #expect(throws: GateBlocked.self) { try PipelineFrameCandidateAudit.save(audit, for: other, dataRoot: project.root) }
        }
    }

    @Test("choosing a candidate publishes the audit stored at that moment and needs one")
    func selectionPublishesTheStoredAudit() async throws {
        let project = try project(.v3_8_2)
        defer { try? FileManager.default.removeItem(at: project.temporary) }
        let observation = try receipt(project)
        let saved = await audit(project, receipt: observation)
        #expect(!saved.isError, "\(ToolHarness.textOf(saved))")
        var stored = try #require(try loadFrameAudit(dataRoot: project.root, shotId: "s001"))
        let chosen = candidate(path: "media/s001-start.png", sha256: stored.renderSha256)
        #expect(throws: GateBlocked.self) { try PipelineFrameCandidateAudit.selected(chosen, dataRoot: project.root) }

        try PipelineFrameCandidateAudit.save(stored, for: chosen, dataRoot: project.root)
        _ = try PipelineFrameCandidateAudit.selected(chosen, dataRoot: project.root)
        stored.auditor = "second reviewer"
        try PipelineFrameCandidateAudit.save(stored, for: chosen, dataRoot: project.root)
        let published = try PipelineFrameCandidateAudit.selected(chosen, dataRoot: project.root)
        #expect(published.path == "frames/s001-start.audit.yaml")
        #expect(try YAMLCoding.decode(FrameAudit.self, from: String(decoding: published.bytes, as: UTF8.self)) == stored)
    }

    // MARK: - Fixtures

    private func inspection(of url: URL) throws -> (coverage: FrameInspectionCoverageV1, tiles: [ImageEncoder.Output]) {
        let whole = try #require(ImageEncoder.encode(url: url)).data
        let source = try FileDigest.sha256(of: url)
        return try #require(FrameInspectionCoverageV1.inspect(url: url, sourceSHA256: source, whole: whole))
    }

    private func images(_ result: ToolResult) -> Int {
        result.content.filter { if case .image = $0 { return true } else { return false } }.count
    }

    private func png(width: Int, height: Int, shade: CGFloat = 0.3) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: shade, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        return try #require(ImageEncoder.encodePNG(image))
    }
}
