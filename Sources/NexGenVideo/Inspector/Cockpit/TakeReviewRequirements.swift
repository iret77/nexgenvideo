import Foundation
import NexGenEngine

/// Take evidence of knowledge 3.8.2: a take is accepted only when every result the approved plan requires
/// of its shot was seen in it.
extension TakeReview {
    /// One result the approved plan requires of a shot.
    struct Requirement: Codable, Sendable, Equatable {
        enum Kind: String, Codable, Sendable { case acceptance, fixedSide }
        let kind: Kind
        let id: String
        let requirement: String
        let severity: String

        fileprivate var identity: [String] { [kind.rawValue, id, requirement] }
    }

    enum RequirementVerdict: String, Codable, Sendable { case open, seen, missing }

    struct RequirementResult: Codable, Sendable, Equatable {
        let requirement: Requirement
        var verdict: RequirementVerdict = .open
        var observation = ""
        var startSeconds = 0.0
        var endSeconds = 0.0
        /// True for a result every frame of its range shows, such as composition or light, false for an action.
        var holdsThroughout = false

        /// Whether the row can be stored: an undecided row as it is, a decided one with its observation and range.
        func isRecordable(duration: Double) -> Bool {
            verdict == .open || !observation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && startSeconds.isFinite && endSeconds.isFinite && startSeconds >= 0
                && endSeconds > startSeconds && endSeconds <= duration
        }

        /// An action needs all of its frames; a side-bound detail and a result that holds throughout are proved
        /// by any frame of their range.
        var needsWholeRange: Bool { requirement.kind == .acceptance && !holdsThroughout }

        /// Whether the used frames still show the result.
        func survives(in used: IndexSet, frameSeconds: Double) -> Bool {
            let shown = TakeReview.frames(startSeconds..<endSeconds, frameSeconds: frameSeconds)
            return needsWholeRange ? used.contains(integersIn: shown) : used.intersects(integersIn: shown)
        }

        var payload: [String: Any] {
            ["kind": requirement.kind.rawValue, "id": requirement.id, "requirement": requirement.requirement,
             "severity": requirement.severity, "verdict": verdict.rawValue, "observation": observation,
             "start_seconds": startSeconds, "end_seconds": endSeconds,
             "holds_throughout": !needsWholeRange]
        }
    }

    enum State: String, Sendable { case accepted, rejected, open, planChanged = "plan_changed" }

    var state: State {
        if planChanged { return .planChanged }
        if rejectedAxis != nil { return .rejected }
        return findings.count == Pass.allCases.count && (requirements ?? []).allSatisfy { $0.verdict == .seen } ? .accepted : .open
    }

    var isDecided: Bool { state == .accepted || state == .rejected }

    /// The one pass this take fails on, as the iteration policy counts it. A missing action is a timing
    /// failure and a detail on the wrong side a continuity failure.
    var rejectedAxis: Pass? {
        if let missing = requirements?.first(where: { $0.verdict == .missing }) {
            return missing.requirement.kind == .fixedSide ? .continuity : .timing
        }
        return findings.first { $0.verdict == .rejected }?.pass
    }

    /// The required results of a shot in the current plan, or nil where the project's knowledge asks for none.
    static func requiredResults(shotID: String, dataRoot: URL) throws -> [Requirement]? {
        try requiredResults(dataRoot: dataRoot)(shotID)
    }

