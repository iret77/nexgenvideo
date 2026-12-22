import Foundation
import NexGenEngine

enum PipelineReadinessPresentation {
    static func message(for requirement: PhaseArtifactFailure.Requirement, phase: String) -> String {
        let name = PhaseDisplay.label(phase)
        let missing: String = switch requirement {
        case .document: "a valid document with reference images for every subject"
        case .entities: "at least one character, group, or location"
        case .priorArtifacts: "the approved Brief, Production Design, and Storyboard"
        case .projectIdentity: "a document belonging to this project"
        case .style: "the approved Production Design style"
        case .lighting: "the approved lighting reference"
        case .referenceImages: "reference images that are available in this project"
        case .imageProvenance: "verified generation records or confirmed identities for its images"
        case .identityVariants: "valid links between identity variants and their references"
        case .locations: "all locations used in the Storyboard"
        case .locationViews: "the location views required by the Storyboard"
        case .characterViews: "the character views required by the Storyboard"
        case .props: "reference images for the props required by the Storyboard"
        }
        return "\(name) is incomplete: it needs \(missing)."
    }

    /// Names what still needs an approved image, in the words of the Bible or of Shot Planning.
    static func message(for missing: BibleAnchorCoverageV1.Missing, phase: String) -> String {
        let items = missing.gaps.map { gap -> String in
            let name = gap.isInBible ? gap.name : gap.name.replacingOccurrences(of: "_", with: " ")
            let kind = switch gap.kind {
            case .character: "character"
            case .location: "place"
            case .prop: "prop"
            case .state: "state"
            }
            return "\(name) (\(kind))"
        }
        return "\(PhaseDisplay.label(phase)) needs an approved image for " + items.joined(separator: ", ") + "."
    }

    static func message(for stage: NativeGateApprovalStage, phase: String) -> String {
        let name = PhaseDisplay.label(phase)
        return switch stage {
        case .phaseAccess: "\(name) needs its required input before approval."
        case .priorApprovals: "\(name) needs the preceding phases to be approved."
        case .artifact:
            switch phase {
            case "production_design": "Production Design is incomplete: finish its visual references and look, using the current approved Brief."
            case "shotlist": "Shot List is incomplete: finish its shots and production routes using the current approved plan and References."
            default: "\(name) is incomplete: finish its required content using the current approved inputs."
            }
        case .productionStyle: "Production Design needs a complete style record."
        case .treatment: "Treatment needs current story relationships."
        case .storyboard: "Storyboard needs current story relationships."
        case .frames: "Frames needs review against the approved production style."
        case .render: "Render needs approved takes for the current shots."
        case .executionPlan: "Shot List needs a matching execution plan."
        }
    }
}

enum PipelinePhasePresentation: Equatable {
    case running, approved, outdated, needsRevision, checking, waiting, ready, incomplete, upcoming, question, notStarted, unreadable

    static func resolve(phase: ProjectPhase, isCurrent: Bool, isRunning: Bool, checking: Bool = false,
                        waiting: Bool = false, ready: Bool, artifact: PhaseArtifactReadState = .unknown) -> Self {
        if isRunning { return .running }
        if phase.approvalCurrent { return .approved }
        if phase.approved { return .outdated }
        if phase.state == "needs_revision" { return .needsRevision }
        if isCurrent {
            if checking { return .checking }
            if waiting { return .waiting }
            switch artifact {
            case .missing: return .notStarted
            case .unreadable: return .unreadable
            case .unknown: return ready ? .ready : .checking
            case .readable: return ready ? .ready : .incomplete
            }
        }
        return .upcoming
    }

    var label: String {
        switch self {
        case .notStarted: "Not started"
        case .unreadable: "Failed"
        case .question: "Question from the AI"
        case .running: "In progress"
        case .approved: "Approved"
        case .outdated: "Approval outdated"
        case .needsRevision: "Needs revision"
        case .checking: "Checking"
        case .waiting: "Waiting"
        case .ready: "Ready for review"
        case .incomplete: "Incomplete"
        case .upcoming: "Upcoming"
        }
    }

    var symbol: String {
        switch self {
        case .notStarted: "circle.lefthalf.filled"
        case .unreadable: "exclamationmark.triangle.fill"
        case .question: "questionmark.circle"
        case .running: "circle.dotted.circle"
        case .approved: "checkmark.circle.fill"
        case .outdated, .needsRevision: "exclamationmark.triangle.fill"
        case .checking: "circle.dotted"
        case .waiting: "hourglass"
        case .ready: "checkmark.circle"
        case .incomplete: "circle.lefthalf.filled"
        case .upcoming: "circle"
        }
    }
}
