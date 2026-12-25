import Foundation
import NexGenEngine

/// What a generated image was requested to show, with the approved obligation it serves.
struct ImageVerdictRequest: Equatable, Sendable {
    struct Origin: Codable, Equatable, Sendable {
        let packageID: String
        let batchID: String?
        let itemID: String?
    }
    let expected: String
    let referenceShotID: String?
    let obligationID: String?

    /// The request recorded for an image; nil when none was.
    static func stored(_ origin: Origin, dataRoot: URL) throws -> Self? {
        var batch: GenerationBatchAuthorization?
        if let batchID = origin.batchID, let itemID = origin.itemID { batch = .init(batchID: batchID, itemID: itemID) }
        return try StoryEvidenceStore.imageRequest(packageID: origin.packageID, batch: batch, dataRoot: dataRoot).map {
            .init(expected: $0.expected, referenceShotID: $0.referenceShotID, obligationID: $0.obligationID)
        }
    }
}

/// The recorded look at one exact generated still for its target; frames have their own audit.
struct ImageVerdictV1: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable, CaseIterable {
        case match, mismatch
        case notApplicable = "not_applicable"
    }
    enum Kind: String, Codable, Sendable, CaseIterable {
        case character, ensemble, prop, location, look, sketch

        static func judged(in phase: String?) -> [Kind] {
            switch phase {
            case "production_design": [.look]
            case "bible": [.character, .ensemble, .prop, .location, .look]
            case "shotlist": [.sketch]
            default: []
            }
        }
    }
    enum Check: String, Codable, Sendable, CaseIterable {
        case subject, depictedContent, state, view, panels, oneSidedDetails
        func mustApply(to kind: Kind) -> Bool { self == .subject || (self == .view && kind != .look) }
    }
    struct Subject: Codable, Equatable, Sendable {
        let kind: ImageVerdictV1.Kind
        /// The exact Bible entity, where a state is its own entity; a sketch's moment; a look's name.
        let entityID: String
        let name: String
        var view: String? = nil
    }
    static let maximumMismatchLength = 48

    let mediaID: String
    let sha256: String
    let subject: Subject
    let origin: ImageVerdictRequest.Origin?
    let expected: String
    let referenceShotID: String?
    let obligationID: String?
    /// The approved text it was judged against: the obligation, or the moment of a sketch.
    let approvedSHA256: String?
    var checks: [String: Outcome]
    let observation: String
    /// One short line for the user; set exactly when a check found a mismatch.
    let mismatch: String?
    let receiptID: String
    let transmittedSHA256: String
    let recordedAt: String
    /// The user has answered the image question while this mismatch was shown.
    var answered: Bool? = nil

    var matches: Bool {
        mismatch == nil && Check.allCases.allSatisfy { check in
            checks[check.rawValue] == .match || (checks[check.rawValue] == .notApplicable && !check.mustApply(to: subject.kind))
        }
    }
    /// The picture itself is wrong for its entity, whatever view it is used as.
    var faultsImage: Bool { checks.contains { $0.value == .mismatch && $0.key != Check.view.rawValue } }

    func judges(_ sha256: String, _ kind: Kind, _ entityID: String) -> Bool {
        self.sha256 == sha256 && subject.kind == kind && subject.entityID == entityID
    }
}

struct ImageVerdictDocument: Codable, Equatable, Sendable {
    /// An anchor of a Bible that was approved before generated images needed a verdict.
    struct ApprovedAnchor: Codable, Hashable, Sendable {
        let sha256: String
        let kind: ImageVerdictV1.Kind
        let entityID: String
        let view: String?
    }
    static let path = "image-verdicts.v1.json"
    static let schemaVersion = "image-verdicts/v1"

    let schema: String
    let project: String
    var verdicts: [ImageVerdictV1]
    var approvedAnchors: [ApprovedAnchor]

