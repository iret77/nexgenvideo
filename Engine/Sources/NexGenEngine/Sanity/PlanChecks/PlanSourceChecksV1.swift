import Foundation

/// Whether the model gets what it needs to show the planned people, places and movement.
enum PlanSourceChecksV1 {
    // MARK: - Bible

    static func bible(_ bible: Bible?) -> [Finding] {
        guard let bible else { return [] }
        return bible.characters.filter { !$0.sheets.isEmpty && $0.sheets["front"] == nil }.map {
            Finding(.noFrontSheet, message: "Character \($0.name) has sheets but no front view, the best default reference.")
        } + bible.locations.flatMap(geometry)
    }

    /// Views of one place agree only while they come from its one panorama.
    private static func geometry(_ location: Location) -> [Finding] {
        let scene = location.scene3d
        guard !scene.povs.isEmpty else {
            guard !scene.panorama.trimmingCharacters(in: .whitespaces).isEmpty, !location.sheets.isEmpty else { return [] }
            return [Finding(.scene3dPovsUnrecorded, message:
                "\(location.name) has a panorama and \(location.sheets.count) sheet(s) but no recorded views. Record the `scene3d` "
                + "result of extract_scene3d_povs, otherwise no reverse shot can be derived.")]
        }
        var out: [Finding] = []
        let single = Scene3DCamera.viewsWithoutReverse(in: scene.specs)
        if !single.isEmpty {
            out.append(Finding(.scene3dViewWithoutReverse, message:
                "\(location.name): \(single.joined(separator: ", ")) have no opposite view, so the model would invent the far wall "
                + "in a reverse shot. Extract the opposite views too."))
        }
        let strays = Set(location.sheets.keys).subtracting(scene.povs.map(\.name)).sorted()
        if !strays.isEmpty {
            out.append(Finding(.scene3dSheetNotInPovSet, message:
                "\(location.name): \(strays.joined(separator: ", ")) do not come from its panorama, so shots using them can disagree "
                + "with the rest of the place."))
        }
        return out
    }

    static func proportions(_ shots: [PlannedShotV1], bible: Bible?) -> [Finding] {
        (bible?.locations ?? []).compactMap { location in
            guard let anchorID = location.proportionAnchorShot?.trimmingCharacters(in: .whitespaces), !anchorID.isEmpty else { return nil }
            guard let anchor = shots.first(where: { $0.id == anchorID }) else {
                return Finding(.proportionAnchorUnknown, message: "\(location.name) names \(anchorID) as proportion_anchor_shot, which the plan does not have.")
            }
            let shown = (anchor.shows ?? []).filter { $0.kind == .location }
            guard !shown.isEmpty, !shown.contains(where: { $0.entityID == location.id || $0.shownEntityID == location.id }) else { return nil }
            return Finding(.proportionAnchorMismatch, shotId: anchor.id, message:
                "\(location.name) takes its proportions from \(anchor.id), but that shot shows \(shown.map(\.shownEntityID).joined(separator: ", ")).")
        }
    }

    static func views(_ shots: [PlannedShotV1]) -> [Finding] {
        var views: [String: Set<String>] = [:]
        var users: [String: [String]] = [:]
        for shot in shots {
            let places = Set((shot.shows ?? []).filter { $0.kind == .location }.flatMap { [$0.entityID, $0.shownEntityID] })
            for asset in (shot.references ?? []).map(\.asset) {
                guard let place = asset.entityID, places.contains(place), let view = asset.viewID else { continue }
                views[place, default: []].insert(view)
                if users[place]?.contains(shot.id) != true { users[place, default: []].append(shot.id) }
            }
        }
        return views.filter { $0.value.count >= 2 }.sorted { $0.key < $1.key }.map { place, names in
            let ids = users[place] ?? []
            return Finding(.multiViewLocation, shotId: ids.first, relatedShotIds: Array(ids.dropFirst()), message:
                "\(place) is used with the views \(names.sorted().joined(separator: ", ")). They must not contradict each other in what they show.")
        }
    }

    // MARK: - References

