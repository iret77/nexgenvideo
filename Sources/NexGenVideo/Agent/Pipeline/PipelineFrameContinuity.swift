import Foundation
import NexGenEngine

/// The continuity part of a production frame's reference plan: state sheets as required references and earlier
/// approved frames as additional identity anchors.
enum PipelineFrameContinuity {
    static let stateSheetRole = "stateSheet"
    static let predecessorRole = "predecessorFrame"
    static let anchorRole = "identityAnchor"

    /// Anchors depend on which frames are approved. A finished frame is checked against the anchors it was made with.
    enum Anchors: Sendable {
        case current
        case recorded(FrameReferencePlanV1)
    }

    struct ApprovedFrame: Sendable, Equatable {
        let shotID: String
        let role: String
        let path: String
        let sha256: String
    }

    static func isAnchor(_ binding: FrameReferenceBindingV1) -> Bool { [predecessorRole, anchorRole].contains(binding.role) }

    // MARK: - Reference budget

    /// Required references keep their order and are never dropped: what the model cannot accept is a named deficit.
    /// Optional ones fill the rest by fixed priority: predecessor frame, planned optional references, identity anchors.
    static func plan(shotID: String, capacity: Int, bindings: [FrameReferenceBindingV1],
                     deficits: [FrameReferenceDeficitV1]) -> FrameReferencePlanV1 {
        let required = bindings.filter(\.isRequired)
        let optional = bindings.filter { !$0.isRequired }
        let ranked = optional.filter { $0.role == predecessorRole } + optional.filter { !isAnchor($0) } + optional.filter { $0.role == anchorRole }
        let ordered = required + ranked
        let limit = max(0, capacity)
        let overflow = required.dropFirst(limit).map { value in
            FrameReferenceDeficitV1(requirementID: value.requirementIDs.joined(separator: ","),
                detail: "The selected model accepts \(limit) reference images, but this frame requires \(required.count): "
                    + "\(value.entityID.isEmpty ? value.role : value.entityID) (\(value.role)) does not fit. Choose a model with a higher limit.")
        }
        return FrameReferencePlanV1(shotID: shotID, maxReferenceImages: limit, bindings: Array(ordered.prefix(limit)),
            optionalDrops: ordered.dropFirst(limit).filter { !$0.isRequired }, deficits: deficits + overflow)
    }

    /// Separates the roles of one image that serves several obligations.
    static let roleSeparator = "+"

    static func roles(of binding: FrameReferenceBindingV1) -> [String] { binding.role.components(separatedBy: roleSeparator) }

    /// The draft's own obligation and the derived one may use the same sheet; it takes only one place in the budget and keeps every role.
    static func mergingSameImage(_ bindings: [FrameReferenceBindingV1]) -> [FrameReferenceBindingV1] {
        var out: [FrameReferenceBindingV1] = []
        for value in bindings {
            guard let index = out.firstIndex(where: { $0.path == value.path && $0.sha256 == value.sha256 && $0.entityID == value.entityID }) else {
                out.append(value)
                continue
            }
            let first = out[index]
            let role = roles(of: first).contains(value.role) ? first.role : first.role + roleSeparator + value.role
            out[index] = .init(path: first.path, sha256: first.sha256, role: role, entityID: first.entityID, viewID: first.viewID,
                purpose: first.purpose == value.purpose ? first.purpose : first.purpose + " " + value.purpose,
                requirementIDs: first.requirementIDs + value.requirementIDs, isRequired: first.isRequired || value.isRequired, priority: first.priority)
        }
        return out
    }

    // MARK: - State sheets

    /// A shot plans the sheets of everything it shows; each boundary frame uses only what that boundary shows. A binding of
    /// an element the row names, or of any state of it, stays only at a boundary that shows exactly that state, whatever its path.
    static func shownAtBoundary(_ bindings: [FrameReferenceBindingV1], row: ContinuityRowV1, role: String,
                                canon: ContinuityCanonV1) -> [FrameReferenceBindingV1] {
        let shown = row.appearances(role: role)
        let visible = Set(shown.map(\.shownEntityID))
        let families = Set((row.shows + row.ends).map(\.entityID))
        // A derived state may list the base sheet as an inherited reference; only its own sheets prove it.
        let own = Set(shown.flatMap { item in
            Array(canon.sheets(of: item.shownEntityID).values) + (item.stateID == nil ? canon.referenceImages(of: item.shownEntityID) : [])
        })
        let excluded = Set((row.shows + row.ends).filter { !visible.contains($0.shownEntityID) }.flatMap {
            Array(canon.sheets(of: $0.shownEntityID).values) + canon.referenceImages(of: $0.shownEntityID)
        }).subtracting(own)
        return bindings.filter { binding in
            !excluded.contains(binding.path)
                && (binding.entityID.isEmpty || !families.contains(canon.families.root(of: binding.entityID)) || visible.contains(binding.entityID))
        }
    }

