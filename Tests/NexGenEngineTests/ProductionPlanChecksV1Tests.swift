import Foundation
import Testing
@testable import NexGenEngine

/// Eight shots at two places in two song sections, 100 BPM, 16:9 live action: a plan the checks have nothing to say about.
struct PlanSketch {
    struct Shot {
        var seconds = 3.0
        var gapBefore = 0.0
        var scene = "scene-a"
        var size: String
        var view: String
        var composition: String
        var action: String
        var startState = "The room is quiet"
        var beats = 1
        var movement = CameraMovement.static
        var imported = false
        var still = false
        var firstFrame = true
        var lastFrame = false
        var continues = false
        var demandIDs: [String] = []
        var risks: [String] = []
        var rescue: String?
        var story: NarrativeBeat? = .performance
        var shows: [ContinuityRowV1.Appearance]? = [PlanSketch.mara, PlanSketch.hall]
        var ends: [ContinuityRowV1.Appearance] = []
        /// Length of the generated take and where the used part starts in it.
        var takeSeconds: Double?
        var trim = 0.0
        var aspectRatio: String?
        var pose: String? = "Sings to the camera"
        var relation = "Beside the piano"
        var references: [ProductionPlanFactsV1.BoundReference] = []
        var route = ProductionRouteDisciplineV1(maximumVisibleCharacters: 3, maximumDurationSeconds: 15, maximumReferences: 9,
            minimumDurationSeconds: 2, aspectRatios: ["16:9", "9:16"], takesLastFrame: true)
    }

    static let mara = ContinuityRowV1.Appearance(kind: .character, entityID: "mara")
    static let noa = ContinuityRowV1.Appearance(kind: .character, entityID: "noa")
    static let choir = ContinuityRowV1.Appearance(kind: .ensemble, entityID: "choir")
    static let hall = ContinuityRowV1.Appearance(kind: .location, entityID: "hall")
    static let roof = ContinuityRowV1.Appearance(kind: .location, entityID: "roof")

    var mode = Mode.beat
    var briefMode: Mode?
    var medium = VisualMedium.liveActionRealistic
    var profiles: Set<ProductionProfileID> = [.generativeFilm]
    var tail = 0.0
    var bpm: Double? = 100
    /// Shot counts of the song sections in order; empty for a project without music.
    var sections = [4, 4]
    var pattern: ProductionPlanFactsV1.DirectorPattern?
    var bible: Bible
    var shots: [Shot]

    init() throws {
        bible = try Bible(project: "fixture", generated: "fixture", generator: "fixture",
            characters: [Character(id: "mara", name: "Mara", visualPrompt: "A singer", sheets: ["front": "bible/mara.png"])],
            ensembles: [Ensemble(id: "choir", name: "Choir", visualPrompt: "A choir", memberCount: 6, referenceImages: ["bible/choir.png"])],
            locations: [Location(id: "hall", name: "Hall", visualPrompt: "A hall", referenceImages: ["bible/hall.png"]),
                        Location(id: "roof", name: "Roof", visualPrompt: "A roof", referenceImages: ["bible/roof.png"])])
        shots = [
            Shot(size: "Wide shot", view: "front", composition: "small figure under tall windows", action: "Mara enters the empty hall"),
            Shot(size: "medium", view: "left profile", composition: "piano fills the lower third", action: "Mara opens the piano lid"),
            Shot(size: "close-up", view: "front", composition: "hands over white keys", action: "Fingers touch the first chord"),
            Shot(size: "medium close-up", view: "right profile", composition: "face against dark curtain", action: "Mara begins the verse"),
            Shot(scene: "scene-b", size: "full", view: "back", composition: "city skyline behind her", action: "Mara steps onto the roof"),
            Shot(scene: "scene-b", size: "medium", view: "front", composition: "wind moves the coat", action: "Mara sings the chorus"),
            Shot(scene: "scene-b", size: "close-up", view: "left profile", composition: "eyes reflect neon signs", action: "Mara looks down at the street"),
            Shot(scene: "scene-b", size: "wide", view: "high angle", composition: "tiny figure between chimneys", action: "Mara raises both arms"),
        ]
        for index in 4..<8 { shots[index].shows = [Self.mara, Self.roof] }
    }

    static func id(_ index: Int) -> String { String(format: "shot-00000000-0000-0000-0000-%012d", index + 1) }

