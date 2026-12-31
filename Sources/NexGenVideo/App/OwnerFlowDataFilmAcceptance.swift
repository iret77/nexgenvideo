import AppKit
import Foundation
import NexGenEngine

/// The film data of the owner flows after the approved Render: film review, style review, save and reopen.
extension OwnerFlowData {
    static let wholeFilmObservation = "The complete native V2 film played from its first to last frame; picture and the intended source sound were checked."
    static let timingCoverageObservation = "Played both actual shots with the original song. The timing-only test shape continues across the cut; provider song audio is muted."

    static func cutObservation(_ cut: Int) -> String {
        "The actual cut at frame \(cut) and both adjacent pictures were played and accepted."
    }

    /// The whole-film finding and one finding per picture boundary, each over the frames the review played.
    static func filmFindings(_ snapshot: PipelineProductionSequenceReviewStore.Snapshot) -> [SequenceReviewFindingV1] {
        let fps = snapshot.input.edl.timebase.framesPerSecond, frames = snapshot.durationFrames
        func finding(_ scope: SequenceReviewScopeV1, _ start: Int, _ end: Int, _ evidence: String) -> SequenceReviewFindingV1 {
            .init(id: UUID().uuidString.lowercased(), scope: scope, category: .stateAndProps, severity: .info, shotIDs: [],
                startFrame: start, endFrame: end, evidence: evidence, recommendedAction: .accept,
                provenance: .init(kind: .nativeUser, reviewerID: "native-sequence-review"))
        }
        return [finding(.wholePlayback, 0, frames, wholeFilmObservation)] + snapshot.cutFrames.map { cut in
            finding(.adjacentPair, max(0, cut - Int(fps.rounded(.up))), min(frames, cut + Int(fps.rounded(.up))), cutObservation(cut))
        }
    }

    /// Every timing-only performance requirement, seen over the whole film.
    static func musicCoverage(_ snapshot: PipelineProductionSequenceReviewStore.Snapshot) throws -> [ProductionMusicCoverageObservationV2] {
        try snapshot.input.musicRequirements.map { requirement in
            guard requirement.id.hasPrefix("performance."), requirement.roleID == CoreReferenceInputSlotIDV1.audioTiming else {
                throw GateBlocked("This timing-only scenario cannot attest an untested performer or mouth requirement.")
            }
            return .init(id: requirement.id, visible: true, startFrame: 0, endFrame: snapshot.durationFrames, evidence: timingCoverageObservation)
        }
    }

    /// Every measured cut cleared, its intended light change with a reason; empty where the project has no cut checks.
    static func cutDecisions(_ snapshot: PipelineProductionSequenceReviewStore.Snapshot) -> [ProductionCutChecksV1.Cut] {
        snapshot.cuts.map {
            .init(cut: $0.cut, measurement: $0.measurement, verdict: .clear, lightChangeIntended: $0.measurement?.isLightJump == true,
                observation: cutObservation($0.cut.cutFrame))
        }
    }

    /// Film review: the review film of the current cut with its whole-film and boundary findings, recorded as the sheet does.
    static func reviewFilm(in context: Context) async throws {
        let editor = context.editor, root = context.dataRoot
        let snapshot = try await PipelineProductionSequenceReviewStore.capture(editor: editor)
        guard !snapshot.cutFrames.isEmpty else { throw GateBlocked("The owner film requires an actual picture boundary.") }
        let findings = filmFindings(snapshot)
        try await PipelineProductionSequenceReviewStore.save(snapshot: snapshot, adjacentPairCompleted: true,
            wholePlaybackCompleted: true, findings: findings, musicCoverage: try musicCoverage(snapshot),
            cuts: cutDecisions(snapshot), mirrors: snapshot.mirrors, editor: editor)
        let timeline = editor.timeline, resolver = editor.mediaResolver.snapshot()
        let review = try await Task.detached {
            try PipelineProductionSequenceReviewStore.requireCurrent(dataRoot: root, timeline: timeline, resolver: resolver)
        }.value
        guard review.findings.count == findings.count, review.wholePlaybackCompleted, review.adjacentPairCompleted else {
            throw GateBlocked("The recorded film review differs from its findings.")
        }
        await editor.refreshEngineState()
    }

