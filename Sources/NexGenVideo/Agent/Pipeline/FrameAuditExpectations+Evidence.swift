import Foundation
import NexGenEngine

/// The further checks of a still from knowledge 3.8.2 on (post-audio-legal ch. 19 "Still sign-off"), each
/// stated from the approved data. A check without approved data behind it is left out.
extension FrameAuditExpectations {
    static let wholePictureKey = "whole_picture"
    static let physicalKey = "physical_plausibility"
    static let identityKey = "identity_details"
    static let backgroundKey = "background_figures"
    static let neighboursKey = "scene_neighbours"
    static let fixedSidePrefix = "fixed_side."
    static let preservedKey = "preserved_from_source"
    static let requestedChangeKey = "requested_change"

    /// Checks that always have a verdict; "not applicable" cannot settle them.
    static let alwaysJudgedKeys = [wholePictureKey, preservedKey, requestedChangeKey]

    static let evidenceInstruction = "Look at the whole picture first, then at its details. Trace every visible limb to its owner, and every grip, contact and support to the object it carries. Compare with the identity sheets, the plan and the neighbouring stills. Follow check_order: the requested correction is judged last. Finish every check even after one fails. Report only departures from the brief, the plan or physics; leave harmless details nobody asked for out of the findings. Never put these checks into a generation prompt. A corrected, cropped or upscaled still is a new picture: inspect and audit it from the start."

    static func evidence(shot: ExecutionShotV1, role: String, picture: String, projection: ProductionPlanProjectionV1,
                         imageSHA256: String?, dataRoot: URL) throws -> [String: String] {
        let plan = try SceneContinuityPlanStoreV1.loadIfPresent(dataRoot: dataRoot)
        return makeEvidence(shot: shot, role: role, picture: picture, bible: try loadBible(dataRoot: dataRoot),
            scene: plan?.scenes.first { $0.shots.contains { $0.shotID == shot.id } },
            neighbours: neighbours(of: shot.id, projection: projection, plan: plan),
            correction: try correction(shotID: shot.id, role: role, imageSHA256: imageSHA256,
                                       projectID: projection.header.projectID, dataRoot: dataRoot))
    }

    static func makeEvidence(shot: ExecutionShotV1, role: String, picture: String, bible: Bible?, scene: SceneContinuityV1?,
                             neighbours: [String], correction: PipelineProductionFrameCandidates.Iteration?) -> [String: String] {
        let line = scene?.shots.first { $0.shotID == shot.id }
        let state = role == "end" ? shot.endState : shot.startState
        var seen = Set<String>()
        let entityIDs = shot.blocking.map(\.entityID).filter { seen.insert($0).inserted }
        var result: [String: String] = [:]

        var whole = ["The whole picture, with every edge and the background, agrees with the approved plan: " + picture]
        if let line { whole.append("Behind the subject: " + line.background) }
        if let scene { whole.append("Time and light: " + scene.timeAndLight) }
        result[wholePictureKey] = whole.joined(separator: "; ")

        var owners = entityIDs.filter { entityID in
            switch bible?.lookupId(entityID) {
            case .prop, .location: false
            case .character, .ensemble, nil: true
            }
        }.map { bible?.name(of: $0) ?? $0 }
        if let line, !line.extras.isEmpty { owners.append("the planned background people") }
        let ownership = owners.isEmpty ? "No limb is visible without an owner."
            : "Every visible limb traces back to its owner (\(owners.joined(separator: ", ")))."
        result[physicalKey] = ownership
            + " Reach, grips, contacts, attachments and supports hold in this state, with no extra or missing connection: \(state.summary)"

        let identities = entityIDs.compactMap { identity(of: $0, bible: bible) }
        if !identities.isEmpty {
            result[identityKey] = "Match the approved identity sheet, body details included. " + identities.joined(separator: " ")
        }
        if let line {
            result[backgroundKey] = line.extras.isEmpty ? "No background people."
                : "Exactly these background people: " + line.extras.map { "\($0.count), \($0.place), \($0.activity)" }.joined(separator: "; ")
            for side in line.fixedSides {
                let base = fixedSidePrefix + slug(side.subjectID) + "." + slug(side.detail)
                var key = base, number = 2
                while result[key] != nil { key = base + "-\(number)"; number += 1 }
                result[key] = "\(side.detail): on the \(side.side.rawValue) side of \(bible?.name(of: side.subjectID) ?? side.subjectID)'s own body, whatever the side of the picture."
            }
        }
        if !neighbours.isEmpty {
            result[neighboursKey] = "Place, light, wardrobe, props and screen direction agree with the neighbouring shots of this scene. "
                + neighbours.joined(separator: " ")
        }
        if let correction {
            result[preservedKey] = "Unchanged from the source still: " + correction.sources.map { source in
                source.aspects.map { $0.rawValue.lowercased() }.joined(separator: ", ") + " of " + source.image.path
            }.joined(separator: "; ")
            result[requestedChangeKey] = "The requested correction is visible (\(correction.reason.rawValue.lowercased()))"
                + (correction.note.isEmpty ? "." : ": " + correction.note)
        }
        return result
    }