    static func load(dataRoot: URL) throws -> Self {
        let project = try YAMLArtifactStore(dataRoot: dataRoot).load(ProjectMeta.self, at: PipelineLayout.projectFile).project
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path) else {
            return .init(schema: schemaVersion, project: project, verdicts: [], approvedAnchors: [])
        }
        let document = try PlanningWriterIO.read(Self.self, at: path, dataRoot: dataRoot)
        guard document.schema == schemaVersion, document.project == project else {
            throw GateBlocked("The recorded image checks belong to another project or version.")
        }
        return document
    }

    func save(dataRoot: URL) throws {
        try PlanningWriterIO.json(self).write(to: dataRoot.appendingPathComponent(Self.path), options: .atomic)
    }

    mutating func record(_ new: ImageVerdictV1) throws {
        var verdict = new
        let sameImage = verdicts.filter { $0.judges(verdict.sha256, verdict.subject.kind, verdict.subject.entityID) }
        let answered = sameImage.first {
            $0.answered == true && ($0.faultsImage || $0.subject.view == verdict.subject.view)
                && $0.expected == verdict.expected && $0.approvedSHA256 == verdict.approvedSHA256
        }
        if let answered {
            guard !verdict.matches, verdict.faultsImage || !answered.faultsImage else {
                throw ToolError("The user already answered the image question about \(verdict.mediaID) with this mismatch shown: "
                    + "\(answered.mismatch ?? ""). That difference stands; use another image for \(verdict.subject.name).")
            }
            verdict.answered = true
        }
        verdicts.removeAll {
            $0.mediaID == verdict.mediaID && $0.judges(verdict.sha256, verdict.subject.kind, verdict.subject.entityID)
                && $0.subject.view == verdict.subject.view
        }
        verdicts.append(verdict)
    }
}

/// The recorded verdicts read against the approved facts of this moment.
struct ImageVerdictReview {
    let document: ImageVerdictDocument
    let draft: ShotPlanningDraftV1?
    /// SHA-256 of each Storyboard moment's intent; read only when a sketch was judged.
    var moments: [String: String] = [:]
    let dataRoot: URL