    static func picture(_ id: String, of entity: String?, view: String? = nil, required: Bool = true) -> ProductionPlanFactsV1.BoundReference {
        .init(demand: .init(id: "demand-" + id, assetID: id, modality: .image, semanticJobID: "identity", isRequired: required,
                            priority: 1, inputSlotID: "references", modeID: "reference"),
              asset: .init(id: id, version: 1, path: "bible/\(id).png", sha256: String(repeating: "0", count: 64), modality: .image,
                           entityID: entity, viewID: view, approval: .approved,
                           provenance: .init(kindID: "generated", recordedAt: "fixture"), allowedUseIDs: ["identity"]))
    }

    func report(longTakesApart: Bool = false) throws -> SanityReport {
        let timebase = RationalTimebaseV1(ticksPerSecond: 24, fpsNumerator: 24)
        func reference(_ id: String, _ path: String) -> CanonicalArtifactReferenceV1 {
            .init(id: id, role: "core.fixture", path: path, sha256: String(repeating: "0", count: 64))
        }
        let draft = reference("draft", ShotPlanningDraftV1.versionPath(1)), board = reference("board", StoryboardTimingV1.versionPath(1))
        let header = PlanningArtifactHeaderV1(projectID: "fixture", revision: 1, origin: .userRevision, inputs: [draft, board])
        var cursor: Int64 = 0
        var planned: [StoryboardTimingV1.PlannedShot] = []
        for (index, shot) in shots.enumerated() {
            let start = mode == .multicam ? 0 : cursor + Int64((shot.gapBefore * 24).rounded())
            let duration = Int64((shot.seconds * 24).rounded())
            planned.append(.init(id: Self.id(index), primaryStepID: "step", startTicks: start, durationTicks: duration,
                cameraID: mode == .multicam ? "camera-\(index)" : nil,
                framing: .init(scale: shot.size, composition: shot.composition, cameraView: shot.view), moments: []))
            cursor = start + duration
        }
        let timing = StoryboardTimingV1(header: header, timebase: timebase, mode: mode,
                                        rangeDurationTicks: cursor + Int64((tail * 24).rounded()), shots: planned)
        let execution = shots.enumerated().map { executionShot($0.offset, $0.element) }
        let context = reference("context", ShotPlanningPromotionV1.creativeContextPath(revision: 1))
        let bindings = shots.enumerated().map { index, shot in
            ProductionPlanProjectionV1.EditorialBinding(shotID: Self.id(index), sceneID: shot.scene, narrativeBeat: shot.story)
        }
        let chains = shots.indices.filter { shots[$0].continues }.map { index in
            ProductionPlanProjectionV1.ChainBinding(shotID: Self.id(index), kind: .frameContinuation, predecessorShotID: Self.id(index - 1))
        }
        var endFrames: [String: ProductionFrameBoundaryV1] = [:]
        for index in shots.indices where shots[index].lastFrame {
            endFrames[Self.id(index)] = ProductionFrameBoundaryV1(characterCount: 0, characterPositions: "", gaze: "", visibleZones: [],
                                                                  framing: "wide", cameraAngle: "front", cameraHeight: "eye level")
        }
        let plan = ProductionPlanProjectionV1(header: header, timebase: timebase, mode: mode,
            executionPlan: ExecutionPlanV1(id: "plan", projectID: "fixture",
                creativeContext: .init(id: ExecutionPlanV1.creativeContextArtifactID, role: ExecutionPlanV1.creativeContextArtifactRole,
                                       path: context.path, sha256: context.sha256), shots: execution),
            timings: zip(planned, shots).map { timed, shot in
                .init(shotID: timed.id, startTicks: timed.startTicks, durationTicks: timed.durationTicks,
                      nativeDurationTicks: shot.takeSeconds.map { Int64(($0 * 24).rounded()) }, sourceInTicks: Int64((shot.trim * 24).rounded()))
            },
            sourceBindings: shots.contains(where: { $0.imported }) ? [reference("footage", "import/footage.mov")] : [],
            draftReference: draft, storyboardReference: board, editorialBindings: bindings, chains: chains, endFrameBoundaries: endFrames)
        var song: [MusicvideoSongSectionV2] = []
        var first = 0
        for (number, count) in sections.enumerated() where first + count <= planned.count {
            let range = planned[first..<(first + count)]
            let start = range.map(\.startTicks).min() ?? 0, end = range.map { $0.startTicks + $0.durationTicks }.max() ?? 0
            song.append(.init(id: "section-\(number + 1)", startSeconds: timebase.seconds(for: start),
                              endSeconds: timebase.seconds(for: end), shotIDs: range.map(\.id)))
            first += count
        }
        var shows: [String: [ContinuityRowV1.Appearance]] = [:]
        var ends: [String: [ContinuityRowV1.Appearance]] = [:]
        var references: [String: [ProductionPlanFactsV1.BoundReference]] = [:]
        var routes: [String: ProductionRouteDisciplineV1] = [:]
        for (index, shot) in shots.enumerated() {
            shows[Self.id(index)] = shot.shows
            ends[Self.id(index)] = shot.ends
            references[Self.id(index)] = shot.references
            routes[Self.id(index)] = shot.route
        }
        let brief = try Brief(project: "fixture", generated: "fixture", mission: .demo, targetPlatform: "web", aspectRatio: .landscape16x9,
            projectMode: (briefMode ?? mode).rawValue, conceptType: .performance, visualMedium: medium, visualMediumNotes: "Hand-drawn lines", figures: .artistOnly,
            lyricsIntegration: .ignored)
        return try ProductionPlanAuditV1.run(projection: plan, timing: timing, profileIDs: profiles, routes: .init(routesByShotID: routes),
            renderability: .init(), facts: ProductionPlanFactsV1(brief: brief, bible: bible, shows: shows, ends: ends, songSections: song, perceivedBPM: bpm, pattern: pattern,
                                         references: references), longTakesApart: longTakesApart)
    }

