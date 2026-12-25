import Foundation

/// What the plan check knows beyond the projection and its timing. A missing value means unknown, never a default.
public struct ProductionPlanFactsV1: Sendable {
    struct BoundReference: Sendable {
        let demand: ReferenceDemandV1
        let asset: AssetGraphNodeV1
    }

    /// The framing and shot-length targets of the director pattern the project chose.
    struct DirectorPattern: Decodable, Sendable {
        struct AverageShotLength: Decodable, Sendable {
            let min_s: Double
            let max_s: Double
        }

        struct FramingMix: Decodable, Sendable {
            let wide_pct, full_pct, ms_pct, mcu_pct, cu_pct, ecu_pct, ots_pct, pov_pct, insert_pct, aerial_pct: Int

            var percentages: [(Framing, Int)] {
                [(.wide, wide_pct), (.full, full_pct), (.ms, ms_pct), (.mcu, mcu_pct), (.cu, cu_pct), (.ecu, ecu_pct),
                 (.ots, ots_pct), (.pov, pov_pct), (.insert, insert_pct), (.aerial, aerial_pct)]
            }
        }

        let id: String
        let name: String
        let framing_mix: FramingMix
        let asl_range: AverageShotLength
    }

    var brief: Brief?
    var bible: Bible?
    /// What each shot shows at its start, and what differs at its end.
    var shows: [String: [ContinuityRowV1.Appearance]] = [:]
    var ends: [String: [ContinuityRowV1.Appearance]] = [:]
    var songSections: [MusicvideoSongSectionV2] = []
    var perceivedBPM: Double?
    var pattern: DirectorPattern?
    var references: [String: [BoundReference]] = [:]

    public init() {}

    init(brief: Brief?, bible: Bible? = nil, shows: [String: [ContinuityRowV1.Appearance]] = [:],
         ends: [String: [ContinuityRowV1.Appearance]] = [:], songSections: [MusicvideoSongSectionV2] = [], perceivedBPM: Double? = nil, pattern: DirectorPattern? = nil,
         references: [String: [BoundReference]] = [:]) {
        self.brief = brief
        self.bible = bible
        self.shows = shows
        self.ends = ends
        self.songSections = songSections
        self.perceivedBPM = perceivedBPM
        self.pattern = pattern
        self.references = references
    }
}

extension ProductionPlanFactsV1 {
    private struct Tempo: Decodable {
        let bpm: Double
        let tempo_multiplier: Double?
    }

    private struct PatternSelection: Decodable {
        let id: String
        let patternID: String?
        let selectedPatternSHA256: String?
    }

    private static let patternSelectionPath = "brief/pattern-selection.current.v1.json"