    static func load(dataRoot: URL) throws -> Self {
        let document = try ImageVerdictDocument.load(dataRoot: dataRoot)
        let hasDraft = FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(ShotPlanningDraftV1.currentPath).path)
        let draft = try hasDraft ? PlanningWriterIO.read(ShotPlanningDraftV1.self, at: ShotPlanningDraftV1.currentPath, dataRoot: dataRoot) : nil
        var moments: [String: String] = [:]
        if document.verdicts.contains(where: { $0.subject.kind == .sketch }),
           let board = try? PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false) {
            for moment in board.timing.shots.flatMap(\.moments) { moments[moment.id] = FileDigest.sha256(of: Data(moment.intent.utf8)) }
        }
        return .init(document: document, draft: draft, moments: moments, dataRoot: dataRoot)
    }

    static func digest(_ obligation: ShotPlanningDraftV1.Obligation) throws -> String {
        FileDigest.sha256(of: try PlanningWriterIO.json(obligation))
    }

    /// The approved obligations an image of this entity can serve.
    func obligations(for subject: ImageVerdictV1.Subject) -> [(shotID: String, obligation: ShotPlanningDraftV1.Obligation)] {
        guard let draft else { return [] }
        let kind: BibleAnchorCoverageV1.Kind
        switch subject.kind {
        case .character, .ensemble: kind = .character
        case .location: kind = .location
        case .prop: kind = .prop
        case .look:
            return draft.shots.flatMap { shot in shot.obligations.filter { $0.kind == .look }.map { (shotID: shot.shotID, obligation: $0) } }
        case .sketch: return []
        }
        return BibleAnchorCoverageV1.obligations(namingID: subject.entityID, name: subject.name, kind: kind, in: draft)
    }

    /// Whether the verdict still compares the image with what is approved and requested now, for the entity's name in the Bible.
    func isCurrent(_ verdict: ImageVerdictV1, name: String? = nil) throws -> Bool {
        if let origin = verdict.origin, let request = try ImageVerdictRequest.stored(origin, dataRoot: dataRoot),
           request.expected != verdict.expected
            || (request.obligationID != nil && request.obligationID != verdict.obligationID)
            || (request.referenceShotID != nil && request.referenceShotID != verdict.referenceShotID) { return false }
        if verdict.subject.kind == .sketch { return moments[verdict.subject.entityID] == verdict.approvedSHA256 }
        let serving = obligations(for: .init(kind: verdict.subject.kind, entityID: verdict.subject.entityID, name: name ?? verdict.subject.name))
        guard let shotID = verdict.referenceShotID, let id = verdict.obligationID else {
            return verdict.subject.kind == .look || serving.isEmpty
        }
        guard let obligation = serving.first(where: { $0.shotID == shotID && $0.obligation.id == id })?.obligation else { return false }
        return try Self.digest(obligation) == verdict.approvedSHA256
    }

    /// The verdict that decides about one image: a fault of the picture itself, then a match, then a mismatching view.
    func deciding(_ own: [ImageVerdictV1], view: String? = nil, name: String? = nil) throws -> ImageVerdictV1? {
        let current = try own.filter { try isCurrent($0, name: name) }
        if let fault = current.last(where: \.faultsImage) { return fault }
        let used = current.filter { view == nil || $0.subject.view == view }
        return used.first(where: \.matches) ?? used.last
    }

    /// Why these verdicts on one image do not clear it; nil with a current match.
    func finding(_ own: [ImageVerdictV1], view: String? = nil, name: String? = nil) throws -> String? {
        if let verdict = try deciding(own, view: view, name: name) {
            return verdict.matches ? nil : " does not match: " + (verdict.mismatch ?? "its checks are incomplete")
        }
        return own.contains { view == nil || $0.subject.view == view }
            ? " was checked against an earlier request or obligation" : " has no recorded visual check"
    }

    /// An assigned sketch becomes a reference for later sketches.
    func requireSketch(sha256: String, mediaID: String, shotID: String, momentID: String) throws {
        let own = document.verdicts.filter {
            $0.judges(sha256, .sketch, momentID) && $0.referenceShotID == shotID
        }
        guard let reason = try finding(own) else { return }
        throw GateBlocked("The generated sketch (media \(mediaID), shot \(shotID), moment \(momentID))" + reason
            + ". A sketch needs a current matching visual check before it is assigned: look at it with inspect_media and record the result "
            + "with record_image_verdict. Ask the user before you generate a mismatching sketch again. If the user wants exactly this image, "
            + "they choose it for the moment in the Storyboard.")
    }
}

/// Which images of a Bible were generated here, and which of those still need a matching verdict.
final class BibleImageVerdictGate {
    struct Anchor {
        let path: String
        let sha256: String
        let kind: ImageVerdictV1.Kind
        let entityID: String
        let name: String
        /// The sheet view; nil for a reference image.
        let view: String?

        var approved: ImageVerdictDocument.ApprovedAnchor {
            .init(sha256: sha256, kind: kind, entityID: entityID, view: view)
        }
    }

    private let review: ImageVerdictReview
    private let provenance: Provenance
    private let dataRoot: URL
    /// The saved Bible's anchors while its approval stands.
    private lazy var approvedNow: Set<ImageVerdictDocument.ApprovedAnchor> = {
        guard let gates = try? YAMLArtifactStore(dataRoot: dataRoot).load(Gates.self, at: PipelineLayout.gatesFile),
              gates.get("bible").approved else { return [] }
        return Self.anchorsWithoutVerdict(document: review.document, provenance: provenance, dataRoot: dataRoot)
    }()

    init(dataRoot: URL) throws {
        let review = try ImageVerdictReview.load(dataRoot: dataRoot)
        self.review = review
        provenance = try Provenance(document: review.document, dataRoot: dataRoot)
        self.dataRoot = dataRoot
    }

