import Foundation
import NexGenEngine

/// The recorded look at one exact generated still for its target; frames have their own audit.
struct ImageVerdictV1: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable, CaseIterable {
        case match, mismatch
        case notApplicable = "not_applicable"
    }
    enum Kind: String, Codable, Sendable, CaseIterable {
        case character, ensemble, prop, location, look, sketch
        /// Any generated image, judged only against its own request, so that it may be sent as a reference.
        case image

        static func judged(in phase: String?) -> [Kind] {
            switch phase {
            case "production_design": [.look]
            case "bible": [.character, .ensemble, .prop, .location, .look]
            case "shotlist": [.sketch, .image]
            default: [.image]
            }
        }
        /// Whether an image generated in this phase needs its look before the user is asked about it. A sketch needs it when it is
        /// assigned, any other image when it is sent as a reference.
        static func precedesQuestion(in phase: String?) -> Bool { judged(in: phase).contains(.look) }
    }
    enum Check: String, Codable, Sendable, CaseIterable {
        case subject, depictedContent, state, view, panels, oneSidedDetails, background
        func mustApply(to kind: Kind) -> Bool { self == .subject || (self == .view && kind != .look && kind != .image) }
        /// Whether the image's own request asks for it, so that a new look must judge it. Recorded looks keep their result.
        /// `hidden` is the planned lettering whose place the picture does not show.
        func isOrdered(by request: StoryImageRequestV1, for kind: Kind, hiding hidden: [String] = []) -> Bool {
            switch self {
            case .depictedContent: request.depicts != nil || request.lettering?.contains { !hidden.contains($0) } == true
            case .background: request.isReference && [.character, .ensemble, .prop].contains(kind)
            case .subject, .state, .view, .panels, .oneSidedDetails: false
            }
        }
    }
    struct Subject: Codable, Equatable, Sendable {
        let kind: ImageVerdictV1.Kind
        /// The exact Bible entity, where a state is its own entity; a sketch's moment; a look's name; the media ID of any other image.
        let entityID: String
        let name: String
        var view: String? = nil
    }
    /// The paid request that made the image.
    struct Origin: Codable, Equatable, Sendable {
        let packageID: String
        let batchID: String?
        let itemID: String?

        /// What the agent requested; nil for an image the user generated.
        func request(dataRoot: URL) throws -> StoryImageRequestV1? {
            let batch = batchID.flatMap { batchID in itemID.map { GenerationBatchAuthorization(batchID: batchID, itemID: $0) } }
            return try StoryEvidenceStore.imageRequest(packageID: packageID, batch: batch, dataRoot: dataRoot)
        }
    }
    /// Why a matching image should still be made again. It never blocks the image.
    struct Recommendation: Codable, Equatable, Sendable {
        let reason: String
        /// The user has answered the image question while this recommendation was shown.
        var answered = false
    }
    static let maximumMismatchLength = 48

    let mediaID: String
    let sha256: String
    let subject: Subject
    let origin: Origin?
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
    var answered = false
    var recommendation: Recommendation? = nil
    /// Lettering of the request whose place is not in view.
    var hiddenLettering: [String]? = nil
    /// The Bible's description of the entity's state or variant; nil until the Bible binds the image.
    var descriptionSHA256: String? = nil

    var matches: Bool {
        mismatch == nil && Check.allCases.allSatisfy { check in
            // Looks recorded before the background was checked have no result for it.
            let outcome = checks[check.rawValue] ?? (check == .background ? .notApplicable : nil)
            return outcome == .match || (outcome == .notApplicable && !check.mustApply(to: subject.kind))
        }
    }
    /// The picture itself is wrong for its entity, whatever view it is used as.
    var faultsImage: Bool { checks.contains { $0.value == .mismatch && $0.key != Check.view.rawValue } }

    func rests(onFactsOf other: Self) -> Bool {
        expected == other.expected && approvedSHA256 == other.approvedSHA256
            && (descriptionSHA256 == nil || other.descriptionSHA256 == nil || descriptionSHA256 == other.descriptionSHA256)
    }

    func judges(_ sha256: String, _ kind: Kind, _ entityID: String) -> Bool {
        self.sha256 == sha256 && subject.kind == kind && subject.entityID == entityID
    }
}

struct ImageVerdictDocument: Codable, Equatable, Sendable {
    static let path = "image-verdicts.v1.json"
    static let schemaVersion = "image-verdicts/v1"

