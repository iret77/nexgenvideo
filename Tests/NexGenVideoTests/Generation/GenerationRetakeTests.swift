import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("A repeated run needs a check of the previous result")
@MainActor
struct GenerationRetakeTests {
    private struct Project {
        let home: URL, root: URL
        init() throws {
            home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("retake-" + UUID().uuidString)
            root = try ProjectScaffold.initProject(home: home, name: "fixture")
        }
        func remove() { try? FileManager.default.removeItem(at: home) }

        /// A started run; `kept` is false once its result left the library.
        func run(_ id: String, minute: Int, input: GenerationInput, type: ClipType = .image, order: String? = nil, finished: Bool = true,
                 kept: Bool = true) throws -> GenerationRunHistory.Run {
            let url = home.appendingPathComponent("media/\(id).png")
            if finished {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(id.utf8).write(to: url)
            }
            return .init(order: order ?? id, createdAt: Date(timeIntervalSince1970: Double(minute) * 60), type: type, input: input, package: nil,
                delivered: finished, outputs: finished && kept ? [.init(assetID: id, url: url)] : [])
        }
        func history(_ runs: [GenerationRunHistory.Run]) -> GenerationRunHistory { .init(home: home, dataRoot: root, runs: runs) }
        func sha(_ id: String) -> String { FileDigest.sha256(of: Data(id.utf8)) }
        func audit(_ id: String, _ overall: AuditStatus = .blocking) throws {
            _ = try saveFrameAudit(FrameAudit(shotId: "s001", renderPath: "media/\(id).png", renderSha256: sha(id),
                generated: "2026-12-25T12:00:00+00:00", auditor: "fixture", overall: overall), dataRoot: root)
        }
        func retake(_ id: String, _ cause: GenerationRetake.Cause, change: String? = nil) -> GenerationRetake {
            .init(previousAssetID: id, previousSHA256: sha(id), cause: cause, finding: "The marker points right instead of left.", change: change)
        }
        func save(_ request: StoryImageRequestV1, as packageID: String) throws { try StoryEvidenceStore.save(request, id: packageID, dataRoot: root) }
    }

    private let frame = GenerationRetakeTarget.frame(shotID: "s001", role: "start")

    private func input(_ prompt: String = "A marker points left.", plan: String = "plan-1") -> GenerationInput {
        var input = GenerationInput(prompt: prompt, model: "fixture-image", duration: 0, aspectRatio: "16:9")
        input.promptShotId = "s001"; input.promptShotFingerprint = plan
        input.referenceImageAssetIds = ["reference-one"]
        return input
    }

    private func refusal(_ target: GenerationRetakeTarget, _ input: GenerationInput, _ retake: GenerationRetake?, _ history: GenerationRunHistory) -> String? {
        var input = input
        input.retake = retake
        do { try GenerationRetake.requireChecked(target: target, input: input, history: history); return nil }
        catch { return error.localizedDescription }
    }

    @Test func onlyAResultMakesTheNextRunARepeat() throws {
        let project = try Project()
        defer { project.remove() }
        #expect(refusal(frame, input(), nil, project.history([])) == nil)
        let failed = try project.run("failed", minute: 1, input: input(), finished: false)
        #expect(refusal(frame, input(), nil, project.history([failed])) == nil)
        let first = try project.run("first", minute: 2, input: input())
        #expect(refusal(frame, input(), nil, project.history([failed, first]))?.contains("first") == true)
        #expect(refusal(.frame(shotID: "s001", role: "end"), input(), nil, project.history([first])) == nil)
        #expect(refusal(frame, input(), project.retake("first", .chance), project.history([]))?.contains("not a repeat") == true)
    }

    @Test func theLookMustBeRecordedAndCoverTheNewestResult() throws {
        let project = try Project()
        defer { project.remove() }
        let first = try project.run("first", minute: 1, input: input()), second = try project.run("second", minute: 2, input: input())
        try project.audit("first")
        #expect(refusal(frame, input(), project.retake("first", .chance), project.history([first])) == nil)
        #expect(refusal(frame, input(), project.retake("first", .chance), project.history([first, second]))?.contains("newest result") == true)
        #expect(refusal(frame, input(), project.retake("second", .chance), project.history([first, second]))?.contains("not recorded") == true)
        try project.audit("second")
        #expect(refusal(frame, input(), project.retake("second", .chance), project.history([first, second])) == nil)
        try Data("replaced".utf8).write(to: second.outputs[0].url)
        #expect(refusal(frame, input(), project.retake("second", .chance), project.history([first, second]))?.contains("changed after it was checked") == true)
    }