    static func styleObservation(_ criterion: ResolvedProductionStyleCriterionV1, totalFrames: Int) -> String {
        "Frames 0–\(totalFrames): the full played cut uses simplified moving geometric source footage. Its deviation from ‘\(criterion.expected)’ is explicitly accepted for this deterministic fixture."
    }

    /// Style review of the current cut against every Production Design criterion.
    static func reviewStyle(in context: Context) async throws {
        let editor = context.editor, timeline = editor.timeline
        guard let snapshot = try await TimelineStyleReview.capture(timeline: timeline, resolver: editor.mediaResolver.snapshot()),
              !snapshot.style.criteria.isEmpty else { throw GateBlocked("The film has no required Production Design criteria.") }
        let findings = try snapshot.style.criteria.map { criterion -> TimelineStyleFinding in
            guard snapshot.targetsByCriterion[criterion.auditKey]?.isEmpty == false else {
                throw GateBlocked("No actual cut evidence supports the style criterion " + criterion.auditKey)
            }
            return TimelineStyleReview.makeFinding(criterion: criterion, result: .fail, acceptedDeviation: true,
                observation: styleObservation(criterion, totalFrames: timeline.totalFrames), snapshot: snapshot)
        }
        try await TimelineStyleReview.save(snapshot: snapshot, findings: findings, editor: editor)
        try TimelineStyleReview.requireCurrent(snapshot)
    }

    /// Saves the document, closes it and opens the package again in an editor session without a window.
    /// `configure` binds the reopened editor's providers before its session restores generations.
    static func saveAndReopen(_ context: Context, agentService: AgentService? = nil, configure: (EditorViewModel) -> Void,
                              executor: (EditorViewModel) -> ToolExecutor) async throws -> Context {
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                context.document.save(to: context.packageURL, ofType: VideoProject.typeIdentifier, for: .saveOperation) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
        } catch { context.document.close(); throw error }
        context.document.close()
        let reopened = try await VideoProject.load(from: context.packageURL, agentService: agentService)
        configure(reopened.editorViewModel)
        reopened.prepareEditorSession(presentation: .editorSession)
        await reopened.generationRestorationTask?.value
        guard let home = reopened.editorViewModel.workingRoot, let root = DataRootResolver.dataRoot(of: home) else {
            reopened.close()
            throw GateBlocked("The saved film could not reopen its working copy.")
        }
        await reopened.editorViewModel.refreshEngineState()
        return Context(document: reopened, packageURL: context.packageURL, dataRoot: root,
            executor: executor(reopened.editorViewModel), presentation: .editorSession)
    }

    /// The canonical planning, selection, film review and delivery files, by path and digest.
    nonisolated static func canonicalEvidence(dataRoot root: URL) throws -> [String: String] {
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: root)
        let board = try PlanningWriterIO.storyboard(dataRoot: root)
        let paths = [ScriptV1.currentPath, StoryboardV2.currentPath, StoryboardTimingV1.currentPath,
            ShotPlanningDraftV1.currentPath, ProductionPlanProjectionV1.versionPath(projection.header.revision),
            RenderReviewV1.currentPath, ProductionPlanAssemblyProofV1.relativePath, ProductionSequenceReviewV2.relativePath,
            PipelineLayout.gatesFile, TimelineStyleReview.relativePath] + board.timing.shots.flatMap { $0.moments.compactMap(\.asset).flatMap { [$0.image.path, $0.proof.path] } }
        return try Dictionary(uniqueKeysWithValues: Set(paths).map { ($0, try FileDigest.sha256(of: ProjectLocalFile.resolve($0, dataRoot: root))) })
    }
}
