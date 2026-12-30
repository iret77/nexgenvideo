import Foundation
import Testing
@testable import NexGenVideo

@Suite("Workflow progress presentation")
struct WorkflowProgressPresentationTests {
    private let all: [PipelinePhasePresentation] = [.running, .approved, .outdated, .needsRevision, .checking,
                                                    .waiting, .ready, .incomplete, .upcoming, .notStarted, .unreadable, .question, .paused, .checkFailed]

    @Test("Every glyph state differs in shape and in what VoiceOver reads")
    func glyphStatesAreDistinct() {
        let states = PhaseStatusGlyph.State.allCases
        #expect(Set(states.map(\.accessibilityLabel)).count == states.count)
        let symbols = states.compactMap(\.symbol)
        #expect(Set(symbols).count == symbols.count)
        // Not started and running are drawn shapes; every other state has its own symbol.
        #expect(states.filter { $0.symbol == nil } == [.notStarted, .running])
    }

    @Test("Phase states map to the glyph a reader expects")
    func glyphMapping() {
        #expect(PipelinePhasePresentation.ready.glyphState == .needsApproval)
        #expect(PipelinePhasePresentation.approved.glyphState == .done)
        #expect(PipelinePhasePresentation.running.glyphState == .running)
        #expect(PipelinePhasePresentation.upcoming.glyphState == .notStarted)
        #expect(PipelinePhasePresentation.outdated.glyphState == .failed)
        #expect(PipelinePhasePresentation.needsRevision.glyphState == .failed)
        #expect(PipelinePhasePresentation.checkFailed.glyphState == .failed)
        for current in [PipelinePhasePresentation.incomplete, .checking, .waiting] {
            #expect(current.glyphState == .current)
        }
        // The current incomplete phase never looks like a phase that has not started.
        #expect(PipelinePhasePresentation.incomplete.glyphState != PipelinePhasePresentation.upcoming.glyphState)
    }

    @Test("Only the current or a blocked phase carries a word")
    func rowWords() {
        #expect(PipelinePhasePresentation.approved.rowWord(phase: "brief") == nil)
        #expect(PipelinePhasePresentation.upcoming.rowWord(phase: "brief") == nil)
        #expect(PipelinePhasePresentation.ready.rowWord(phase: "project_init") == "Review")
        #expect(PipelinePhasePresentation.running.rowWord(phase: "brief") == "Drafting")
        #expect(PipelinePhasePresentation.running.rowWord(phase: "script") == "Writing")
        #expect(PipelinePhasePresentation.running.rowWord(phase: "storyboard") == "Working")
        for status in all where status != .approved && status != .upcoming {
            #expect(status.rowWord(phase: "brief")?.isEmpty == false, "\(status)")
        }
        #expect(!all.compactMap { $0.rowWord(phase: "brief") }.contains("Upcoming"))
    }

    @Test("The header chip names the state in the mock's words")
    func chipText() {
        #expect(PipelinePhasePresentation.ready.chipText == "Ready for review")
        #expect(PipelinePhasePresentation.running.chipText == "AI working")
        #expect(PipelinePhasePresentation.upcoming.chipText == "Not started")
        #expect(PipelinePhasePresentation.incomplete.chipText == PipelinePhasePresentation.incomplete.label)
    }

    @Test("The summary counts the current step and asks for the user while an approval waits")
    func summaryWaitingForApproval() {
        let statuses: [PipelinePhasePresentation] = [.approved, .approved, .ready, .upcoming, .upcoming]
        let summary = WorkflowProgressSummary.resolve(statuses: statuses, currentIndex: 2, hostDecisionPending: false)
        #expect(summary.stepText == "Step 3 of 5")
        #expect(summary.attention == .waitingForYou)
        #expect(summary.segments == [.done, .done, .needsApproval, .notStarted, .notStarted])
        #expect(summary.approvedCount == 2)
    }