    @Test func theNamedCauseIsWhatChanges() throws {
        let project = try Project()
        defer { project.remove() }
        let history = try project.history([project.run("first", minute: 1, input: input())])
        try project.audit("first")
        let reworded = input("The marker clearly points to the left edge.")
        var referenced = input()
        referenced.referenceImageAssetIds = ["reference-two"]
        var remodeled = input()
        remodeled.model = "other-image"
        #expect(refusal(frame, reworded, project.retake("first", .wording, change: "The marker's direction is explicit."), history) == nil)
        #expect(refusal(frame, referenced, project.retake("first", .reference, change: "Another reference."), history) == nil)
        #expect(refusal(frame, remodeled, project.retake("first", .model, change: "Another model."), history) == nil)
        for (request, cause) in [(input(), GenerationRetake.Cause.wording), (reworded, .reference), (referenced, .model)] {
            #expect(refusal(frame, request, project.retake("first", cause, change: "Something."), history)?.contains("does not fit") == true)
        }
        for request in [reworded, referenced, remodeled] {
            #expect(refusal(frame, request, project.retake("first", .chance), history)?.contains("does not fit") == true)
        }
        var chosen = project.retake("first", .chance)
        chosen.routeChosenByUser = true
        #expect(refusal(frame, remodeled, chosen, history) == nil)
    }

    @Test func aReferenceRepeatsItsSubjectInTheSameStateWhateverItsViewIsCalled() throws {
        let project = try Project()
        defer { project.remove() }
        func request(_ obligation: String, name: String, view: String, state: String? = nil) -> StoryImageRequestV1 {
            StoryImageRequestV1(expected: "A lamp.", referenceShotID: "s001", obligationID: obligation, subject: name, name: name, kind: "prop",
                stateID: state, view: view)
        }
        func target(_ story: StoryImageRequestV1) throws -> GenerationRetakeTarget {
            var free = input()
            free.promptShotId = "none"
            return try #require(GenerationRetakeTarget(type: .image, input: free, frameRole: nil, story: story, dataRoot: project.root))
        }
        var made = input()
        made.promptShotId = nil; made.generationPackageID = "package-one"
        try project.save(request("lamp", name: "Brass lamp", view: "Front"), as: "package-one")
        let history = try project.history([project.run("lamp", minute: 1, input: made)])
        #expect(try refusal(target(request("lamp", name: "Lamp of brass", view: "front")), made, nil, history) != nil)
        #expect(try refusal(target(request("other-shot", name: "brass  lamp", view: "front")), made, nil, history) != nil)
        #expect(try refusal(target(request("lamp", name: "Brass lamp", view: "seen from the front")), made, nil, history) != nil)
        for other in ["front, second attempt", "3/4 front view", "back"] {
            #expect(try refusal(target(request("lamp", name: "Brass lamp", view: other)), made, nil, history)?.contains("lamp (") == true)
        }
        #expect(try target(request("lamp", name: "Brass lamp", view: "top view")).sharesView(with: target(request("lamp", name: "Brass lamp", view: "Top-down"))))
        #expect(try refusal(target(request("candle", name: "Candle", view: "front")), made, nil, history) == nil)
        #expect(try refusal(target(request("broken-lamp", name: "Brass lamp", view: "front", state: "broken")), made, nil, history) == nil)
        var document = try ImageVerdictDocument.load(dataRoot: project.root)
        func record(_ media: String) throws {
            try document.record(ImageVerdictFixture.verdict(media: media, sha256: project.sha("lamp"),
                subject: .init(kind: .prop, entityID: "lamp", name: "Brass lamp", view: "front"), mismatch: "The lamp is silver."))
            try document.save(dataRoot: project.root)
        }
        try record("another-image")
        #expect(try refusal(target(request("lamp", name: "Brass lamp", view: "front")), made, project.retake("lamp", .chance), history)?.contains("not recorded") == true)
        try record("lamp")
        #expect(try refusal(target(request("lamp", name: "Brass lamp", view: "front")), made, project.retake("lamp", .chance), history) == nil)
        var free = made
        free.generationPackageID = nil
        #expect(GenerationRetakeTarget(type: .image, input: free, frameRole: nil, story: nil, dataRoot: project.root) == nil)
    }

    @Test func aFrameRepeatsTwiceOnItsOwnAndThenTheUserDecides() throws {
        let project = try Project()
        defer { project.remove() }
        let runs = try [project.run("first", minute: 1, input: input()),
                        project.run("lost", minute: 2, input: input(), finished: false),
                        project.run("third", minute: 3, input: input())]
        func asks(_ count: Int, plan: String = "plan-1", requests: Int = 1) -> Bool {
            let request = (target: frame, plan: Optional(plan), retake: Optional(project.retake(count == 3 ? "third" : "first", .chance)))
            return GenerationRetake.needUserDecision(Array(repeating: request, count: requests), history: project.history(Array(runs.prefix(count))))
        }
        #expect(!asks(0))
        #expect(asks(1))
        try project.audit("first")
        #expect(!asks(1))
        #expect(!asks(1, requests: 2))
        #expect(asks(1, requests: 3))
        #expect(!asks(2))
        #expect(asks(2, requests: 2))
        try project.audit("third")
        #expect(asks(3))
        #expect(!asks(3, plan: "plan-2"))
        try project.audit("first", .clean)
        #expect(asks(1))
    }

