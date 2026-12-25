import Foundation
import NexGenEngine

/// Compares one References image request with the approved Shot Planning obligation it names.
struct StoryImageRequestInput: Sendable, Equatable {
    enum Kind: String, Sendable, CaseIterable { case character, ensemble, prop, location, look }

    static let maximumExpectedLength = 160
    static let maximumLookLength = 80

    let expected: String
    let shotID: String?
    let obligationID: String?
    let kind: Kind?
    let name: String?
    let view: String?
    let stateID: String?
    let depicts: String?
    let look: String?
    /// The project images the request sends along.
    let referencePaths: [String]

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
            stateID: text("stateID", in: subject), depicts: text("depicts", in: args), look: text("look", in: args),
            referencePaths: args["referenceProjectPaths"] as? [String] ?? [])
    }
}

extension StoryImageRequestInput {
    /// A stored request as it was sent, to check it again.
    init(_ request: StoryImageRequestV1) {
        self.init(expected: request.expected, shotID: request.referenceShotID, obligationID: request.obligationID,
            kind: request.kind.flatMap(Kind.init(rawValue:)), name: request.name, view: request.view, stateID: request.stateID,
            depicts: request.depicts, look: request.look, referencePaths: [request.designReference].compactMap { $0 })
    }
}

struct StoryImageRequestCheck: Sendable {
    typealias Decision = StoryEvidenceV1.Decision

    let context: StoryContext
    let decisions: [Decision]
    let designPaths: Set<String>
    let skipped: Set<String>

    struct Outcome: Sendable {
        let request: StoryImageRequestV1
        let questions: [StoryDecisionPlan.Question]
    }

    static func load(workflow: HostWorkflowKey, dataRoot: URL) throws -> Self {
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
            skipped: skippedObligations(workflow: workflow, dataRoot: dataRoot))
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
            guard let path = input.referencePaths.first(where: designPaths.contains) else {
                throw ToolError("A look image needs the shot and look obligation it fulfils (referenceShotID, obligationID), or the exact path of an "
                    + "approved Production Design image in referenceProjectPaths.")
            }
            return .init(request: .init(expected: input.expected, name: name, kind: kind.rawValue, view: view, designReference: path),
                questions: [])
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
        if kind == .prop, let wanted = Viewpoint.stated(in: view), let demanded = Viewpoint.stated(in: obligation.requirement), wanted != demanded {
            throw ToolError("Obligation \(obligationID) asks for another view: \"\(obligation.requirement)\"")
        }

        let open = StoryContext.Open(shotID: shotID, obligationID: obligationID, subject: obligation.subject)
        var questions: [StoryDecisionPlan.Question] = []
        if kind != .look, !isKnownName(name, names: names, kind: matcher, open: open) {
            let key = StoryNameMatcher.normalized(name)
            switch answer(.name, open: open, valueKey: key) {
            case .keep: break
            case .leaveOut: throw ToolError("The user said that \"\(name)\" is not \"\(obligation.subject)\". Request the planned subject under its own name.")
            case nil: questions.append(.init(topic: .name, open: open, value: name, valueKey: key))
            }
        }
        if kind != .look, let depicts = try picture(input, name: name, obligation: obligation, open: open) {
            questions.append(.init(topic: .picture, open: open, value: depicts, valueKey: Self.pictureKey(depicts)))
        }
        return .init(request: .init(expected: input.expected, referenceShotID: shotID, obligationID: obligationID,
            obligationSHA256: try Self.digest(obligation), subject: obligation.subject, name: name, kind: kind.rawValue,
            stateID: input.stateID ?? (obligation.kind == .stateVariant ? obligation.subject : nil), view: view, depicts: input.depicts),
            questions: questions)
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

    // MARK: - Names and pictures

    private func isKnownName(_ name: String, names: [String], kind: StoryNameMatcher.Kind, open: StoryContext.Open) -> Bool {
        if names.contains(where: { StoryNameMatcher.isSame($0, name, kind: kind) }) { return true }
        return StoryContext.decision(for: open, in: decisions)?.quote.map { StoryNameMatcher.names(name, kind: kind, in: $0.text) } == true
    }

    private func answer(_ topic: Decision.Topic, open: StoryContext.Open, valueKey: String) -> Decision.Answer? {
        decisions.last { $0.topic == topic && $0.subjectKey == open.key && $0.valueKey == valueKey }?.answer
    }

