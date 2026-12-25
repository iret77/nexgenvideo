import Foundation
import NexGenEngine

/// A subject the agent quotes a passage for, or states that the story has none.
struct StoryEvidenceClaim: Codable, Sendable, Equatable {
    let shotID: String
    let obligationID: String
    let quote: String?
}

/// Compares one References image request with the approved Shot Planning obligation it names.
struct StoryImageRequestInput: Sendable, Equatable {
    enum Kind: String, Sendable, CaseIterable { case character, ensemble, prop, location, look }

    static let maximumExpectedLength = 160

    let expected: String
    let shotID: String?
    let obligationID: String?
    let kind: Kind?
    let name: String?
    let view: String?
    let stateID: String?
    let depicts: String?
    let designReference: String?
    let claims: [StoryEvidenceClaim]

    static func parse(_ args: [String: Any]) throws -> Self {
        func text(_ key: String, in values: [String: Any]) -> String? {
            let value = (values[key] as? String).map(StoryContext.collapsed)
            return value?.isEmpty == false ? value : nil
        }
        guard let expected = text("expected", in: args) else {
            throw ToolError("expected: say in one sentence what the image shows: the object, the picture on it if it carries one, and from where it is seen.")
        }
        guard expected.count <= maximumExpectedLength else {
            throw ToolError("expected: use one sentence of at most \(maximumExpectedLength) characters.")
        }
        let subject = args["referenceSubject"] as? [String: Any] ?? [:]
        return Self(expected: expected, shotID: text("referenceShotID", in: args), obligationID: text("obligationID", in: args),
            kind: text("kind", in: subject).flatMap(Kind.init(rawValue:)), name: text("name", in: subject), view: text("view", in: subject),
            stateID: text("stateID", in: subject), depicts: text("depicts", in: args), designReference: text("designReference", in: args),
            claims: try claims(args["storyEvidence"]))
    }

    static func claims(_ raw: Any?) throws -> [StoryEvidenceClaim] {
        try raw.map { try ToolExecutor.decodePlanningArgument([StoryEvidenceClaim].self, value: $0, field: "storyEvidence") } ?? []
    }
}

struct StoryImageRequestCheck: Sendable {
    typealias Decision = StoryEvidenceV1.Decision

    let context: StoryContext
    let decisions: [Decision]
    let designPaths: Set<String>
    let skipped: Set<String>
    /// What the user wrote in the chat.
    let userTexts: [String]

    struct Outcome: Sendable {
        let request: StoryImageRequestV1
        let questions: [StoryDecisionPlan.Question]
        /// The request's own subject when it has no story source and no decision yet.
        let open: StoryContext.Open?
    }

    static func load(workflow: HostWorkflowKey, dataRoot: URL, userTexts: [String] = []) throws -> Self {
        let gates = try YAMLArtifactStore(dataRoot: dataRoot).load(Gates.self, at: PipelineLayout.gatesFile)
        guard gates.get("shot_planning").approved else {
            throw GateBlocked("Approve Shot Planning before creating reference images.")
        }
        let registry = PackCatalog.registry(activePack: workflow.packID)
        try PipelineGateEvidenceValidator.requireCurrent(phase: "shot_planning", dataRoot: dataRoot,
            requirement: PhaseContractRuntime.gateRequirement(workflow: workflow, phase: "shot_planning", registry: registry), workflow: workflow)
        let context = try StoryContext.load(dataRoot: dataRoot)
        let design = try YAMLArtifactStore(dataRoot: dataRoot).load(ProductionDesign.self, at: PipelineLayout.productionDesignFile)
        return Self(context: context, decisions: try StoryEvidenceStore.load(projectID: context.projectID, dataRoot: dataRoot)?.decisions ?? [],
            designPaths: Set(design.refs.map(\.path) + [design.lightingAnchor].filter { !$0.isEmpty }),
            skipped: skippedObligations(workflow: workflow, dataRoot: dataRoot), userTexts: userTexts)
    }

    private static func skippedObligations(workflow: HostWorkflowKey, dataRoot: URL) -> Set<String> {
        guard let preparation = try? PipelineShotPlanningPromotionStore.requirePreparation(dataRoot: dataRoot),
              let resolutions = try? PipelineShotPlanningPromotionStore.resolutions(preparation: preparation,
                workflowID: workflow.contractID, dataRoot: dataRoot) else { return [] }
        return Set(resolutions.compactMap { value in
            if case .skipped = value.outcome { return value.shotID + ":" + value.obligationID }
            return nil
        })
    }