    private func executionShot(_ index: Int, _ shot: Shot) -> ExecutionShotV1 {
        var requirement: GenerationRequirementV1?
        if !shot.imported {
            requirement = GenerationRequirementV1(modalityID: shot.still ? "image" : "video",
                modeIDs: [shot.still ? ShotDeliveryModeResolverV1.timelineAnimatedStillModeID : "keyframe"], visibleEntityCount: 1,
                referenceDemandIDs: shot.demandIDs, requiresFirstFrame: shot.firstFrame && !shot.still, requiresLastFrame: shot.lastFrame,
                aspectRatio: shot.aspectRatio)
        }
        let blocking = ExecutionBlockingV1(entityID: "mara", anchorAssetID: "piano", relation: shot.relation, performance: shot.pose)
        return ExecutionShotV1(id: Self.id(index), sourceMode: shot.imported ? .imported : .generated,
            sourceAssetID: shot.imported ? "footage" : nil, startState: .init(summary: shot.startState), endState: .init(summary: "End"),
            primaryAction: shot.action, camera: .init(movementID: shot.movement.rawValue), blocking: shot.imported ? [] : [blocking],
            timedActionBeats: (0..<shot.beats).map { TimedActionBeatV1(timeSeconds: Double($0) * 0.5, action: "Beat \($0)") },
            renderability: shot.risks.isEmpty ? .green : .yellow, risks: shot.risks, rescue: shot.rescue,
            acceptance: [.init(id: "picture", requirement: "Readable picture", severity: "blocking")], generationRequirement: requirement)
    }
}

struct PlanCase: Sendable, CustomTestStringConvertible {
    typealias Change = @Sendable (inout PlanSketch) throws -> Void
    let code: SanityFindingCodeV1
    let shot: Int?
    let reports: Change
    let staysSilent: Change
    var testDescription: String { code.rawValue }

    init(_ code: SanityFindingCodeV1, shot: Int? = nil, reports: @escaping Change, staysSilent: @escaping Change) {
        self.code = code
        self.shot = shot
        self.reports = reports
        self.staysSilent = staysSilent
    }
}

@Suite("Production plan checks")
struct ProductionPlanChecksV1Tests {
    // MARK: - One plan that reports a code, one similar plan that does not

