import Foundation
import NexGenEngine

struct GateArtifactFingerprint: Equatable, Sendable {
    let path: String
    let sha256: String
    let lineageSHA256: String?
    var phase: String? = nil

    func matches(dataRoot: URL) -> Bool {
        if phase == "shotlist" {
            guard let plan = try? ProductionPlanningLineageV2.projection(dataRoot: dataRoot),
                  path == ProductionPlanProjectionV1.versionPath(plan.header.revision) else { return false }
        }
        guard let url = try? ProjectLocalFile.resolve(path, dataRoot: dataRoot),
              (try? FileDigest.sha256(of: url)) == sha256 else { return false }
        let lineage = try? FileDigest.sha256(of: PipelineLayout.url(PipelineLayout.lineageFile, in: dataRoot))
        return lineage == lineageSHA256
    }
}

/// Host-recorded approval history. `untracked` marks a gate change the host could not fingerprint,
/// so no later comparison may claim to know the last approved version.
struct GateApprovalEvidence: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case approved
        case rewound
        case untracked
    }

    let kind: Kind
    /// Affected phases; nil means every phase.
    let phases: [String]?
    var sha256: String? = nil
    var text: String? = nil
    var reason: String? = nil
    let recordedAt: Date

    func affects(_ phase: String) -> Bool { phases?.contains(phase) ?? true }
}

/// The host-recorded approval of the same phase that preceded this request.
struct GatePriorApproval: Equatable, Sendable {
    let sha256: String
    let revisionReason: String?
    var text: String? = nil
}

struct PhaseReopenRequest: Equatable, Sendable {
    static let maxLength = 100
    let change: String
    let reason: String

    /// `viewIDs` are the project's own location views; a hyphenated one reads like prose, so it is only found by name.
    init(change: String, reason: String, viewIDs: Set<String> = []) throws {
        self.change = try Self.sentence(change, field: "change", viewIDs: viewIDs)
        self.reason = try Self.sentence(reason, field: "reason", viewIDs: viewIDs)
    }

    private static func sentence(_ value: String, field: String, viewIDs: Set<String>) throws -> String {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let identifiers = [
            #"[_/\\`\r\n]|[\p{L}\d]\.\p{L}|\p{L}\.\d"#,
            #"(?i)\b(?:[a-z]{1,4}|beat|shot|step|scene|phase|version|rev|revision|artifact)[-:#]?\d+[\p{L}\d-]*\b"#,
            #"(?i)\b(?:step|beat|phase|version|revision|rev|artifact|v)\s*[-:#]?\s*\d+|#\d+"#,
            #"(?i)\b(?:artifacts?|schema|yaml|json|sha256)\b"#,
            #"\p{L}-\d|\p{L}\d+-\p{L}"#,
            #"\b\p{Ll}{2,}\p{Lu}\p{Ll}"#,
        ]
        let words = Set(text.split { !($0.isLetter || $0.isNumber || $0 == "-") }.map(String.init))
        guard text.count <= maxLength, text.contains(where: { $0.isLetter }),
              !identifiers.contains(where: { text.range(of: $0, options: .regularExpression) != nil }),
              words.filter({ $0.contains("-") }).isDisjoint(with: viewIDs) else {
            throw ToolError("Rewrite rewind.\(field) in plain language in at most \(maxLength) characters. Omit internal IDs, keys, file names and versions. Call rewind again.")
        }
        return text.last.map { ".!?。！？".contains($0) } == true ? text : text + "."
    }
}

/// A durable user decision that outlives the requesting gate tool call.
struct GateApproval: Identifiable, Equatable, Sendable {
    enum PriorComparison: Equatable, Sendable {
        case identical
        case changed(revisionReason: String?)
    }

    enum Action: Equatable, Sendable {
        case approve
        case rewind(gatesSHA256: String, phases: [String])
        case setState(GateState)

        static func == (lhs: Action, rhs: Action) -> Bool {
            switch (lhs, rhs) {
            case (.rewind(let a, let ap), .rewind(let b, let bp)):
                return a == b && ap == bp
            case (.approve, .approve):
                return true
            case (.setState(let lhsState), .setState(let rhsState)):
                return lhsState.rawValue == rhsState.rawValue
            default:
                return false
            }
        }
    }