    /// Every shown state keeps its sheet as a required reference: a missing one is added, an optional one is raised.
    static func requiringStateSheets(_ requirements: PipelineContinuityRequirements, canon: ContinuityCanonV1,
                                     planned: [FrameReferenceBindingV1]) -> [FrameReferenceBindingV1] {
        var out = planned
        for subject in requirements.subjects where subject.isStateSheet {
            let paths = Set(canon.sheets(of: subject.shownEntityID).values)
            guard !out.contains(where: { $0.isRequired && paths.contains($0.path) }) else { continue }
            let id = "state-sheet-" + subject.shownEntityID
            let purpose = "Exact state of \(canon.name(of: subject.entityID)) in this frame."
            if let index = out.firstIndex(where: { paths.contains($0.path) }) {
                let value = out[index]
                let role = ([stateSheetRole] + roles(of: value).filter { $0 != stateSheetRole }).joined(separator: roleSeparator)
                out[index] = .init(path: value.path, sha256: value.sha256, role: role, entityID: subject.shownEntityID,
                    viewID: value.viewID, purpose: purpose + " " + value.purpose, requirementIDs: value.requirementIDs + [id],
                    isRequired: true, priority: value.priority)
            } else {
                out.append(.init(path: subject.path, sha256: subject.sha256, role: stateSheetRole, entityID: subject.shownEntityID,
                    viewID: subject.viewID, purpose: purpose, requirementIDs: [id], isRequired: true, priority: out.count))
            }
        }
        return out
    }

    // MARK: - Earlier approved frames

    /// The predecessor frame plus, for every element it does not show in the same state, the first approved frame
    /// that does. `excluding` names frames by `frameID`. `approved` returns a frame only when it is current and its audit is resolved.
    static func anchors(shotID: String, role: String, rows: [ContinuityRowV1], order: [String], predecessorShotID: String?,
                        canon: ContinuityCanonV1, planned: [FrameReferenceBindingV1], excluding: Set<String> = [],
                        approved: (_ shotID: String, _ role: String) -> ApprovedFrame?) -> [FrameReferenceBindingV1] {
        let byShot = Dictionary(rows.map { ($0.targetID, $0) }, uniquingKeysWith: { first, _ in first })
        guard let index = order.firstIndex(of: shotID), let row = byShot[shotID] else { return [] }
        func usable(_ earlier: String, _ role: String) -> ApprovedFrame? {
            excluding.contains(frameID(earlier, role)) ? nil : approved(earlier, role)
        }
        let shown = row.appearances(role: role)
        let subjects = shown.filter { $0.kind != .location }
        var used = Set(planned.map(\.path))
        var out: [FrameReferenceBindingV1] = []

        func same(_ frame: ApprovedFrame) -> [ContinuityRowV1.Appearance] {
            let visible = byShot[frame.shotID]?.appearances(role: frame.role) ?? []
            return shown.filter { item in visible.contains { $0.entityID == item.entityID && $0.shownEntityID == item.shownEntityID } }
        }
        func changed(_ frame: ApprovedFrame) -> [ContinuityRowV1.Appearance] {
            let visible = byShot[frame.shotID]?.appearances(role: frame.role) ?? []
            return shown.filter { item in visible.contains { $0.entityID == item.entityID && $0.shownEntityID != item.shownEntityID } }
        }

        var covered = Set<String>()
        let predecessor: ApprovedFrame? = role == "end"
            ? usable(shotID, "start") ?? predecessorShotID.flatMap { usable($0, "end") ?? usable($0, "start") }
            : predecessorShotID.flatMap { usable($0, "end") ?? usable($0, "start") }
        if let predecessor, used.insert(predecessor.path).inserted {
            let kept = same(predecessor), differs = changed(predecessor)
            if !kept.isEmpty {
                covered = Set(kept.map(\.entityID))
                let visible = byShot[predecessor.shotID]?.appearances(role: predecessor.role) ?? []
                let moved = kept.filter { item in
                    guard item.kind == .prop, let before = visible.first(where: { $0.entityID == item.entityID }) else { return false }
                    return canon.holder(of: before) != canon.holder(of: item) || canon.holding(of: before) != canon.holding(of: item)
                }
                var purpose = "Earlier approved frame: keep " + kept.map { canon.name(of: $0.shownEntityID) }.joined(separator: ", ") + " exactly as shown here"
                if !moved.isEmpty {
                    purpose += ", but only the look of " + moved.map { canon.name(of: $0.shownEntityID) }.joined(separator: ", ")
                        + ", because who holds it has changed"
                }
                purpose += differs.isEmpty ? "." : "; take " + differs.map { canon.name(of: $0.shownEntityID) }.joined(separator: ", ")
                    + " from its own state sheet, because its state is different now."
                let entity = kept.first { $0.kind != .location } ?? kept[0]
                out.append(binding(predecessor, role: predecessorRole, entityID: entity.shownEntityID, purpose: purpose, priority: planned.count))
            }
        }
        for subject in subjects where !covered.contains(subject.entityID) {
            search: for earlier in order[..<index] {
                for earlierRole in ["start", "end"] {
                    guard byShot[earlier]?.appearances(role: earlierRole).contains(where: { $0.entityID == subject.entityID
                        && $0.shownEntityID == subject.shownEntityID }) == true,
                          let frame = usable(earlier, earlierRole), changed(frame).isEmpty else { continue }
                    covered.formUnion(same(frame).map(\.entityID))
                    if used.insert(frame.path).inserted {
                        out.append(binding(frame, role: anchorRole, entityID: subject.shownEntityID,
                            purpose: "Earlier approved frame of \(canon.name(of: subject.shownEntityID)): match its identity.", priority: planned.count + out.count))
                    }
                    break search
                }
            }
        }
        return out
    }