    private static let pacing: [PlanCase] = [
        PlanCase(.shotOverTempoCap, shot: 2, reports: { $0.shots[2].seconds = 6.5; $0.shots[2].beats = 3 },
                 staysSilent: { $0.shots[2].seconds = 6; $0.shots[2].beats = 3 }),
        PlanCase(.pacingTooManyBreakers, reports: { for index in 0..<3 { $0.shots[index].seconds = 7 } },
                 staysSilent: { for index in 0..<2 { $0.shots[index].seconds = 7 } }),
        PlanCase(.pacingDrift, reports: { for index in 0..<8 { $0.shots[index].seconds = index < 2 ? 20 : 5 } },
                 staysSilent: { for index in 0..<8 { $0.shots[index].seconds = index < 2 ? 8 : 5 } }),
        PlanCase(.shotPacingImplausible, shot: 1, reports: { $0.shots[1].seconds = 6 },
                 staysSilent: { $0.shots[1].seconds = 6; $0.shots[1].beats = 2 }),
        PlanCase(.shotPacingImplausible, shot: 1, reports: { $0.shots[1].beats = 3 }, staysSilent: { $0.shots[1].beats = 2 }),
        // Beats lie at 0, 0.5, 1 … s of the visible shot: extra footage before it moves none out, and those after its end do not count.
        PlanCase(.shotPacingImplausible, shot: 1, reports: { $0.shots[1].seconds = 6; $0.shots[1].takeSeconds = 8; $0.shots[1].trim = 1 },
                 staysSilent: { $0.shots[1].seconds = 1; $0.shots[1].beats = 8 }),
        PlanCase(.uncoveredGap, reports: { $0.shots[3].gapBefore = 1 }, staysSilent: { $0.shots[3].gapBefore = 0.5 }),
        PlanCase(.uncoveredTail, reports: { $0.tail = 1 }, staysSilent: { $0.tail = 0.5 }),
        PlanCase(.modeMismatch, reports: { $0.briefMode = .section }, staysSilent: { $0.briefMode = .beat }),
    ]

    private static let pictures: [PlanCase] = [
        PlanCase(.postEstablishingNoVariation, shot: 0, reports: { $0.shots[1].size = "full"; $0.shots[2].size = "aerial" },
                 staysSilent: { $0.shots[1].size = "full" }),
        PlanCase(.sectionNoArc, shot: 0, reports: { for (index, size) in ["wide", "full", "aerial", "wide"].enumerated() { $0.shots[index].size = size } },
                 staysSilent: { for (index, size) in ["wide", "full", "aerial", "insert"].enumerated() { $0.shots[index].size = size } }),
        PlanCase(.visualRedundancy, shot: 2, reports: { $0.shots[2] = $0.shots[1] },
                 staysSilent: { $0.shots[2] = $0.shots[1]; $0.shots[2].shows = [PlanSketch.mara, PlanSketch.roof] }),
        PlanCase(.framingMonokultur, shot: 3, reports: { for index in 1..<4 { $0.shots[index].size = "medium" } },
                 staysSilent: { $0.shots[1].size = "medium"; $0.shots[3].size = "medium" }),
        PlanCase(.consecutiveSameLocationWide, shot: 1, reports: { $0.shots[1].size = "wide" },
                 staysSilent: { $0.shots[1].size = "wide"; $0.shots[1].shows = [PlanSketch.mara, PlanSketch.roof] }),
        PlanCase(.jumpCutSameFraming, shot: 2, reports: { $0.shots[2].size = "medium"; $0.shots[2].view = "Left profile" },
                 staysSilent: { $0.shots[2].size = "medium" }),
        PlanCase(.jumpCutSameFraming, shot: 2, reports: { $0.shots[2].size = "medium"; $0.shots[2].view = "left profile" },
                 staysSilent: { sketch in
                     sketch.shots[2].size = "medium"; sketch.shots[2].view = "left profile"
                     sketch.shots[2].shows = [PlanSketch.noa, PlanSketch.hall]; sketch.shots[2].ends = [PlanSketch.mara]
                 }),
        PlanCase(.noEstablishingAtSectionStart, shot: 4, reports: { $0.shots[4].size = "medium" },
                 staysSilent: { sketch in
                     sketch.shots[4].size = "medium"
                     for index in 4..<8 { sketch.shots[index].shows = [PlanSketch.mara, PlanSketch.hall] }
                 }),
        PlanCase(.patternDrift, reports: { $0.pattern = pattern(wide: 80, close: 0) }, staysSilent: { $0.pattern = pattern(wide: 25, close: 25) }),
        PlanCase(.patternDrift, reports: { $0.pattern = pattern(wide: 25, close: 25, longest: 2.5) },
                 staysSilent: { $0.pattern = pattern(wide: 25, close: 25, longest: 3) }),
    ]

