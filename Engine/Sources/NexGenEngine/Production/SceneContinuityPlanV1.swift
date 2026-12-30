import Foundation

/// Shot sizes, widest first.
public enum SceneFramingSizeV1: String, Codable, Sendable, CaseIterable {
    case extremeWide = "extreme_wide"
    case wide
    case full
    case medium
    case mediumCloseUp = "medium_close_up"
    case closeUp = "close_up"
    case extremeCloseUp = "extreme_close_up"
    /// One detail fills the frame; as tight as an extreme close-up.
    case insert

    // Half sizes: a medium close-up sits halfway between medium and close-up.
    private var halfSizes: Int {
        switch self {
        case .extremeWide: 0
        case .wide: 2
        case .full: 4
        case .medium: 6
        case .mediumCloseUp: 7
        case .closeUp: 8
        case .extremeCloseUp, .insert: 10
        }
    }

    /// True when a cut between the two sizes changes the picture by at least one full shot size.
    public func isFullSizeStep(to other: Self) -> Bool { abs(halfSizes - other.halfSizes) >= 2 }
}

/// Background people of one shot, derived from the ground plan and the lens coverage.
public struct SceneExtrasV1: Codable, Sendable, Equatable {
    public let count: Int
    public let place: String
    public let activity: String

    private enum CodingKeys: String, CodingKey { case count, place, activity }

    public init(count: Int, place: String, activity: String) {
        self.count = count
        self.place = place
        self.activity = activity
    }
}

/// A detail that belongs to one side of a subject's own body in every view.
public struct SceneFixedSideV1: Codable, Sendable, Equatable {
    public enum BodySide: String, Codable, Sendable, CaseIterable { case left, right }

    public let subjectID: String
    public let detail: String
    public let side: BodySide

    private enum CodingKeys: String, CodingKey {
        case subjectID = "subject_id"
        case detail
        case side
    }

    public init(subjectID: String, detail: String, side: BodySide) {
        self.subjectID = subjectID
        self.detail = detail
        self.side = side
    }
}

public struct SceneShotContinuityV1: Codable, Sendable, Equatable {
    public let shotID: String
    public let framingSize: SceneFramingSizeV1
    /// Where the camera stands on the ground plan.
    public let cameraPosition: String
    public let background: String
    public let extras: [SceneExtrasV1]
    public let fixedSides: [SceneFixedSideV1]

    private enum CodingKeys: String, CodingKey {
        case shotID = "shot_id"
        case framingSize = "framing_size"
        case cameraPosition = "camera_position"
        case background
        case extras
        case fixedSides = "fixed_sides"
    }

    public init(shotID: String, framingSize: SceneFramingSizeV1, cameraPosition: String, background: String,
                extras: [SceneExtrasV1] = [], fixedSides: [SceneFixedSideV1] = []) {
        self.shotID = shotID
        self.framingSize = framingSize
        self.cameraPosition = cameraPosition
        self.background = background
        self.extras = extras
        self.fixedSides = fixedSides
    }
}

public struct SceneContinuityV1: Codable, Sendable, Equatable {
    public let sceneID: String
    /// The place in words: landmarks, props, light sources, access, axis and routes.
    public let groundPlan: String
    /// Time of day, weather and light.
    public let timeAndLight: String
    /// One line per shot of the scene, in shot order.
    public let shots: [SceneShotContinuityV1]

    private enum CodingKeys: String, CodingKey {
        case sceneID = "scene_id"
        case groundPlan = "ground_plan"
        case timeAndLight = "time_and_light"
        case shots
    }

    public init(sceneID: String, groundPlan: String, timeAndLight: String, shots: [SceneShotContinuityV1]) {
        self.sceneID = sceneID
        self.groundPlan = groundPlan
        self.timeAndLight = timeAndLight
        self.shots = shots
    }
}

/// How one shot of the approved order hands over to the next.
public struct SceneBoundaryV1: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case cut, continuation, ellipsis }

    public let outgoingShotID: String
    public let incomingShotID: String
    public let kind: Kind
    /// The camera moves by about 30° or more around the subject, or to another place.
    public let changesCameraAngle: Bool
    /// What carries over and which phase of the action resumes.
    public let handover: String
    /// The director's words for a jump cut at exactly this cut.
    public let directedException: String?

    private enum CodingKeys: String, CodingKey {
        case outgoingShotID = "outgoing_shot_id"
        case incomingShotID = "incoming_shot_id"
        case kind
        case changesCameraAngle = "changes_camera_angle"
        case handover
        case directedException = "directed_exception"
    }

    public init(outgoingShotID: String, incomingShotID: String, kind: Kind, changesCameraAngle: Bool,
                handover: String, directedException: String? = nil) {
        self.outgoingShotID = outgoingShotID
        self.incomingShotID = incomingShotID
        self.kind = kind
        self.changesCameraAngle = changesCameraAngle
        self.handover = handover
        self.directedException = directedException
    }
}

