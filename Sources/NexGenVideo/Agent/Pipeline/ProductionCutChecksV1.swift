import Foundation
import NexGenEngine

/// The reviewer's decision at every picture cut of one exact review film. Stored once per recorded film review and
/// read only through the reference in that review's head.
struct ProductionCutChecksV1: Codable, Sendable, Equatable {
    static let schemaVersion = "production-cut-checks/v1"

    enum Verdict: String, Codable, Sendable, CaseIterable { case open, clear, reject }

    enum Blocker: String, Sendable, Equatable {
        case undecided = "no decision, or a light change without a reason"
        case rejected = "rejected"
        case unmeasured = "not measured"
        case nearDuplicate = "pictures almost identical without the director's exception"
        case lightJump = "light jumps without a planned or confirmed change"
    }

    struct Cut: Codable, Sendable, Equatable, Identifiable {
        let cut: ProductionPictureCut
        let measurement: ProductionCutMeasurement?
        var verdict = Verdict.open
        /// The reviewer states that the light change is intended; the observation gives the reason.
        var lightChangeIntended = false
        var observation = ""

        var id: Int { cut.id }

        /// Everything that keeps this cut from being clear. A clean measurement never replaces the verdict.
        func blockers(plan: SceneContinuityPlanV1?) -> [Blocker] {
            guard verdict != .reject else { return [.rejected] }
            guard let measurement else { return [.unmeasured] }
            var blockers: [Blocker] = []
            if verdict == .open || (needsReason(plan: plan) && observation.isBlank) { blockers.append(.undecided) }
            if measurement.isNearDuplicate, !cut.mayRepeatThePicture(plan: plan) { blockers.append(.nearDuplicate) }
            if measurement.isLightJump, !cut.changesLight(plan: plan), !lightChangeIntended { blockers.append(.lightJump) }
            return blockers
        }

        /// An unplanned light jump the reviewer calls intended needs the reason in words.
        func needsReason(plan: SceneContinuityPlanV1?) -> Bool {
            lightChangeIntended && measurement?.isLightJump == true && !cut.changesLight(plan: plan)
        }

        /// Undecided and measured without any flag, planned or not, so it can be cleared together with others like it.
        var isUnremarkable: Bool {
            guard verdict == .open, let measurement else { return false }
            return !measurement.isNearDuplicate && !measurement.isLightJump
        }

        /// False while only a change to the film or its approved plan can clear this cut.
        func canBeCleared(plan: SceneContinuityPlanV1?) -> Bool {
            guard let measurement else { return false }
            return !measurement.isNearDuplicate || cut.mayRepeatThePicture(plan: plan)
        }

        /// A decision that can be recorded: clear without a blocker, or rejected with what was seen.
        func isDecided(plan: SceneContinuityPlanV1?) -> Bool {
            verdict == .reject ? !observation.isBlank : blockers(plan: plan).isEmpty
        }
    }

    /// What a horizontal flip can break in the shot itself and against its neighbours.
    enum MirrorPoint: String, Codable, Sendable, CaseIterable {
        case faces, text, handedness, geography
        case lightSide = "light_side"
        case screenDirection = "screen_direction"
    }

    struct Mirror: Codable, Sendable, Equatable, Identifiable {
        let clip: ProductionMirroredClip
        var harmless: [MirrorPoint] = []
        var observation = ""

        var id: String { clip.clipID }
        var isAnswered: Bool { Set(harmless) == Set(MirrorPoint.allCases) && !observation.isBlank }
    }

    let schema: String
    let projectID: String
    let inputFingerprint: String
    let reel: CanonicalArtifactReferenceV1
    let edl: CanonicalArtifactReferenceV1
    let cuts: [Cut]
    let mirrors: [Mirror]
    let reviewedAt: String
    let supersedes: CanonicalArtifactReferenceV1?

    init(projectID: String, inputFingerprint: String, reel: CanonicalArtifactReferenceV1, edl: CanonicalArtifactReferenceV1,
         cuts: [Cut], mirrors: [Mirror], reviewedAt: String, supersedes: CanonicalArtifactReferenceV1? = nil) {
        schema = Self.schemaVersion
        self.projectID = projectID
        self.inputFingerprint = inputFingerprint
        self.reel = reel
        self.edl = edl
        self.cuts = cuts
        self.mirrors = mirrors
        self.reviewedAt = reviewedAt
        self.supersedes = supersedes
    }

    func isDecided(plan: SceneContinuityPlanV1?) -> Bool {
        cuts.allSatisfy { $0.isDecided(plan: plan) } && mirrors.allSatisfy(\.isAnswered)
    }

    /// What keeps the film review incomplete, in the order of the film.
    func openPoints(plan: SceneContinuityPlanV1?) -> [String] {
        var points: [String] = []
        for row in cuts {
            let blockers = row.blockers(plan: plan)
            guard !blockers.isEmpty else { continue }
            points.append("cut at frame \(row.cut.cutFrame): " + blockers.map(\.rawValue).joined(separator: ", "))
        }
        if mirrors.contains(where: { !$0.isAnswered }) { points.append("a mirrored shot has unanswered points") }
        return points
    }

    /// Binds the rows to the exact reviewed film and its picture cuts; with `requireClear` every row must be clear.
    func validate(review: ProductionSequenceReviewV2, scope: ProductionCutScope, requireClear: Bool) throws {
        guard schema == Self.schemaVersion, projectID == review.projectID, inputFingerprint == review.inputFingerprint,
              reel == review.reel, edl == review.edl, reviewedAt == review.reviewedAt,
              cuts.map(\.cut) == scope.cuts, mirrors.map(\.clip) == scope.mirrored,
              cuts.allSatisfy({ $0.measurement?.isValid ?? true }) else {
            throw GateBlocked("The recorded cut checks belong to another film. Build the review film and check its cuts again.")
        }
        guard requireClear else { return }
        guard scope.lostResults.isEmpty else {
            throw GateBlocked("The film review is not complete. " + scope.lostResults.map(\.message).joined(separator: " "))
        }
        let open = openPoints(plan: scope.plan)
        guard open.isEmpty else {
            throw GateBlocked("The film review is not complete. Check these cuts in Film review: " + open.joined(separator: "; ") + ".")
        }
    }