    private static let bible: [PlanCase] = [
        PlanCase(.noFrontSheet, reports: { $0.bible.characters[0].sheets = ["side": "bible/side.png"] },
                 staysSilent: { $0.bible.characters[0].sheets = [:] }),
        PlanCase(.scene3dPovsUnrecorded, reports: {
            $0.bible.locations[0].scene3d = Scene3D(panorama: "bible/pano.png"); $0.bible.locations[0].sheets = ["wide_front": "bible/front.png"]
        }, staysSilent: { $0.bible.locations[0].sheets = ["wide_front": "bible/front.png"] }),
        PlanCase(.scene3dViewWithoutReverse, reports: { $0.bible.locations[0].scene3d = scene(Array(defaultFourWallPovs.prefix(1))) },
                 staysSilent: { $0.bible.locations[0].scene3d = scene(defaultFourWallPovs) }),
        PlanCase(.scene3dSheetNotInPovSet, reports: {
            $0.bible.locations[0].scene3d = scene(defaultFourWallPovs); $0.bible.locations[0].sheets = ["hand_made": "bible/detail.png"]
        }, staysSilent: {
            $0.bible.locations[0].scene3d = scene(defaultFourWallPovs); $0.bible.locations[0].sheets = ["wide_front": "bible/front.png"]
        }),
        PlanCase(.proportionAnchorUnknown, reports: { $0.bible.locations[0].proportionAnchorShot = "shot-9" },
                 staysSilent: { $0.bible.locations[0].proportionAnchorShot = PlanSketch.id(0) }),
        PlanCase(.proportionAnchorMismatch, shot: 5, reports: { $0.bible.locations[0].proportionAnchorShot = PlanSketch.id(5) },
                 staysSilent: { sketch in
                     sketch.bible.locations[0].proportionAnchorShot = PlanSketch.id(5)
                     sketch.shots[5].shows = [PlanSketch.mara, PlanSketch.roof, PlanSketch.hall]
                 }),
        PlanCase(.multiViewLocation, shot: 0, reports: {
            $0.shots[0].references = [PlanSketch.picture("front", of: "hall", view: "wide_front")]
            $0.shots[1].references = [PlanSketch.picture("back", of: "hall", view: "wide_back")]
        }, staysSilent: {
            for index in 0..<2 { $0.shots[index].references = [PlanSketch.picture("front", of: "hall", view: "wide_front")] }
        }),
        PlanCase(.undefinedGroup, shot: 5, reports: { $0.shots[5].action = "The crowd raises its hands" },
                 staysSilent: { sketch in
                     sketch.shots[5].action = "The crowd raises its hands"
                     sketch.shots[5].shows = [PlanSketch.choir, PlanSketch.roof]
                 }),
        PlanCase(.undefinedGroup, shot: 5, reports: { $0.shots[5].action = "The crowd enters" },
                 staysSilent: { $0.shots[5].action = "The crowd enters"; $0.shots[5].ends = [PlanSketch.choir] }),
        PlanCase(.noBlockingAtT0, shot: 1, reports: { $0.shots[1].pose = nil },
                 staysSilent: { $0.shots[1].pose = nil; $0.shots[1].relation = "Leans on the piano" }),
    ]

