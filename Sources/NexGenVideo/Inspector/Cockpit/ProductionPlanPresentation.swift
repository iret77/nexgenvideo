import Foundation
import NexGenEngine

enum ProductionPlanPresentation {
    struct Snapshot: Sendable, Equatable {
        let projection: ProductionPlanProjectionV1
        let draft: ShotPlanningDraftV1
        let storyboard: StoryboardBundleSnapshot
        let inventory: PipelineProductionPlanReadStore.Inventory
        let names: ProductionReferenceNames
        let continuity: Continuity

        /// Marked shots stop every change of the plan until they are repaired.
        var needsRepair: Bool { !inventory.problems.isEmpty }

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

        func scene(of shotID: String) -> Scene? { sceneIDByShot[shotID].flatMap { scenes[$0] } }

        /// What approving the Shot List also approves, in film order: skipped scene plans and directed jump cuts.
        struct Exception: Identifiable, Sendable, Equatable {
            let id: String
            let title: String
            let detail: String
        }

        func exceptions(_ shotIDs: [String]) -> [Exception] {
            var seen = Set<String>()
            return shotIDs.enumerated().flatMap { index, shotID -> [Exception] in
                var result: [Exception] = []
                if let scene = self.scene(of: shotID), let waiver = scene.waiver, seen.insert(scene.id).inserted {
                    result.append(.init(id: "scene." + scene.id, title: scene.title + " · " + String(localized: "Scene plan skipped by the director"), detail: waiver))
                }
                if let cut = cuts[shotID], let directed = cut.directed {
                    result.append(.init(id: "cut." + shotID, title: String(localized: "Before shot \(index + 1)") + " · " + cut.title, detail: directed))
                }
                return result
            }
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

    /// The current Shot List. A missing file or stale model marks its shots; a problem of the whole plan is thrown.
    static func load(dataRoot: URL) throws -> Snapshot? {
        do { return try loadCurrent(dataRoot: dataRoot) }
        catch {
            guard let shown = try? loadWithProblems(dataRoot: dataRoot) else { throw error }
            return shown
        }
    }

    /// Nil when no single shot explains why the plan cannot be used.
    private static func loadWithProblems(dataRoot: URL) throws -> Snapshot? {
        let board = try PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false)
        let plan = try ProductionPlanDisplayReadV1.read(dataRoot: dataRoot, storyboard: board)
        let inventory = try PipelineProductionPlanReadStore.shownInventory(plan, dataRoot: dataRoot)
        guard !inventory.problems.isEmpty else { return nil }
        return try snapshot(plan.projection, draft: plan.draft, board: board, inventory: inventory, dataRoot: dataRoot)
    }

    private static func loadCurrent(dataRoot: URL) throws -> Snapshot? {
        guard let projection = try projectionIfPresent(dataRoot: dataRoot) else { return nil }
        let board = try PlanningWriterIO.storyboard(dataRoot: dataRoot)
        let draft = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: board)
        try ProductionPlanProjectionValidatorV1.validate(projection, storyboard: board, draft: draft)
        let inventory = try PipelineProductionPlanReadStore.inventory(dataRoot: dataRoot)
        guard inventory.projection == projection else { throw ToolError("The Shot List changed. Reload it before reviewing.") }
        return try snapshot(projection, draft: draft, board: board, inventory: inventory, dataRoot: dataRoot)
    }