    @Test func aResultThatLeftTheLibraryStillCountsAndLeavesTheDecisionToTheUser() throws {
        let project = try Project()
        defer { project.remove() }
        func asks(_ target: GenerationRetakeTarget, checked: String? = nil, _ history: GenerationRunHistory) -> Bool {
            GenerationRetake.needUserDecision([(target: target, plan: "plan-1", retake: checked.map { project.retake($0, .chance) })], history: history)
        }
        // Nothing is left to check, so the request needs no check and the user decides; for a video too.
        let gone = try project.run("first", minute: 1, input: input(), kept: false)
        #expect(refusal(frame, input(), nil, project.history([gone])) == nil)
        #expect(refusal(frame, input(), project.retake("first", .chance), project.history([gone]))?.contains("no longer in the media library") == true)
        #expect(asks(frame, project.history([gone])))
        #expect(try asks(.take(shotID: "s001"), project.history([project.run("take", minute: 1, input: input(), type: .video, kept: false)])))
        // The first of three results is gone: both repeats after it were made all the same.
        let later = try [project.run("second", minute: 2, input: input()), project.run("third", minute: 3, input: input())]
        try project.audit("third")
        #expect(asks(frame, checked: "third", project.history([gone] + later)))
        #expect(!asks(frame, checked: "third", project.history(later)))
        // A run whose request cannot be read may have been any of them.
        #expect(asks(frame, GenerationRunHistory(home: project.home, dataRoot: project.root, runs: [], isComplete: false)))
    }

    @Test func aFrameWhoseDeviationTheUserAcceptedIsNotRepeatedUnasked() throws {
        let project = try Project()
        defer { project.remove() }
        let run = try project.run("first", minute: 1, input: input()), path = "frames/first.png"
        try FileManager.default.createDirectory(at: project.root.appendingPathComponent("frames"), withIntermediateDirectories: true)
        try Data("first".utf8).write(to: project.root.appendingPathComponent(path))
        try JSONArtifactStore(dataRoot: project.root).save(FramesManifest(project: "fixture", generated: "2026-12-25",
            shots: [.init(shotId: "s001", keyframeStrategy: "start", frames: [.init(role: "start", path: path)])]), to: PipelineLayout.framesManifestFile)
        func audit(observed: String) throws -> FrameAudit {
            let audit = try FrameAudit(shotId: "s001", renderPath: path, renderSha256: project.sha("first"), generated: "2026-12-25T12:00:00+00:00",
                auditor: "fixture", checks: ["framing": AuditCheck(status: .blocking, observed: observed)], overall: .blocking)
            try saveFrameAudit(audit, dataRoot: project.root)
            return audit
        }
        func asks() -> Bool {
            GenerationRetake.needUserDecision([(target: frame, plan: "plan-1", retake: project.retake("first", .chance))], history: project.history([run]))
        }
        try project.audit("first")
        let shown = try audit(observed: "A close-up.")
        #expect(!asks())
        try FrameAuditAcceptanceStoreV1.accept(audit: shown, expectedSnapshot: FrameAuditAcceptanceStoreV1.snapshot(audit: shown, dataRoot: project.root),
            reason: "The close-up works.", dataRoot: project.root)
        #expect(asks())
        _ = try audit(observed: "A tight close-up.")
        #expect(asks())
    }