    static func references(_ shots: [PlannedShotV1]) -> [Finding] {
        shots.compactMap { shot in
            // A chained shot is anchored by its predecessor and a frame carries its own Bible references.
            guard shot.execution.sourceMode == .generated, shot.delivery == .providerVideo, !shot.isChained, shot.frameRoles.isEmpty,
                  let requirement = shot.execution.generationRequirement, requirement.sourceVideoAssetID == nil,
                  let shows = shot.shows, !shows.isEmpty else { return nil }
            if requirement.referenceDemandIDs.isEmpty && requirement.identityLockAssetIDs.isEmpty {
                return Finding(.missingBibleAnchorForT2V, shotId: shot.id, message:
                    "The shot is made from text alone but shows \(shows.map(\.shownEntityID).joined(separator: ", ")). Without a frame or "
                    + "reference the model invents them, so they will not match the other shots.")
            }
            let pictures = (shot.references ?? []).map(\.asset).filter { $0.modality == .image || $0.modality == .video }
            // A picture without a named subject may show anyone.
            guard !pictures.isEmpty, pictures.allSatisfy({ $0.entityID != nil }) else { return nil }
            let covered = Set(pictures.flatMap { [$0.entityID, $0.stateID].compactMap { $0 } + $0.canonIDs })
            let missing = (shot.people ?? []).filter { !covered.contains($0.entityID) && !covered.contains($0.shownEntityID) }
            guard !missing.isEmpty else { return nil }
            return Finding(.requiredReferenceMissing, shotId: shot.id, message:
                "The shot shows \(missing.map(\.shownEntityID).joined(separator: ", ")) without a reference of them.")
        }
    }

    private static let crowdWords = ["crowd", "menge", "zuschauer", "publikum", "zuschauermenge", "statisten", "passanten",
        "passantinnen", "leute", "spectators", "audience", "bystanders", "extras"]

    static func crowds(_ shots: [PlannedShotV1]) -> [Finding] {
        shots.compactMap { shot in
            guard shot.execution.sourceMode != .imported, let shows = shot.shows, !shows.contains(where: { $0.kind == .ensemble }) else { return nil }
            let words = Set(shot.execution.primaryAction.lowercased().split { !$0.isLetter }.map(String.init))
            guard let word = crowdWords.first(where: words.contains) else { return nil }
            return Finding(.undefinedGroup, shotId: shot.id, message:
                "The action names a group (\"\(word)\"), but the shot shows no ensemble of the Bible, so the model invents one.")
        }
    }

    // MARK: - First moment and movement

    private static let poseVerbs = ["steht", "sitzt", "kniet", "kauert", "lehnt", "hält", "blickt",
        "schaut", "streckt", "legt", "wirft", "zeigt", "greift", "hebt", "senkt", "neigt", "stützt",
        "umarmt", "öffnet", "schließt", "stands", "sits", "kneels", "leans", "holds", "looks", "gazes",
        "reaches", "lifts", "lowers", "tilts", "rests", "opens", "closes"]