    private static let model: [PlanCase] = [
        PlanCase(.missingBibleAnchorForT2V, shot: 1, reports: { $0.shots[1].firstFrame = false },
                 staysSilent: { $0.shots[1].firstFrame = false; $0.shots[1].demandIDs = ["mara"] }),
        PlanCase(.requiredReferenceMissing, shot: 1, reports: { sketch in
            sketch.shots[1].firstFrame = false; sketch.shots[1].demandIDs = ["hall"]
            sketch.shots[1].references = [PlanSketch.picture("hall", of: "hall")]
        }, staysSilent: { sketch in
            sketch.shots[1].firstFrame = false; sketch.shots[1].demandIDs = ["hall", "mara"]
            sketch.shots[1].references = [PlanSketch.picture("hall", of: "hall"), PlanSketch.picture("mara", of: "mara")]
        }),
        PlanCase(.ratioNotSupported, shot: 1, reports: { $0.shots[1].route = route(ratios: ["1:1", "9:16"]) },
                 staysSilent: { $0.shots[1].route = route(ratios: ["1:1", "16:9"]) }),
        PlanCase(.ratioNotSupported, shot: 1, reports: { $0.shots[1].aspectRatio = "1:1"; $0.shots[1].route = route(ratios: ["1:1", "2.39:1"]) },
                 staysSilent: { $0.shots[1].route = route(ratios: ["1:1", "16:9"]) }),
        PlanCase(.ratioNotSupported, shot: 1, reports: { $0.shots[1].aspectRatio = "1:1"; $0.shots[1].route = route(ratios: ["1:1", "16:9"]) },
                 staysSilent: { $0.shots[1].aspectRatio = "16:9"; $0.shots[1].route = route(ratios: ["1:1", "16:9"]) }),
        PlanCase(.shotUnderModelMinimum, shot: 1, reports: { $0.shots[1].route = route(shortest: 4) },
                 staysSilent: { $0.shots[1].route = route(shortest: 3) }),
        PlanCase(.tooManyCharacters, shot: 1, reports: { $0.shots[1].shows = [PlanSketch.mara, PlanSketch.choir, PlanSketch.hall] },
                 staysSilent: { sketch in
                     sketch.shots[1].shows = [PlanSketch.mara, PlanSketch.choir, PlanSketch.hall]
                     sketch.shots[1].route = route(people: 7)
                 }),
        PlanCase(.tooManyCharacters, shot: 1, reports: { sketch in
            sketch.bible.ensembles[0].memberCount = .max
            sketch.shots[1].shows = [PlanSketch.mara, PlanSketch.choir, PlanSketch.hall]
        }, staysSilent: { sketch in
            sketch.bible.ensembles[0].memberCount = 2
            sketch.shots[1].shows = [PlanSketch.mara, PlanSketch.choir, PlanSketch.hall]
        }),
        PlanCase(.referenceCapacityExceeded, shot: 1, reports: { sketch in
            sketch.shots[1].references = [PlanSketch.picture("mara", of: "mara"), PlanSketch.picture("mood", of: nil, required: false)]
            sketch.shots[1].route = route(references: 1)
        }, staysSilent: { sketch in
            sketch.shots[1].references = [PlanSketch.picture("mara", of: "mara"), PlanSketch.picture("mood", of: nil, required: false)]
            sketch.shots[1].route = route(references: 2)
        }),
        PlanCase(.expandingCameraNeedsEndFrame, shot: 1, reports: { $0.shots[1].movement = .dollyOut },
                 staysSilent: { $0.shots[1].movement = .dollyOut; $0.shots[1].lastFrame = true }),
        PlanCase(.expandingCameraNoEndKeyframeSupport, shot: 1,
                 reports: { $0.shots[1].movement = .dollyOut; $0.shots[1].route = route(lastFrame: false) },
                 staysSilent: { $0.shots[1].movement = .dollyIn; $0.shots[1].route = route(lastFrame: false) }),
        PlanCase(.blockingRiskMultiCharacter, shot: 1, reports: { sketch in
            sketch.medium = .animation2d; sketch.shots[1].shows = [PlanSketch.mara, PlanSketch.noa, PlanSketch.hall]
        }, staysSilent: { $0.shots[1].shows = [PlanSketch.mara, PlanSketch.noa, PlanSketch.hall] }),
        PlanCase(.stillOnlyLiveActionWithCharacters, shot: 1, reports: { $0.shots[1].still = true },
                 staysSilent: { $0.shots[1].still = true; $0.shots[1].shows = [PlanSketch.hall] }),
    ]

    static let examples = pacing + pictures + bible + model

    private static func pattern(wide: Int, close: Int, longest: Double = 6) -> ProductionPlanFactsV1.DirectorPattern {
        .init(id: "pattern", name: "Pattern",
              framing_mix: .init(wide_pct: wide, full_pct: 10, ms_pct: 25, mcu_pct: 10, cu_pct: close, ecu_pct: 0, ots_pct: 0, pov_pct: 0,
                                 insert_pct: 0, aerial_pct: 0),
              asl_range: .init(min_s: 1, max_s: longest))
    }

    private static func scene(_ povs: [PovSpec]) -> Scene3D {
        Scene3D(panorama: "bible/pano.png", povs: povs.map(Scene3D.PovRecord.init), provider: "fixture")
    }

    private static func route(people: Int = 3, references: Int = 9, shortest: Double = 2, ratios: [String] = ["16:9"],
                              lastFrame: Bool = true) -> ProductionRouteDisciplineV1 {
        .init(maximumVisibleCharacters: people, maximumDurationSeconds: 15, maximumReferences: references,
              minimumDurationSeconds: shortest, aspectRatios: ratios, takesLastFrame: lastFrame)
    }