    // MARK: - Agent request

    func resolve(_ input: StoryImageRequestInput) throws -> Outcome {
        guard let kind = input.kind, let name = input.name, let view = input.view else {
            throw ToolError("referenceSubject: name the kind, the subject and the view of this reference image.")
        }
        if kind == .look, input.obligationID == nil, input.shotID == nil {
            guard let path = input.designReference, designPaths.contains(path) else {
                throw ToolError("A look image needs the shot and look obligation it fulfils (referenceShotID, obligationID), or designReference with "
                    + "the exact path of an approved Production Design image.")
            }
            return .init(request: .init(expected: input.expected, name: name, kind: kind.rawValue, view: view, designReference: path),
                questions: [], open: nil)
        }
        guard let shotID = input.shotID, let obligationID = input.obligationID else {
            throw ToolError("Every image in References names the approved Shot Planning obligation it fulfils: referenceShotID and obligationID. "
                + "An image that fulfils none is not made.")
        }
        let obligation = try self.obligation(shotID: shotID, id: obligationID)
        try requireMatch(kind, input: input, obligation: obligation)
        let matcher = context.matcherKind(of: obligation)
        let names = context.element(of: obligation).names
        guard kind == .look || StoryNameMatcher.names(name, kind: matcher, in: input.expected)
                || names.contains(where: { StoryNameMatcher.names($0, kind: matcher, in: input.expected) }) else {
            throw ToolError("expected does not name \"\(name)\". Name the subject the image shows, in the same words as referenceSubject.name.")
        }
        if let wanted = Viewpoint.stated(in: view), let said = Viewpoint.stated(in: input.expected), wanted != said {
            throw ToolError("referenceSubject.view says \"\(view)\", but expected describes another view. Use one view in both.")
        }

        let open = StoryContext.Open(shotID: shotID, obligationID: obligationID, subject: obligation.subject)
        var questions: [StoryDecisionPlan.Question] = []
        var undecided: StoryContext.Open?
        if StoryContext.needsEvidence(obligation.kind), context.source(for: obligation, shotID: shotID) == nil {
            switch StoryContext.decision(for: open, in: decisions)?.answer {
            case .keep: break
            case .leaveOut: throw leftOut(open)
            case nil: undecided = open
            }
        }
        if kind != .look, !isKnownName(name, names: names, kind: matcher, open: open) {
            questions.append(.init(topic: .name, open: open, value: name, valueKey: StoryNameMatcher.normalized(name)))
        }
        if kind != .look, let depicts = try picture(input, name: name, obligation: obligation, open: open) {
            questions.append(.init(topic: .picture, open: open, value: depicts, valueKey: Self.pictureKey(depicts)))
        }
        return .init(request: .init(expected: input.expected, referenceShotID: shotID, obligationID: obligationID,
            obligationSHA256: try Self.digest(obligation), subject: obligation.subject, name: name, kind: kind.rawValue,
            stateID: input.stateID ?? (obligation.kind == .stateVariant ? obligation.subject : nil), view: view, depicts: input.depicts),
            questions: questions, open: undecided)
    }

    static func digest(_ obligation: ShotPlanningDraftV1.Obligation) throws -> String {
        FileDigest.sha256(of: try PlanningWriterIO.json(obligation))
    }

    private func obligation(shotID: String, id: String) throws -> ShotPlanningDraftV1.Obligation {
        guard let shot = context.draft.shots.first(where: { $0.shotID == shotID }) else {
            throw ToolError("referenceShotID: \"\(shotID)\" is no shot of the approved Shot Planning.")
        }
        guard let value = shot.obligations.first(where: { $0.id == id }) else {
            let known = shot.obligations.filter { ![.geometry, .sourceFootage].contains($0.kind) }.map(\.id)
            throw ToolError("obligationID: \"\(id)\" is no obligation of shot \(shotID). "
                + (known.isEmpty ? "This shot asks for no reference image." : "It has: " + known.joined(separator: ", ") + "."))
        }
        guard ![.geometry, .sourceFootage].contains(value.kind) else {
            throw ToolError("Obligation \(id) asks for \(value.kind == .geometry ? "geometry" : "source footage"), which no generated image can fulfil.")
        }
        guard !skipped.contains(shotID + ":" + id) else {
            throw ToolError("The user skipped obligation \(id) of shot \(shotID), so it needs no image.")
        }
        return value
    }