    /// Reads the current artifacts and returns the ones the projection does not already bind.
    static func load(projection: ProductionPlanProjectionV1, timing: StoryboardTimingV1, draft: ShotPlanningDraftV1,
                     brief: Brief, dataRoot: URL) throws -> (facts: Self, references: [CanonicalArtifactReferenceV1]) {
        var facts = Self(brief: brief, bible: try loadBible(dataRoot: dataRoot))
        var references: [CanonicalArtifactReferenceV1] = []
        func read<Value: Decodable>(_ type: Value.Type, _ path: String) throws -> Value {
            let reference = try ProductionPlanFilesV1.reference(path, dataRoot: dataRoot)
            references.append(reference)
            return try JSONDecoder().decode(type, from: Data(contentsOf:
                ProjectLocalFile.requireHash(reference.sha256, at: path, dataRoot: dataRoot)))
        }
        func exists(_ path: String) -> Bool {
            FileManager.default.fileExists(atPath: PipelineLayout.url(path, in: dataRoot).path)
        }
        if facts.bible != nil { references.append(try ProductionPlanFilesV1.reference(PipelineLayout.bibleFile, dataRoot: dataRoot)) }

        let ledgerPath = ContinuityLedgerV1.versionPath(.shotPlanning, revision: draft.header.revision)
        if draft.header.inputs.contains(where: { $0.path == ledgerPath }) {
            let ledger = try read(ContinuityLedgerV1.self, ledgerPath)
            facts.shows = Dictionary(ledger.rows.map { ($0.targetID, $0.shows) }, uniquingKeysWith: { first, _ in first })
            facts.ends = Dictionary(ledger.rows.map { ($0.targetID, $0.ends) }, uniquingKeysWith: { first, _ in first })
        }

        if let bound = projection.executionPlan.extensionReferences.first(where: { $0.id == MusicvideoProductionExtensionV2.artifactID }) {
            let music = try read(MusicvideoProductionExtensionV2.self, bound.path)
            facts.songSections = try MusicvideoProductionExtensionStoreV2.sections(analysis: music.analysis, timing: timing, dataRoot: dataRoot)
            let tempo = try read(Tempo.self, music.analysis.path)
            let perceived = tempo.bpm * (tempo.tempo_multiplier ?? 1)
            facts.perceivedBPM = perceived > 0 ? perceived : nil
        }

        if let chosen = brief.directorPattern, exists(patternSelectionPath) {
            let selection = try read(PatternSelection.self, patternSelectionPath)
            if selection.patternID == chosen, let sha256 = selection.selectedPatternSHA256 {
                let path = "brief/pattern-selections/\(selection.id).pattern.json"
                _ = try ProjectLocalFile.requireHash(sha256, at: path, dataRoot: dataRoot)
                facts.pattern = try read(DirectorPattern.self, path)
            }
        }

        let bound = Set(projection.header.inputs.map(\.path))
        let graphPath = ShotPlanningPromotionV1.assetGraphPath(revision: projection.header.revision)
        if bound.contains(graphPath) {
            let assets = Dictionary(try read(AssetGraphV1.self, graphPath).assets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for shot in projection.shots {
                let path = ShotPlanningPromotionV1.demandPath(shotID: shot.id, revision: projection.header.revision)
                guard bound.contains(path) else { continue }
                facts.references[shot.id] = try read(ReferenceDemandSetV1.self, path).demands.compactMap { demand in
                    assets[demand.assetID].map { BoundReference(demand: demand, asset: $0) }
                }
            }
        }
        return (facts, references)
    }
}

/// One shot as the checks see it, in timeline order.
struct PlannedShotV1: Sendable {
    let execution: ExecutionShotV1
    let framing: StoryboardTimingV1.FramingIntent
    /// Nil when the free-text shot size is not one of the common names.
    let size: Framing?
    /// The song section holding most of the shot, otherwise its scene; nil outside every section.
    let part: String?
    let startShows: [ContinuityRowV1.Appearance]?
    /// The start and whatever enters until the end; an element that only changes its state counts once.
    let shows: [ContinuityRowV1.Appearance]?
    let route: ProductionRouteDisciplineV1?
    let references: [ProductionPlanFactsV1.BoundReference]?
    let frameRoles: [String]
    let isChained: Bool
    /// The shot goes on with the take of the shot right before it, so there is no cut between them.
    let continuesPrevious: Bool
    let durationSeconds: Double
    let takeSeconds: Double
    /// The action beats inside the part of the take that the film uses.
    let usedBeats: Int

    var id: String { execution.id }
    var delivery: ShotDeliveryModeV1? { ShotDeliveryModeResolverV1.resolve(execution) }
    /// Nil when the plan names no place.
    var places: Set<String>? {
        let ids = Set((shows ?? []).filter { $0.kind == .location }.map(\.shownEntityID))
        return ids.isEmpty ? nil : ids
    }
    var people: [ContinuityRowV1.Appearance]? { shows?.filter(Self.isPerson) }
    var startPeople: [ContinuityRowV1.Appearance]? { startShows?.filter(Self.isPerson) }

    private static func isPerson(_ appearance: ContinuityRowV1.Appearance) -> Bool {
        appearance.kind == .character || appearance.kind == .ensemble
    }

    func isAtSamePlace(as other: Self) -> Bool { places != nil && places == other.places }