    @Test("each rule reports its plan and stays silent on the similar one", arguments: ProductionPlanChecksV1Tests.examples)
    func ruleReportsOnlyItsPlan(_ example: PlanCase) throws {
        var reported = try PlanSketch()
        try example.reports(&reported)
        let findings = try reported.report().findings.filter { $0.code == example.code.rawValue }
        #expect(!findings.isEmpty)
        #expect(findings.allSatisfy { $0.level == example.code.level })
        if let shot = example.shot { #expect(findings.first?.shotId == PlanSketch.id(shot)) }

        var silent = try PlanSketch()
        try example.staysSilent(&silent)
        #expect(try silent.report().findings.filter { $0.code == example.code.rawValue }.isEmpty)
    }

    // MARK: - Whole plans

    @Test("a sensible Music Video plan has no finding")
    func sensibleMusicVideo() throws {
        #expect(try PlanSketch().report().findings.isEmpty)
    }

    @Test("a sensible Core story without music has no finding")
    func sensibleCoreStory() throws {
        var plan = try PlanSketch()
        plan.sections = []
        plan.bpm = nil
        plan.profiles = [.generativeFilm, .narrativeStorytelling]
        for (index, beat) in [NarrativeBeat.establish, .action, .detail, .reaction, .establish, .action, .reaction, .atmosphere].enumerated() {
            plan.shots[index].story = beat
        }
        #expect(try plan.report().findings.isEmpty)
    }

    @Test("angles of one multicam take are no repetition")
    func multicam() throws {
        var plan = try PlanSketch()
        plan.mode = .multicam
        plan.sections = [8]
        for index in 1..<8 { plan.shots[index] = plan.shots[0] }
        for index in 0..<8 { plan.shots[index].seconds = 12; plan.shots[index].beats = 4 }
        #expect(try plan.report().findings.isEmpty)
        plan.mode = .beat
        #expect(try plan.report().findings.contains { $0.code == SanityFindingCodeV1.visualRedundancy.rawValue })
    }

    @Test("a deliberately long take is named once, but never an error")
    func deliberatelyLongTake() throws {
        var plan = try PlanSketch()
        plan.shots[1].seconds = 30
        plan.shots[1].beats = 1
        let undeclared = try plan.report().findings.map(\.code)
        #expect(undeclared.contains(SanityFindingCodeV1.pacingDrift.rawValue)
            && undeclared.contains(SanityFindingCodeV1.shotPacingImplausible.rawValue))
        plan.shots[1].risks = [RenderabilityRisk.longTake.rawValue]
        plan.shots[1].rescue = "Cut to the hands"
        let apart = try plan.report(longTakesApart: true)
        #expect(apart.findings.map(\.code) == [SanityFindingCodeV1.shotOverTempoCap.rawValue])
        #expect(apart.errors.isEmpty)
    }

    @Test("a stored report keeps the pace findings it was approved with")
    func storedPaceFindings() throws {
        var plan = try PlanSketch()
        plan.shots[1].seconds = 30
        plan.shots[1].risks = [RenderabilityRisk.longTake.rawValue]
        plan.shots[1].rescue = "Cut to the hands"
        let earlier = try plan.report().findings, apart = try plan.report(longTakesApart: true).findings
        #expect(earlier.contains { $0.code == SanityFindingCodeV1.pacingDrift.rawValue } && earlier != apart)
        func accepts(_ stored: [Finding], _ revision: ProductionKnowledgeRevisionV1) throws -> Bool {
            try ProductionPlanAuditV1.accepts(stored, revision: revision) { try plan.report(longTakesApart: $0).findings }
        }
        #expect(try accepts(earlier, .v3_6_0))
        #expect(try !accepts(apart, .v3_6_0))
        #expect(try accepts(earlier, .v3_8_2))
        #expect(try accepts(apart, .v3_8_2))
        #expect(try !accepts([], .v3_8_2))
    }

    @Test("imported footage is not judged like a generated shot")
    func importedFootage() throws {
        var plan = try PlanSketch()
        plan.shots[5].imported = true
        plan.shots[5].action = "The crowd raises its hands"
        #expect(try plan.report().findings.map(\.code) == [SanityFindingCodeV1.sourceModeCoverage.rawValue])
    }