    private func requireMatch(_ kind: StoryImageRequestInput.Kind, input: StoryImageRequestInput, obligation: ShotPlanningDraftV1.Obligation) throws {
        let allowed: [StoryImageRequestInput.Kind] = switch obligation.kind {
        case .characterIdentity: [.character, .ensemble]
        case .locationAppearance: [.location]
        case .prop: [.prop]
        case .look: [.look]
        case .stateVariant:
            switch context.element(of: obligation).kind {
            case .character, .ensemble: [.character, .ensemble]
            case .location: [.location]
            case .prop: [.prop]
            case nil: [.character, .ensemble, .location, .prop]
            }
        case .geometry, .sourceFootage: []
        }
        guard allowed.contains(kind) else {
            throw ToolError("Obligation \(obligation.id) asks for \(obligation.kind.rawValue) \"\(obligation.subject)\", not for a \(kind.rawValue). "
                + "Name the obligation this image fulfils, or correct referenceSubject.")
        }
        let isDerivedState = obligation.kind == .stateVariant && obligation.id.hasPrefix(ContinuityLedgerV1.obligationPrefix)
        if let stateID = input.stateID, !ProductionIdentifierNormalizerV1.matches(stateID, obligation.subject) {
            throw ToolError("Obligation \(obligation.id) asks for \"\(obligation.subject)\", not for state \"\(stateID)\".")
        }
        if isDerivedState, input.stateID == nil {
            throw ToolError("Obligation \(obligation.id) asks for one state. Set referenceSubject.stateID to \"\(obligation.subject)\" and show that state.")
        }
    }

    func leftOut(_ open: StoryContext.Open) -> ToolError {
        ToolError("The user left \"\(open.subject)\" out of the film, so it gets no image. Reopen Shot Planning with rewind and remove its "
            + "obligations and continuity appearances once.")
    }

    // MARK: - Names and pictures

    private func isKnownName(_ name: String, names: [String], kind: StoryNameMatcher.Kind, open: StoryContext.Open) -> Bool {
        if names.contains(where: { StoryNameMatcher.isSame($0, name, kind: kind) }) { return true }
        if let quote = StoryContext.decision(for: open, in: decisions)?.quote, StoryNameMatcher.names(name, kind: kind, in: quote.text) { return true }
        let key = StoryNameMatcher.normalized(name)
        return decisions.contains { $0.topic == .name && $0.subjectKey == open.key && $0.valueKey == key && $0.answer == .keep }
    }

    /// What the image must show on its canvas, poster or photo when no approved fact says so; nil needs no question.
    private func picture(_ input: StoryImageRequestInput, name: String, obligation: ShotPlanningDraftV1.Obligation,
                         open: StoryContext.Open) throws -> String? {
        guard let depicts = input.depicts else {
            guard StoryPictureSurface.isCarried(by: name) || StoryPictureSurface.isCarried(by: obligation.subject)
                    || input.kind == .prop && StoryPictureSurface.isCarried(by: input.expected) else { return nil }
            throw ToolError("depicts: say what the picture on this object shows, or \"blank\". Name it in expected as well.")
        }
        let words = StoryNameMatcher.contentWords(depicts)
        if StoryPictureSurface.isBlank(depicts) {
            guard StoryPictureSurface.describesPicture(obligation.requirement), !StoryPictureSurface.isBlank(obligation.requirement) else { return nil }
        } else {
            guard words.contains(where: { StoryNameMatcher.contains(word: $0, in: input.expected) }) else {
                throw ToolError("expected does not say what the picture shows. depicts is \"\(depicts)\"; name it in expected.")
            }
            let approved = facts(for: open)
            if words.allSatisfy({ word in StoryPictureSurface.isCarried(by: word) || approved.contains { StoryNameMatcher.contains(word: word, in: $0) } }) {
                return nil
            }
        }
        let key = Self.pictureKey(depicts)
        guard let decided = decisions.last(where: { $0.topic == .picture && $0.subjectKey == open.key && $0.valueKey == key }) else { return depicts }
        guard decided.answer == .keep else {
            throw ToolError("The user refused \"\(depicts)\" as the picture on \"\(obligation.subject)\". Ask what it shows instead.")
        }
        return nil
    }