    /// A rejected cut of the same film becomes clear only with a new observation.
    func requireRetainedRejections(from previous: ProductionCutChecksV1?, history: [Int: String] = [:]) throws {
        let recorded = (previous?.cuts ?? []).filter { $0.verdict == .reject }.map { ($0.cut.cutFrame, $0.observation) }
        for (frame, observation) in recorded + history.sorted(by: { $0.key < $1.key }).map({ ($0.key, $0.value) }) {
            guard let current = cuts.first(where: { $0.cut.cutFrame == frame }),
                  current.verdict == .reject
                    || (!current.observation.isBlank && current.observation != observation) else {
                throw GateBlocked("Describe what you see now at frame \(frame) before clearing this rejected cut.")
            }
        }
    }

    /// Undecided rows for a newly built film. A cut the reviewer rejected in this same film stays rejected, also when
    /// only the film review's `history` still says so.
    static func rows(cuts: [ProductionPictureCut], measurements: [ProductionCutMeasurement?], previous: ProductionCutChecksV1?,
                     history: [Int: String] = [:]) -> [Cut] {
        zip(cuts, measurements).map { cut, measurement in
            var row = Cut(cut: cut, measurement: measurement)
            if let observation = history[cut.cutFrame]
                ?? previous?.cuts.first(where: { $0.cut == cut && $0.verdict == .reject })?.observation {
                row.verdict = .reject
                row.observation = observation
            }
            return row
        }
    }

    /// The mirrored clips of a rebuilt film keep what was written about them; their points are confirmed again.
    static func mirrors(_ rebuilt: [Mirror], keeping previous: [Mirror]) -> [Mirror] {
        rebuilt.map { row in
            var row = row
            if row.observation.isBlank { row.observation = previous.first { $0.clip == row.clip }?.observation ?? "" }
            return row
        }
    }

    private static let directory = "reviews/sequence/cuts/archive"

    static func reference(_ bytes: Data) -> CanonicalArtifactReferenceV1 {
        PlanningWriterIO.reference(directory + "/" + FileDigest.sha256(of: bytes) + ".v1.json",
            id: "production-cut-checks", role: "host.production-cut-checks", bytes: bytes)
    }

    /// The exact record a film review is bound to.
    static func load(_ bound: CanonicalArtifactReferenceV1, dataRoot: URL) throws -> ProductionCutChecksV1 {
        guard let bytes = try? Data(contentsOf: ProjectLocalFile.requireHash(bound.sha256, at: bound.path, dataRoot: dataRoot)),
              reference(bytes) == bound else {
            throw GateBlocked("The recorded cut checks of this film are missing or damaged. Build the review film again and decide every cut.")
        }
        return try JSONDecoder().decode(ProductionCutChecksV1.self, from: bytes)
    }

    /// The newest record of one film input that can still be read. It carries earlier rejections into the next
    /// record even when the bound one is lost; it never completes a review.
    static func newestReadable(fingerprint: String, projectID: String,
                               dataRoot: URL) -> (checks: ProductionCutChecksV1, reference: CanonicalArtifactReferenceV1)? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dataRoot.appendingPathComponent(directory).path)) ?? []
        var records: [(checks: ProductionCutChecksV1, reference: CanonicalArtifactReferenceV1)] = []
        for name in names {
            let path = directory + "/" + name
            guard let bytes = try? Data(contentsOf: ProjectLocalFile.resolve(path, dataRoot: dataRoot)), reference(bytes).path == path,
                  let checks = try? JSONDecoder().decode(ProductionCutChecksV1.self, from: bytes), checks.schema == schemaVersion,
                  checks.projectID == projectID, checks.inputFingerprint == fingerprint else { continue }
            records.append((checks, reference(bytes)))
        }
        let superseded = Set(records.compactMap { $0.checks.supersedes?.sha256 })
        return records.filter { !superseded.contains($0.reference.sha256) }.max { $0.checks.reviewedAt < $1.checks.reviewedAt }
    }
}

extension ProductionPictureCut {
    /// The director's words when the approved scene plan allows a jump cut at exactly this cut.
    func directedException(plan: SceneContinuityPlanV1?) -> String? { boundary(in: plan)?.directedException }

    /// A continuation starts on its predecessor's last picture by plan, so a repeated picture is expected there.
    func mayRepeatThePicture(plan: SceneContinuityPlanV1?) -> Bool {
        directedException(plan: plan) != nil || boundary(in: plan)?.kind == .continuation
    }

    /// The approved scene plan changes the time or the place at this cut.
    func changesLight(plan: SceneContinuityPlanV1?) -> Bool {
        guard let plan, let outgoingShotID, let incomingShotID else { return false }
        if boundary(in: plan)?.kind == .ellipsis { return true }
        func scene(_ shotID: String) -> String? { plan.scenes.first { $0.shots.contains { $0.shotID == shotID } }?.sceneID }
        return scene(outgoingShotID) != scene(incomingShotID)
    }

    private func boundary(in plan: SceneContinuityPlanV1?) -> SceneBoundaryV1? {
        guard !isInsideShot, let outgoingShotID, let incomingShotID else { return nil }
        return plan?.boundary(from: outgoingShotID, to: incomingShotID)
    }
}

private extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