    /// Why this image cannot be an anchor yet; nil when it can.
    func refusal(_ anchor: Anchor) throws -> String? {
        guard provenance.covers(anchor), !review.document.approvedAnchors.contains(anchor.approved) else { return nil }
        let role: ConfirmedIdentityAssetRoleV1? = anchor.kind == .character ? .character : anchor.kind == .location ? .location : nil
        if let role, try ConfirmedIdentityAssetStoreV1.matchesCurrent(anchor.path, role: role, identityID: anchor.entityID,
            identityName: anchor.name, dataRoot: dataRoot) { return nil }
        let own = review.document.verdicts.filter { $0.judges(anchor.sha256, anchor.kind, anchor.entityID) }
        guard let finding = try review.finding(own, view: anchor.view, name: anchor.name) else { return nil }
        if approvedNow.contains(anchor.approved) { return nil }
        if try isUserSupplied(anchor) { return nil }
        guard let mediaID = provenance.mediaIDs[anchor.sha256] else {
            return anchor.path + " changed after it was staged; copy its image again with copy_project_file"
        }
        let label = anchor.path + " (media \(mediaID), \(anchor.kind.rawValue) \(anchor.entityID)" + (anchor.view.map { ", view " + $0 } ?? "") + ")"
        return label + finding
    }

    static func blocked(_ refusals: [String]) -> GateBlocked {
        GateBlocked("Generated images need a current matching visual check before they become Bible references: "
            + refusals.joined(separator: "; ")
            + ". Look at each unchecked image with inspect_media and record all results in one record_image_verdict call. "
            + "A mismatching image stays in the library; ask in the image question whether to regenerate it. If the user wants exactly "
            + "this image, they confirm it as their own reference in the Brief: Characters or Locations for those, Style references for a "
            + "prop or group; then bind its copy. In a project without these Brief steps, the approved Shot Planning requirement for it "
            + "is changed or added with the user to what the image shows; then judge it against that.")
    }

    /// Keeps the anchors of an approved Bible that never had a verdict, before its approval ends.
    static func keepApproved(dataRoot: URL) throws {
        guard let gates = try? YAMLArtifactStore(dataRoot: dataRoot).load(Gates.self, at: PipelineLayout.gatesFile),
              gates.get("bible").approved else { return }
        var document = try ImageVerdictDocument.load(dataRoot: dataRoot)
        let added = anchorsWithoutVerdict(document: document, provenance: try .init(document: document, dataRoot: dataRoot),
            dataRoot: dataRoot).subtracting(document.approvedAnchors)
        guard !added.isEmpty else { return }
        document.approvedAnchors += added.sorted { ($0.entityID, $0.view ?? "", $0.sha256) < ($1.entityID, $1.view ?? "", $1.sha256) }
        try document.save(dataRoot: dataRoot)
    }

    static func keepApproved(before: Gates, after: Gates, dataRoot: URL) throws {
        guard before.get("bible").approved, !after.get("bible").approved else { return }
        try keepApproved(dataRoot: dataRoot)
    }

