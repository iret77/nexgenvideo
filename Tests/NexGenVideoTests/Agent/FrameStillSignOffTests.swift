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
        try ProductionPlanningAcceptanceFixture.pin(revision, dataRoot: saved)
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

    /// A clean observation for every key that `get_frame_audit` states for the recorded still.
    private func everyCheck(_ fixture: ProductionFramesFixture, shotID: String, path: String) async throws -> [String: [String: String]] {
        let read = try await fixture.object("get_frame_audit", ["shot_id": shotID, "role": "start", "path": path])
        let expected = try #require(read["current_expected"] as? [String: String])
        #expect(Set(standardAuditCheckKeys).isSubset(of: expected.keys))
        return expected.mapValues { _ in ["status": "clean", "observed": "Two flat colour fields fill the picture.", "note": ""] }
    }

    private func candidate(_ fixture: ProductionFramesFixture, shotID: String) async throws -> PipelineProductionFrameCandidates.Item {
        let boundaries = try await PipelineProductionFrameCandidates.capture(home: fixture.home)
        let boundary = try #require(boundaries.first { $0.shotID == shotID && $0.role == "start" })
        return try #require(boundary.items.last)
    }

    @Test("a 3.8.2 still is audited once recorded, with every check and a complete inspection behind it")
    func auditNeedsACompleteInspection() async throws {
        let fixture = try await ProductionFramesFixture.make(knowledge: .v3_8_2)
        defer { fixture.context.document.close() }
        let image = try await fixture.generateNextImage(width: 320), root = fixture.root
        let unrecorded = try await fixture.audit(shotID: image.shotID, image: image.asset)
        #expect(unrecorded.isError)
        #expect(ToolHarness.textOf(unrecorded).contains("record_render"), "\(ToolHarness.textOf(unrecorded))")

        let recorded = try await fixture.object("record_render", ["phase": "frames", "shot_id": image.shotID, "output": image.asset.id])
        let output = try #require(recorded["output"] as? String)
        let waiting = try await candidate(fixture, shotID: image.shotID)
        #expect(waiting.awaitsAudit)
        #expect(throws: GateBlocked.self) { try PipelineFrameCandidateAudit.requireComplete(waiting.candidate, dataRoot: root) }

        let checks = try await everyCheck(fixture, shotID: image.shotID, path: output)
        let partial = try await fixture.audit(shotID: image.shotID, image: image.asset, path: output)
        #expect(partial.isError)
        #expect(ToolHarness.textOf(partial).contains("missing required keys: whole_picture"), "\(ToolHarness.textOf(partial))")
        let unjudged = try await fixture.audit(shotID: image.shotID, image: image.asset, path: output) {
            $0 = checks
            $0["whole_picture"] = ["status": "n/a", "observed": "", "note": "Not looked at."]
        }
        #expect(unjudged.isError)
        let saved = try await fixture.audit(shotID: image.shotID, image: image.asset, path: output) { $0 = checks }
        #expect(!saved.isError, "\(ToolHarness.textOf(saved))")

        let audited = try await candidate(fixture, shotID: image.shotID)
        #expect(!audited.awaitsAudit)
        try PipelineFrameCandidateAudit.requireComplete(audited.candidate, dataRoot: root)
        let stored = try #require(try PipelineFrameCandidateAudit.load(audited.candidate, dataRoot: root))
        #expect(stored.checks["inspection_coverage"]?.observed == "The whole picture at source resolution (320 × 180).")
        try FrameAuditExpectations.requireCurrent(stored, dataRoot: root)

        let receiptID = try #require(stored.checks[FrameObservationStoreV1.auditKey]?.observed)
        let coverage = root.appendingPathComponent(FrameInspectionCoverageV1.path(receiptID: receiptID))
        #expect(FileManager.default.fileExists(atPath: coverage.path))
        // Every inspection file belongs to the Frames lineage; an audit from before that keeps the lineage it was approved with.
        let inspection = [".json", ".image", ".coverage.json"].map { "frames/observations/" + receiptID + $0 }
        let evidence = try FrameAuditFile.evidence.path(of: stored, dataRoot: root)
        let bound = try ProductionPlanningLineageV2.artifactPaths(phase: "frames", dataRoot: root)
        #expect(Set(inspection + [evidence]).isSubset(of: Set(bound)))
        let names = try Data(contentsOf: root.appendingPathComponent(evidence))
        try FileManager.default.removeItem(at: root.appendingPathComponent(evidence))
        #expect(try Set(ProductionPlanningLineageV2.artifactPaths(phase: "frames", dataRoot: root)) == Set(bound).subtracting(inspection + [evidence]))
        try names.write(to: root.appendingPathComponent(evidence))
        try FileManager.default.removeItem(at: coverage)
        #expect(try !ProductionPlanningLineageV2.artifactPaths(phase: "frames", dataRoot: root).contains(inspection[2]))
        #expect(throws: (any Error).self) { try FrameAuditExpectations.requireCurrent(stored, dataRoot: root) }
        #expect(throws: GateBlocked.self) { try PipelineFrameCandidateAudit.requireComplete(audited.candidate, dataRoot: root) }
    }

    @Test("a 3.8.2 audit refuses an inspection behind a coordinate grid")
    func gridIsNoCompleteInspection() async throws {
        let fixture = try await ProductionFramesFixture.make(knowledge: .v3_8_2)
        defer { fixture.context.document.close() }
        let image = try await fixture.generateNextImage(width: 320)
        let recorded = try await fixture.object("record_render", ["phase": "frames", "shot_id": image.shotID, "output": image.asset.id])
        let output = try #require(recorded["output"] as? String)
        let checks = try await everyCheck(fixture, shotID: image.shotID, path: output)
        let gridded = try await fixture.object("inspect_media", ["mediaRef": image.asset.id, "coordinateGrid": true])
        var args: [String: Any] = ["shot_id": image.shotID, "role": "start", "auditor": "fixture observer", "overall": "clean",
            "checks": checks, "path": output]
        args["observation_receipt"] = gridded["observationReceipt"] ?? "none"
        let refused = await fixture.call("save_frame_audit", args)
        #expect(refused.isError)
        #expect(try await candidate(fixture, shotID: image.shotID).awaitsAudit)
    }

    @Test("a 3.6.0 still is audited as before: unrecorded, without the further checks")
    func earlierProjectsKeepTheirAudit() async throws {
        let fixture = try await ProductionFramesFixture.make(knowledge: .v3_6_0)
        defer { fixture.context.document.close() }
        let image = try await fixture.generateNextImage(width: 320), root = fixture.root
        let saved = try await fixture.audit(shotID: image.shotID, image: image.asset)
        #expect(!saved.isError, "\(ToolHarness.textOf(saved))")
        let path = FrameInventory.relativePath(of: image.asset.url, to: fixture.home)
        let read = try await fixture.object("get_frame_audit", ["shot_id": image.shotID, "path": path])
        let checks = try #require(read["checks"] as? [String: Any])
        #expect(Set(checks.keys) == Set(standardAuditCheckKeys + [FrameObservationStoreV1.auditKey]))
        #expect(read["check_order"] == nil)
        let observations = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("frames/observations").path)
        #expect(!observations.contains { $0.hasSuffix(".coverage.json") })
        _ = try await fixture.object("record_render", ["phase": "frames", "shot_id": image.shotID, "output": image.asset.id])
        #expect(try await !candidate(fixture, shotID: image.shotID).awaitsAudit)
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

    private func png(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        return try #require(ImageEncoder.encodePNG(image))
    }
}
