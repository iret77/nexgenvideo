import Foundation
import Testing
@testable import NexGenVideo
import NexGenEngine
import MusicvideoPlugin

/// `save_frame_audit` / `get_frame_audit` driven through ToolExecutor against a temp scaffolded
/// project. Asserts the strict schema (all standard keys, enum statuses, overall/worst consistency),
/// that machine-owned fields (render_sha256, expected, auto_rerender_attempt) are executor-set and
/// adversarial agent values are ignored, and the routing verdict.
@MainActor
@Suite("Frame audit tools")
struct FrameAuditToolTests {

    private func scaffold() throws -> (ToolHarness, URL, URL) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("frameaudit-tools-\(UUID().uuidString)", isDirectory: true)
        let home = tmp.appendingPathComponent("proj", isDirectory: true)
        let dataRoot = try ProjectScaffold.initProject(home: home, name: "demo", mode: .beat)
        return (ToolHarness(), dataRoot, tmp)
    }

    private func minimalShotlist() throws -> Shotlist {
        let shot = try Shot(
            id: "s001", section: "verse", timeStart: 0.0, timeEnd: 4.0, durationS: 4.0,
            type: .performance, description: "d", visualPrompt: "p", mood: "m")
        let song = try Song(title: "t", audioPath: "a.wav", analysisPath: "an.json", bpm: 120.0, durationS: 4.0)
        return try Shotlist(
            schema_: shotlistSchemaVersion, mode: .section, project: "demo", song: song,
            generated: "2026-01-01", generator: "test", shots: [shot])
    }

    /// All 10 standard keys, defaulting to clean; `overrides` swaps individual statuses. `extra`
    /// injects additional per-check fields (e.g. an adversarial `expected`) into the given key.
    private func checks(_ overrides: [String: String] = [:], extra: [String: [String: Any]] = [:]) -> [String: Any] {
        var out: [String: Any] = [:]
        for k in standardAuditCheckKeys {
            var c: [String: Any] = ["status": overrides[k] ?? "clean", "observed": "Fixture observation for " + k, "note": ""]
            for (ek, ev) in extra[k] ?? [:] { c[ek] = ev }
            out[k] = c
        }
        return out
    }

    /// Write `bytes` to a frame image under the project home and return its absolute path.
    private func writeFrame(_ bytes: String, dataRoot: URL, name: String = "s001-start.png") throws -> String {
        let home = FrameInventory.projectHome(of: dataRoot)
        let dir = home.appendingPathComponent("media", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try Data(bytes.utf8).write(to: url)
        return url.path
    }

    /// The receipt inspect_media issues for the bytes now at `path`.
    private func inspected(_ path: String, _ h: ToolHarness, _ dataRoot: URL) throws -> String {
        let url = URL(fileURLWithPath: path)
        return try h.executor.imageObservations.observe(project: FrameInventory.projectHome(of: dataRoot),
            sourceSHA256: FileDigest.sha256(of: url), image: Data(contentsOf: url), mediaID: "frame").id
    }

    @Test("an audit needs the observation of exactly the current image, also without a style")
    func auditNeedsCurrentObservation() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(try minimalShotlist(), to: dataRoot)
        let path = try writeFrame("frameA", dataRoot: dataRoot)
        var args: [String: Any] = ["project_dir": dataRoot.path, "shot_id": "s001", "auditor": "x",
            "overall": "clean", "path": path, "checks": checks()]
        #expect(await h.runRaw("save_frame_audit", args: args).isError)
        args["observation_receipt"] = try inspected(path, h, dataRoot)
        _ = try writeFrame("frameB", dataRoot: dataRoot)
        #expect(await h.runRaw("save_frame_audit", args: args).isError)
        #expect(try loadFrameAudit(dataRoot: dataRoot, shotId: "s001") == nil)
        args["observation_receipt"] = try inspected(path, h, dataRoot)
        let saved = try await h.runOK("save_frame_audit", args: args) as? [String: Any]
        #expect(saved?["verdict"] as? String == "APPROVE")
    }

    @Test("clean audit → APPROVE, with machine-set sha + spec-derived expected")
    func cleanApprove() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(try minimalShotlist(), to: dataRoot)
        let path = try writeFrame("frameA", dataRoot: dataRoot)

        let res = try await h.runOK("save_frame_audit", args: [
            "project_dir": dataRoot.path, "shot_id": "s001", "auditor": "orchestrator-claude",
            "overall": "clean", "path": path, "observation_receipt": try inspected(path, h, dataRoot), "checks": checks(),
        ]) as? [String: Any]
        #expect(res?["verdict"] as? String == "APPROVE")
        #expect(res?["has_blocking"] as? Bool == false)
        #expect((res?["render_sha256"] as? String)?.isEmpty == false)
        #expect(res?["auto_rerender_attempt"] as? Int == 0)
        // character_count expected comes from the shot spec (0 refs), not the model.
        let ck = try #require(res?["checks"] as? [String: Any])
        let cc = try #require(ck["character_count"] as? [String: Any])
        #expect(cc["expected"] as? String == "0")
    }

    @Test("adversarial expected inside a check is overridden by the shot spec")
    func expectedIsMachineOwned() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(try minimalShotlist(), to: dataRoot)
        let path = try writeFrame("frameA", dataRoot: dataRoot)

        let res = try await h.runOK("save_frame_audit", args: [
            "project_dir": dataRoot.path, "shot_id": "s001", "auditor": "x", "overall": "clean",
            "path": path, "observation_receipt": try inspected(path, h, dataRoot), "checks": checks(extra: ["character_count": ["expected": "999 LIE"]]),
        ]) as? [String: Any]
        let ck = try #require(res?["checks"] as? [String: Any])
        let cc = try #require(ck["character_count"] as? [String: Any])
        #expect(cc["expected"] as? String == "0")
    }

    @Test("blocking check with a non-blocking overall is rejected (fix-and-recall)")
    func inconsistentOverallRejected() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(try minimalShotlist(), to: dataRoot)
        let path = try writeFrame("frameA", dataRoot: dataRoot)

        let raw = await h.runRaw("save_frame_audit", args: [
            "project_dir": dataRoot.path, "shot_id": "s001", "auditor": "x", "overall": "clean",
            "path": path, "observation_receipt": try inspected(path, h, dataRoot), "checks": checks(["framing": "blocking"]),
        ])
        #expect(raw.isError)
        #expect(ToolHarness.textOf(raw).contains("blocking"))
    }

    @Test("a missing standard check key is rejected")
    func missingKeyRejected() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(try minimalShotlist(), to: dataRoot)
        let path = try writeFrame("frameA", dataRoot: dataRoot)
        var partial = checks()
        partial.removeValue(forKey: "gaze")

        let raw = await h.runRaw("save_frame_audit", args: [
            "project_dir": dataRoot.path, "shot_id": "s001", "auditor": "x", "overall": "clean",
            "path": path, "observation_receipt": try inspected(path, h, dataRoot), "checks": partial,
        ])
        #expect(raw.isError)
        #expect(ToolHarness.textOf(raw).contains("gaze"))
    }

    @Test("the attempt counter follows the repeats that were started, whether or not each was audited")
    func rerenderAttemptCounter() async throws {
        let (h, scaffolded, cleanup) = try scaffold()
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(try minimalShotlist(), to: scaffolded)
        let dataRoot = try h.openProject(dataRoot: scaffolded)
        func generate(_ id: String, minute: Double) throws -> String {
            let path = try writeFrame(id, dataRoot: dataRoot, name: id + ".png")
            var input = GenerationInput(prompt: "A marker.", model: "fixture-image", duration: 0, aspectRatio: "16:9")
            input.promptShotId = "s001"; input.promptShotFingerprint = "plan"; input.createdAt = Date(timeIntervalSince1970: minute * 60)
            h.editor.mediaAssets.append(MediaAsset(id: id, url: URL(fileURLWithPath: path), type: .image, name: id, generationInput: input))
            return path
        }
        func audit(_ path: String) async throws -> [String: Any]? {
            try await h.runOK("save_frame_audit", args: ["project_dir": dataRoot.path, "shot_id": "s001", "auditor": "x", "overall": "blocking",
                "path": path, "observation_receipt": try inspected(path, h, dataRoot), "checks": checks(["framing": "blocking"])]) as? [String: Any]
        }
        let first = try await audit(generate("first", minute: 1))
        #expect(first?["verdict"] as? String == "RERENDER")
        #expect(first?["auto_rerender_attempt"] as? Int == 0)
        #expect(first?["attempts_left"] as? Int == 2)

        _ = try generate("second", minute: 2)
        let third = try await audit(generate("third", minute: 3))
        #expect(third?["auto_rerender_attempt"] as? Int == 2)
        #expect(third?["verdict"] as? String == "USER_DECIDES")

        // get_frame_audit reflects the stored verdict.
        let got = try await h.runOK("get_frame_audit", args: ["project_dir": dataRoot.path, "shot_id": "s001"]) as? [String: Any]
        #expect(got?["exists"] as? Bool == true)
        #expect(got?["auto_rerender_attempt"] as? Int == 2)
        #expect(got?["overall"] as? String == "blocking")
    }

    @Test("get_frame_audit reports exists:false when nothing was saved")
    func getAbsent() async throws {
        let (h, dataRoot, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let got = try await h.runOK("get_frame_audit", args: [
            "project_dir": dataRoot.path, "shot_id": "s001",
        ]) as? [String: Any]
        #expect(got?["exists"] as? Bool == false)
    }

    @Test("end-frame expectations use the planned exit state and camera endpoint")
    func endStateIsNotStartPose() throws {
        let shot = try #require(minimalShotlist().shots.first)
        let execution = ExecutionShotV1(id: shot.id, sourceMode: .generated,
            startState: ExecutionStateV1(summary: "mouse seated at table", spatialState: "table zone"),
            endState: ExecutionStateV1(summary: "mouse exits through door", spatialState: "door zone"),
            primaryAction: "walk to door",
            camera: ExecutionCameraPlanV1(movementID: "dolly", placement: "table close-up", endpoint: "door wide shot"),
            renderability: .green)
        let end = try FrameAuditExpectations.make(shot: shot, role: "end", execution: execution, brief: nil, bible: nil,
            boundary: FrameBoundaryInput(characterCount: 0, characterPositions: "", gaze: "", visibleZones: ["door zone"],
                framing: "wide", cameraAngle: "eye-level", cameraHeight: "standing"))
        #expect(end["anchor_at_t0"]?.contains("mouse exits through door") == true)
        #expect(end["character_position"]?.contains("mouse seated") == false)
        #expect(end["character_count"] == "0")
        #expect(end["framing"] == "wide")
        #expect(end["camera_angle"] == "eye-level")
        #expect(end["camera_height"] == "standing")
        #expect(end["visible_zones"] == "door zone")
        let start = try FrameAuditExpectations.make(shot: shot, role: "start", execution: execution, brief: nil, bible: nil)
        #expect(start["anchor_at_t0"]?.contains("mouse seated at table") == true)
        #expect(start["anchor_at_t0"]?.contains("exits") == false)
    }

    @Test("end audit cannot invent an end state from a legacy shot")
    func endRequiresPlan() async throws {
        let (h, root, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(try minimalShotlist(), to: root)
        let path = try writeFrame("end", dataRoot: root, name: "s001-end.png")
        let result = await h.runRaw("save_frame_audit", args: [
            "project_dir": root.path, "shot_id": "s001", "role": "end", "auditor": "fixture",
            "overall": "clean", "path": path, "observation_receipt": try inspected(path, h, root), "checks": checks(),
        ])
        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("declared end state"))
    }

    @Test("an unknown shot cannot supply its own audit expectations")
    func unknownShotRejected() async throws {
        let (h, root, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        let path = try writeFrame("frame", dataRoot: root)
        let result = await h.runRaw("save_frame_audit", args: [
            "project_dir": root.path, "shot_id": "invented", "auditor": "fixture",
            "overall": "clean", "path": path, "observation_receipt": try inspected(path, h, root), "checks": checks(),
        ])
        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("No canonical shot"))
    }

    @Test("empty observations and unexplained n/a are not inspection evidence")
    func emptyObservationsRejected() async throws {
        let (h, root, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(try minimalShotlist(), to: root)
        let path = try writeFrame("frame", dataRoot: root)
        for status in ["clean", "n/a"] {
            let result = await h.runRaw("save_frame_audit", args: [
                "project_dir": root.path, "shot_id": "s001", "auditor": "fixture", "overall": "clean", "path": path,
                "observation_receipt": try inspected(path, h, root), "checks": checks(["framing": status], extra: ["framing": ["observed": "  ", "note": ""]]),
            ])
            #expect(result.isError)
        }
    }
    @Test("saved audits remain readable when the execution plan is corrupt")
    func historicalAuditSurvivesPlanFailure() async throws {
        let (h, root, cleanup) = try scaffold()
        defer { try? FileManager.default.removeItem(at: cleanup) }
        _ = try saveShotlist(try minimalShotlist(), to: root)
        let path = try writeFrame("frame", dataRoot: root)
        _ = try await h.runOK("save_frame_audit", args: ["project_dir": root.path, "shot_id": "s001",
            "auditor": "fixture", "overall": "clean", "path": path, "observation_receipt": try inspected(path, h, root), "checks": checks()])
        let plan = PipelineLayout.url(PipelineLayout.executionPlanFile, in: root)
        try FileManager.default.createDirectory(at: plan.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("corrupt plan".utf8).write(to: plan)
        let result = try #require(try await h.runOK("get_frame_audit", args: ["project_dir": root.path, "shot_id": "s001"]) as? [String: Any])
        #expect(result["exists"] as? Bool == true)
        #expect(result["current_expected_available"] as? Bool == false)
        #expect(result["expected_unavailable"] as? String != nil)
        #expect(result["checks"] != nil)
    }

    @Test("static end cameras retain separate constraints and missing boundaries fail closed")
    func staticEndCamera() throws {
        var shot = try #require(minimalShotlist().shots.first)
        shot.framing = .wide
        shot.cameraSetup = .init(height: .high, angle: .frontal)
        let execution = ExecutionShotV1(id: shot.id, sourceMode: .generated,
            startState: .init(summary: "subject seated"), endState: .init(summary: "subject standing"),
            primaryAction: "stand", camera: .init(movementID: "static", placement: "fixed"), renderability: .green)
        #expect(throws: (any Error).self) {
            try FrameAuditExpectations.make(shot: shot, role: "end", execution: execution, brief: nil, bible: nil)
        }
        let start = try FrameAuditExpectations.make(shot: shot, role: "start", execution: execution, brief: nil, bible: nil)
        let end = try FrameAuditExpectations.make(shot: shot, role: "end", execution: execution, brief: nil, bible: nil,
            boundary: .init(characterCount: 1, characterPositions: "subject standing", gaze: "toward door", visibleZones: ["room"],
                framing: nil, cameraAngle: nil, cameraHeight: nil))
        for key in ["framing", "camera_angle", "camera_height"] { #expect(end[key] == start[key]) }
        #expect(end["character_count"] == "1")
        #expect(end["character_position"] == "subject standing")
    }

}