    /// The approved texts of every shot that needs this subject.
    private func facts(for open: StoryContext.Open) -> [String] {
        let shots = context.draft.shots.filter { shot in shot.obligations.contains { StoryNameMatcher.normalized($0.subject) == open.key } }
        let ids = Set(shots.map(\.shotID))
        return shots.flatMap(\.obligations).filter { StoryNameMatcher.normalized($0.subject) == open.key }.map(\.requirement)
            + context.passages.filter { $0.source.shotID.map(ids.contains) == true }.map(\.text)
    }

    static func pictureKey(_ depicts: String) -> String {
        let words = StoryNameMatcher.contentWords(depicts).map(StoryNameMatcher.normalized)
        return words.isEmpty ? StoryNameMatcher.normalized(depicts) : Set(words).sorted().joined(separator: " ")
    }

    // MARK: - Subjects without a source

    /// Every undecided subject of the approved plan, the requested ones first, so one answer covers them all.
    func objectQuestions(requested: [StoryContext.Open], claims: [StoryEvidenceClaim]) throws -> [StoryDecisionPlan.Question] {
        let undecided = context.open.filter { isUndecided($0, claims: claims) }
        let keys = requested.map(\.key)
        let ordered = undecided.filter { keys.contains($0.key) } + undecided.filter { !keys.contains($0.key) }
        let unclaimed = ordered.filter { claim(for: $0, in: claims) == nil }
        guard unclaimed.isEmpty else {
            throw ToolError("These planned subjects are not named in the story: \(StoryContext.list(unclaimed)). Send storyEvidence with one entry each: "
                + "the exact passage you mean in quote, for example when the story uses another word or language, or no quote when there is none. "
                + "The user then decides once.")
        }
        return try ordered.map { open in
            .init(topic: .object, open: open, quote: try claim(for: open, in: claims)?.quote.flatMap { try quote($0, open: open) })
        }
    }

    /// A subject left out before is asked about again only when the agent quotes a new message of the user.
    private func isUndecided(_ open: StoryContext.Open, claims: [StoryEvidenceClaim]) -> Bool {
        guard let decided = StoryContext.decision(for: open, in: decisions) else { return true }
        guard decided.answer == .leaveOut, let text = claim(for: open, in: claims)?.quote,
              let passage = try? quote(text, open: open), passage.source.kind == .chat else { return false }
        return passage.text != decided.quote?.text
    }

    private func claim(for open: StoryContext.Open, in claims: [StoryEvidenceClaim]) -> StoryEvidenceClaim? {
        claims.first { claim in
            claim.shotID == open.shotID && claim.obligationID == open.obligationID
                || context.draft.shots.first { $0.shotID == claim.shotID }?.obligations.first { $0.id == claim.obligationID }
                    .map { StoryNameMatcher.normalized($0.subject) == open.key } == true
        }
    }

    private func quote(_ text: String, open: StoryContext.Open) throws -> StoryEvidenceV1.Quote? {
        let wanted = StoryContext.collapsed(text)
        guard !wanted.isEmpty else { return nil }
        if let found = context.quote(wanted, shotID: open.shotID) { return found }
        if wanted.count >= 3, userTexts.contains(where: { StoryContext.collapsed($0).contains(wanted) }) {
            return .init(text: wanted, source: .init(kind: .chat, id: "", shotID: nil))
        }
        throw ToolError("The quote for \"\(open.subject)\" is not in the story or in the user's messages word for word. "
            + "Copy the passage exactly, or send the entry without a quote.")
    }

    // MARK: - Before submission

    /// Repeats the check right before an image is sent, for a single request, a batch item and a restored batch alike.
    @MainActor
    static func requireCurrent(_ generation: GenerationController.PreparedGeneration, editor: EditorViewModel) async throws {
        guard let package = generation.reviewedPackage, package.payload.modality == "image", let home = generation.home,
              let root = DataRootResolver.dataRoot(of: home),
              let workflow = try PipelineProductionPromptCompiler.workflow(editor: editor), workflow.requiresContinuityLedger else { return }
        let single = generation.storyRequest, item = generation.batchItem
        try await Task.detached(priority: .userInitiated) {
            if let record = try single ?? StoryEvidenceStore.imageRequest(packageID: package.id, batch: item, dataRoot: root) {
                if record.isReference { try load(workflow: workflow, dataRoot: root).requireCurrent(record) }
                if item == nil { try StoryEvidenceStore.save(record, id: package.id, dataRoot: root) }
                return
            }
            // A batch from before requests named their obligation still says whose sheet it makes.
            guard let item else { return }
            let payload = try GenerationBatchStore.load(id: item.batchID, home: home).batch.payload
            guard payload.phase == "bible", let subject = payload.items.first(where: { $0.id == item.itemID })?.sheetSubject else { return }
            try load(workflow: workflow, dataRoot: root).requireCurrent(subject)
        }.value
    }

