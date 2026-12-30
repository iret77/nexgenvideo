import NexGenEngine
import SwiftUI

extension PipelinePhasePresentation {
    /// The phase's glyph: outdated and needs-revision phases share the attention glyph.
    var glyphState: PhaseStatusGlyph.State {
        switch self {
        case .running: .running
        case .approved: .done
        case .outdated, .needsRevision, .unreadable, .checkFailed: .failed
        case .ready, .question, .paused: .needsApproval
        case .checking, .waiting, .incomplete, .notStarted: .current
        case .upcoming: .notStarted
        }
    }

    /// The word beside a workflow row. Only the current phase or one that needs the user carries one.
    func rowWord(phase: String) -> String? {
        switch self {
        case .notStarted: String(localized: "Start")
        case .unreadable, .checkFailed: String(localized: "Failed")
        case .ready: String(localized: "Review")
        case .question: String(localized: "Answer")
        case .paused: String(localized: "Paused")
        case .incomplete: String(localized: "Incomplete")
        case .checking: String(localized: "Checking…")
        case .waiting: String(localized: "Waiting")
        case .running:
            switch phase {
            case "brief", "treatment": String(localized: "Drafting")
            case "script": String(localized: "Writing")
            default: String(localized: "Working")
            }
        case .outdated: String(localized: "Outdated")
        case .needsRevision: String(localized: "Revise")
        case .approved, .upcoming: nil
        }
    }

    /// A question or a result to review says so at the point of work; a pause also names itself in the header.
    var showsHeaderChip: Bool { self == .paused || glyphState != .needsApproval }

    /// The state chip beside the shown phase's name.
    var chipText: String {
        switch self {
        case .ready: String(localized: "Ready for review")
        case .running: String(localized: "AI working")
        case .upcoming: String(localized: "Not started")
        default: label
        }
    }
}

extension EditorViewModel {
    var pendingInputReview: PipelinePhasePresentation? {
        guard projectState?.nextPhaseName == "render_review" else { return nil }
        switch renderReviewRun.state {
        case .awaitingApproval: return .question
        case .preparing, .running, .stopping: return .running
        case .idle, .interrupted, .failed, .completed: return nil
        }
    }

    /// The phase an active generation batch produces results for.
    var generatingPhase: String? {
        let coordinator = generationBatchCoordinator
        return coordinator.snapshots.first { $0.batch.id == coordinator.activeBatchID }?.batch.payload.phase
    }

    /// A phase's state as the workflow sidebar, the workspace header and VoiceOver report it.
    func phasePresentation(of phase: ProjectPhase, current: String?) -> PipelinePhasePresentation {
        let isCurrent = phase.phase == current
        if isCurrent, phase.phase == "render_review", let pendingInputReview { return pendingInputReview }
        let root = workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) }
        let running = root.flatMap { pipelinePhaseRunCoordinator.runningPhase(projectRoot: $0) } == phase.phase
            || agentService.currentTaskPhase == phase.phase || generatingPhase == phase.phase
        let readiness = phaseApprovalReadiness
        let layout = isCurrent ? PhaseDockLayout.resolve(phase: phase.phase,
            current: PhaseDockReadiness(phase: readiness.phase,
                mutation: root.flatMap { pipelinePhaseRunCoordinator.activeMutation(projectRoot: $0) }
                    .map(PhaseControlReadiness.busy) ?? readiness.mutation,
                approval: readiness.approval, artifact: readiness.artifact),
            settled: readiness.settled, saving: false) : nil
        if isCurrent, !running, agentService.pendingDialog != nil { return .question }
        return .resolve(phase: phase, isCurrent: isCurrent, isRunning: running, checking: layout?.checking == true,
                        waiting: layout?.waiting == true, ready: isCurrent && readiness.approval.isReady, artifact: layout?.stable?.artifact ?? .unknown,
                        paused: isCurrent && generationBatchCoordinator.pausedBatch(phase: phase.phase, projectID: projectId) != nil,
                        hasResults: isCurrent && generationBatchCoordinator.hasResults(phase: phase.phase, projectID: projectId))
    }
}

