import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Phase artifact read states")
struct PhaseArtifactReadStateTests {
    @Test func absentCorruptAndIncompleteDesignAreDistinct() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        #expect(PhaseArtifactReadState.read(phase: "production_design", dataRoot: root) == .missing)
        #expect(PhaseArtifactReadState.isMissing(phase: "production_design", dataRoot: root))
        let path = root.appendingPathComponent(PipelineLayout.productionDesignFile)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[not closed".utf8).write(to: path)
        #expect(!PhaseArtifactReadState.isMissing(phase: "production_design", dataRoot: root))
        #expect(PhaseArtifactReadState.read(phase: "production_design", dataRoot: root).diagnostic != nil)
        try Data("project: example\n".utf8).write(to: path)
        #expect(PhaseArtifactReadState.read(phase: "production_design", dataRoot: root).diagnostic != nil)
        let incomplete = try ProductionDesign(project: "Example", generated: "2026-12-12", generator: "fixture",
            visualMedium: .liveActionRealistic, refs: [.init(path: "production_design/refs/missing.png")])
        try YAMLCoding.encode(incomplete).write(to: path, atomically: true, encoding: .utf8)
        #expect(PhaseArtifactReadState.read(phase: "production_design", dataRoot: root) == .readable)
    }

    @Test func treatmentDirectoryFailureIsNotAnEmptyProject() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        #expect(try TreatmentStore.checkedVersions(dataRoot: root).isEmpty)
        try Data("not a directory".utf8).write(to: root.appendingPathComponent(PipelineLayout.treatmentDir))
        #expect(throws: (any Error).self) { try TreatmentStore.load(dataRoot: root) }
        #expect(throws: (any Error).self) { try NativeCockpitReader.treatmentJSON(dataRoot: root) }
        #expect(PhaseArtifactReadState.read(phase: "treatment", dataRoot: root).diagnostic != nil)
    }

    @Test func missingAndUnreadableUseDifferentOrdersAndCurrentGlyphs() throws {
        let phase = try JSONDecoder().decode(ProjectPhase.self, from: Data(#"{"phase":"shotlist","approved":false,"state":"pending"}"#.utf8))
        let missing = PipelinePhasePresentation.resolve(phase: phase, isCurrent: true, isRunning: false, ready: false, artifact: .missing)
        let broken = PipelinePhasePresentation.resolve(phase: phase, isCurrent: true, isRunning: false, ready: false, artifact: .unreadable("Invalid YAML"))
        #expect(missing == .notStarted && missing.rowWord(phase: "shotlist") == "Start" && missing.glyphState == .current)
        #expect(broken == .unreadable && broken.chipText == "Failed" && broken.glyphState == .failed)
        #expect(PipelinePhasePresentation.resolve(phase: phase, isCurrent: true, isRunning: false, ready: false) == .checkFailed,
                "a finished check never keeps reading as checking")
        #expect(PipelinePhasePresentation.resolve(phase: phase, isCurrent: true, isRunning: false, checking: true, ready: false) == .checking)
        let start = PhaseWorkOrderPresentation(phase: "shotlist", artifact: .missing, diagnostic: "Missing artifact", approvable: false)
        let repair = PhaseWorkOrderPresentation(phase: "shotlist", artifact: .unreadable("Invalid YAML"), diagnostic: nil, approvable: false)
        #expect(start.title == "Start Shot List" && start.prompt.contains("first result"))
        #expect(!start.prompt.contains("Missing artifact") && !start.prompt.contains("missing evidence"))
        #expect(repair.title == "Repair Shot List" && repair.prompt.contains("Invalid YAML"))
    }

    @Test func theBarNamesWhyADocumentCannotBeReadAndKeepsTheFullError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent(PipelineLayout.productionDesignFile)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(!PhaseArtifactReadState.hasDocument(phase: "production_design", dataRoot: root))
        try Data("project: example\n".utf8).write(to: path)
        #expect(PhaseArtifactReadState.hasDocument(phase: "production_design", dataRoot: root))
        let artifact = PhaseArtifactReadState.read(phase: "production_design", dataRoot: root)
        #expect(artifact.readFailure == .incomplete)
        let dock = PhaseDockReadiness(phase: "production_design", mutation: .ready, approval: .blocked("Blocked"), artifact: artifact)
        #expect(dock.message.hasPrefix(PhaseReadFailure.incomplete.message))
        let diagnostic = try #require(artifact.diagnostic)
        #expect(!dock.message.contains(diagnostic) && dock.diagnostic == diagnostic)
        #expect(PhaseReadFailure(CocoaError(.fileReadNoPermission)) == .access)
        #expect(PhaseReadFailure(CocoaError(.fileReadCorruptFile)) == .damaged)
    }

    @Test func theStartQuestionNamesWhatThePhaseCosts() {
        let generators: Set<String> = ["generate_image", "generate_video", "generate_audio"]
        for phase in ProductionWorkflowV2.musicvideoPhases {
            let generates = !ProductionWorkflowV2.phaseBound(phase).union(ProductionWorkflowV2.supporting(phase)).isDisjoint(with: generators)
            let message = PhaseStartPresentation.message(phase)
            #expect(message.contains("money") == generates, "\(phase)")
            #expect(message.contains("needs no paid generation") != generates, "\(phase)")
        }
    }

    @Test func sketchesCostMoneyWhereTheyAreGenerated() {
        #expect(PhaseStartPresentation.message("shotlist").contains("Generated sketches cost money."))
        #expect(!PhaseStartPresentation.message("storyboard").contains("cost money"))
    }

    @Test func aPhaseWithResultsOrAPausedBatchHasStarted() throws {
        let phase = try JSONDecoder().decode(ProjectPhase.self, from: Data(#"{"phase":"bible","approved":false,"state":"pending"}"#.utf8))
        func state(running: Bool = false, current: Bool = true, paused: Bool = false, results: Bool = false) -> PipelinePhasePresentation {
            .resolve(phase: phase, isCurrent: current, isRunning: running, ready: false, artifact: .missing, paused: paused, hasResults: results)
        }
        #expect(state() == .notStarted)
        #expect(state(results: true) == .incomplete)
        #expect(state(paused: true) == .paused)
        #expect(state(paused: true, results: true) == .paused)
        #expect(state(running: true, paused: true) == .running)
        #expect(state(current: false, paused: true) == .upcoming)

        let started = PhaseDockReadiness(phase: "bible", mutation: .ready, approval: .blocked("Missing"), artifact: .missing, hasResults: true)
        #expect(!started.starts && !started.approves)
        #expect(started.message == PhaseDockReadiness.resultsMessage)
        #expect(PhaseDockReadiness(phase: "bible", mutation: .ready, approval: .blocked("Missing"), artifact: .missing).starts)
        let order = PhaseWorkOrderPresentation(phase: "bible", artifact: .missing, diagnostic: nil, approvable: false, hasResults: true)
        #expect(order.title.hasPrefix("Continue") && order.prompt.contains("keep the completed outputs"))
    }
}