    /// What the image must show on its canvas, poster or photo when no approved fact says so; nil needs no question.
    private func picture(_ input: StoryImageRequestInput, name: String, obligation: ShotPlanningDraftV1.Obligation,
                         open: StoryContext.Open) throws -> String? {
        guard let depicts = input.depicts else {
            guard StoryPictureSurface.isCarried(by: name) || StoryPictureSurface.isCarried(by: obligation.subject)
                    || input.kind == .prop && StoryPictureSurface.isCarried(by: input.expected) else { return nil }
            throw ToolError("depicts: say what the picture on this object shows, or \"blank\". Name it in expected as well.")
        }
        let key = Self.pictureKey(depicts), present = Self.present(in: depicts).joined(separator: ", ")
        let words = StoryNameMatcher.contentWords(present.isEmpty ? depicts : present)
        let said = userWords(open, unlessRefusedLater: key)
        if StoryPictureSurface.isBlank(depicts) {
            guard StoryPictureSurface.describesPicture(obligation.requirement), !StoryPictureSurface.isBlank(obligation.requirement) else { return nil }
            if said.contains(where: StoryPictureSurface.isBlank) { return nil }
        } else {
            guard words.contains(where: { StoryNameMatcher.contains(word: $0, in: input.expected) }) else {
                throw ToolError("expected does not say what the picture shows. depicts is \"\(depicts)\"; name it in expected.")
            }
            if Self.addsNothing(words, of: present, to: facts(for: open) + said) { return nil }
        }
        switch answer(.picture, open: open, valueKey: key) {
        case .keep: return nil
        case .leaveOut: throw ToolError("The user refused \"\(depicts)\" as the picture on \"\(obligation.subject)\". Ask what it shows instead.")
        case nil:
            let isApproved = isApprovedInAnotherWay(key, open: open) && Self.keepsView(words, of: present, in: facts(for: open) + said)
            return isApproved ? nil : depicts
        }
    }

    /// The user approved the same content, and only one of the two texts says from where it is seen.
    private func isApprovedInAnotherWay(_ key: String, open: StoryContext.Open) -> Bool {
        func parts(_ key: String) -> (content: Set<String>, hasDirection: Bool) {
            let words = key.split(separator: " ").map(String.init)
            return (Set(words.filter { !StoryNameMatcher.isDirection($0) }), words.contains(where: StoryNameMatcher.isDirection))
        }
        let wanted = parts(key)
        return decisions.contains { decision in
            guard decision.topic == .picture, decision.subjectKey == open.key, decision.answer == .keep,
                  let approved = decision.valueKey.map(parts) else { return false }
            return approved.content == wanted.content && !(approved.hasDirection && wanted.hasDirection)
        }
    }

    /// The picture names only what the texts already name. A count, a posture the texts leave open or the same view is nothing new.
    private static func addsNothing(_ words: [String], of depicts: String, to texts: [String]) -> Bool {
        func isNamed(_ word: String) -> Bool { texts.contains { StoryNameMatcher.contains(word: word, in: $0) } }
        guard figures(in: words).allSatisfy(isNamed) else { return false }
        let statements = Self.statements(about: words, in: texts)
        let isNewPosture = words.contains { word in
            StoryNameMatcher.isPosture(word) && !statements.contains { StoryNameMatcher.statesPosture(word, in: $0) }
        }
        if isNewPosture, statements.contains(where: StoryNameMatcher.statesAction) { return false }
        return keepsView(words, of: depicts, in: texts)
    }

    /// No text states only another view of what the picture shows.
    private static func keepsView(_ words: [String], of depicts: String, in texts: [String]) -> Bool {
        guard let view = Viewpoint.pictured(in: depicts) else { return true }
        let planned = statements(about: words, in: texts).compactMap(Viewpoint.pictured)
        return planned.isEmpty || planned.contains(view)
    }

    private static func figures(in words: [String]) -> [String] {
        words.filter { !StoryPictureSurface.isCarried(by: $0) && !StoryNameMatcher.isPosture($0) }
    }

    /// What each sentence says about the figures of a picture.
    private static func statements(about words: [String], in texts: [String]) -> [String] {
        let figures = Self.figures(in: words)
        return texts.flatMap { $0.components(separatedBy: CharacterSet(charactersIn: ".;!?\n")) }
            .compactMap { StoryNameMatcher.statement(in: $0, about: figures) }
    }

    /// What the user last chose or wrote about the picture on this subject, without what they ruled out in that answer.
    private func userWords(_ open: StoryContext.Open, unlessRefusedLater key: String) -> [String] {
        let own = decisions.filter { $0.topic == .picture && $0.subjectKey == open.key }
        guard let index = own.lastIndex(where: { $0.valueKey == nil && $0.answer == .keep }), let text = own[index].value,
              !own[index...].contains(where: { $0.valueKey == key && $0.answer == .leaveOut }) else { return [] }
        return Self.present(in: text)
    }