    static func neighbours(of shotID: String, projection: ProductionPlanProjectionV1, plan: SceneContinuityPlanV1?) -> [String] {
        let around = sceneNeighbours(of: shotID, projection: projection)
        func handover(_ outgoing: String, _ incoming: String) -> String {
            plan?.boundary(from: outgoing, to: incoming).map { " Handover: " + $0.handover } ?? ""
        }
        return [
            around.before.map { "The shot before ends: " + $0.endState.summary + handover($0.id, shotID) },
            around.after.map { "The shot after begins: " + $0.startState.summary + handover(shotID, $0.id) },
        ].compactMap { $0 }
    }

    /// The recorded stills of the neighbouring shots of the same scene, for the comparison.
    static func neighbourStills(of shotID: String, dataRoot: URL) throws -> [[String: String]] {
        let around = sceneNeighbours(of: shotID, projection: try ProductionPlanningLineageV2.projection(dataRoot: dataRoot))
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(PipelineLayout.framesManifestFile).path) else { return [] }
        let manifest = try loadFramesManifest(dataRoot: dataRoot)
        return [("before", around.before), ("after", around.after)].flatMap { position, shot -> [[String: String]] in
            guard let shot else { return [] }
            return (manifest.shot(shot.id)?.frames ?? []).map {
                ["position": position, "shot_id": shot.id, "role": $0.role, "path": $0.path]
            }
        }
    }

    private static func sceneNeighbours(of shotID: String,
                                        projection: ProductionPlanProjectionV1) -> (before: ExecutionShotV1?, after: ExecutionShotV1?) {
        let scenes = Dictionary(projection.editorialBindings.map { ($0.shotID, $0.sceneID) }, uniquingKeysWith: { first, _ in first })
        let shots = projection.shots
        guard let scene = scenes[shotID], let index = shots.firstIndex(where: { $0.id == shotID }) else { return (nil, nil) }
        func sameScene(_ position: Int) -> ExecutionShotV1? {
            shots.indices.contains(position) && scenes[shots[position].id] == scene ? shots[position] : nil
        }
        return (sameScene(index - 1), sameScene(index + 1))
    }

    /// The redo or remix the audited image was generated for; nil for a first take. Without a hash the current frame is meant.
    private static func correction(shotID: String, role: String, imageSHA256: String?, projectID: String,
                                   dataRoot: URL) throws -> PipelineProductionFrameCandidates.Iteration? {
        let index = try PipelineProductionFrameCandidates.load(shotID: shotID, role: role, project: projectID, dataRoot: dataRoot)
        for reference in index.candidates.reversed() where imageSHA256 != nil || reference.id == index.active {
            let candidate = try PipelineProductionFrameCandidates.candidate(reference, index: index, dataRoot: dataRoot)
            if let imageSHA256, candidate.usage.outputSHA256 != imageSHA256 { continue }
            guard let request = candidate.receipt.inputs.first(where: { $0.role == "host.frame-iteration" }) else { return nil }
            _ = try PipelineGenerationEvidenceSnapshot.requireExact(request.sha256, path: request.path, root: dataRoot)
            return try PlanningWriterIO.read(PipelineProductionFrameCandidates.Iteration.self, at: request.path, dataRoot: dataRoot)
        }
        return nil
    }

    /// Whole picture and physics first, the correction last.
    static func reviewOrder(_ keys: some Sequence<String>) -> [String] {
        let present = Set(keys)
        let first = [wholePictureKey, physicalKey], last = [preservedKey, requestedChangeKey]
        let known = Set(first + last + standardAuditCheckKeys)
        return (first + standardAuditCheckKeys).filter { present.contains($0) }
            + present.subtracting(known).sorted() + last.filter { present.contains($0) }
    }

    /// The plain heading of these checks in Review; nil for the checks every project has.
    static func title(of key: String) -> String? {
        switch key {
        case wholePictureKey: String(localized: "Whole picture")
        case physicalKey: String(localized: "Bodies, grips and contacts")
        case identityKey: String(localized: "Match with the identity sheet")
        case backgroundKey: String(localized: "Background people")
        case neighboursKey: String(localized: "Match with the shots before and after")
        case preservedKey: String(localized: "What had to stay the same")
        case requestedChangeKey: String(localized: "Requested change")
        default: key.hasPrefix(fixedSidePrefix) ? String(localized: "Detail on its side of the body") : nil
        }
    }

    private static func identity(of entityID: String, bible: Bible?) -> String? {
        func text(_ name: String, _ trait: String, _ attributes: [String: String], _ sheets: [String: String]) -> String {
            var details = trait.isEmpty ? [] : [trait]
            for attribute in attributes.sorted(by: { $0.key < $1.key }) {
                details.append("\(attribute.key.replacingOccurrences(of: "_", with: " ")) \(attribute.value)")
            }
            if !sheets.isEmpty { details.append("sheets " + sheets.values.sorted().joined(separator: ", ")) }
            return "\(name): \(details.joined(separator: "; "))."
        }
        switch bible?.lookupId(entityID) {
        case .character(let value): return text(value.name, value.hardRecognitionTrait, value.attributes, value.sheets)
        case .ensemble(let value): return text(value.name, value.hardRecognitionTrait, value.attributes, value.sheets)
        case .prop, .location, nil: return nil
        }
    }

    private static func slug(_ value: String) -> String {
        value.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
    }
}