    /// `intactOnly` leaves out images that cannot be read instead of failing for all.
    static func anchors(_ bible: Bible, dataRoot: URL, intactOnly: Bool = false) throws -> [Anchor] {
        var hashes: [String: String] = [:]
        var result: [Anchor] = []
        func add(_ kind: ImageVerdictV1.Kind, _ id: String, _ name: String, sheets: [String: String], references: [String]) throws {
            var slots: [(path: String, view: String?)] = sheets.sorted { $0.key < $1.key }.map { ($0.value, $0.key) }
            for path in references { slots.append((path, nil)) }
            for slot in slots {
                let hash: String
                if let known = hashes[slot.path] { hash = known }
                // A missing reference image is reported by the check that reads the file, not by this one.
                else if intactOnly {
                    guard let url = try? ProjectLocalFile.resolve(slot.path, dataRoot: dataRoot), let read = try? FileDigest.sha256(of: url) else { continue }
                    hash = read
                } else if slot.view == nil, !FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(slot.path).path) { continue }
                else { hash = try FileDigest.sha256(of: ProjectLocalFile.resolve(slot.path, dataRoot: dataRoot)) }
                hashes[slot.path] = hash
                result.append(.init(path: slot.path, sha256: hash, kind: kind, entityID: id, name: name, view: slot.view))
            }
        }
        for entity in bible.characters { try add(.character, entity.id, entity.name, sheets: entity.sheets, references: entity.referenceImages) }
        for entity in bible.ensembles { try add(.ensemble, entity.id, entity.name, sheets: entity.sheets, references: entity.referenceImages) }
        for entity in bible.props { try add(.prop, entity.id, entity.name, sheets: entity.sheets, references: entity.referenceImages) }
        for entity in bible.locations {
            try add(.location, entity.id, entity.name, sheets: entity.sheets, references: entity.referenceImages)
            guard !entity.scene3d.panorama.isEmpty else { continue }
            try add(.location, entity.id, entity.name, sheets: [panoramaView: entity.scene3d.panorama], references: [])
        }
        return result
    }

    static let panoramaView = "panorama"

    private static func anchorsWithoutVerdict(document: ImageVerdictDocument, provenance: Provenance,
                                              dataRoot: URL) -> Set<ImageVerdictDocument.ApprovedAnchor> {
        guard let saved = try? loadBible(dataRoot: dataRoot), let anchors = try? anchors(saved, dataRoot: dataRoot, intactOnly: true) else { return [] }
        return Set(anchors.filter { anchor in
            provenance.isUnchanged(anchor) && !document.verdicts.contains { $0.judges(anchor.sha256, anchor.kind, anchor.entityID) }
        }.map(\.approved))
    }

    /// The images this project generated and staged or judged.
    private struct Provenance {
        /// Media IDs by image hash.
        let mediaIDs: [String: String]
        /// The image hash copy_project_file recorded for each path it filled with a generated image.
        let staged: [String: String]

        init(document: ImageVerdictDocument, dataRoot: URL) throws {
            var mediaIDs = Dictionary(document.verdicts.map { ($0.sha256, $0.mediaID) }, uniquingKeysWith: { first, _ in first })
            let staged = try loadPipelineAssetProof(dataRoot: dataRoot, scope: "bible").entries
            let design = try loadPipelineAssetProof(dataRoot: dataRoot, scope: "production_design").entries
            for entry in Array(design.values) + Array(staged.values) { mediaIDs[entry.sha256] = entry.sourceMediaId }
            self.mediaIDs = mediaIDs
            self.staged = design.merging(staged) { _, bible in bible }.mapValues(\.sha256)
        }

        func covers(_ anchor: Anchor) -> Bool { mediaIDs[anchor.sha256] != nil || staged[anchor.path] != nil }

        func isUnchanged(_ anchor: Anchor) -> Bool {
            mediaIDs[anchor.sha256] != nil && (staged[anchor.path] ?? anchor.sha256) == anchor.sha256
        }
    }

    /// The user brought these exact bytes in through one of the project's reference questions.
    private func isUserSupplied(_ anchor: Anchor) throws -> Bool {
        let root = dataRoot.appendingPathComponent("import", isDirectory: true)
        let size = try ProjectLocalFile.resolve(anchor.path, dataRoot: dataRoot).resourceValues(forKeys: [.fileSizeKey]).fileSize
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { return false }
        for case let url as URL in files {
            if files.level == 1, ["filmflow", "filmflow-adoptions"].contains(url.lastPathComponent) { files.skipDescendants(); continue }
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.fileSize == size else { continue }
            if try FileDigest.sha256(of: url) == anchor.sha256 { return true }
        }
        return false
    }
}