    /// The approved facts this request was checked against still hold.
    func requireCurrent(_ request: StoryImageRequestV1) throws {
        guard let obligationID = request.obligationID, let shotID = request.referenceShotID else {
            guard let path = request.designReference, designPaths.contains(path) else {
                throw GateBlocked("The Production Design image this look comes from is no longer approved. Request the image again.")
            }
            return
        }
        guard let obligation = try? self.obligation(shotID: shotID, id: obligationID), try Self.digest(obligation) == request.obligationSHA256 else {
            throw GateBlocked("Shot Planning no longer asks for \"\(request.subject ?? request.expected)\" as it was requested. Remove this image and request it again.")
        }
        try requireStory(obligation, shotID: shotID)
    }

    /// An image from a batch prepared before requests named their obligation.
    func requireCurrent(_ subject: GenerationSheetSubject) throws {
        let kinds: Set<ShotPlanningDraftV1.Obligation.Kind> = switch subject.kind {
        case .character, .ensemble: [.characterIdentity, .stateVariant]
        case .prop: [.prop, .stateVariant]
        case .location: [.locationAppearance, .stateVariant]
        }
        for shot in context.draft.shots {
            for obligation in shot.obligations where kinds.contains(obligation.kind) {
                let kind = context.matcherKind(of: obligation)
                guard context.element(of: obligation).names.contains(where: { StoryNameMatcher.isSame($0, subject.name, kind: kind) }) else { continue }
                return try requireStory(obligation, shotID: shot.shotID)
            }
        }
        let kind: StoryNameMatcher.Kind = switch subject.kind {
        case .character, .ensemble: .character
        case .location: .location
        case .prop: .object
        }
        guard context.passages.contains(where: { StoryNameMatcher.names(subject.name, kind: kind, in: $0.text) }) else {
            throw GateBlocked("\"\(subject.name)\" is not in the story and Shot Planning does not ask for it. Remove this image from the batch.")
        }
    }

    private func requireStory(_ obligation: ShotPlanningDraftV1.Obligation, shotID: String) throws {
        guard StoryContext.needsEvidence(obligation.kind), context.source(for: obligation, shotID: shotID) == nil else { return }
        let open = StoryContext.Open(shotID: shotID, obligationID: obligation.id, subject: obligation.subject)
        guard StoryContext.decision(for: open, in: decisions)?.answer == .keep else {
            throw GateBlocked("\"\(obligation.subject)\" is not in the story, and you did not keep it. Remove this image and request it again.")
        }
    }

    enum Viewpoint: String {
        case front, back, side, above, below

        /// The viewpoint of a view that says nothing else; nil for "3/4 front view" or "front view, close-up".
        static func named(_ view: String) -> Self? {
            let words = view.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "-" }.map(String.init)
            let own = words.filter { !["a", "the", "view", "seen", "from", "von", "gesehen"].contains($0) }
            return own.count == 1 ? stated(in: words.joined(separator: " ")) : nil
        }

        /// The one viewpoint a text states; nil when it states none or several. Light direction is no viewpoint.
        static func stated(in text: String) -> Self? {
            let lowered = text.lowercased()
            let terms: [(Self, [String])] = [
                (.front, ["front view", "from the front", "seen from front", "frontal", "von vorn", "vorderansicht"]),
                (.back, ["back view", "rear view", "seen from behind", "von hinten gesehen", "rückansicht"]),
                (.side, ["side view", "from the side", "profile", "seitenansicht", "von der seite"]),
                (.above, ["top view", "from above", "top-down", "von oben", "draufsicht"]),
                (.below, ["from below", "von unten"]),
            ]
            let found = terms.filter { entry in entry.1.contains { lowered.contains($0) } }.map(\.0)
            if found.isEmpty {
                let plain: [String: Self] = ["front": .front, "back": .back, "rear": .back, "side": .side, "top": .above]
                return plain[lowered.trimmingCharacters(in: .whitespacesAndNewlines)]
            }
            return found.count == 1 ? found[0] : nil
        }
    }
}