/// The rows of a scene continuity plan before the host binds them to a Shot List.
public struct SceneContinuityDraftV1: Codable, Sendable, Equatable {
    public let scenes: [SceneContinuityV1]
    public let boundaries: [SceneBoundaryV1]

    private enum CodingKeys: String, CodingKey { case scenes, boundaries }

    public init(scenes: [SceneContinuityV1], boundaries: [SceneBoundaryV1]) {
        self.scenes = scenes
        self.boundaries = boundaries
    }
}

/// One continuity plan per scene, bound to the exact Shot List it was written with.
public struct SceneContinuityPlanV1: Codable, Sendable, Equatable {
    public static let schemaVersion = "scene-continuity-plan/v1"

    public let schema: String
    public let projectID: String
    /// Revision of the bound Shot List.
    public let planRevision: Int
    /// Hash of the bound Shot List file.
    public let planSHA256: String
    public let scenes: [SceneContinuityV1]
    public let boundaries: [SceneBoundaryV1]

    private enum CodingKeys: String, CodingKey {
        case schema
        case projectID = "project_id"
        case planRevision = "plan_revision"
        case planSHA256 = "plan_sha256"
        case scenes
        case boundaries
    }

    public init(schema: String = schemaVersion, projectID: String, planRevision: Int, planSHA256: String,
                scenes: [SceneContinuityV1], boundaries: [SceneBoundaryV1]) {
        self.schema = schema
        self.projectID = projectID
        self.planRevision = planRevision
        self.planSHA256 = planSHA256
        self.scenes = scenes
        self.boundaries = boundaries
    }

    public static func versionPath(_ planRevision: Int) -> String { "shotlist/scene-continuity-v\(planRevision).v1.json" }

    public var draft: SceneContinuityDraftV1 { .init(scenes: scenes, boundaries: boundaries) }

    /// The planned line of a shot, or nil when its scene has no entry.
    public func line(for shotID: String) -> SceneShotContinuityV1? {
        scenes.lazy.flatMap(\.shots).first { $0.shotID == shotID }
    }

    public func boundary(from outgoingShotID: String, to incomingShotID: String) -> SceneBoundaryV1? {
        boundaries.first { $0.outgoingShotID == outgoingShotID && $0.incomingShotID == incomingShotID }
    }

    /// Whether the shot size changes by a full step at this boundary; nil when one side has no planned line.
    public func hasFullSizeStep(at boundary: SceneBoundaryV1) -> Bool? {
        guard let outgoing = line(for: boundary.outgoingShotID), let incoming = line(for: boundary.incomingShotID) else { return nil }
        return outgoing.framingSize.isFullSizeStep(to: incoming.framingSize)
    }
}

public enum SceneContinuityPlanValidatorV1 {
    /// Scenes that need a plan or a waiver: every scene with a generated or AI-enhanced shot, in shot order.
    public static func requiredSceneIDs(_ projection: ProductionPlanProjectionV1) -> [String] {
        let scenes = sceneIDs(projection)
        var seen = Set<String>()
        return projection.shots.compactMap { shot in
            guard shot.sourceMode != .imported, let scene = scenes[shot.id], seen.insert(scene).inserted else { return nil }
            return scene
        }
    }

    /// Everything that keeps these rows from being the continuity plan of this Shot List, naming the affected rows.
    public static func problems(_ draft: SceneContinuityDraftV1?, projection: ProductionPlanProjectionV1,
                                waivedSceneIDs: Set<String>) -> [String] {
        let planned = Set(draft?.scenes.map(\.sceneID) ?? [])
        var out = requiredSceneIDs(projection).filter { !planned.contains($0) && !waivedSceneIDs.contains($0) }.map {
            "Scene \($0) has generated or AI-enhanced shots but no continuity plan. Add its ground plan, its time and light, and one line for each of its shots."
        }
        guard let draft else { return out }
        let order = projection.shots.map(\.id)
        let positions = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        func name(_ shotID: String) -> String { positions[shotID].map { "Shot \($0 + 1) (\(shotID))" } ?? "shot \(shotID)" }
        out += sceneProblems(draft.scenes, projection: projection, name: name)
        out += boundaryProblems(draft.boundaries, projection: projection, positions: positions,
                                unplannedSceneIDs: waivedSceneIDs.subtracting(planned), name: name)
        return out
    }