    /// The same for any number of shots, from one read of the plan.
    static func requiredResults(dataRoot: URL) throws -> (String) throws -> [Requirement]? {
        guard try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot).appliesEvidenceDoctrine else { return { _ in nil } }
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot)
        return { try requiredResults(shotID: $0, projection: projection, dataRoot: dataRoot) }
    }

    static func requiredResults(shotID: String, projection: ProductionPlanProjectionV1, dataRoot: URL) throws -> [Requirement]? {
        guard try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot).appliesEvidenceDoctrine else { return nil }
        let acceptance = projection.shots.first { $0.id == shotID }?.acceptance ?? []
        let line = try SceneContinuityPlanStoreV1.loadIfPresent(dataRoot: dataRoot)?
            .scenes.flatMap(\.shots).first { $0.shotID == shotID }
        let fixedSides = line?.fixedSides ?? []
        let bible = fixedSides.isEmpty ? nil : try loadBible(dataRoot: dataRoot)
        let actions = acceptance.map { Requirement(kind: .acceptance, id: $0.id, requirement: $0.requirement, severity: $0.severity) }
        let sides = fixedSides.map { fixed -> Requirement in
            let subject = bible?.name(of: fixed.subjectID) ?? fixed.subjectID
            return Requirement(kind: .fixedSide, id: "\(fixed.subjectID)/\(fixed.detail)/\(fixed.side.rawValue)",
                requirement: "\(fixed.detail), on \(subject)'s own \(fixed.side.rawValue) side", severity: "error")
        }
        return actions + sides
    }

    /// This review against the current plan. New, removed or reworded requirements make it stale.
    func checked(against current: [Requirement]?) -> Self {
        guard let current else { return self }
        var review = self
        review.planChanged = requirements.map { Set($0.map(\.requirement.identity)) } != Set(current.map(\.identity))
        return review
    }

    static func validate(_ findings: [Finding], requirements: [RequirementResult]?, duration: Double) throws {
        guard let requirements else { return try validate(findings, duration: duration) }
        // An unfinished review keeps the passes recorded so far.
        if !findings.isEmpty { try validate(findings, duration: duration, unfinished: true) }
        guard Set(requirements.map(\.requirement.identity)).count == requirements.count, duration.isFinite, duration > 0,
              requirements.allSatisfy({ $0.isRecordable(duration: duration) }) else {
            throw ToolError(String(localized: "Every required result you decide needs an observation and a valid range within the take."))
        }
    }

    /// Whether these results and passes can be saved. A review without any decision is worth saving only when it takes
    /// recorded decisions back.
    static func canSave(_ requirements: [RequirementResult], findings: [Finding], duration: Double, over recorded: TakeReview?) -> Bool {
        func decides(_ requirements: [RequirementResult], _ findings: [Finding]) -> Bool {
            requirements.contains { $0.verdict != .open } || !findings.isEmpty
        }
        return requirements.allSatisfy { $0.isRecordable(duration: duration) }
            && (decides(requirements, findings) || recorded.map { decides($0.requirements ?? [], $0.findings) } == true)
    }

    /// Every frame a nonempty interval touches. Only computing error is rounded away, never a part of a frame.
    static func frames(_ interval: Range<Double>, frameSeconds: Double) -> Range<Int> {
        let rounding = 0.0001
        let first = Int((interval.lowerBound / frameSeconds + rounding).rounded(.down))
        let end = Int((interval.upperBound / frameSeconds - rounding).rounded(.up))
        return first..<max(first + 1, end)
    }

    /// `rangeProblem(review:usedSeconds:frameSeconds:)` for one interval; `tolerance` is the length of one frame.
    static func rangeProblem(review: TakeReview?, startSeconds: Double, endSeconds: Double, tolerance: Double) -> String? {
        rangeProblem(review: review, usedSeconds: endSeconds > startSeconds ? [startSeconds..<endSeconds] : [], frameSeconds: tolerance)
    }

    /// Why these source intervals of the take, together, cannot stand for the shot, naming the requirement, or nil.
    static func rangeProblem(review: TakeReview?, usedSeconds: [Range<Double>], frameSeconds: Double) -> String? {
        guard let review, review.state != .planChanged, let results = review.requirements,
              !results.contains(where: { $0.verdict == .open }) else {
            return String(localized: "Decide every result required in this shot in the take review before using a part of the take.")
        }
        if let missing = results.first(where: { $0.verdict == .missing }) {
            return String(localized: "“\(missing.requirement.requirement)” is missing in this take, so no part of it can stand for the shot.")
        }
        let intervals = usedSeconds.filter { !$0.isEmpty }
        var used = IndexSet()
        for interval in intervals { used.insert(integersIn: frames(interval, frameSeconds: frameSeconds)) }
        guard let cut = results.first(where: { !$0.survives(in: used, frameSeconds: frameSeconds) }) else { return nil }
        guard !intervals.isEmpty else {
            return String(localized: "“\(cut.requirement.requirement)” is not shown, because no part of this take is used.")
        }
        let parts = intervals.map(seconds).joined(separator: ", ")
        let problem = String(localized: "The used part of the take cuts off “\(cut.requirement.requirement)”. It is seen at \(seconds(cut.startSeconds..<cut.endSeconds)) s, but only \(parts) s are used. Choose a source range that contains it.")
        return cut.needsWholeRange ? problem + " "
            + String(localized: "If every frame there shows it, such as composition or light, say so in the take review.") : problem
    }

    // Three digits keep a missing frame visible in the message.
    private static func seconds(_ interval: Range<Double>) -> String {
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...3))
        return interval.lowerBound.formatted(style) + "–" + interval.upperBound.formatted(style)
    }

    /// The part of a whole take the assembly uses for its shot.
    struct FilmRange: Sendable, Equatable {
        let startSeconds: Double
        let endSeconds: Double
        let frameSeconds: Double

        init?(shotID: String, projection: ProductionPlanProjectionV1) {
            guard let timing = projection.timing(for: shotID) else { return nil }
            startSeconds = projection.timebase.seconds(for: timing.sourceInTicks)
            endSeconds = projection.timebase.seconds(for: timing.sourceInTicks) + projection.timebase.seconds(for: timing.durationTicks)
            frameSeconds = Double(projection.timebase.fpsDenominator) / Double(projection.timebase.fpsNumerator)
        }

        func problem(for review: TakeReview) -> String? {
            TakeReview.rangeProblem(review: review, startSeconds: startSeconds, endSeconds: endSeconds, tolerance: frameSeconds)
        }
    }
}

extension Bible {
    /// The readable name of a character, ensemble, prop or location.
    func name(of entityID: String) -> String? {
        switch lookupId(entityID) {
        case .character(let value): value.name
        case .ensemble(let value): value.name
        case .prop(let value): value.name
        case .location(let value): value.name
        case nil: nil
        }
    }
}