    static func firstMoment(_ shots: [PlannedShotV1]) -> [Finding] {
        shots.compactMap { shot in
            guard shot.frameRoles.contains("start"), let people = shot.startPeople, !people.isEmpty else { return nil }
            let state = shot.execution.startState
            let unclear = people.filter { person in
                let placed = shot.execution.blocking.filter { $0.entityID == person.shownEntityID }
                guard placed.allSatisfy({ ($0.performance ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return false }
                let text = ([state.summary, state.spatialState ?? ""] + placed.map(\.relation)).joined(separator: " ").lowercased()
                return Set(text.split { !$0.isLetter }.map(String.init)).isDisjoint(with: poseVerbs)
            }
            guard !unclear.isEmpty else { return nil }
            return Finding(.noBlockingAtT0, shotId: shot.id, message:
                "The start frame shows \(unclear.map(\.shownEntityID).joined(separator: ", ")), but neither the start state nor the blocking "
                + "names a pose. Add the pose or a performance to the blocking.")
        }
    }

    static func expandingCamera(_ shots: [PlannedShotV1]) -> [Finding] {
        shots.compactMap { shot in
            guard !shot.isChained, shot.delivery == .providerVideo, let requirement = shot.execution.generationRequirement,
                  requirement.requiresFirstFrame, !requirement.requiresLastFrame, let takesLastFrame = shot.route?.takesLastFrame,
                  let movement = CameraMovement(rawValue: shot.execution.camera.movementID),
                  CameraMoves.isExpandingMove(movement, detail: shot.execution.camera.movementDetail) else { return nil }
            return takesLastFrame
                ? Finding(.expandingCameraNeedsEndFrame, shotId: shot.id, message:
                    "The camera move (\(movement.rawValue)) brings new space into the picture that only an end frame can show. Without one "
                    + "the model invents it. Plan an end frame or a move that stays inside the start frame.")
                : Finding(.expandingCameraNoEndKeyframeSupport, shotId: shot.id, message:
                    "The camera move (\(movement.rawValue)) brings new space into the picture, but the chosen model takes no end frame. "
                    + "Choose another model or a smaller move.")
        }
    }

    // MARK: - The bound model

    static func model(_ shots: [PlannedShotV1], facts: ProductionPlanFactsV1) -> [Finding] {
        let aspect = facts.brief.flatMap {
            try? Aspect.resolveBriefAspect(aspectRatio: $0.aspectRatio.rawValue, aspectRatioOther: $0.aspectRatioOther)
        }
        let ensembles = Dictionary((facts.bible?.ensembles ?? []).map { ($0.id, $0.memberCount) }, uniquingKeysWith: { first, _ in first })
        return shots.flatMap { shot -> [Finding] in
            guard let route = shot.route, let requirement = shot.execution.generationRequirement else { return [] }
            var out: [Finding] = []
            let ratios = route.aspectRatios ?? [], offered = ratios.compactMap(Aspect.freeformValue)
            if let aspect, let wanted = Aspect.freeformValue(aspect), !offered.isEmpty, offered.count == ratios.count,
               !offered.contains(where: { abs($0 - wanted) <= 0.05 }) {
                out.append(Finding(.ratioNotSupported, shotId: shot.id, message:
                    "The Brief asks for \(aspect); the chosen model makes \(ratios.joined(separator: ", "))."))
            }
            if let minimum = route.minimumDurationSeconds, shot.takeSeconds < minimum {
                out.append(Finding(.shotUnderModelMinimum, shotId: shot.id, message: String(
                    format: "The shot has %.1f s, the chosen model makes at least %.1f s. The rest is paid for and cut off.",
                    shot.takeSeconds, minimum)))
            }
            if let maximum = route.maximumVisibleCharacters, requirement.visibleEntityCount <= maximum, let people = shot.people {
                let count = people.reduce(0) { sum, person in
                    let members = person.kind == .ensemble ? ensembles[person.entityID] ?? 1 : 1
                    return sum > Int.max - members ? Int.max : sum + members
                }
                if count > maximum {
                    out.append(Finding(.tooManyCharacters, shotId: shot.id, message:
                        "The shot shows \(count) people of the Bible; the chosen model keeps \(maximum) apart."))
                }
            }
            // Required references are counted when the route is bound; optional ones are not.
            let references = (shot.references ?? []).filter { $0.asset.modality != .geometry }
            if let maximum = route.maximumReferences, references.count > maximum,
               references.filter(\.demand.isRequired).count <= maximum {
                out.append(Finding(.referenceCapacityExceeded, shotId: shot.id, message:
                    "The shot plans \(references.count) references; the chosen model takes \(maximum). Decide which ones matter."))
            }
            return out
        }
    }

    private static let filteredMedia: Set<VisualMedium> = [.cg3d, .animation2d, .illustration, .stopMotion, .mixed, .other]

    static func medium(_ shots: [PlannedShotV1], brief: Brief?) -> [Finding] {
        guard let medium = brief?.visualMedium else { return [] }
        return shots.compactMap { shot in
            guard shot.execution.sourceMode != .imported, let people = shot.people else { return nil }
            if [.liveActionRealistic, .liveActionStylized].contains(medium), shot.delivery == .timelineAnimatedStill, !people.isEmpty {
                return Finding(.stillOnlyLiveActionWithCharacters, shotId: shot.id, message:
                    "The shot is an animated still with \(people.map(\.shownEntityID).joined(separator: ", ")). In live action people need a real take.")
            }
            guard filteredMedia.contains(medium), shot.delivery == .providerVideo, people.count >= 2,
                  let size = shot.size, ![.insert, .aerial].contains(size) else { return nil }
            let rate = [.wide, .full, .pov].contains(size) ? "about half" : "about nine out of ten"
            return Finding(.blockingRiskMultiCharacter, shotId: shot.id, message:
                "\(people.count) characters in one \(size.rawValue) picture: the output filter of the video model refused \(rate) of such takes. "
                + "Split the shot into single characters, or use an animated still (mode_id=timeline_animated_still) after the user agreed.")
        }
    }
}

/// An expanding move brings new space into the picture that a start frame alone cannot anchor.
enum CameraMoves {
    private static let movePatterns: [(category: String, patterns: [String])] = [
        ("pull", ["pull-out", "pull out", "pull-back", "pullback", "pull back", "dolly-out", "dolly out"]),
        ("pan", ["pan ", "panning", " pan", "whip pan", "whip-pan"]),
        ("tilt", ["tilt up", "tilt down", "tilts up", "tilts down", "tilting"]),
        ("track", ["tracking shot", "tracking ", "track ", "dolly shot", "dolly along", "trucking"]),
        ("orbit", ["orbit", "circle around", "rotate around"]),
        ("crane", ["crane up", "crane down", "boom up", "boom down", "jib"]),
        ("zoom", zoomExpandingPatterns),
    ]
    private static let zoomExpandingPatterns = ["zoom-out", "zoom out", "zoom back"]

    static func isExpandingMove(_ movement: CameraMovement, detail: String?) -> Bool {
        let text = detail?.lowercased() ?? ""
        switch movement {
        case .pan, .tilt, .dollyOut, .tracking, .crane, .orbit: return true
        case .zoom: return zoomExpandingPatterns.contains(where: text.contains)
        case .other: return movePatterns.contains { $0.patterns.contains(where: text.contains) }
        case .static, .dollyIn, .handheld: return false
        }
    }
}