    private static func sceneProblems(_ scenes: [SceneContinuityV1], projection: ProductionPlanProjectionV1,
                                      name: (String) -> String) -> [String] {
        var out: [String] = []
        let known = Dictionary(grouping: projection.editorialBindings, by: \.sceneID).mapValues { $0.map(\.shotID) }
        var seen = Set<String>()
        for scene in scenes {
            guard seen.insert(scene.sceneID).inserted else { out.append("Scene \(scene.sceneID) has more than one entry."); continue }
            guard let expected = known[scene.sceneID] else { out.append("Scene \(scene.sceneID) is not in this Shot List."); continue }
            if blank(scene.groundPlan) { out.append("Scene \(scene.sceneID): describe the ground plan.") }
            if blank(scene.timeAndLight) { out.append("Scene \(scene.sceneID): state the time of day, weather and light.") }
            let actual = scene.shots.map(\.shotID)
            if actual != expected {
                let missing = expected.filter { !actual.contains($0) }
                let foreign = actual.filter { !expected.contains($0) }
                if !missing.isEmpty { out.append("Scene \(scene.sceneID) has no line for \(missing.map(name).joined(separator: ", ")).") }
                if !foreign.isEmpty { out.append("Scene \(scene.sceneID) lists \(foreign.map(name).joined(separator: ", ")), which belongs to another scene or Shot List.") }
                if missing.isEmpty, foreign.isEmpty { out.append("Scene \(scene.sceneID): list each shot once, in shot order.") }
            }
            for line in scene.shots { out += lineProblems(line, name: name(line.shotID)) }
        }
        return out
    }

    private static func lineProblems(_ line: SceneShotContinuityV1, name: String) -> [String] {
        var out: [String] = []
        if blank(line.cameraPosition) { out.append("\(name): state where the camera stands on the ground plan.") }
        if blank(line.background) { out.append("\(name): state what is behind the subject.") }
        if line.extras.contains(where: { $0.count < 1 || blank($0.place) || blank($0.activity) }) {
            out.append("\(name): every group of extras needs a count, a place and an activity. A shot without extras has an empty list.")
        }
        var details = Set<[String]>()
        for fixed in line.fixedSides {
            if blank(fixed.subjectID) || blank(fixed.detail) {
                out.append("\(name): a fixed side names the subject and the detail.")
            } else if namesCameraSide(fixed.detail) {
                out.append("\(name): a fixed side is the subject's own left or right, never a side of the camera or the frame (\(fixed.detail)).")
            } else if !details.insert([fixed.subjectID, folded(fixed.detail)]).inserted {
                out.append("\(name): \(fixed.subjectID) has more than one side for the same detail (\(fixed.detail)).")
            }
        }
        return out
    }

    private static func boundaryProblems(_ boundaries: [SceneBoundaryV1], projection: ProductionPlanProjectionV1,
                                         positions: [String: Int], unplannedSceneIDs: Set<String>,
                                         name: (String) -> String) -> [String] {
        var out: [String] = []
        var seen = Set<[String]>()
        for boundary in boundaries {
            let label = "\(name(boundary.outgoingShotID)) to \(name(boundary.incomingShotID))"
            guard let outgoing = positions[boundary.outgoingShotID], positions[boundary.incomingShotID] == outgoing + 1 else {
                out.append("\(label): these shots do not follow each other in the Shot List."); continue
            }
            guard seen.insert([boundary.outgoingShotID, boundary.incomingShotID]).inserted else {
                out.append("\(label): this boundary is listed more than once."); continue
            }
            if blank(boundary.handover) { out.append("\(label): state what carries over and which phase of the action resumes.") }
            if let exception = boundary.directedException {
                if blank(exception) { out.append("\(label): a directed exception holds the director's words. Omit it when the director gave none.") }
                if boundary.kind == .continuation { out.append("\(label): a continuation has no visible cut, so it takes no directed exception.") }
            }
            let chained = projection.chains.contains {
                $0.shotID == boundary.incomingShotID && $0.predecessorShotID == boundary.outgoingShotID
            }
            if boundary.kind == .continuation, !chained {
                out.append("\(label): only a shot chained to its predecessor in Shot Planning is a continuation. Use cut or ellipsis.")
            } else if boundary.kind != .continuation, chained {
                out.append("\(label): Shot Planning chains these shots without a visible cut. Use continuation.")
            }
        }
        let scenes = sceneIDs(projection)
        let order = projection.shots.map(\.id)
        for (outgoing, incoming) in zip(order, order.dropFirst()) where !seen.contains([outgoing, incoming]) {
            guard ![outgoing, incoming].contains(where: { scenes[$0].map(unplannedSceneIDs.contains) ?? false }) else { continue }
            out.append("\(name(outgoing)) to \(name(incoming)): this boundary has no row.")
        }
        return out
    }