    private static func snapshot(_ projection: ProductionPlanProjectionV1, draft: ShotPlanningDraftV1, board: StoryboardBundleSnapshot,
                                 inventory: PipelineProductionPlanReadStore.Inventory, dataRoot: URL) throws -> Snapshot {
        let plan = try SceneContinuityPlanStoreV1.loadIfPresent(dataRoot: dataRoot)
        let waivers = try SceneContinuityPlanStoreV1.waivers(dataRoot: dataRoot)?.entries ?? []
        let titles = Dictionary(try PlanningWriterIO.script(dataRoot: dataRoot).scenes.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        return Snapshot(projection: projection, draft: draft, storyboard: board, inventory: inventory,
            names: try ProductionReferenceNames.bible(dataRoot: dataRoot),
            continuity: continuity(projection: projection, plan: plan, waivers: waivers, sceneTitles: titles, bible: try loadBible(dataRoot: dataRoot)))
    }

    static let costNote = String(localized: "Generation cost is not quoted in this plan. Each prepared generation request shows its estimate or an explicit unknown price before you approve generation.")

    /// What a shot's full length is: imported footage was not generated.
    static func nativeLengthLabel(_ mode: ExecutionSourceModeV1) -> String {
        mode == .imported ? String(localized: "Source length") : String(localized: "Generated duration")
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
    /// Nil until the Shot List has resolved the shot's picture.
    var picture: ProductionShotPicture?
    /// The Shot List reads its files again; production settings wait for the result.
    var reloading = false
    /// Raised by the inspector; the Shot List owns the settings sheet and opens it.
    var editRequest: UUID?

    var shot: ExecutionShotV1? { snapshot.projection.shots.first { $0.id == shotID } }
    var timing: ProductionPlanProjectionV1.ShotTiming? { snapshot.projection.timing(for: shotID) }
}

/// The picture that stands for a shot in the Shot List.
enum ProductionShotPicture: Equatable, Sendable {
    case frame(ProductionPicture)
    case sketch(ProductionPicture)
    case footage(ProductionPicture)
    case missing
    case unavailable(String)

    var content: ProductionPictureContent {
        switch self {
        case .frame(let picture), .sketch(let picture), .footage(let picture): .picture(picture)
        case .missing: .missing
        case .unavailable: .unavailable
        }
    }

    /// Names what the picture is, so a sketch is never taken for a frame.
    var name: String {
        switch self {
        case .frame: String(localized: "Start frame")
        case .sketch: String(localized: "Sketch")
        case .footage: String(localized: "Footage")
        case .missing: String(localized: "No picture yet")
        case .unavailable: String(localized: "Picture cannot be shown")
        }
    }

    static func resolve(frame: ProductionPicture?, sketch: ProductionPicture?, sketchProblem: String?,
                        footage: ProductionPicture?) -> Self {
        if let frame { return .frame(frame) }
        if let sketchProblem { return .unavailable(sketchProblem) }
        if let sketch { return .sketch(sketch) }
        return footage.map(Self.footage) ?? .missing
    }
}

/// One shot in the Shot List: its picture, its number and its time.
struct ProductionShotTile: Identifiable, Equatable, Sendable {
    let id: String
    let number: Int
    let sourceMode: ExecutionSourceModeV1
    let time: String
    /// Song time of the shot's start; nil without a matching song position.
    let songSeconds: Double?
    let picture: ProductionShotPicture
    var hasProblem = false

    var title: String { "Shot \(number)" }

    /// What help and VoiceOver add to the visible line: what the picture is and what a problem means.
    func description(_ shown: FilmTileView.Picture) -> [String] {
        let name = if case .unavailable = shown { ProductionShotPicture.unavailable("").name } else { picture.name }
        return hasProblem ? [name, ProductionPlanPresentation.problemConsequence] : [name]
    }
}

struct ProductionShotGroup: Identifiable, Equatable {
    let section: AnalysisSurfaceData.Section?
    let tiles: [ProductionShotTile]

    var id: String { tiles.first?.id ?? "" }
}

extension ProductionPlanPresentation {
    static let problemConsequence = String(localized: "This shot cannot be generated with its current plan.")

    /// Start and length on one line, such as "0:07 · 5 s".
    static func time(_ timing: ProductionPlanProjectionV1.ShotTiming, timebase: RationalTimebaseV1) -> String {
        "\(PackSurfaceFormat.position(timebase.seconds(for: timing.startTicks))) · \(duration(timebase.seconds(for: timing.durationTicks)))"
    }

    static func duration(_ seconds: Double) -> String { FilmTileView.duration(seconds) ?? "0 s" }

    /// The planned model by name. A loaded catalog without it says so; before that, an unknown model stays unnamed instead of showing its id.
    static func modelName(_ id: String, displayName: String, catalogLoaded: Bool) -> String? {
        guard displayName == id else { return displayName }
        return catalogLoaded ? String(localized: "Model no longer available") : nil
    }

    /// A length something has to match: hundredths show as soon as it does not last whole seconds.
    static func exactDuration(_ seconds: Double) -> String {
        hundredths(seconds.isFinite ? (seconds * 100).rounded() / 100 : 0)
    }

    /// A length something has to reach, never shown lower than what is checked.
    static func minimumDuration(_ seconds: Double) -> String {
        hundredths(seconds.isFinite ? (seconds * 100 - 1e-6).rounded(.up) / 100 : 0)
    }

    static func count(_ number: Int, _ noun: String) -> String { "\(number) \(noun)\(number == 1 ? "" : "s")" }

    private static func hundredths(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US_POSIX")))) s"
    }

    /// Every shot in film order; a filter leaves shots out but never renumbers the others.
    static func tiles(_ projection: ProductionPlanProjectionV1, board: StoryboardTimingV1, problems: Set<String>,
                      pictures: [String: ProductionShotPicture], source: ExecutionSourceModeV1? = nil) -> [ProductionShotTile] {
        projection.shots.enumerated().compactMap { index, shot in
            guard source == nil || shot.sourceMode == source else { return nil }
            let timing = projection.timing(for: shot.id)
            let song = projection.timebase == board.timebase
                ? timing.flatMap { StoryboardBoardPresentation.songSeconds($0.startTicks, timing: board) } : nil
            return ProductionShotTile(id: shot.id, number: index + 1, sourceMode: shot.sourceMode,
                time: timing.map { time($0, timebase: projection.timebase) } ?? "", songSeconds: song,
                picture: pictures[shot.id] ?? .missing, hasProblem: problems.contains(shot.id))
        }
    }

    /// Consecutive shots that start in the same song section, so the film order never changes. Without sections, one group.
    static func groups(_ tiles: [ProductionShotTile], song: StoryboardBoardSong?) -> [ProductionShotGroup] {
        var result: [ProductionShotGroup] = []
        for tile in tiles {
            let section = StoryboardBoardPresentation.section(at: tile.songSeconds, song: song)
            if let last = result.last, last.section == section {
                result[result.count - 1] = .init(section: section, tiles: last.tiles + [tile])
            } else {
                result.append(.init(section: section, tiles: [tile]))
            }
        }
        return result
    }

    /// The song sections, only from the analysis of exactly the track this Storyboard is timed to.
    static func song(_ snapshot: Snapshot, dataRoot: URL) -> StoryboardBoardSong? {
        StoryboardBoardSong.resolve(AnalysisSurfaceData.load(dataRoot: dataRoot), timing: snapshot.storyboard.timing, waveform: nil)
    }

    /// The approved start frame, else the sketch of the shot's first moment, else the still where its footage starts.
    static func pictures(_ snapshot: Snapshot, framesApproved: Bool, dataRoot: URL) -> [String: ProductionShotPicture] {
        ProductionPictureLoader.withCachedDigests {
            let projection = snapshot.projection
            let shown = sketches(snapshot.storyboard, dataRoot: dataRoot)
            return Dictionary(uniqueKeysWithValues: projection.shots.map { shot -> (String, ProductionShotPicture) in
                let frame = framesApproved
                    ? PipelineFrameContinuity.approvedFrame(shotID: shot.id, role: "start", projection: projection, dataRoot: dataRoot) : nil
                return (shot.id, ProductionShotPicture.resolve(
                    frame: frame.map { ProductionPicture(root: dataRoot, path: $0.path, sha256: $0.sha256) },
                    sketch: shown[shot.id]?.picture, sketchProblem: shown[shot.id]?.problem,
                    footage: footage(shot, projection: projection, dataRoot: dataRoot)))
            })
        }
    }

    /// What the Storyboard shows for each shot, before a Shot List exists.
    static func storyboardPictures(_ storyboard: StoryboardBundleSnapshot, dataRoot: URL) -> [String: ProductionShotPicture] {
        ProductionPictureLoader.withCachedDigests {
            sketches(storyboard, dataRoot: dataRoot).mapValues {
                ProductionShotPicture.resolve(frame: nil, sketch: $0.picture, sketchProblem: $0.problem, footage: nil)
            }
        }
    }

    /// The sketch of each shot's first moment, or why it cannot be shown.
    private static func sketches(_ storyboard: StoryboardBundleSnapshot, dataRoot: URL)
        -> [String: (picture: ProductionPicture?, problem: String?)] {
        // Later sketch assignments replace the Storyboard's own sketches; without them no sketch counts as current.
        let sketched = Result { try PipelineStoryboardSketchAssignments.apply(to: storyboard, dataRoot: dataRoot) }
        var result: [String: (picture: ProductionPicture?, problem: String?)] = [:]
        for shot in storyboard.timing.shots {
            switch sketched {
            case .success(let board):
                let moment = board.timing.shots.first { $0.id == shot.id }?.moments.first
                result[shot.id] = (picture: moment?.asset.map { ProductionPicture(root: dataRoot, path: $0.image.path, sha256: $0.image.sha256) },
                                   problem: moment.flatMap { board.sketchProblems[$0.id] })
            case .failure(let error):
                result[shot.id] = (picture: nil, problem: shot.moments.isEmpty ? nil : error.localizedDescription)
            }
        }
        return result
    }

    /// The footage of an imported or AI-enhanced shot with the range the plan selected from it.
    static func footage(_ shot: ExecutionShotV1, projection: ProductionPlanProjectionV1, dataRoot: URL) -> ProductionPicture? {
        guard let source = projection.source(for: shot.id), let range = footageRange(shot, projection: projection) else { return nil }
        return .init(root: dataRoot, path: source.path, sha256: source.sha256, range: range)
    }

    /// Footage by its role; several different files are numbered in film order.
    static func footageName(_ shot: ExecutionShotV1, projection: ProductionPlanProjectionV1) -> String? {
        guard let source = projection.source(for: shot.id) else { return nil }
        var paths: [String] = []
        for path in projection.shots.compactMap({ projection.source(for: $0.id)?.path }) where !paths.contains(path) { paths.append(path) }
        let role = ProductionReferenceNames.role(.sourceFootage)
        return paths.count > 1 ? "\(role) \((paths.firstIndex(of: source.path) ?? 0) + 1)" : role
    }

    /// Who is placed where and does what, one line per entry.
    static func blocking(_ shot: ExecutionShotV1, names: ProductionReferenceNames) -> String {
        shot.blocking.map { [names.subject($0.entityID), $0.relation, $0.performance].compactMap { $0 }.joined(separator: ": ") }
            .joined(separator: "\n")
    }

    static func provider(_ id: String) -> String {
        GenerationProvider(rawValue: id)?.displayName ?? String(localized: "Unknown")
    }

    static func footageRange(_ shot: ExecutionShotV1, projection: ProductionPlanProjectionV1) -> ProductionInputRange? {
        switch shot.sourceMode {
        case .generated: return nil
        case .imported:
            guard let timing = projection.timing(for: shot.id) else { return nil }
            return .init(timebase: projection.timebase, startTicks: timing.sourceInTicks, durationTicks: timing.durationTicks)
        case .aiEnhanced:
            guard let input = projection.sourceInputRanges.first(where: { $0.shotID == shot.id }),
                  input.source == projection.source(for: shot.id) else { return nil }
            return .init(timebase: input.timebase, startTicks: input.startTicks, durationTicks: input.durationTicks)
        }
    }

    /// "Wide, slow push in": the framing, then the movement in its own words when the plan has them.
    static func camera(_ camera: ExecutionCameraPlanV1) -> String {
        let named = camera.movementID.split(separator: ".").last.map(String.init)
        let movement = camera.movementDetail.flatMap { $0.isEmpty ? nil : $0 } ?? named
        let parts = [camera.framingID, movement].compactMap { $0 }.filter { !$0.isEmpty }
        return FramingDisplay.value(parts.joined(separator: ", "))
    }
}

/// Whether a shot's production settings can be edited now, and why not.
@MainActor
enum ProductionPlanEditing {
    static func unavailableReason(_ editor: EditorViewModel, home: URL?, loading: Bool, failed: Bool, marked: Bool) -> String? {
        if loading { return "Loading the Shot List before production settings can be edited." }
        if failed { return "Reload the Shot List before editing production settings." }
        if marked { return "Repair the marked shots before editing production settings." }
        guard home == editor.workingRoot, let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else {
            return "Open this production project and load its Shot List before editing settings."
        }
        if editor.agentService.isStreaming { return "Wait for the agent to finish before editing production settings." }
        if editor.agentService.isComposerBlocked { return "Complete or dismiss the agent decision before editing production settings." }
        _ = editor.pipelinePhaseExecution.snapshot
        if editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) != nil {
            return "Wait for the current production action to finish before editing settings."
        }
        if editor.projectState?.nextPhaseName == "shotlist" { return nil }
        if let phase = editor.projectState?.phases.first(where: { $0.phase == "shotlist" }), phase.approved && phase.approvalCurrent {
            return "Choose Revise Shot List in the workflow dock to change approved production settings."
        }
        if let phase = editor.projectState?.nextPhaseName {
            return "Complete \(PhaseDisplay.label(phase)) before editing Shot List production settings."
        }
        return "Load the current Shot List before editing production settings."
    }
}