    let id: String
    /// The raw phase key (e.g. `brief`), exactly as written to gates.yaml.
    let phase: String
    /// The human phase name, resolved via `PhaseDisplay.label` — never the raw snake_case id.
    let phaseLabel: String
    /// The notes the agent proposed to attach on approval, if any.
    let notes: String?
    let reopen: PhaseReopenRequest?
    let dataRoot: URL?
    let action: Action
    let declaredPack: String?
    let declaredBinding: ProjectPackBinding?
    let declaredProductionContract: HostProductionContractBinding?
    let sourceToolName: String
    let sourceToolUseID: String?
    let sourceHostStateID: UUID
    let sourceHostTurnReference: AgentHostTurnReference?
    /// Set only for an in-app turn that can be resumed automatically.
    let sessionId: UUID?
    let artifactFingerprint: GateArtifactFingerprint?
    var priorApproval: GatePriorApproval?
    var priorChanges: ArtifactLineDiff.Result?
    /// The numbered file the fingerprinted artifact mirrors, e.g. `treatment/v2.md`.
    var versionedArtifactPath: String?

    init(
        phase: String,
        notes: String? = nil,
        reopen: PhaseReopenRequest? = nil,
        dataRoot: URL? = nil,
        action: Action = .approve,
        declaredPack: String? = nil,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?,
        sourceToolName: String = ToolName.approveGate.rawValue,
        sourceToolUseID: String? = nil,
        sourceHostStateID: UUID = UUID(),
        sourceHostTurnReference: AgentHostTurnReference? = nil,
        sessionId: UUID? = nil,
        artifactFingerprint: GateArtifactFingerprint? = nil,
        id: String = UUID().uuidString
    ) {
        self.id = id
        self.artifactFingerprint = artifactFingerprint
        self.phase = phase
        self.phaseLabel = PhaseDisplay.label(phase)
        self.reopen = reopen
        self.notes = reopen.map { $0.change + " " + $0.reason } ?? notes
        self.dataRoot = dataRoot
        self.action = action
        self.declaredPack = declaredPack
        self.declaredBinding = declaredBinding
        self.declaredProductionContract = declaredProductionContract
        self.sourceToolName = sourceToolName
        self.sourceToolUseID = sourceToolUseID
        self.sourceHostStateID = sourceHostStateID
        self.sourceHostTurnReference = sourceHostTurnReference
        self.sessionId = sessionId
    }

    var isRewind: Bool {
        if case .rewind = action { return true }
        return false
    }

    var resetPhases: [String]? {
        if case .rewind(_, let phases) = action { return phases }
        return nil
    }

    var version: Int? { (versionedArtifactPath ?? artifactFingerprint?.path).flatMap(PhaseArtifactVersion.number(inPath:)) }

    /// The phase with its version where the phase has one, e.g. "Treatment v2".
    var versionedPhaseLabel: String { version.map { "\(phaseLabel) v\($0)" } ?? phaseLabel }

    var decisionTitle: String { isRewind ? "Reopen \(phaseLabel)" : "Approve \(versionedPhaseLabel)" }

    var reopenSummary: String? {
        guard isRewind, let reopen else { return nil }
        let phases = (resetPhases ?? [phase]).map(PhaseDisplay.label).joined(separator: ", ")
        return String(localized: "\(reopen.change) \(reopen.reason) Choose Reopen to allow changes. You’ll approve \(phases) again. Nothing generated is lost. Choose Keep \(phaseLabel) to leave all approvals in place.")
    }

    var priorComparison: PriorComparison? {
        guard !isRewind, let priorApproval, let current = artifactFingerprint?.sha256 else { return nil }
        return priorApproval.sha256 == current
            ? .identical
            : .changed(revisionReason: priorApproval.revisionReason)
    }

    func scoped(to sessionId: UUID?) -> GateApproval {
        var scoped = GateApproval(
            phase: phase,
            notes: notes,
            reopen: reopen,
            dataRoot: dataRoot,
            action: action,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract,
            sourceToolName: sourceToolName,
            sourceToolUseID: sourceToolUseID,
            sourceHostStateID: sourceHostStateID,
            sourceHostTurnReference: sourceHostTurnReference,
            sessionId: sessionId,
            artifactFingerprint: artifactFingerprint,
            id: id
        )
        scoped.priorApproval = priorApproval
        scoped.priorChanges = priorChanges
        scoped.versionedArtifactPath = versionedArtifactPath
        return scoped
    }

    /// Latest host-recorded approval of `phase`, plus the reason of a later revision that reset it.
    static func priorApproval(
        phase: String,
        in evidence: [GateApprovalEvidence]
    ) -> GatePriorApproval? {
        var revisionReason: String?
        for entry in evidence.sorted(by: { $0.recordedAt < $1.recordedAt }).reversed() where entry.affects(phase) {
            switch entry.kind {
            case .untracked:
                return nil
            case .rewound:
                if revisionReason == nil { revisionReason = entry.reason }
            case .approved:
                guard let sha256 = entry.sha256 else { return nil }
                return GatePriorApproval(sha256: sha256, revisionReason: revisionReason, text: entry.text)
            }
        }
        return nil
    }