    @Test func aReferenceRepeatsTwiceOnItsOwnAndThenTheUserDecides() throws {
        let project = try Project()
        defer { project.remove() }
        func story(_ view: String) -> StoryImageRequestV1 {
            .init(expected: "A lamp.", referenceShotID: "s001", obligationID: "lamp", subject: "Brass lamp", name: "Brass lamp", kind: "prop", view: view)
        }
        func target(_ view: String) throws -> GenerationRetakeTarget { .reference(try #require(.init(story(view)))) }
        func run(_ id: String, minute: Int, plan: String, view: String = "front", finished: Bool = true) throws -> GenerationRunHistory.Run {
            var made = input(plan: plan)
            made.promptShotId = "none"; made.generationPackageID = "package-" + id
            try project.save(story(view), as: "package-" + id)
            return try project.run(id, minute: minute, input: made, finished: finished)
        }
        let runs = try [run("first", minute: 1, plan: "none"), run("second", minute: 2, plan: "none", view: "front, second attempt"),
                        run("lost", minute: 3, plan: "plan-2", finished: false), run("third", minute: 4, plan: "none")]
        func look(_ id: String, mismatch: String?) throws {
            var document = try ImageVerdictDocument.load(dataRoot: project.root)
            try document.record(ImageVerdictFixture.verdict(media: id, sha256: project.sha(id),
                subject: .init(kind: .prop, entityID: "lamp", name: "Brass lamp", view: "front"), mismatch: mismatch))
            try document.save(dataRoot: project.root)
        }
        func asks(_ count: Int, checked: String = "first", requests: Int = 1) throws -> Bool {
            let request = (target: try target("front"), plan: Optional("none"), retake: Optional(project.retake(checked, .chance)))
            return GenerationRetake.needUserDecision(Array(repeating: request, count: requests), history: project.history(Array(runs.prefix(count))))
        }
        #expect(try !asks(0))
        #expect(try asks(1))
        try look("first", mismatch: "The lamp is silver.")
        #expect(try !asks(1))
        #expect(try !asks(1, requests: 2))
        #expect(try asks(1, requests: 3))
        // Another word for the view does not start the count again, and a run without a result counts too.
        try look("second", mismatch: "The lamp is silver.")
        #expect(try !asks(2, checked: "second"))
        #expect(try asks(2, checked: "second", requests: 2))
        #expect(try asks(3, checked: "second"))
        try look("third", mismatch: "The lamp is silver.")
        #expect(try asks(4, checked: "third"))
        try look("first", mismatch: nil)
        #expect(try asks(1))
    }

    @Test func theChecksOfAReferenceDecideWhatIsARepeatAndNotTheNameOfItsView() throws {
        let project = try Project()
        defer { project.remove() }
        func story(_ view: String) -> StoryImageRequestV1 {
            .init(expected: "A lamp.", referenceShotID: "s001", obligationID: "lamp", subject: "Brass lamp", name: "Brass lamp", kind: "prop", view: view)
        }
        func target(_ view: String) throws -> GenerationRetakeTarget { .reference(try #require(.init(story(view)))) }
        func run(_ id: String, view: String, minute: Int, order: String? = nil) throws -> GenerationRunHistory.Run {
            var made = input(plan: "none")
            made.promptShotId = "none"; made.generationPackageID = "package-" + id
            try project.save(story(view), as: "package-" + id)
            return try project.run(id, minute: minute, input: made, order: order)
        }
        func check(_ id: String, view: String, mismatch: String?, answered: Bool = false) throws {
            var document = try ImageVerdictDocument.load(dataRoot: project.root)
            var verdict = try ImageVerdictFixture.verdict(media: id, sha256: project.sha(id),
                subject: .init(kind: .prop, entityID: "lamp", name: "Brass lamp", view: view), mismatch: mismatch)
            verdict.answered = answered
            try document.record(verdict)
            try document.save(dataRoot: project.root)
        }
        func asks(_ views: [String], checked: String?, _ runs: [GenerationRunHistory.Run]) throws -> Bool {
            try GenerationRetake.needUserDecision(views.map {
                (target: try target($0), plan: "none", retake: checked.map { project.retake($0, .chance) })
            }, history: project.history(runs))
        }
        func corrects(_ id: String, in view: String, _ runs: [GenerationRunHistory.Run]) throws -> Bool {
            GenerationEdit.requested(project.retake(id, .chance), target: try target(view), history: project.history(runs))
                .corrects(mediaID: id, sha256: project.sha(id))
        }

        // Two views of one batch are no repeats of each other; the rejected one is repeated under any name, the accepted one is not.
        #expect(try !asks(["front", "back", "side"], checked: nil, []))
        var runs = try [run("front", view: "front", minute: 1, order: "batch"), run("back", view: "back", minute: 2, order: "batch")]
        try check("front", view: "front", mismatch: nil)
        try check("back", view: "back", mismatch: "The switch is missing.")
        for view in ["back", "back, second attempt", "side"] {
            let refused = try #require(try refusal(target(view), runs[1].input, nil, project.history(runs)))
            #expect(refused.contains("back (") && !refused.contains("front ("))
            #expect(try refusal(target(view), runs[1].input, project.retake("back", .chance), project.history(runs)) == nil)
            #expect(try !asks([view], checked: "back", runs))
            #expect(try corrects("back", in: view, runs))
        }
        // The accepted view stays the user's decision, also while another view is open.
        #expect(try refusal(target("front"), runs[0].input, project.retake("back", .chance), project.history(runs))?.contains("newest result") == true)
        #expect(try asks(["front"], checked: "front", runs))

        // A newer image of the same view replaces the older one; one under another name does not.
        try runs.append(run("renamed", view: "back, second attempt", minute: 3))
        #expect(try corrects("back", in: "side", runs))
        try runs.append(run("newer", view: "back", minute: 4))
        #expect(try !corrects("back", in: "side", runs))
        #expect(try corrects("newer", in: "side", runs))
        #expect(try corrects("renamed", in: "side", runs))

        // A match, or the user's answer to the image question, ends it: another view is a first run again.
        try check("newer", view: "back", mismatch: "The switch is missing.", answered: true)
        #expect(try refusal(target("side"), runs[1].input, nil, project.history(runs)) == nil)
        #expect(try !asks(["side", "top"], checked: nil, runs))
        try runs.append(run("side", view: "side", minute: 5))
        #expect(try refusal(target("top"), runs[1].input, nil, project.history(runs))?.contains("side (") == true)
        try check("side", view: "side", mismatch: nil)
        #expect(try refusal(target("top"), runs[1].input, nil, project.history(runs)) == nil)
    }

    @Test func theChecksOfLooksDecideWhatIsARepeatAndNotTheirNames() throws {
        let project = try Project()
        defer { project.remove() }
        func look(_ name: String, source: String? = nil) -> GenerationRetakeTarget { .look(name: name, source: source) }
        func run(_ id: String, look: String, minute: Int, order: String? = nil, kept: Bool = true) throws -> GenerationRunHistory.Run {
            var made = input(plan: "none")
            made.promptShotId = "none"; made.generationPackageID = "package-" + id
            try project.save(.init(expected: "A wet street under lamps.", look: look), as: "package-" + id)
            return try project.run(id, minute: minute, input: made, order: order, kept: kept)
        }
        func check(_ id: String, mismatch: String?, answered: Bool = false) throws {
            var document = try ImageVerdictDocument.load(dataRoot: project.root)
            var verdict = try ImageVerdictFixture.verdict(media: id, sha256: project.sha(id),
                subject: .init(kind: .look, entityID: "Night street light", name: "Night street light"), mismatch: mismatch)
            verdict.answered = answered
            try document.record(verdict)
            try document.save(dataRoot: project.root)
        }
        func asks(_ target: GenerationRetakeTarget, checked: String?, _ runs: [GenerationRunHistory.Run]) -> Bool {
            GenerationRetake.needUserDecision([(target: target, plan: "none", retake: checked.map { project.retake($0, .chance) })],
                history: project.history(runs))
        }
        let runs = try [run("first", look: "Night street light", minute: 1), run("second", look: "Night street light, second try", minute: 2),
                        run("third", look: "Blue hour", minute: 3)]
        let next = look("Night street light, fourth try"), other = look("Dawn haze")

        // Not looked at yet, or rejected: the next look repeats it, whatever it is called.
        #expect(refusal(other, runs[0].input, nil, project.history([runs[0]]))?.contains("first") == true)
        for id in ["first", "second", "third"] { try check(id, mismatch: "The street is dry.") }
        for target in [next, other] {
            #expect(refusal(target, runs[2].input, nil, project.history(runs))?.contains("third") == true)
            #expect(refusal(target, runs[2].input, project.retake("third", .chance), project.history(runs)) == nil)
            #expect(!asks(target, checked: "first", [runs[0]]))
            #expect(!asks(target, checked: "second", Array(runs.prefix(2))))
            #expect(asks(target, checked: "third", runs))
        }
        let edit = GenerationEdit.requested(project.retake("third", .wording, change: "Wet street"), target: other, history: project.history(runs))
        #expect(edit.corrects(mediaID: "third", sha256: project.sha("third")))
        // A look made in Bible from an approved image has its own count.
        #expect(refusal(look("Dawn haze", source: "production_design/refs/night.png"), runs[2].input, nil, project.history(runs)) == nil)

        // The user answered the image question about the newest one, or it matches: the next look is a first run.
        try check("third", mismatch: "The street is dry.", answered: true)
        #expect(refusal(other, runs[2].input, nil, project.history(runs)) == nil)
        let matching = try runs + [run("fourth", look: "Night street light", minute: 4)]
        #expect(refusal(other, runs[2].input, nil, project.history(matching))?.contains("fourth") == true)
        try check("fourth", mismatch: nil)
        #expect(refusal(other, runs[2].input, nil, project.history(matching)) == nil)
        #expect(!asks(other, checked: nil, matching))
        #expect(asks(next, checked: "fourth", matching))

        // Looks of one batch are ordered together, and each keeps its own check.
        #expect(!GenerationRetake.needUserDecision([next, other, look("Neon rain")].map { (target: $0, plan: "none", retake: nil) },
            history: project.history(matching)))
        let batch = try [run("rejected", look: "Dawn haze", minute: 5, order: "batch"), run("matching", look: "Neon rain", minute: 6, order: "batch")]
        try check("rejected", mismatch: "The haze is missing.")
        try check("matching", mismatch: nil)
        let refused = try #require(refusal(next, runs[2].input, nil, project.history(matching + batch)))
        #expect(refused.contains("rejected (") && !refused.contains("matching ("))

        // Once the newest undecided look left the library, the user decides.
        #expect(!asks(other, checked: "rejected", matching + batch))
        #expect(try asks(other, checked: "rejected", matching + batch + [run("gone", look: "Dawn haze", minute: 7, kept: false)]))
    }

    @Test func theUserDecidesAboutEveryRepeatOfASketch() throws {
        let project = try Project()
        defer { project.remove() }
        var sketch = input()
        sketch.promptShotId = "none"
        sketch.storyboardCompileReceipt = try PipelineStoryboardSketchGeneration.CompileSelection.store(shotID: "s001", momentID: "m1", intentSHA256: "intent", dataRoot: project.root)
        let moment = GenerationRetakeTarget.moment(shotID: "s001", momentID: "m1")
        let run = try project.run("sketch", minute: 1, input: sketch)
        func asks(_ target: GenerationRetakeTarget, _ runs: [GenerationRunHistory.Run]) -> Bool {
            GenerationRetake.needUserDecision([(target: target, plan: "plan-1", retake: project.retake("sketch", .chance))], history: project.history(runs))
        }
        #expect(!asks(moment, []))
        #expect(asks(moment, [run]))
        #expect(!asks(.moment(shotID: "s001", momentID: "m2"), [run]))
    }

    @Test func theCheckDoesNotStartANewPromptRevision() throws {
        let project = try Project()
        defer { project.remove() }
        var checked = input()
        checked.retake = project.retake("first", .chance)
        #expect(try PipelineRenderTakeStore.promptRevision(input()) == PipelineRenderTakeStore.promptRevision(checked))
    }

    // MARK: - The way to the provider

    private func open(_ project: Project, service: AgentService = AgentService(refreshBackendStatusOnInit: false)) throws -> (EditorViewModel, URL, URL) {
        try Fixtures.prepareProjectPackage(at: project.home)
        let editor = EditorViewModel(agentService: service)
        editor.projectURL = project.home
        let home = try #require(editor.workingRoot)
        return (editor, home, try #require(DataRootResolver.dataRoot(of: home)))
    }

    private func prepare(_ story: StoryImageRequestV1, retake: GenerationRetake? = nil, editor: EditorViewModel) async
        -> Result<GenerationController.PreparedGeneration, GenerationRequestError> {
        let target = ResolvedGenerationTarget(modelId: "fixture-image", provider: .fal, endpoint: "fixture-image", binding: nil)
        let request = GenerationRequest(modality: .image, modelId: target.modelId, intent: "", aspectRatio: "1:1",
            placement: .mediaLibrary(folderId: nil), origin: .agentTool, target: target, submission: .image { prompt in
                var input = GenerationInput(prompt: prompt, model: target.modelId, duration: 0, aspectRatio: "1:1")
                input.retake = retake
                return ImageGenerationSubmission(genInput: input, references: [], name: "Fixture", numImages: 1, folderId: nil, buildParams: {
                    .image(.init(prompt: prompt, aspectRatio: "1:1", resolution: nil, quality: nil, imageURLs: $0, numImages: 1))
                })
            })
        return await GenerationController.prepare(request, editor: editor, storyRequest: story)
    }

    @Test func preparingAnotherViewKeepsTheRequestOfAnEarlierImage() async throws {
        let project = try Project()
        defer { project.remove() }
        let (editor, _, root) = try open(project)
        defer { editor.releaseWorkingCopy() }
        func package(_ view: String) async throws -> (story: StoryImageRequestV1, value: GenerationPackageV1) {
            let story = StoryImageRequestV1(expected: "The lamp from the \(view).", referenceShotID: "s001", obligationID: "lamp", subject: "Lamp",
                name: "Lamp", kind: "prop", view: view)
            let generation = try await prepare(story, editor: editor).get()
            return (story, try await GenerationController.prepareReviewPackage(generation, editor: editor,
                quoteLoader: { _, _ in GenerationPackageFixture.money() }))
        }
        let front = try await package("front"), back = try await package("back")
        for made in [front, back] {
            #expect(try StoryEvidenceStore.imageRequest(packageID: made.value.id, batch: nil, dataRoot: root) == made.story)
        }
        #expect(try front.value.replacingPricing(estimate: back.value.payload.estimate, failure: nil) == front.value)
    }

    @Test func anUncheckedRepeatStopsBeforeApprovalAndAgainBeforeTheProvider() async throws {
        let project = try Project()
        defer { project.remove() }
        let (editor, home, root) = try open(project)
        defer { editor.releaseWorkingCopy() }
        let story = StoryImageRequestV1(expected: "The lamp from the front.", referenceShotID: "s001", obligationID: "lamp", subject: "Lamp",
            name: "Lamp", kind: "prop", view: "front")
        func quote(_ generation: GenerationController.PreparedGeneration) async throws -> GenerationPackageV1 {
            try await GenerationController.prepareReviewPackage(generation, editor: editor, quoteLoader: { _, _ in GenerationPackageFixture.money() })
        }
        let first = try await prepare(story, editor: editor).get()
        let package = try await quote(first)

        // The first result arrives while another request for the same picture still waits for its approval.
        var made = package.payload.generationInput
        made.generationPackageID = "earlier-package"
        try StoryEvidenceStore.save(story, id: "earlier-package", dataRoot: root)
        let url = home.appendingPathComponent("lamp.png")
        try Data("lamp".utf8).write(to: url)
        let earlier = MediaAsset(id: "lamp-one", url: url, type: .image, name: "Lamp", generationInput: made)
        editor.mediaAssets.append(earlier)
        editor.recordFixtureRun(of: earlier)
        guard case .failure(let stopped) = await GenerationController.submitPrepared(first, editor: editor) else {
            Issue.record("An unchecked repeat was submitted."); return
        }
        #expect(stopped.localizedDescription.contains("lamp-one"))
        guard case .failure(.retake(let message)) = await prepare(story, editor: editor) else {
            Issue.record("An unchecked repeat reached the approval."); return
        }
        #expect(message.contains("lamp-one") && message.contains("record_image_verdict"))

        var document = try ImageVerdictDocument.load(dataRoot: root)
        try document.record(ImageVerdictFixture.verdict(media: "lamp-one", sha256: project.sha("lamp"),
            subject: .init(kind: .prop, entityID: "lamp", name: "Lamp", view: "front")))
        try document.save(dataRoot: root)
        let chance = GenerationRetake(previousAssetID: "lamp-one", previousSHA256: project.sha("lamp"), cause: .chance,
            finding: "The lamp is cut off.", change: nil)
        let repeated = try await quote(prepare(story, retake: chance, editor: editor).get())
        // The approval knows which reference a single request repeats, and this one passed its check.
        #expect(await GenerationRetake.needUserDecision([(repeated, nil)], editor: editor))
        let batch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: repeated.payload.binding.projectKey, phase: "bible", items: [
            .init(id: UUID().uuidString, purpose: "Lamp", package: package), .init(id: UUID().uuidString, purpose: "Lamp", package: repeated)]))
        #expect(GenerationBatchReviewProjection(batch: batch).sections.flatMap(\.items).map(\.retakeLine) == [nil, "Same prompt, new attempt"])
        #expect(editor.mediaAssets.count == 1)
        #expect(Set(editor.generationLog.spendEvents.map(\.transactionId)) == ["run-lamp-one"])
    }

    @Test func removingAResultFromTheLibraryDoesNotMakeTheNextOrderAFirstRun() async throws {
        let project = try Project()
        defer { project.remove() }
        let (editor, home, _) = try open(project)
        defer { editor.releaseWorkingCopy() }
        let story = StoryImageRequestV1(expected: "The lamp from the front.", referenceShotID: "s001", obligationID: "lamp", subject: "Lamp",
            name: "Lamp", kind: "prop", view: "front")
        let package = try await GenerationController.prepareReviewPackage(prepare(story, editor: editor).get(), editor: editor,
            quoteLoader: { _, _ in GenerationPackageFixture.money() })
        try package.persist(editor: editor)
        func asks() async -> Bool { await GenerationRetake.needUserDecision([(package, nil)], editor: editor) }

        // The receipts of one run, as the generation service writes them.
        let run = GenerationAuthorization(transactionId: "run-one", target: package.payload.target, estimate: nil, generationPackage: package)
        try editor.recordSpendEvent(authorization: run, kind: .reserved)
        try editor.recordSpendEvent(authorization: run, kind: .submitted, providerRequestId: "request-one")
        try editor.recordSpendEvent(authorization: run, kind: .settled)
        #expect(await !asks())
        var made = package.payload.generationInput
        made.generationPackageID = package.id; made.spendTransactionId = "run-one"
        let url = home.appendingPathComponent("lamp.png")
        try Data("lamp".utf8).write(to: url)
        let result = MediaAsset(id: "lamp-one", url: url, type: .image, name: "Lamp", generationInput: made)
        editor.mediaAssets.append(result)
        editor.appendGenerationLog(for: result)
        #expect(await asks())

        editor.deleteMediaAssets(ids: [result.id])
        #expect(editor.mediaAssets.isEmpty)
        #expect(await asks())
        // The user can still order it: there is nothing left to check.
        _ = try await prepare(story, editor: editor).get()
    }

    @Test func rerunOfAProductionResultIsATaskForTheAgentAndFreeMediaRunsDirectly() async throws {
        let project = try Project()
        defer { project.remove() }
        let runtime = SilentRuntime(), service = runtime.service()
        let (editor, home, _) = try open(project, service: service)
        defer { service.cancel(); editor.releaseWorkingCopy() }
        // Opening a project opens a chat; without one, a turn ends as soon as it starts.
        service.newChat()
        var free = input()
        free.promptShotId = nil
        var assets: [MediaAsset] = []
        for (id, request) in [("free", free), ("frame", input())] {
            let url = home.appendingPathComponent(id + ".png")
            try Data(id.utf8).write(to: url)
            assets.append(MediaAsset(id: id, url: url, type: .image, name: id, generationInput: request))
        }
        editor.mediaAssets = assets
        editor.recordFixtureRun(of: assets[1])
        #expect(try await editor.startProductionRerun(asset: assets[0]) == false)
        // A model that is gone stops only what would run again directly.
        #expect(!EditAction.rerun.availability(for: assets[0], in: editor, isModelRunnable: { _ in false }).isAvailable)
        #expect(EditAction.rerun.availability(for: assets[1], in: editor, isModelRunnable: { _ in false }).isAvailable)
        // The plan is read in the background: the window stays usable, and a result that goes away meanwhile is not sent.
        let removal = Task { @MainActor in editor.mediaAssets.removeAll() }
        await #expect(throws: ToolError.self) { try await editor.startProductionRerun(asset: assets[1]) }
        await removal.value
        #expect(service.messages.isEmpty)
        editor.mediaAssets = assets
        #expect(try await editor.startProductionRerun(asset: assets[1]))
        let sent = try #require(service.messages.last { $0.role == .user })
        let text = sent.blocks.compactMap { block -> String? in
            if case .text(let text) = block { return text }
            return nil
        }.joined()
        #expect(text.contains("media frame") && text.contains(GenerationRetake.instruction))
        // The user reads shot and frame, not the media or shot ID; this project has no Shot List to number the shot from.
        #expect(sent.userPresentation?.choiceRecord?.summary == "Action: Regenerate · Shot: No longer in the Shot List · Frame: Start")
        #expect(editor.pendingPanelSeed == nil && editor.mediaAssets.count == 2)
        #expect(Set(editor.generationLog.spendEvents.map(\.transactionId)) == ["run-frame"])
        // While the agent works, a second click is refused with a reason instead of being dropped.
        await #expect(throws: ToolError.self) { try await editor.startProductionRerun(asset: assets[1]) }
    }
}

extension EditorViewModel {
    /// Leaves the receipts of the finished run that delivered this library image.
    func recordFixtureRun(of asset: MediaAsset, minute: Double = 1) {
        guard var input = asset.generationInput else { return }
        let transaction = "run-" + asset.id
        input.spendTransactionId = transaction
        asset.generationInput = input
        for kind in [GenerationSpendEvent.Kind.reserved, .submitted, .settled] {
            generationLog.spendEvents.append(.init(transactionId: transaction, kind: kind, model: input.model, provider: .fal, transport: .api,
                endpoint: input.model, providerRequestId: kind == .submitted ? "request-" + asset.id : nil,
                createdAt: Date(timeIntervalSince1970: minute * 60), generationPackageID: input.generationPackageID ?? "package-" + asset.id))
        }
        generationLog.stampVersion()
        generationLog.entries.append(.init(model: input.model, costCredits: nil, createdAt: nil, spendTransactionId: transaction))
    }
}

extension PipelineStoryboardSketchGeneration.CompileSelection {
    /// Stores the compilation a sketch of this moment was generated from; returns its path.
    static func store(shotID: String, momentID: String, intentSHA256: String, dataRoot: URL) throws -> String {
        let reference = CanonicalArtifactReferenceV1(id: momentID, role: "test", path: "script/v1.v1.json", sha256: String(repeating: "b", count: 64))
        let selection = Self(schema: "storyboard-sketch-compilation/v1", projectKey: "demo",
            workflow: HostWorkflowKey(packID: nil, packVersion: nil, projectSchema: "core/1", manifestSchema: "test",
                contractID: "core.production.v2", engineContract: 12),
            shotID: shotID, momentID: momentID, intentSHA256: intentSHA256, framingSHA256: "", script: reference, compiled: reference)
        let bytes = try PlanningWriterIO.json(selection)
        let path = "storyboard/sketch-compilations/" + FileDigest.sha256(of: bytes) + ".v1.json"
        let url = dataRoot.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
        return path
    }
}

@MainActor
private final class SilentRuntime: AgentRuntimeAdapter {
    let descriptor = AgentBackend.anthropicAPI.runtimeDescriptor(toolNames: [], providerExtensions: [])
    private(set) var state: AgentRuntimeState = .idle

    func service() -> AgentService {
        AgentService(backend: .anthropicAPI, refreshBackendStatusOnInit: false, runtimeAdapterFactory: { _ in self }, runtimeReadinessOverride: { nil },
            runtimeHostContextOverride: { .hostOwned(tools: []) })
    }
    func start(_ request: AgentRuntimeSessionRequest) throws { state = .ready(sessionID: request.sessionID) }
    func resume(_ request: AgentRuntimeSessionRequest) throws { try start(request) }
    func send(_ request: AgentRuntimeTurnRequest) throws -> AsyncStream<AgentRuntimeEventEnvelope> {
        state = .running(sessionID: request.sessionID, turnID: request.turnID)
        return AsyncStream { _ in }
    }
    func cancel(sessionID: UUID) { state = .ready(sessionID: sessionID) }
    func end(sessionID: UUID) { state = .ended(sessionID: sessionID) }
}