    /// The clauses that say what is there: "a red moon, without any text" says "a red moon", "its face not visible" says nothing.
    private static func present(in text: String) -> [String] {
        let absent = "\\b(not|nicht) (visible|seen|shown|sichtbar|zu sehen)\\b"
        return text.replacingOccurrences(of: "\\b(but|aber|sondern)\\b", with: ",", options: [.regularExpression, .caseInsensitive])
            .components(separatedBy: CharacterSet(charactersIn: ",.;:!?()\n"))
            .filter { $0.range(of: absent, options: [.regularExpression, .caseInsensitive]) == nil }
            .map {
                $0.replacingOccurrences(of: "\\b(no|not|never|without|except|instead of|don['’]t|kein\\w*|nicht|nie|ohne|statt)\\b.*$", with: "",
                    options: [.regularExpression, .caseInsensitive])
            }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// The approved texts of every shot that needs this subject.
    private func facts(for open: StoryContext.Open) -> [String] {
        let shots = context.draft.shots.filter { shot in shot.obligations.contains { StoryNameMatcher.normalized($0.subject) == open.key } }
        let ids = Set(shots.map(\.shotID))
        return shots.flatMap(\.obligations).filter { StoryNameMatcher.normalized($0.subject) == open.key }.map(\.requirement)
            + context.passages.filter { $0.source.shotID.map(ids.contains) == true }.map(\.text)
    }

    /// The view belongs to the picture. With several directions the order says which figure each one belongs to.
    private static func pictureKey(_ depicts: String) -> String {
        let words = StoryNameMatcher.pictureWords(present(in: depicts).joined(separator: ", "))
        guard !words.isEmpty else { return StoryNameMatcher.normalized(depicts) }
        let hasSeveralDirections = Set(words.filter(StoryNameMatcher.isDirection)).count > 1
        return (hasSeveralDirections ? words : Set(words).sorted()).joined(separator: " ")
    }

    // MARK: - Before submission

    /// Repeats the check of an image, and of the references of an image or video, right before it is sent, for a single request, a batch item and a restored batch alike.
    @MainActor
    static func requireCurrent(_ generation: GenerationController.PreparedGeneration, editor: EditorViewModel) async throws {
        guard let package = generation.reviewedPackage, ["image", "video"].contains(package.payload.modality), let home = generation.home,
              let root = DataRootResolver.dataRoot(of: home),
              let workflow = try PipelineProductionPromptCompiler.workflow(editor: editor), workflow.isProductionV2 else { return }
        try await GeneratedImageGate.requireOrder(generation, package: package, workflow: workflow, dataRoot: root, editor: editor)
        guard package.payload.modality == "image" else { return }
        let single = generation.storyRequest, item = generation.batchItem
        try await Task.detached(priority: .userInitiated) {
            if let item {
                guard try GenerationBatchStore.load(id: item.batchID, home: home).batch.payload.phase == "bible" else { return }
                guard let record = try StoryEvidenceStore.imageRequest(packageID: package.id, batch: item, dataRoot: root) else {
                    throw GateBlocked("This image names no approved Shot Planning obligation. Request it again.")
                }
                try load(workflow: workflow, dataRoot: root).requireCurrent(record)
            } else if let single, single.isReference {
                try load(workflow: workflow, dataRoot: root).requireCurrent(single)
            }
        }.value
    }

    /// The approved facts this request was checked against still give the same result.
    func requireCurrent(_ request: StoryImageRequestV1) throws {
        guard let outcome = try? resolve(.init(request)), outcome.questions.isEmpty, outcome.request == request else {
            throw GateBlocked("The approved plan no longer asks for \"\(request.subject ?? request.expected)\" as it was requested. "
                + "Remove this image and request it again.")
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

        /// The view of a figure in a picture, where "from behind" says nothing about the light.
        static func pictured(in text: String) -> Self? {
            stated(in: text.lowercased().replacingOccurrences(of: "\\bfrom (behind|the back)\\b", with: "seen from behind", options: .regularExpression)
                .replacingOccurrences(of: "von hinten", with: "von hinten gesehen"))
        }

        /// The one viewpoint a text states; nil when it states none or several. "Lit from above" says nothing about it.
        static func stated(in text: String) -> Self? {
            let lowered = text.lowercased().replacingOccurrences(
                of: "\\b(lit|backlit|light|lights|lighting|sunlight|licht|beleuchtet)\\b[^,.;]*?\\b(from|von)\\s+(the\\s+|der\\s+)?\\w+", with: " ",
                options: .regularExpression)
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