    static func frameID(_ shotID: String, _ role: String) -> String { "earlier-frame-" + shotID + "-" + role }

    /// The frames of the shots right before and after this one that show another view: a full frame carries its composition over.
    /// The view is the framing and the camera the frame's own prompt states; an unplanned camera position is never the same one.
    static func neighboursWithAnotherView(shotID: String, role: String, shots: [StoryboardTimingV1.PlannedShot],
                                          cameras: [String: ExecutionCameraPlanV1],
                                          endBoundaries: [String: ProductionFrameBoundaryV1]) -> Set<String> {
        guard let index = shots.firstIndex(where: { $0.id == shotID }) else { return [] }
        func view(_ shot: StoryboardTimingV1.PlannedShot, _ role: String) -> [String]? {
            guard let camera = cameras[shot.id], PromptComposer.ShotProjection.cameraPosition(camera, role: role) != nil else { return nil }
            let end = role == "end" ? endBoundaries[shot.id] : nil
            let line = PromptComposer.ShotProjection.cameraLine(camera, view: shot.framing.cameraView, role: role, endBoundary: end)
            return [end?.framing ?? shot.framing.scale, line].map(ProductionIdentifierNormalizerV1.canonical)
        }
        let own = view(shots[index], role)
        return Set([index - 1, index + 1].filter(shots.indices.contains).flatMap { neighbour in
            ["start", "end"].filter { own == nil || view(shots[neighbour], $0) != own }.map { frameID(shots[neighbour].id, $0) }
        })
    }

    private static func binding(_ frame: ApprovedFrame, role: String, entityID: String, purpose: String, priority: Int) -> FrameReferenceBindingV1 {
        .init(path: frame.path, sha256: frame.sha256, role: role, entityID: entityID, viewID: frame.role, purpose: purpose,
            requirementIDs: [frameID(frame.shotID, frame.role)], isRequired: false, priority: priority)
    }

    /// The active frame of a shot when its evidence is current and it passes the per-frame checks of Frames approval, provenance included.
    static func approvedFrame(shotID: String, role: String, projection: ProductionPlanProjectionV1, dataRoot: URL) -> ApprovedFrame? {
        guard projection.shots.contains(where: { $0.id == shotID }), projection.requiredFrameRoles(for: shotID).contains(role) else { return nil }
        do {
            let frame = try PipelineProductionFramesWriter.requireFrame(shotID: shotID, role: role, projection: projection, dataRoot: dataRoot)
            let audit = try ProductionPlanFramesV1.requireApprovableFrame(shotID: shotID, role: role, path: frame.path,
                style: ProductionStyleStoreV1.load(dataRoot: dataRoot), dataRoot: dataRoot)
            try FrameAuditExpectations.requireCurrent(audit, dataRoot: dataRoot)
            try ProductionPlanFramesV1.requireProvenance(shotID: shotID, path: frame.path, sha256: audit.renderSha256, dataRoot: dataRoot)
            return .init(shotID: shotID, role: role, path: frame.path, sha256: audit.renderSha256)
        } catch { return nil }
    }

    /// The anchors a finished frame was generated with. Each submitted one is still an unchanged host-recorded frame of this
    /// project; omitted ones were never sent, so they stay as recorded.
    static func recordedAnchors(_ plan: FrameReferencePlanV1, projection: ProductionPlanProjectionV1, dataRoot: URL) throws -> [FrameReferenceBindingV1] {
        try recordedAnchors(plan) { value in
            _ = try ProjectLocalFile.requireHash(value.sha256, at: value.path, dataRoot: dataRoot)
            let known = try projection.shots.contains { shot in
                guard value.requirementIDs == [frameID(shot.id, value.viewID)],
                      projection.requiredFrameRoles(for: shot.id).contains(value.viewID) else { return false }
                let index = try PipelineProductionFrameCandidates.load(shotID: shot.id, role: value.viewID,
                    project: projection.header.projectID, dataRoot: dataRoot)
                return try index.candidates.contains { reference in
                    let candidate = try PipelineProductionFrameCandidates.candidate(reference, index: index, dataRoot: dataRoot)
                    return candidate.receipt.frame.path == value.path && candidate.usage.outputSHA256 == value.sha256
                }
            }
            guard known else { throw GateBlocked("An earlier frame used as an identity anchor is no longer a recorded frame of this project.") }
        }
    }

    static func recordedAnchors(_ plan: FrameReferencePlanV1, verifySubmitted: (FrameReferenceBindingV1) throws -> Void) rethrows -> [FrameReferenceBindingV1] {
        let submitted = plan.bindings.filter(isAnchor)
        for value in submitted { try verifySubmitted(value) }
        return submitted + plan.optionalDrops.filter(isAnchor)
    }
}