    static func timeline(projection: ProductionPlanProjectionV1, timing: StoryboardTimingV1,
                         routes: ProductionDisciplineSidecarV1, facts: ProductionPlanFactsV1) -> [Self] {
        let scenes = Dictionary(projection.editorialBindings.map { ($0.shotID, $0.sceneID) }, uniquingKeysWith: { first, _ in first })
        let chains = Dictionary(projection.chains.map { ($0.shotID, $0) }, uniquingKeysWith: { first, _ in first })
        let execution = Dictionary(projection.shots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let native = Dictionary(projection.timings.map { ($0.shotID, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = timing.shots.enumerated().sorted {
            $0.element.startTicks == $1.element.startTicks ? $0.offset < $1.offset : $0.element.startTicks < $1.element.startTicks
        }.map(\.element)
        var previousID: String?
        return ordered.compactMap { planned in
            defer { previousID = planned.id }
            guard let shot = execution[planned.id] else { return nil }
            let start = timing.timebase.seconds(for: planned.startTicks)
            let duration = timing.timebase.seconds(for: planned.durationTicks)
            let chain = chains[planned.id]
            let sourceIn = native[planned.id]?.sourceInTicks ?? 0
            let used = timing.timebase.seconds(for: sourceIn)..<timing.timebase.seconds(for: sourceIn + planned.durationTicks)
            let startShows = facts.shows[planned.id]
            let known = Set((startShows ?? []).map(\.entityID))
            return Self(execution: shot, framing: planned.framing, size: size(named: planned.framing.scale),
                part: facts.songSections.isEmpty ? scenes[planned.id] : section(from: start, to: start + duration, in: facts.songSections),
                startShows: startShows, shows: startShows.map { $0 + (facts.ends[planned.id] ?? []).filter { !known.contains($0.entityID) } },
                route: routes.route(for: planned.id), references: facts.references[planned.id],
                frameRoles: projection.requiredFrameRoles(for: planned.id), isChained: chain != nil,
                continuesPrevious: chain != nil && chain?.predecessorShotID == previousID, durationSeconds: duration,
                takeSeconds: native[planned.id]?.nativeDurationTicks.map { timing.timebase.seconds(for: $0) } ?? duration,
                usedBeats: shot.timedActionBeats.filter { used.contains($0.timeSeconds) }.count)
        }
    }

    private static func section(from start: Double, to end: Double, in sections: [MusicvideoSongSectionV2]) -> String? {
        var best: (id: String, seconds: Double)?
        for section in sections {
            let seconds = min(end, section.endSeconds) - max(start, section.startSeconds)
            if seconds > (best?.seconds ?? 0) { best = (section.id, seconds) }
        }
        return best?.id
    }

    static func size(named text: String) -> Framing? {
        switch text.lowercased().split(whereSeparator: { !$0.isLetter }).joined(separator: " ") {
        case "wide", "wide shot", "ws", "long shot", "extreme wide", "extreme wide shot", "establishing", "establishing shot": .wide
        case "full", "full shot", "fs": .full
        case "medium", "medium shot", "ms": .ms
        case "medium close up", "medium closeup", "mcu": .mcu
        case "close up", "closeup", "close", "cu": .cu
        case "extreme close up", "extreme closeup", "ecu": .ecu
        case "over the shoulder", "over the shoulder shot", "ots": .ots
        case "point of view", "point of view shot", "pov": .pov
        case "insert", "insert shot": .insert
        case "aerial", "aerial shot": .aerial
        default: nil
        }
    }
}

extension Array where Element == PlannedShotV1 {
    /// The shots of each song section or scene in timeline order. Shots outside every part are left out.
    var parts: [(id: String, shots: [PlannedShotV1])] {
        var order: [String] = []
        var groups: [String: [PlannedShotV1]] = [:]
        for shot in self {
            guard let part = shot.part else { continue }
            if groups[part] == nil { order.append(part) }
            groups[part, default: []].append(shot)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    /// The shots without those that go on with the take before them at the same size, which show the same picture.
    var pictures: [PlannedShotV1] {
        enumerated().filter { $0.offset == 0 || !$0.element.continuesPrevious || $0.element.size != self[$0.offset - 1].size }.map(\.element)
    }

    /// Each cut inside the timeline: two shots in a row that are not one continued take.
    var cuts: [(before: PlannedShotV1, after: PlannedShotV1)] {
        zip(self, dropFirst()).filter { !$1.continuesPrevious }.map { (before: $0, after: $1) }
    }
}
