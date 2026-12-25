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

    private func project(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try YAMLArtifactStore(dataRoot: root).save(ProjectMeta(project: "fixture", mode: .generic), to: PipelineLayout.projectFile)
        try FullflowAcceptanceFixture.writeReference(to: root.appendingPathComponent(sheet))
        let bytes = try OwnerFlowData.distinctImage(from: Data(contentsOf: root.appendingPathComponent(sheet)))
        try bytes.write(to: root.appendingPathComponent(reference))
        try stage([sheet, reference], root)
        try body(root)
    }

    /// The provenance copy_project_file writes for a generated image.
    private func stage(_ paths: [String], _ root: URL) throws {
        try savePipelineAssetProof(.init(project: "fixture", scope: "bible", entries: Dictionary(uniqueKeysWithValues: try paths.map { path in
            (path, PipelineAssetProofEntry(path: path, sha256: try hash(path, root), providerPrompt: "Compiled prompt.",
                generationModel: "image-model", sourceMediaId: "media-" + path))
        })), dataRoot: root)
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

    private func approveBible(_ approved: Bool, _ root: URL) throws {
        try YAMLArtifactStore(dataRoot: root).save(Gates(project: "fixture", gates: ["bible": Gate(approved: approved)]), to: PipelineLayout.gatesFile)
    }

    @Test func aSheetAndAReferenceImageBothNeedTheirOwnMatch() throws {
        try project { root in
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

    @Test func aVerdictCountsOnlyForItsEntityAndView() throws {
        try project { root in
            for subject in [ImageVerdictV1.Subject(kind: .character, entityID: "anna", name: "Anna", view: "back"),
                            .init(kind: .character, entityID: "berta", name: "Berta", view: "front"),
                            .init(kind: .ensemble, entityID: "anna", name: "Anna", view: "front")] {
                try record(ImageVerdictFixture.verdict(sha256: hash(sheet, root), subject: subject), root)
            }
            #expect(refusal(try bible(sheets: ["front": sheet]), root)?.contains("has no recorded visual check") == true)
        }
    }

    @Test func aMismatchNamesTheDifferenceAndTheWayToKeepTheImage() throws {
        try project { root in
            try record(ImageVerdictFixture.verdict(sha256: hash(sheet, root), subject: front, mismatch: "The scar is on the right cheek."), root)
            let reason = try #require(refusal(try bible(sheets: ["front": sheet]), root))
            #expect(reason.contains("does not match: The scar is on the right cheek."))
            #expect(reason.contains("confirm it as their own reference in the Brief"))
        }
    }

    @Test func aFaultOfThePictureStandsWhateverViewItIsUsedAs() throws {
        try project { root in
            let image = try hash(reference, root)
            let back = ImageVerdictV1.Subject(kind: .character, entityID: "anna", name: "Anna", view: "back")
            try record(ImageVerdictFixture.verdict(sha256: image, subject: back, mismatch: "The scar is on the right cheek."), root)
            try record(ImageVerdictFixture.verdict(sha256: image, subject: front), root)
            #expect(refusal(try bible(references: [reference]), root)?.contains("does not match: The scar is on the right cheek.") == true)
        }
    }

    @Test func theNameInTheBibleDecidesWhichObligationApplies() throws {
        try project { root in
            try plan([.init(id: "look", kind: .characterIdentity, subject: "Anna", requirement: "A scar on her left cheek.", required: true)], root)
            let renamed = ImageVerdictV1.Subject(kind: .character, entityID: "anna_1", name: "Person", view: "front")
            try record(ImageVerdictFixture.verdict(sha256: hash(sheet, root), subject: renamed), root)
            let bound = try Bible(project: "fixture", generated: "2026-12-25", generator: "test", characters: [
                try Character(id: "anna_1", name: "Anna", visualPrompt: "A woman in a grey coat.", sheets: ["front": sheet])])
            #expect(refusal(bound, root)?.contains("was checked against an earlier request or obligation") == true)
        }
    }

    @Test func onlyAChangedOwnObligationNeedsANewLook() throws {
        try project { root in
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

    @Test func aVerdictWithoutObligationEndsWhenOneNamesTheEntity() throws {
        try project { root in
            try plan([], root)
            try record(ImageVerdictFixture.verdict(sha256: hash(sheet, root), subject: front), root)
            try check(try bible(sheets: ["front": sheet]), root)
            try plan([scar], root)
            #expect(refusal(try bible(sheets: ["front": sheet]), root) != nil)
        }
    }

    @Test func replacedBytesNeedTheirOwnLook() throws {
        try project { root in
            let bound = try bible(references: [reference])
            try record(ImageVerdictFixture.verdict(sha256: hash(reference, root), subject: front), root)
            try check(bound, root)
            try Data("other bytes".utf8).write(to: root.appendingPathComponent(reference))
            #expect(refusal(bound, root)?.contains("changed after it was staged") == true)
            try stage([sheet, reference], root)
            #expect(refusal(bound, root)?.contains("has no recorded visual check") == true)
        }
    }

    @Test func anchorsApprovedBeforeVerdictsStayValidAfterTheirApprovalEnds() throws {
        try project { root in
            let approved = try bible(sheets: ["front": sheet])
            try YAMLArtifactStore(dataRoot: root).save(approved, to: PipelineLayout.bibleFile)
            try approveBible(false, root)
            #expect(refusal(approved, root) != nil)
            try approveBible(true, root)
            try check(approved, root)
            let before = try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile)
            try BibleImageVerdictGate.keepApproved(before: before, after: Gates(project: "fixture"), dataRoot: root)
            try approveBible(false, root)
            try check(approved, root)
            #expect(refusal(try bible(sheets: ["front": sheet], references: [reference]), root)?.contains("media-" + reference) == true)
            #expect(refusal(try bible(sheets: ["back": sheet]), root) != nil)
        }
    }

    @Test func aDamagedSheetDoesNotEndTheApprovalOfTheOthers() throws {
        try project { root in
            try YAMLArtifactStore(dataRoot: root).save(bible(sheets: ["front": sheet, "back": reference]), to: PipelineLayout.bibleFile)
            try approveBible(true, root)
            try FileManager.default.removeItem(at: root.appendingPathComponent(reference))
            try BibleImageVerdictGate.keepApproved(dataRoot: root)
            try approveBible(false, root)
            try check(try bible(sheets: ["front": sheet]), root)
        }
    }

    @Test func anImageReplacedBehindAnApprovalIsNotKept() throws {
        try project { root in
            let approved = try bible(references: [reference])
            try YAMLArtifactStore(dataRoot: root).save(approved, to: PipelineLayout.bibleFile)
            try approveBible(true, root)
            let other = try Data(contentsOf: root.appendingPathComponent(sheet))
            try other.write(to: root.appendingPathComponent(reference))
            try BibleImageVerdictGate.keepApproved(dataRoot: root)
            try approveBible(false, root)
            #expect(refusal(approved, root)?.contains("has no recorded visual check") == true)
        }
    }

    @Test func anApprovedAnchorWithAVerdictIsNotKeptWithoutOne() throws {
        try project { root in
            let approved = try bible(sheets: ["front": sheet])
            try plan([scar], root)
            try record(ImageVerdictFixture.verdict(sha256: hash(sheet, root), subject: front, serving: (shotID: "s001", obligation: scar)), root)
            try YAMLArtifactStore(dataRoot: root).save(approved, to: PipelineLayout.bibleFile)
            try approveBible(true, root)
            try BibleImageVerdictGate.keepApproved(dataRoot: root)
            try approveBible(false, root)
            try plan([.init(id: scar.id, kind: scar.kind, subject: scar.subject, requirement: "No scar.", required: true)], root)
            #expect(refusal(approved, root) != nil)
        }
    }

    @Test func theUsersOwnReferenceNeedsNoVerdict() throws {
        try project { root in
            let bound = try bible(references: [reference])
            for (folder, accepted) in [("import/filmflow/snapshot", false), ("import", true)] {
                let copy = root.appendingPathComponent(folder + "/own.png")
                try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: root.appendingPathComponent(reference), to: copy)
                #expect((refusal(bound, root) == nil) == accepted)
            }
        }
    }

    @Test func aSketchNeedsAMatchForItsOwnUnchangedMoment() throws {
        try project { root in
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

    @Test func anAnsweredMismatchCannotBecomeAMatchForTheSameFacts() throws {
        try project { root in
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