    private static func sceneIDs(_ projection: ProductionPlanProjectionV1) -> [String: String] {
        Dictionary(projection.editorialBindings.map { ($0.shotID, $0.sceneID) }, uniquingKeysWith: { first, _ in first })
    }

    private static func blank(_ value: String) -> Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    static func folded(_ value: String) -> String {
        value.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func namesCameraSide(_ detail: String) -> Bool {
        let pattern = #"\b(camera|frame|screen|picture)[ -]?(left|right)\b|\b(left|right) (side )?of (the )?(camera|frame|screen|picture)\b|\b(nearest|closest|next|near|close)( to)? (the )?(camera|lens|viewer)\b"#
        return detail.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// The director's decision to skip the continuity plan of the named scenes, or to keep it after an earlier waiver.
public struct ScenePlanWaiverV1: Codable, Sendable, Equatable {
    public static let directorReviewer = "native-user"

    public let sceneIDs: [String]
    public let directorWords: String
    public let recordedAt: String
    public let reviewer: String
    /// True when the decision revokes an earlier waiver; absent in a waiver.
    public let revokesWaiver: Bool?

    private enum CodingKeys: String, CodingKey {
        case sceneIDs = "scene_ids"
        case directorWords = "director_words"
        case recordedAt = "recorded_at"
        case reviewer
        case revokesWaiver = "revokes_waiver"
    }

    public init(sceneIDs: [String], directorWords: String, recordedAt: String, reviewer: String = directorReviewer,
                revokesWaiver: Bool? = nil) {
        self.revokesWaiver = revokesWaiver
        self.sceneIDs = sceneIDs
        self.directorWords = directorWords
        self.recordedAt = recordedAt
        self.reviewer = reviewer
    }
}

/// Append-only log of the director's waivers and their revocations.
public struct ScenePlanWaiverLogV1: Codable, Sendable, Equatable {
    public static let schemaVersion = "scene-plan-waiver-log/v1"
    public static let relativePath = "shotlist/scene-plan-waivers.v1.json"

    public let schema: String
    public let entries: [ScenePlanWaiverV1]

    /// The waiver in force for each scene: the latest decision about a scene counts.
    public var inForce: [String: ScenePlanWaiverV1] {
        entries.reduce(into: [:]) { result, entry in
            for id in entry.sceneIDs { result[id] = entry.revokesWaiver == true ? nil : entry }
        }
    }
}

public enum SceneContinuityPlanStoreV1 {
    /// The continuity plan of the project's current Shot List. Nil without a Shot List, for a project on an
    /// older knowledge revision, and when the director waived every scene; consumers then use the Shot List alone.
    public static func loadIfPresent(dataRoot: URL) throws -> SceneContinuityPlanV1? {
        guard try applies(dataRoot: dataRoot),
              FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent("shotlist").path),
              let revision = try ProductionPlanningLineageV2.latestProjectionRevision(dataRoot: dataRoot) else { return nil }
        return try stored(planRevision: revision, dataRoot: dataRoot)
    }

    public static func load(dataRoot: URL) throws -> SceneContinuityPlanV1 {
        guard let plan = try loadIfPresent(dataRoot: dataRoot) else { throw GateBlocked("This Shot List has no scene continuity plan.") }
        return plan
    }

    /// Requires a complete plan or the director's waiver for every scene with generated or AI-enhanced shots.
    @discardableResult
    public static func requireCurrent(projection: ProductionPlanProjectionV1, dataRoot: URL) throws -> SceneContinuityPlanV1? {
        guard try applies(dataRoot: dataRoot) else { return nil }
        let plan = try stored(planRevision: projection.header.revision, dataRoot: dataRoot)
        if let plan, plan.projectID != projection.header.projectID { throw changed() }
        try require(plan?.draft, projection: projection, waivedSceneIDs: waivedSceneIDs(dataRoot: dataRoot))
        return plan
    }

    public static func require(_ draft: SceneContinuityDraftV1?, projection: ProductionPlanProjectionV1,
                               waivedSceneIDs: Set<String>) throws {
        let problems = SceneContinuityPlanValidatorV1.problems(draft, projection: projection, waivedSceneIDs: waivedSceneIDs)
        guard problems.isEmpty else {
            throw GateBlocked("The scene continuity plan is not complete for this Shot List:\n" + problems.joined(separator: "\n"))
        }
    }

    /// The plan and waiver files behind this Shot List, for lineage and audit inputs.
    public static func artifactPaths(projection: ProductionPlanProjectionV1, dataRoot: URL) throws -> [String] {
        guard try applies(dataRoot: dataRoot) else { return [] }
        return possiblePaths(projection: projection)
            .filter { FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent($0).path) }
    }

    static func possiblePaths(projection: ProductionPlanProjectionV1) -> [String] {
        [SceneContinuityPlanV1.versionPath(projection.header.revision), ScenePlanWaiverLogV1.relativePath]
    }

    /// The recorded waivers, or nil when the director never waived a plan.
    public static func waivers(dataRoot: URL) throws -> ScenePlanWaiverLogV1? {
        guard let log = try decoded(ScenePlanWaiverLogV1.self, at: ScenePlanWaiverLogV1.relativePath, dataRoot: dataRoot) else { return nil }
        guard log.schema == ScenePlanWaiverLogV1.schemaVersion, log.entries.allSatisfy(isComplete) else {
            throw GateBlocked("The scene plan waiver log is unreadable.")
        }
        return log
    }

    public static func waivedSceneIDs(dataRoot: URL) throws -> Set<String> {
        Set(try waivers(dataRoot: dataRoot)?.inForce.keys.map { $0 } ?? [])
    }

    /// Appends the director's decisions in one write and returns whether the log changed. Existing entries are never
    /// rewritten or removed; a waiver of waived scenes and a revocation without a waiver leave the log as it was.
    @discardableResult
    public static func record(_ decisions: [ScenePlanWaiverV1], dataRoot: URL) throws -> Bool {
        guard try applies(dataRoot: dataRoot) else {
            throw GateBlocked("This project's production knowledge has no scene continuity plan to waive.")
        }
        guard decisions.allSatisfy(isComplete) else {
            throw GateBlocked("A scene plan waiver needs the scenes it covers, the director's words and the date.")
        }
        let prior = try waivers(dataRoot: dataRoot)?.entries ?? []
        var log = ScenePlanWaiverLogV1(schema: ScenePlanWaiverLogV1.schemaVersion, entries: prior)
        for decision in decisions {
            let waived = Set(log.inForce.keys)
            let changes = decision.revokesWaiver == true ? !waived.isDisjoint(with: decision.sceneIDs)
                : !waived.isSuperset(of: decision.sceneIDs)
            if changes { log = ScenePlanWaiverLogV1(schema: log.schema, entries: log.entries + [decision]) }
        }
        guard log.entries.count > prior.count else { return false }
        let path = ScenePlanWaiverLogV1.relativePath as NSString
        let target = try ProjectLocalFile.ensureDirectory(path.deletingLastPathComponent, dataRoot: dataRoot)
            .appendingPathComponent(path.lastPathComponent, isDirectory: false)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(log).write(to: target, options: .atomic)
        return true
    }

    private static func isComplete(_ waiver: ScenePlanWaiverV1) -> Bool {
        func concrete(_ value: String) -> Bool { !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return !waiver.sceneIDs.isEmpty && Set(waiver.sceneIDs).count == waiver.sceneIDs.count
            && waiver.sceneIDs.allSatisfy(concrete) && concrete(waiver.directorWords) && concrete(waiver.recordedAt)
            && waiver.reviewer == ScenePlanWaiverV1.directorReviewer
    }

    private static func applies(dataRoot: URL) throws -> Bool {
        try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot).appliesEvidenceDoctrine
    }

    private static func stored(planRevision: Int, dataRoot: URL) throws -> SceneContinuityPlanV1? {
        let path = SceneContinuityPlanV1.versionPath(planRevision)
        guard let plan = try decoded(SceneContinuityPlanV1.self, at: path, dataRoot: dataRoot) else { return nil }
        guard plan.schema == SceneContinuityPlanV1.schemaVersion, plan.planRevision == planRevision,
              try plan.planSHA256 == FileDigest.sha256(of: ProjectLocalFile.resolve(
                ProductionPlanProjectionV1.versionPath(planRevision), dataRoot: dataRoot)) else { throw changed() }
        return plan
    }

    private static func decoded<T: Decodable>(_ type: T.Type, at path: String, dataRoot: URL) throws -> T? {
        let target = dataRoot.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: target.path) else {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: target.path)) != nil {
                throw ProjectLocalFileError.symbolicLink(path)
            }
            return nil
        }
        return try JSONDecoder().decode(type, from: Data(contentsOf: ProjectLocalFile.resolve(path, dataRoot: dataRoot)))
    }

    private static func changed() -> GateBlocked {
        GateBlocked("The scene continuity plan belongs to another version of this Shot List. Write the Shot List again with its plan.")
    }
}