    /// Line changes against the prior approval, when both texts are host-verified.
    static func priorChanges(prior: GatePriorApproval?, fingerprint: GateArtifactFingerprint?, dataRoot: URL?)
        -> ArtifactLineDiff.Result? {
        guard let prior, let old = prior.text, let fingerprint, prior.sha256 != fingerprint.sha256,
              let new = ArtifactLineDiff.verifiedText(path: fingerprint.path, sha256: fingerprint.sha256,
                  dataRoot: dataRoot) else { return nil }
        return ArtifactLineDiff.changes(old: old, new: new)
    }

    func matchesRequest(_ other: GateApproval) -> Bool {
        artifactFingerprint == other.artifactFingerprint
            && phase == other.phase
            && notes == other.notes
            && reopen == other.reopen
            && dataRoot == other.dataRoot
            && action == other.action
            && declaredPack == other.declaredPack
            && declaredBinding == other.declaredBinding
            && declaredProductionContract == other.declaredProductionContract
            && sourceToolName == other.sourceToolName
            && sessionId == other.sessionId
    }

    /// The two gate states that MEAN approval — the only ones an agent tool surfaces a user
    /// confirmation for. `.needsRevision` / `.pending` are not approvals and write straight through.
    static func isApproval(_ state: GateState) -> Bool {
        switch state {
        case .approved, .approvedWithNotes: return true
        case .pending, .needsRevision: return false
        }
    }
}

struct GateApprovalRequest: Equatable, Sendable {
    let approval: GateApproval
    let isNew: Bool
    let matchesRequestedApproval: Bool
}

/// The user's decision on a surfaced gate approval. Only `.approved` writes the gate.
enum GateDecision: Equatable, Sendable {
    case approved
    /// Later, or Keep it for a rewind: closes the request without starting an AI turn.
    case declined
    /// One operation: closes the request and hands the user's verbatim note to its origin.
    case changesRequested(note: String)
    /// Closes a request whose artifact changed after it was asked.
    case dismissed
}

/// A decision on an external MCP client's approval request, returned once by its next gate read.
struct ExternalGateDecision: Equatable, Sendable {
    let requestID: String
    let phase: String
    let decision: String
    let note: String?
    let message: String
}

/// Version numbers come from numbered artifact files (`v3.md`); a `current` mirror maps to the numbered file with its bytes.
enum PhaseArtifactVersion {
    static func number(inPath path: String) -> Int? {
        let name = (path as NSString).lastPathComponent
        guard name.hasPrefix("v") else { return nil }
        let digits = name.dropFirst().prefix { $0.isNumber }
        guard !digits.isEmpty, name.dropFirst(1 + digits.count).first == "." else { return nil }
        return Int(digits)
    }

    /// Nil when no numbered file has the shown bytes; an unreadable folder or file throws.
    static func versionedPath(_ path: String, dataRoot: URL) throws -> String? {
        if number(inPath: path) != nil { return path }
        let name = (path as NSString).lastPathComponent
        guard name.hasPrefix("current.") else { return nil }
        let directory = (path as NSString).deletingLastPathComponent
        let suffix = String(name.dropFirst("current".count))
        let folder = PipelineLayout.url(directory, in: dataRoot)
        let current: Data
        do { current = try Data(contentsOf: PipelineLayout.url(path, in: dataRoot)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        let entries = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let numbered = entries.compactMap { entry -> (Int, String)? in
            guard entry.hasSuffix(suffix), let n = number(inPath: entry),
                  entry == "v\(n)\(suffix)" else { return nil }
            return (n, entry)
        }.sorted { $0.0 > $1.0 }
        guard let latest = numbered.first,
              try Data(contentsOf: folder.appendingPathComponent(latest.1)) == current else { return nil }
        return directory.isEmpty ? latest.1 : directory + "/" + latest.1
    }

    /// The shown version of a versioned phase artifact; nil for phases without versions.
    static func current(phase: String, dataRoot: URL) throws -> Int? {
        switch phase {
        case "treatment": try versionedPath(PipelineLayout.treatmentCurrentFile, dataRoot: dataRoot).flatMap(number(inPath:))
        case "script": try versionedPath(ScriptV1.currentPath, dataRoot: dataRoot).flatMap(number(inPath:))
        case "storyboard": try versionedPath(StoryboardV2.currentPath, dataRoot: dataRoot).flatMap(number(inPath:))
        case "shotlist": try? ProductionPlanningLineageV2.projection(dataRoot: dataRoot).header.revision
        default: nil
        }
    }
}