/// Colour roles of workflow state (#1344). Amber means "your turn" and marks only the phase glyph and the
/// point of work; red marks a problem; normal pending states stay neutral.
enum WorkflowTone: Equatable {
    case accent, accentMuted, track, neutral, success, yourTurn, problem

    func color(accent: Color) -> Color {
        switch self {
        case .accent: accent
        case .accentMuted: accent.opacity(AppTheme.Opacity.balanced)
        case .track: AppTheme.Background.prominentColor
        case .neutral: AppTheme.Text.secondaryColor
        case .success: AppTheme.Status.successColor
        case .yourTurn: AppTheme.Status.warningColor
        case .problem: AppTheme.Status.errorColor
        }
    }
}

/// The workflow's position for its sidebar header: "Step N of M", one segment per phase, and the one
/// state that needs attention.
struct WorkflowProgressSummary: Equatable {
    enum Attention: Equatable {
        case waitingForYou, aiWorking, complete

        /// The word beside "Step N of M". A step that waits for the user shows none: its row says "Answer" or "Review".
        var label: String? {
            switch self {
            case .waitingForYou: nil
            case .aiWorking: String(localized: "AI working")
            case .complete: String(localized: "Complete")
            }
        }

        var tone: WorkflowTone {
            switch self {
            case .waitingForYou: .neutral
            case .aiWorking: .accent
            case .complete: .success
            }
        }
    }

    /// A segment shows progress only; the phase row's glyph carries approval and problem states.
    static func segmentTone(_ state: PhaseStatusGlyph.State) -> WorkflowTone {
        switch state {
        case .done, .running: .accent
        case .current, .needsApproval, .failed: .accentMuted
        case .notStarted: .track
        }
    }

    let step: Int
    let total: Int
    let segments: [PhaseStatusGlyph.State]
    let attention: Attention?

    var stepText: String { String(localized: "Step \(step) of \(total)") }
    var approvedCount: Int { segments.filter { $0 == .done }.count }

    static func resolve(statuses: [PipelinePhasePresentation], currentIndex: Int?,
                        hostDecisionPending: Bool) -> Self {
        let total = statuses.count
        let attention: Attention? = if hostDecisionPending || statuses.contains(.ready) || statuses.contains(.paused) {
            .waitingForYou
        } else if statuses.contains(.running) {
            .aiWorking
        } else if total > 0, currentIndex == nil, statuses.allSatisfy({ $0 == .approved }) {
            .complete
        } else {
            nil
        }
        return Self(step: currentIndex.map { $0 + 1 } ?? total, total: total,
                    segments: statuses.map(\.glyphState), attention: attention)
    }
}

/// "Step N of M", the attention word and the segmented progress bar above the workflow's phases.
struct WorkflowProgressHeader: View {
    let summary: WorkflowProgressSummary
    @Environment(\.projectPalette) private var palette
    @Environment(\.interfaceScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                Text(summary.stepText)
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                Spacer(minLength: AppTheme.Spacing.sm)
                if let attention = summary.attention, let label = attention.label {
                    Text(label)
                        .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                        .foregroundStyle(attention.tone.color(accent: palette.accent))
                }
            }
            HStack(spacing: AppTheme.Spacing.xxs) {
                ForEach(Array(summary.segments.enumerated()), id: \.offset) { _, segment in
                    Capsule()
                        .fill(WorkflowProgressSummary.segmentTone(segment).color(accent: palette.accent))
                        .frame(maxWidth: .infinity)
                        .frame(height: AppTheme.ComponentSize.workflowProgressSegmentHeight * scale)
                        .shimmering(active: segment == .running && !reduceMotion)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(summary.stepText)
            .accessibilityValue(String(localized: "\(summary.approvedCount) of \(summary.total) approved"))
        }
    }
}
