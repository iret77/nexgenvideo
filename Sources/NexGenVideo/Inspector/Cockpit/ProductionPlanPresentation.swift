import Foundation
import NexGenEngine

enum ProductionPlanPresentation {
    struct Snapshot: Sendable, Equatable {
        let projection: ProductionPlanProjectionV1
        let draft: ShotPlanningDraftV1
        let storyboard: StoryboardBundleSnapshot
        let inventory: PipelineProductionPlanReadStore.Inventory
        let continuity: Continuity

        func number(_ id: String) -> Int? { projection.shots.firstIndex { $0.id == id }.map { $0 + 1 } }
    }

    /// The scene continuity plan as the director reads it; empty for projects without one.
    struct Continuity: Sendable, Equatable {
        struct Scene: Sendable, Equatable {
            let id: String
            let title: String
            let groundPlan: String?
            let timeAndLight: String?
            /// The director's words when the plan of this scene was skipped.
            let waiver: String?
        }

        /// What happens between a shot and the one before it.
        struct Cut: Sendable, Equatable {
            let title: String
            let change: String?
            let handover: String
            let directed: String?
        }

        struct Line: Sendable, Equatable {
            let view: String
            let background: String
            let extras: [String]
            let fixedSides: [String]
        }

        var scenes: [String: Scene] = [:]
        var sceneIDByShot: [String: String] = [:]
        /// Keyed by the incoming shot.
        var cuts: [String: Cut] = [:]
        var lines: [String: Line] = [:]

        /// The scenes that begin with these shots, keyed by the first shown shot of each scene.
        func openings(_ shotIDs: [String]) -> [String: Scene] {
            var seen = Set<String>()
            var result: [String: Scene] = [:]
            for id in shotIDs {
                guard let sceneID = sceneIDByShot[id], seen.insert(sceneID).inserted, let scene = scenes[sceneID] else { continue }
                result[id] = scene
            }
            return result
        }
    }

    static func continuity(projection: ProductionPlanProjectionV1, plan: SceneContinuityPlanV1?, waivers: [ScenePlanWaiverV1],
                           sceneTitles: [String: String], bible: Bible?) -> Continuity {
        guard plan != nil || !waivers.isEmpty else { return .init() }
        var result = Continuity()
        for binding in projection.editorialBindings {
            let id = binding.sceneID, title = sceneTitles[id] ?? id
            result.sceneIDByShot[binding.shotID] = id
            guard result.scenes[id] == nil else { continue }
            if let scene = plan?.scenes.first(where: { $0.sceneID == id }) {
                result.scenes[id] = .init(id: id, title: title, groundPlan: scene.groundPlan, timeAndLight: scene.timeAndLight, waiver: nil)
            } else if let waiver = waivers.first(where: { $0.sceneIDs.contains(id) }) {
                result.scenes[id] = .init(id: id, title: title, groundPlan: nil, timeAndLight: nil, waiver: waiver.directorWords)
            }
        }
        guard let plan else { return result }
        for line in plan.scenes.flatMap(\.shots) {
            result.lines[line.shotID] = .init(view: sizeLabel(line.framingSize) + " · " + line.cameraPosition, background: line.background,
                extras: line.extras.map { "\($0.count) · \($0.place) · \($0.activity)" },
                fixedSides: line.fixedSides.map { fixed in
                    let name = bible?.name(of: fixed.subjectID) ?? fixed.subjectID
                    let side = fixed.side == .left ? String(localized: "own left side") : String(localized: "own right side")
                    return "\(name): \(fixed.detail) · \(side)"
                })
        }
        for boundary in plan.boundaries { result.cuts[boundary.incomingShotID] = cut(boundary, plan: plan) }
        return result
    }

    static func cut(_ boundary: SceneBoundaryV1, plan: SceneContinuityPlanV1) -> Continuity.Cut {
        let title = switch boundary.kind {
        case .cut: String(localized: "Cut")
        case .ellipsis: String(localized: "Cut with a time jump")
        case .continuation: String(localized: "Continues without a cut")
        }
        var changes: [String] = []
        if boundary.kind != .continuation {
            if let outgoing = plan.line(for: boundary.outgoingShotID)?.framingSize, let incoming = plan.line(for: boundary.incomingShotID)?.framingSize {
                changes.append(outgoing == incoming ? String(localized: "Same shot size (\(sizeLabel(incoming)))")
                    : String(localized: "\(sizeLabel(outgoing)) to \(sizeLabel(incoming))"))
            }
            changes.append(boundary.changesCameraAngle ? String(localized: "New camera angle") : String(localized: "Same camera angle"))
        }
        return .init(title: title, change: changes.isEmpty ? nil : changes.joined(separator: " · "), handover: boundary.handover,
            directed: boundary.directedException.map { String(localized: "Jump cut. Approving this Shot List allows it, with this reason: \($0)") })
    }

    static func sizeLabel(_ size: SceneFramingSizeV1) -> String {
        switch size {
        case .extremeWide: String(localized: "Extreme wide")
        case .wide: String(localized: "Wide")
        case .full: String(localized: "Full")
        case .medium: String(localized: "Medium")
        case .mediumCloseUp: String(localized: "Medium close-up")
        case .closeUp: String(localized: "Close-up")
        case .extremeCloseUp: String(localized: "Extreme close-up")
        case .insert: String(localized: "Insert")
        }
    }

    static func projectionIfPresent(dataRoot: URL) throws -> ProductionPlanProjectionV1? {
        let directory = dataRoot.appendingPathComponent("shotlist")
        guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw ToolError("The Shot List folder cannot be read safely. Restore it before continuing.")
        }
        guard try FileManager.default.contentsOfDirectory(atPath: directory.path).contains(where: { $0.hasSuffix(".v5.yaml") }) else { return nil }
        return try ProductionPlanningLineageV2.projection(dataRoot: dataRoot)
    }

    static func load(dataRoot: URL) throws -> Snapshot? {
        guard let projection = try projectionIfPresent(dataRoot: dataRoot) else { return nil }
        let board = try PlanningWriterIO.storyboard(dataRoot: dataRoot)
        let draft = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: board)
        try ProductionPlanProjectionValidatorV1.validate(projection, storyboard: board, draft: draft)
        let inventory = try PipelineProductionPlanReadStore.inventory(dataRoot: dataRoot)
        guard inventory.projection == projection else { throw ToolError("The Shot List changed. Reload it before reviewing.") }
        let plan = try SceneContinuityPlanStoreV1.loadIfPresent(dataRoot: dataRoot)
        let waivers = try SceneContinuityPlanStoreV1.waivers(dataRoot: dataRoot)?.entries ?? []
        let titles = Dictionary(try PlanningWriterIO.script(dataRoot: dataRoot).scenes.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        return Snapshot(projection: projection, draft: draft, storyboard: board, inventory: inventory,
            continuity: continuity(projection: projection, plan: plan, waivers: waivers, sceneTitles: titles, bible: try loadBible(dataRoot: dataRoot)))
    }

    static func sourceLabel(_ mode: ExecutionSourceModeV1) -> String {
        switch mode {
        case .generated: "Generated"
        case .imported: "Imported footage"
        case .aiEnhanced: "AI-enhanced footage"
        }
    }
}

struct ProductionPlanSelection: Equatable {
    let home: URL
    let snapshot: ProductionPlanPresentation.Snapshot
    let shotID: String

    var shot: ExecutionShotV1? { snapshot.projection.shots.first { $0.id == shotID } }
    var timing: ProductionPlanProjectionV1.ShotTiming? { snapshot.projection.timing(for: shotID) }
}