    @Test("Running work shows as AI working unless a decision waits; a finished workflow is complete")
    func summaryAttention() {
        let running = WorkflowProgressSummary.resolve(statuses: [.approved, .running, .upcoming], currentIndex: 1,
                                                      hostDecisionPending: false)
        #expect(running.attention == .aiWorking)
        let decision = WorkflowProgressSummary.resolve(statuses: [.approved, .running, .upcoming], currentIndex: 1,
                                                       hostDecisionPending: true)
        #expect(decision.attention == .waitingForYou)
        let incomplete = WorkflowProgressSummary.resolve(statuses: [.approved, .incomplete], currentIndex: 1,
                                                         hostDecisionPending: false)
        #expect(incomplete.attention == nil)
        let complete = WorkflowProgressSummary.resolve(statuses: [.approved, .approved], currentIndex: nil,
                                                       hostDecisionPending: false)
        #expect(complete.attention == .complete)
        #expect(complete.stepText == "Step 2 of 2")
        let outdated = WorkflowProgressSummary.resolve(statuses: [.approved, .outdated], currentIndex: nil,
                                                       hostDecisionPending: false)
        #expect(outdated.attention == nil)
    }

    @Test("Amber marks only the waiting phase glyph; the progress header and step header stay neutral (#1344)")
    func yourTurnColourStaysAtThePhaseGlyph() {
        for state in PhaseStatusGlyph.State.allCases {
            let tone = WorkflowProgressSummary.segmentTone(state)
            #expect(tone != .yourTurn && tone != .problem, "\(state)")
        }
        #expect(WorkflowProgressSummary.segmentTone(.needsApproval) == WorkflowProgressSummary.segmentTone(.current))
        #expect(WorkflowProgressSummary.Attention.waitingForYou.label == nil)
        for attention in [WorkflowProgressSummary.Attention.waitingForYou, .aiWorking, .complete] {
            #expect(attention.tone != .yourTurn, "\(attention)")
        }
    }

    @Test("A step that waits for the user shows no status chip in its header, in every step")
    func waitingStepHasNoHeaderChip() {
        #expect(!PipelinePhasePresentation.question.showsHeaderChip)
        #expect(!PipelinePhasePresentation.ready.showsHeaderChip)
        for status in all where status != .question && status != .ready {
            #expect(status.showsHeaderChip, "\(status)")
        }
    }

    @Test("A paused batch reads as the user's decision in the header, the row and the summary")
    func pausedPhase() {
        let paused = PipelinePhasePresentation.paused
        #expect(paused.glyphState == .needsApproval && paused.rowWord(phase: "bible") == "Paused")
        #expect(paused.showsHeaderChip && paused.chipText == "Generation paused")
        #expect(WorkflowProgressSummary.resolve(statuses: [.approved, .paused, .upcoming], currentIndex: 1,
                                                hostDecisionPending: false).attention == .waitingForYou)
    }

    @Test("A clean analysis names no problem; a degraded one names exactly one, most serious first")
    func analysisProblemOnlyForDegradedResults() {
        #expect(AnalysisHeaderProblem.resolve(hasBeatGrid: true, canonicalStructure: true, needsReview: false, reducedEvidence: false) == nil)
        #expect(AnalysisHeaderProblem.resolve(hasBeatGrid: false, canonicalStructure: false, needsReview: true, reducedEvidence: true) == .noBeatGridOrSections)
        #expect(AnalysisHeaderProblem.resolve(hasBeatGrid: false, canonicalStructure: true, needsReview: true, reducedEvidence: true) == .noBeatGrid)
        #expect(AnalysisHeaderProblem.resolve(hasBeatGrid: true, canonicalStructure: false, needsReview: false, reducedEvidence: true) == .unresolvedStructure)
        #expect(AnalysisHeaderProblem.resolve(hasBeatGrid: true, canonicalStructure: true, needsReview: true, reducedEvidence: false) == .uncertainBoundaries)
        #expect(AnalysisHeaderProblem.resolve(hasBeatGrid: true, canonicalStructure: true, needsReview: false, reducedEvidence: true) == .reducedEvidence)
    }

    @Test("An open question leads the step column; approvals keep their place below the result")
    func questionLeadsTheStep() {
        #expect(ProductionCenterContent.dockLeadsContent(.dialog))
        for owner in [AgentSurfaceState.DockOwner.gateApproval, .spendApproval, .storyChoice, .handover, .repairRecovery, .backendRecovery, .composer] {
            #expect(!ProductionCenterContent.dockLeadsContent(owner), "\(owner)")
        }
    }
}