    @Test("a chained shot goes on with the take before it")
    func chainedShot() throws {
        var plan = try PlanSketch()
        plan.shots[2] = plan.shots[1]
        #expect(try Set(plan.report().findings.map(\.code)) == ["VISUAL_REDUNDANCY", "JUMP_CUT_SAME_FRAMING"])
        plan.shots[2].continues = true
        plan.shots[2].movement = .dollyOut
        #expect(try plan.report().findings.isEmpty)
    }

    @Test("the parts of one wide take count as one picture")
    func continuedWideTake() throws {
        var plan = try PlanSketch()
        for index in 1..<4 { plan.shots[index].size = "wide" }
        #expect(try plan.report().findings.contains { $0.code == SanityFindingCodeV1.sectionNoArc.rawValue })
        for index in 1..<4 { plan.shots[index].continues = true }
        #expect(try plan.report().findings.isEmpty)
    }

    @Test("multicam angles have no story order")
    func multicamStory() throws {
        var plan = try PlanSketch()
        plan.profiles = [.narrativeStorytelling]
        for index in 0..<8 { plan.shots[index].story = .action }
        #expect(try plan.report().findings.contains { $0.code == SanityFindingCodeV1.narrativeContextMissing.rawValue })
        plan.mode = .multicam
        plan.sections = [8]
        #expect(try plan.report().findings.isEmpty)
    }

    @Test("an end frame alone anchors a shot")
    func endFrameAnchors() throws {
        var plan = try PlanSketch()
        plan.shots[1].firstFrame = false
        plan.shots[1].lastFrame = true
        #expect(try plan.report().findings.isEmpty)
    }

    @Test("values the plan does not have are not guessed")
    func unknownValues() throws {
        var plan = try PlanSketch()
        for index in plan.shots.indices {
            plan.shots[index] = plan.shots[0]
            plan.shots[index].shows = nil
            plan.shots[index].size = "as fits the moment"
            plan.shots[index].route = .init()
            plan.shots[index].firstFrame = false
        }
        plan.bpm = nil
        #expect(try plan.report().findings.isEmpty)

        plan = try PlanSketch()
        for index in 1..<3 { plan.shots[index] = plan.shots[1]; plan.shots[index].size = "as fits the moment" }
        #expect(try plan.report().findings.isEmpty)

        plan = try PlanSketch()
        plan.shots[2].size = "medium"
        plan.shots[1].view = ""
        plan.shots[2].view = ""
        #expect(try plan.report().findings.isEmpty)
    }

    @Test("the story of a music video is read by song section, not by scene")
    func storyFollowsSongSections() throws {
        var plan = try PlanSketch()
        plan.profiles = [.narrativeStorytelling]
        for (index, beat) in [NarrativeBeat.establish, .establish, .atmosphere, .action, .reaction, .detail, .detail, .transition].enumerated() {
            plan.shots[index].story = beat
        }
        plan.sections = [8]
        #expect(try plan.report().findings.isEmpty)
        plan.sections = [3, 5]
        let missing = try #require(plan.report().findings.first)
        #expect(missing.code == SanityFindingCodeV1.narrativeActionMissing.rawValue)
        #expect(missing.shotId == PlanSketch.id(0) && missing.relatedShotIds == [PlanSketch.id(1), PlanSketch.id(2)])
    }

    @Test("a hundred shots are checked in under a second")
    func hundredShots() throws {
        var plan = try PlanSketch()
        let eight = plan.shots
        plan.shots = (0..<100).map { eight[$0 % 8] }
        plan.sections = Array(repeating: 4, count: 25)
        var report: SanityReport?
        let elapsed = try ContinuousClock().measure { report = try plan.report() }
        #expect(report?.errors.isEmpty == true)
        #expect(elapsed < .seconds(1))
    }

    // MARK: - User line

    @Test("a line names every shot of its rule once and in order")
    func userLine() {
        #expect(SanityFindingCodeV1.visualRedundancy.line(shotNumbers: [5, 4, 5])
            == "Shots 4 and 5: the same picture again: same place, same size.")
        #expect(SanityFindingCodeV1.shotOverTempoCap.line(shotNumbers: [7]) == "Shot 7: long for the tempo of the song.")
        #expect(SanityFindingCodeV1.uncoveredTail.line(shotNumbers: []) == "The end of the timeline has no picture.")
    }
}