    let schema: String
    let project: String
    var verdicts: [ImageVerdictV1]

    static func load(dataRoot: URL) throws -> Self {
        let project = try YAMLArtifactStore(dataRoot: dataRoot).load(ProjectMeta.self, at: PipelineLayout.projectFile).project
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path) else {
            return .init(schema: schemaVersion, project: project, verdicts: [])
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
            $0.answered && ($0.faultsImage || $0.subject.view == verdict.subject.view) && $0.rests(onFactsOf: verdict)
        }
        if let answered {
            guard !verdict.matches, verdict.faultsImage || !answered.faultsImage else {
                throw ToolError("The user already answered the image question about \(verdict.mediaID) with this mismatch shown: "
                    + "\(answered.mismatch ?? ""). That difference stands; use another image for \(verdict.subject.name).")
            }
            verdict.answered = true
        }
        if verdict.matches, let declined = sameImage.first(where: {
            $0.recommendation?.answered == true && $0.subject.view == verdict.subject.view && $0.rests(onFactsOf: verdict)
        }) {
            verdict.recommendation = declined.recommendation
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
    /// SHA-256 of each state or variant description in the Bible.
    var descriptions: [String: String] = [:]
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
        let isDescribed = document.verdicts.contains { $0.descriptionSHA256 != nil }
        // An unreadable Bible is reported by the check that reads it and must not stop its repair.
        let descriptions = isDescribed ? (try? ImageVerdictDescriptions.saved(dataRoot: dataRoot))?.digests ?? [:] : [:]
        return .init(document: document, draft: draft, moments: moments, descriptions: descriptions, dataRoot: dataRoot)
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
        case .sketch, .image: return []
        }
        return BibleAnchorCoverageV1.obligations(namingID: subject.entityID, name: subject.name, kind: kind, in: draft)
    }

    /// Whether the verdict still compares the image with what is approved and requested now, for the entity's name in the Bible.
    func isCurrent(_ verdict: ImageVerdictV1, name: String? = nil) throws -> Bool {
        if let request = try verdict.origin?.request(dataRoot: dataRoot),
           request.expected != verdict.expected
            || (request.obligationID != nil && request.obligationID != verdict.obligationID)
            || (request.referenceShotID != nil && request.referenceShotID != verdict.referenceShotID) { return false }
        if verdict.subject.kind == .sketch { return moments[verdict.subject.entityID] == verdict.approvedSHA256 }
        if verdict.subject.kind == .image { return true }
        if isRedescribed(verdict) { return false }
        let serving = obligations(for: .init(kind: verdict.subject.kind, entityID: verdict.subject.entityID, name: name ?? verdict.subject.name))
        guard let shotID = verdict.referenceShotID, let id = verdict.obligationID else {
            return verdict.subject.kind == .look || serving.isEmpty
        }
        guard let obligation = serving.first(where: { $0.shotID == shotID && $0.obligation.id == id })?.obligation else { return false }
        return try StoryImageRequestCheck.digest(obligation) == verdict.approvedSHA256
    }

    private func isRedescribed(_ verdict: ImageVerdictV1) -> Bool {
        guard let judged = verdict.descriptionSHA256, let current = descriptions[verdict.subject.entityID] else { return false }
        return judged != current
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
        let earlier = own.filter { view == nil || $0.subject.view == view }
        guard !earlier.isEmpty else { return " has no recorded visual check" }
        return earlier.contains(where: isRedescribed) ? " was checked against an earlier description of its state in the Bible"
            : " was checked against an earlier request or obligation"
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

/// Which generated images need a recorded look, and whether they have one. Every step that binds an image as a reference asks here.
struct GeneratedImageGate {
    struct Use {
        let path: String
        let kind: ImageVerdictV1.Kind
        /// The Bible entity; nil for a look, which any look verdict on the image clears.
        var entityID: String?
        var name: String?
        /// The sheet view; nil for a reference image or a look.
        var view: String?
    }
    enum Target { case look, bible }

    private let review: ImageVerdictReview
    /// The media ID of every image generated here, by image hash.
    private let mediaIDs: [String: String]
    /// The image hash copy_project_file recorded for each file it filled with a generated image.
    private let staged: [String: String]
    private let dataRoot: URL

    private init(dataRoot: URL, comparesDescriptions: Bool = true) throws {
        var review = try ImageVerdictReview.load(dataRoot: dataRoot)
        if !comparesDescriptions { review.descriptions = [:] }
        self.review = review
        var mediaIDs = try GenerationOutputReceipt.images(home: FrameInventory.projectHome(of: dataRoot))
        var staged: [String: String] = [:]
        for scope in ["production_design", "bible"] {
            for (path, entry) in try loadPipelineAssetProof(dataRoot: dataRoot, scope: scope).entries {
                mediaIDs[entry.sha256] = entry.sourceMediaId
                staged[dataRoot.appendingPathComponent(path).standardizedFileURL.path] = entry.sha256
            }
        }
        self.mediaIDs = mediaIDs
        self.staged = staged
        self.dataRoot = dataRoot
    }

    /// Refuses the step that binds these images while one that was generated here has no current matching look.
    /// A Bible write does not compare descriptions: only a saved one can be judged. The approval does.
    static func require(_ uses: [Use], as target: Target, dataRoot: URL, comparesDescriptions: Bool = true) throws {
        guard !uses.isEmpty else { return }
        let refusals = try Self(dataRoot: dataRoot, comparesDescriptions: comparesDescriptions).refusals(uses)
        guard refusals.isEmpty else { throw blocked(refusals, as: target) }
    }

    /// An image an order sends to the provider as a reference.
    struct OrderReference: Sendable {
        let name: String
        let url: URL
        let sha256: String
    }
    /// How a request sends its reference images; a mask or an upscale source is no reference.
    static let orderRoles: Set<String> = ["start_frame", "end_frame", "image_reference"]

    /// Refuses an order whose references include an image generated here without a current matching look for any target, in every phase.
    /// A mismatching image passes as the source that `edit` corrects.
    static func requireOrder(_ references: [OrderReference], edit: GenerationEdit?, dataRoot: URL) throws {
        guard !references.isEmpty else { return }
        let gate = try Self(dataRoot: dataRoot)
        let refusals = try references.compactMap { try gate.refusal($0, edit: edit) }
        guard refusals.isEmpty else {
            throw GateBlocked("A generated image is sent as a reference only with a current matching visual check: "
                + refusals.joined(separator: "; ")
                + ". Look at each unchecked image with inspect_media and record all results in one record_image_verdict call; while Frames "
                + "is open, a shot's frame gets its look with save_frame_audit. "
                + "To correct a detail of a mismatching image of Production Design or References, edit it: send it as a reference image of its "
                + "repeat, for a reference with the same obligation (name the obligation in compile_prompt too), with retake "
                + "naming it and the finding to correct. "
                + "For anything else use another reference; if the user wants exactly this one, they send it themselves from the Generation panel.")
        }
    }

    /// Checks the free references of an agent's prepared request right before it is sent. Planned references passed the approval of
    /// their Bible, sketch or frame; what the user picks in the Generation panel is their own choice.
    @MainActor
    static func requireOrder(_ generation: GenerationController.PreparedGeneration, package: GenerationPackageV1,
                             dataRoot: URL, editor: EditorViewModel) async throws {
        let payload = package.payload, input = package.payload.generationInput
        guard generation.request.origin == .agentTool || generation.batchItem != nil, let sources = generation.references?.sources,
              payload.binding.shotId == "none", input.storyboardCompileReceipt == nil, input.frameReferencePlan == nil,
              payload.routing == nil else { return }
        guard sources.count == payload.references.count else { throw GateBlocked("The references of this request changed. Prepare it again.") }
        let references = sources.indices.filter { orderRoles.contains(payload.referenceRoles[$0]) }.map { index in
            OrderReference(name: payload.references[index].displayName ?? payload.references[index].assetID, url: sources[index].url,
                sha256: payload.references[index].sourceSHA256)
        }
        let single = generation.storyRequest, item = generation.batchItem
        let history = await input.retake == nil ? nil : GenerationRunHistory.load(editor: editor, excluding: item?.batchID)
        try await Task.detached(priority: .userInitiated) {
            var edit: GenerationEdit?
            if payload.modality == "image", let retake = input.retake, let history {
                let story = try item == nil ? single : StoryEvidenceStore.imageRequest(packageID: package.id, batch: item, dataRoot: dataRoot)
                edit = GenerationRetakeTarget(type: .image, input: input, frameRole: nil, story: story, dataRoot: dataRoot)
                    .map { .requested(retake, target: $0, history: history) }
            }
            try requireOrder(references, edit: edit, dataRoot: dataRoot)
        }.value
    }

    /// The references the design draft binds, without the looks that were rejected since. An unreadable file stays in the list, so the
    /// request that sends it names the fault.
    static func designReferences(dataRoot: URL) throws -> [String] {
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(PipelineLayout.productionDesignFile).path) else { return [] }
        let design = try YAMLArtifactStore(dataRoot: dataRoot).load(ProductionDesign.self, at: PipelineLayout.productionDesignFile)
        let gate = try Self(dataRoot: dataRoot)
        return try design.refs.map(\.path).filter { path in
            guard let url = try? ProjectLocalFile.resolve(path, dataRoot: dataRoot), let sha256 = try? FileDigest.sha256(of: url) else { return true }
            let own = gate.review.document.verdicts.filter { $0.sha256 == sha256 }
            return try gate.review.deciding(own) == nil || gate.refusal(.init(name: path, url: url, sha256: sha256), edit: nil) == nil
        }
    }

    private func refusal(_ reference: OrderReference, edit: GenerationEdit?) throws -> String? {
        let sha256 = reference.sha256
        guard let mediaID = mediaIDs[sha256] else { return nil }
        let own = review.document.verdicts.filter { $0.sha256 == sha256 }
        let targets = Dictionary(grouping: own) { $0.subject.kind.rawValue + ":" + $0.subject.entityID }
        guard try !targets.values.contains(where: { try review.finding($0) == nil }) else { return nil }
        let isRejected = try review.deciding(own) != nil
        let audits = isRejected ? [] : try Self.frameAudits(sha256: sha256, dataRoot: dataRoot)
        // The same picture can be audited in two files of one frame; what clears it in one of them holds for the picture.
        let isBlocked = Dictionary(grouping: audits) { $0.shotId + ":" + $0.role }.values.contains { looks in
            looks.allSatisfy { $0.hasBlocking && (try? FrameAuditAcceptanceStoreV1.requireResolved(audit: $0, dataRoot: dataRoot)) == nil }
        }
        guard audits.isEmpty || isBlocked,
              let finding = try isBlocked ? " has a blocking finding in its frame audit" : review.finding(own),
              !(isRejected && edit?.corrects(mediaID: mediaID, sha256: sha256) == true),
              try !isUserSupplied(reference.url, sha256: sha256),
              try !ConfirmedIdentityAssetStoreV1.load(dataRoot: dataRoot).entries.values.contains(where: { $0.sha256 == sha256 }),
              !PipelineStoryboardSketchAssignments.userChose(sha256: sha256, dataRoot: dataRoot) else { return nil }
        return reference.name + " (media \(mediaID))" + finding
    }

    /// The looks save_frame_audit recorded at these bytes, for whatever frame and file.
    static func frameAudits(sha256: String, dataRoot: URL) throws -> [FrameAudit] {
        let folder = dataRoot.appendingPathComponent(PipelineLayout.framesDir, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix("." + FrameAuditFile.audit.rawValue) }
            .compactMap { try? YAMLCoding.decode(FrameAudit.self, from: folder.appendingPathComponent($0)) }
            .filter { $0.renderSha256 == sha256 }
    }

    private func refusals(_ uses: [Use]) throws -> [String] {
        var files: [String: (url: URL, sha256: String)] = [:]
        var refusals: [String] = []
        for use in uses {
            if files[use.path] == nil {
                do {
                    let url = try ProjectLocalFile.resolve(use.path, dataRoot: dataRoot)
                    files[use.path] = (url: url, sha256: try FileDigest.sha256(of: url))
                } catch let error as ProjectLocalFileError {
                    // A missing image is reported by the check that reads it.
                    guard case .missingOrNonRegularFile = error else { throw error }
                    continue
                }
            }
            guard let file = files[use.path], let reason = try refusal(use, url: file.url, sha256: file.sha256) else { continue }
            refusals.append(reason)
        }
        return refusals
    }

    private func refusal(_ use: Use, url: URL, sha256: String) throws -> String? {
        guard mediaIDs[sha256] != nil || staged[url.path] != nil else { return nil }
        let role: ConfirmedIdentityAssetRoleV1? = use.kind == .character ? .character : use.kind == .location ? .location : nil
        if let role, let id = use.entityID, let name = use.name,
           try ConfirmedIdentityAssetStoreV1.matchesCurrent(use.path, role: role, identityID: id, identityName: name, dataRoot: dataRoot) { return nil }
        let own = review.document.verdicts.filter { verdict in
            use.entityID.map { verdict.judges(sha256, use.kind, $0) } ?? (verdict.sha256 == sha256 && verdict.subject.kind == use.kind)
        }
        guard let finding = try review.finding(own, view: use.view, name: use.name) else { return nil }
        if try isUserSupplied(url, sha256: sha256) { return nil }
        guard let mediaID = mediaIDs[sha256] else {
            return use.path + " changed after it was staged; copy its image again with copy_project_file"
        }
        return use.path + " (media \(mediaID), \(use.kind.rawValue)" + (use.entityID.map { " " + $0 } ?? "")
            + (use.view.map { ", view " + $0 } ?? "") + ")" + finding
    }

    private static func blocked(_ refusals: [String], as target: Target) -> GateBlocked {
        let ownReference: String = switch target {
        case .look:
            "they confirm it as their own style reference in the Brief; then bind its copy. In a project without this Brief step, "
                + "choose or generate another look image with the user."
        case .bible:
            "they confirm it as their own reference in the Brief: Characters or Locations for those, Style references for a "
                + "prop, group or look; then bind its copy. In a project without these Brief steps, the approved Shot Planning requirement for it "
                + "is changed or added with the user to what the image shows; then judge it against that."
        }
        return GateBlocked("Generated images need a current matching visual check before they become "
            + (target == .look ? "look" : "Bible") + " references: " + refusals.joined(separator: "; ")
            + ". Look at each unchecked image with inspect_media and record all results in one record_image_verdict call. "
            + "A mismatching image stays in the library; ask in the image question whether to regenerate it. If the user wants exactly "
            + "this image, " + ownReference)
    }

    static func uses(_ design: ProductionDesign) -> [Use] {
        (design.refs.map(\.path) + [design.lightingAnchor]).filter { !$0.isEmpty }.map { Use(path: $0, kind: .look) }
    }

    /// Every image a Bible binds.
    static func uses(_ bible: Bible) -> [Use] {
        var result: [Use] = []
        func add(_ kind: ImageVerdictV1.Kind, _ id: String, _ name: String, sheets: [String: String], references: [String]) {
            for view in sheets.keys.sorted() { result.append(.init(path: sheets[view]!, kind: kind, entityID: id, name: name, view: view)) }
            for path in references { result.append(.init(path: path, kind: kind, entityID: id, name: name)) }
        }
        for entity in bible.characters { add(.character, entity.id, entity.name, sheets: entity.sheets, references: entity.referenceImages) }
        for entity in bible.ensembles { add(.ensemble, entity.id, entity.name, sheets: entity.sheets, references: entity.referenceImages) }
        for entity in bible.props { add(.prop, entity.id, entity.name, sheets: entity.sheets, references: entity.referenceImages) }
        for entity in bible.locations {
            add(.location, entity.id, entity.name, sheets: entity.sheets, references: entity.referenceImages)
            if !entity.scene3d.panorama.isEmpty {
                add(.location, entity.id, entity.name, sheets: [panoramaView: entity.scene3d.panorama], references: [])
            }
            let checked = Set(entity.sheets.values).union(entity.referenceImages).union([entity.scene3d.panorama, ""])
            add(.location, entity.id, entity.name, sheets: [:],
                references: Set(entity.zones.flatMap(\.bibleAssets) + [entity.floorplan]).subtracting(checked).sorted())
        }
        if !bible.look.lightingAnchor.isEmpty { result.append(.init(path: bible.look.lightingAnchor, kind: .look)) }
        return result
    }

    static let panoramaView = "panorama"

    /// The user brought these exact bytes in through one of the project's reference questions.
    private func isUserSupplied(_ image: URL, sha256: String) throws -> Bool {
        let root = dataRoot.appendingPathComponent("import", isDirectory: true)
        let size = try image.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { return false }
        for case let url as URL in files {
            if files.level == 1, ["filmflow", "filmflow-adoptions"].contains(url.lastPathComponent) { files.skipDescendants(); continue }
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.fileSize == size else { continue }
            if try FileDigest.sha256(of: url) == sha256 { return true }
        }
        return false
    }
}
