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
    let look: String?
    /// Planned lettering this view does not show.
    let hiddenLettering: [String]
    /// The project images the request sends along.
    let referencePaths: [String]

    static func parse(_ args: [String: Any]) throws -> Self {
        func text(_ key: String, in values: [String: Any]) -> String? {
            let value = (values[key] as? String).map(StoryContext.collapsed)
            return value?.isEmpty == false ? value : nil
        }
        guard let expected = text("expected", in: args) else {
            throw ToolError("expected: say in one sentence what the image shows: the object, what is on it if it has writing or a picture, and from where it is seen.")
        }
        guard expected.count <= maximumExpectedLength else {
            throw ToolError("expected: use one sentence of at most \(maximumExpectedLength) characters.")
        }
        guard isOneSentence(expected) else {
            throw ToolError("expected: write one sentence. Join what belongs to the same image with a comma, and request a second object as its own image.")
        }
        let subject = args["referenceSubject"] as? [String: Any] ?? [:]
        return Self(expected: expected, shotID: text("referenceShotID", in: args), obligationID: text("obligationID", in: args),
            kind: text("kind", in: subject).flatMap(Kind.init(rawValue:)), name: text("name", in: subject), view: text("view", in: subject),
            stateID: text("stateID", in: subject), look: text("look", in: args),
            hiddenLettering: args["hiddenLettering"] as? [String] ?? [],
            referencePaths: args["referenceProjectPaths"] as? [String] ?? [])
    }

    /// The end of a sentence and the start of another, in capitals or not. A title, an initial or an ordinal before the period ends none.
    static func isOneSentence(_ text: String) -> Bool {
        let abbreviations: Set<String> = ["dr", "mr", "mrs", "ms", "prof", "st", "jr", "sr", "no", "nr", "vs", "ca", "approx", "fig", "hr", "fr", "ing",
            "sgt", "capt", "lt", "col", "gen", "rev", "hon", "mt", "ave", "etc", "bzw", "inkl", "usw", "evtl", "ggf", "vgl", "max", "min", "sog", "str",
            "blvd", "rd", "bldg", "inc", "ltd", "vol", "jh", "geb"]
        guard let end = try? NSRegularExpression(pattern: #"(\S*?)([.!?…]+)["”’»)]*\s+["“‘«(]*(?=([\p{L}\p{Nd}]+))"#) else { return true }
        // What the image shows in writing is no sentence of this line.
        let text = text.replacingOccurrences(of: #"“[^”]*”|„[^“”]*[“”]|«[^»]*»|"[^"]*""#, with: "“”", options: .regularExpression)
        return end.matches(in: text, range: NSRange(text.startIndex..., in: text)).allSatisfy { match in
            guard let mark = Range(match.range(at: 2), in: text), let before = Range(match.range(at: 1), in: text),
                  let after = Range(match.range(at: 3), in: text) else { return false }
            guard text[mark] == "." else { return text[mark].allSatisfy { ".…".contains($0) } && text[after].first?.isLowercase == true }
            let word = text[before].drop { !$0.isLetter && !$0.isNumber }
            if !word.isEmpty, word.allSatisfy(\.isNumber) {
                return isOrdinal(after: text[..<before.lowerBound].split(whereSeparator: \.isWhitespace).last, before: text[after])
            }
            return word.count == 1 || word.contains(".") || abbreviations.contains(word.lowercased())
        }
    }

    /// Whether a number with a period counts what follows ("am 12. März", "The 2. Etage") instead of ending its sentence.
    private static func isOrdinal(after previous: Substring?, before next: Substring) -> Bool {
        let openers: Set<String> = ["der", "die", "das", "den", "dem", "des", "am", "im", "zum", "zur", "vom", "beim", "ins", "ein", "eine", "einen",
            "einem", "einer", "eines", "ihr", "ihre", "ihrem", "ihren", "ihrer", "sein", "seine", "seinem", "seinen", "seiner", "jede", "jeder", "jedes",
            "und", "oder", "bis", "the", "a", "his", "her", "its", "their"]
        let starters: Set<String> = ["der", "die", "das", "den", "dem", "ein", "eine", "einer", "einem", "einen", "es", "er", "sie", "im", "in", "am", "an",
            "auf", "aus", "bei", "mit", "unter", "über", "vor", "hinter", "neben", "zwischen", "daneben", "dahinter", "davor", "darunter", "darüber",
            "darauf", "darin", "dazu", "dort", "hier", "links", "rechts", "oben", "unten", "dann", "the", "a", "it", "he", "she", "they", "there",
            "this", "these", "on", "at", "by", "with", "behind", "beside", "next", "above", "below", "under", "over", "then"]
        guard let previous else { return true }
        return openers.contains(previous.lowercased()) && !starters.contains(next.lowercased())
    }
}

extension StoryImageRequestInput {
    /// A stored request as it was sent, to check it again.
    init(_ request: StoryImageRequestV1) {
        self.init(expected: request.expected, shotID: request.referenceShotID, obligationID: request.obligationID,
            kind: request.kind.flatMap(Kind.init(rawValue:)), name: request.name, view: request.view, stateID: request.stateID,
            look: request.look, hiddenLettering: request.hiddenLettering ?? [], referencePaths: [request.designReference].compactMap { $0 })
    }
}

struct StoryImageRequestCheck: Sendable {
    let context: StoryContext
    let designPaths: Set<String>
    let skipped: Set<String>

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
        return Self(context: context,
            designPaths: Set(design.refs.map(\.path) + [design.lightingAnchor].filter { !$0.isEmpty }),
            skipped: skippedObligations(workflow: workflow, dataRoot: dataRoot))
    }

    static func skippedObligations(workflow: HostWorkflowKey, dataRoot: URL) -> Set<String> {
        guard let preparation = try? PipelineShotPlanningPromotionStore.requirePreparation(dataRoot: dataRoot),
              let resolutions = try? PipelineShotPlanningPromotionStore.resolutions(preparation: preparation,
                workflowID: workflow.contractID, dataRoot: dataRoot) else { return [] }
        return Set(resolutions.compactMap { value in
            if case .skipped = value.outcome { return value.shotID + ":" + value.obligationID }
            return nil
        })
    }

    // MARK: - Agent request

    func resolve(_ input: StoryImageRequestInput) throws -> StoryImageRequestV1 {
        guard let kind = input.kind, let name = input.name, let view = input.view else {
            throw ToolError("referenceSubject: name the kind, the subject and the view of this reference image.")
        }
        if kind == .look, input.obligationID == nil, input.shotID == nil {
            guard let path = input.referencePaths.first(where: designPaths.contains) else {
                throw ToolError("A look image needs the shot and look obligation it fulfils (referenceShotID, obligationID), or the exact path of an "
                    + "approved Production Design image in referenceProjectPaths.")
            }
            return .init(expected: input.expected, name: name, kind: kind.rawValue, view: view, designReference: path)
        }
        guard let shotID = input.shotID, let obligationID = input.obligationID else {
            throw ToolError("Every image in References names the approved Shot Planning obligation it fulfils: referenceShotID and obligationID. "
                + "An image that fulfils none is not made.")
        }
        let obligation = try self.obligation(shotID: shotID, id: obligationID)
        try requireMatch(kind, input: input, obligation: obligation)
        let element = context.element(of: obligation)
        if let element {
            let known = element.names + context.evidence.words(for: element)
            guard known.contains(where: { StoryNameMatcher.isSame($0, name, kind: element.kind) }) else {
                throw ToolError("The plan calls this subject \"\(element.subject)\", not \"\(name)\". Use the planned name in referenceSubject.name.")
            }
            guard ([name] + known).contains(where: { StoryNameMatcher.names($0, kind: element.kind, in: input.expected) }) else {
                throw ToolError("expected does not name \"\(name)\". Name the subject the image shows, in the same words as referenceSubject.name.")
            }
        }
        if let wanted = Viewpoint.stated(in: view), let said = Viewpoint.stated(in: input.expected), wanted != said {
            throw ToolError("referenceSubject.view says \"\(view)\", but expected describes another view. Use one view in both.")
        }
        if kind == .prop, let wanted = Viewpoint.stated(in: view),
           let demanded = Viewpoint.stated(in: StoryEvidenceV2.ownRequirement(obligation.requirement)), wanted != demanded {
            throw ToolError("Obligation \(obligationID) asks for another view: \"\(obligation.requirement)\"")
        }
        let content = element.flatMap { context.evidence.content(for: $0) }
        if content == nil, let element, element.needsLettering {
            throw ToolError("Nothing says which lettering belongs to \"\(name)\". Say it once in lettering of compile_prompt, or in blankBecause why it has none, "
                + "then request the image.")
        }
        if content == nil, let element, element.carriesContent || element.kind == .object && StoryPictureSurface.isCarried(by: input.expected) {
            throw ToolError("Nothing says what is on \"\(name)\". Say it once in depicts of compile_prompt, or that it is blank, then request the image.")
        }
        try Self.requirePlanned(input.hiddenLettering, in: content, name: name)
        let texts = (content?.texts ?? []).map(\.text).filter { !input.hiddenLettering.contains($0) }
        return .init(expected: StoryImageRequestV1.expected(input.expected, showing: texts), referenceShotID: shotID, obligationID: obligationID,
            obligationSHA256: try Self.digest(obligation), subject: obligation.subject, name: name, kind: kind.rawValue,
            stateID: input.stateID ?? (obligation.kind == .stateVariant ? obligation.subject : nil), view: view,
            depicts: content?.text(hiding: input.hiddenLettering),
            hiddenLettering: input.hiddenLettering.isEmpty ? nil : input.hiddenLettering)
    }

    static func requirePlanned(_ hidden: [String], in content: StoryEvidenceV2.Content?, name: String) throws {
        let planned = (content?.texts ?? []).map(\.text)
        guard let other = hidden.first(where: { !planned.contains($0) }) else { return }
        throw ToolError("hiddenLettering: \"\(other)\" is no planned text of \"\(name)\". "
            + (planned.isEmpty ? "It has none, so leave hiddenLettering out." : "It has: " + planned.map { "\"\($0)\"" }.joined(separator: ", ") + "."))
    }

    /// The submitted prompt orders the planned lettering, word for word.
    func requireLettering(_ request: StoryImageRequestV1, in prompt: String) throws {
        guard let shotID = request.referenceShotID, let id = request.obligationID,
              let element = context.element(of: try obligation(shotID: shotID, id: id)),
              let content = context.evidence.content(for: element) else { return }
        let hidden = request.hiddenLettering ?? []
        let missing = content.texts.filter { !hidden.contains($0.text) && !prompt.contains($0.text) }
        let extra = content.texts.filter { hidden.contains($0.text) && prompt.contains($0.sentence) }
        guard missing.isEmpty, extra.isEmpty else {
            let name = request.name ?? element.subject
            throw ToolError((missing.isEmpty ? [] : ["The prompt does not order this lettering of \"\(name)\": " + missing.map(\.sentence).joined(separator: "; ") + "."]
                + (extra.isEmpty ? [] : ["The prompt orders lettering that hiddenLettering leaves out: " + extra.map(\.sentence).joined(separator: "; ") + "."])
                + ["Compile again with compile_prompt, the same obligation and the same hiddenLettering."]).joined(separator: " "))
        }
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
            switch context.element(of: obligation)?.rowKind {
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

    // MARK: - Before submission

    /// Repeats the check of an image, and of the references of an image or video, right before it is sent, for a single request, a batch item and a restored batch alike.
    @MainActor
    static func requireCurrent(_ generation: GenerationController.PreparedGeneration, editor: EditorViewModel) async throws {
        guard let package = generation.reviewedPackage, ["image", "video"].contains(package.payload.modality), let home = generation.home,
              let root = DataRootResolver.dataRoot(of: home),
              let workflow = try PipelineProductionPromptCompiler.workflow(editor: editor) else { return }
        try await GeneratedImageGate.requireOrder(generation, package: package, dataRoot: root, editor: editor)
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
        guard (try? resolve(.init(request))) == request else {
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
