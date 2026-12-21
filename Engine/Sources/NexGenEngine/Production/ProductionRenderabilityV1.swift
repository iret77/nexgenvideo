import Foundation

/// Model families that renderability §2 (ai-film-production 3.6.0) names for its in-frame text exceptions.
public enum ProductionVideoModelFamilyV1: String, Codable, Sendable, CaseIterable {
    case kling40 = "kling_4_0"
    case geminiOmni = "gemini_omni"
    /// Seedance 2.5 and 2.6: what the skill states for 2.5 holds on 2.6 (video-prompting ch. 14b).
    case seedance25 = "seedance_2_5"
    case minimaxH3 = "minimax_h3"
    case other

    /// Classifies a route's model identity (catalog model ID and endpoint ID, in any combination).
    public static func classify(_ modelIdentity: String) -> Self {
        let id = modelIdentity.lowercased()
        if id.range(of: #"kling[a-z_/-]*?v?4([._-]0)?(?![0-9a-z]|[._-][1-9])"#, options: .regularExpression) != nil {
            return .kling40
        }
        if id.contains("gemini"), id.contains("omni"), !id.contains("omnihuman") { return .geminiOmni }
        if id.contains("seedance"), ["2.5", "2-5", "2_5", "2.6", "2-6", "2_6"].contains(where: id.contains) {
            return .seedance25
        }
        if id.contains("minimax") || id.contains("hailuo"), id.contains("h3") { return .minimaxH3 }
        return .other
    }
}

/// The documented exceptions to "all exact on-screen text goes to post-compositing" (renderability §2).
public enum ProductionInFrameTextExceptionV1: String, Codable, Sendable, CaseIterable {
    /// (a) Static short text locked via a master plate and a prompt lock.
    case masterPlateLock = "master_plate_lock"
    /// (b) MiniMax H3's quoted-text channel.
    case quotedTextChannel = "quoted_text_channel"
    /// (c) Designed typography as the product (motion-design presets), not a film shot.
    case designedTypography = "designed_typography"
    /// (d) The exact text supplied as an image reference, as a repair (3.6.0).
    case imageReferenceRepair = "image_reference_repair"
    /// (e) Short static text written in the prompt on Kling 4.0 and Gemini Omni (3.6.0).
    case promptStaticText = "prompt_static_text"

    public var isNewIn360: Bool { self == .imageReferenceRepair || self == .promptStaticText }

    /// The model families the exception covers; nil means every model.
    public var modelFamilies: Set<ProductionVideoModelFamilyV1>? {
        switch self {
        case .masterPlateLock: nil
        case .quotedTextChannel: [.minimaxH3]
        case .designedTypography: []
        case .imageReferenceRepair: [.seedance25, .kling40]
        case .promptStaticText: [.kling40, .geminiOmni]
        }
    }
}

public struct ProductionInFrameTextRequestV1: Codable, Sendable, Equatable {
    /// The exact text the frame must show.
    public let text: String
    /// True for changing, animated or timed text (for example burned-in subtitles with stated windows).
    public let changesOverTime: Bool

    public init(text: String, changesOverTime: Bool) {
        self.text = text
        self.changesOverTime = changesOverTime
    }
}

public struct ProductionInFrameTextAssessmentV1: Codable, Sendable, Equatable {
    public enum Route: String, Codable, Sendable {
        case inModel = "in_model"
        case postCompositing = "post_compositing"
    }

    public let route: Route
    public let exception: ProductionInFrameTextExceptionV1?
    /// Every in-model text is checked frame by frame against the script before delivery.
    public let requiresFrameByFrameCheck: Bool
    /// False only under exception (e): the take's prohibition sentence then leaves out `no text` and keeps
    /// `no subtitles`.
    public let prohibitionKeepsNoText: Bool
    public let reason: String

    public init(route: Route, exception: ProductionInFrameTextExceptionV1?, requiresFrameByFrameCheck: Bool,
                prohibitionKeepsNoText: Bool, reason: String) {
        self.route = route
        self.exception = exception
        self.requiresFrameByFrameCheck = requiresFrameByFrameCheck
        self.prohibitionKeepsNoText = prohibitionKeepsNoText
        self.reason = reason
    }
}

/// Renderability §2 "In-frame text: unified rule".
public enum ProductionInFrameTextPolicyV1 {
    /// The longest text the frame-checked evidence for exceptions (d) and (e) covers: a two-word sign.
    public static let testedShortTextMaximumWords = 2

    public static func assess(
        _ request: ProductionInFrameTextRequestV1,
        exception: ProductionInFrameTextExceptionV1?,
        modelIdentity: String,
        revision: ProductionKnowledgeRevisionV1
    ) -> ProductionInFrameTextAssessmentV1 {
        func post(_ reason: String) -> ProductionInFrameTextAssessmentV1 {
            .init(route: .postCompositing, exception: nil, requiresFrameByFrameCheck: false,
                  prohibitionKeepsNoText: true, reason: reason)
        }
        let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.changesOverTime else {
            return post("Changing, animated or timed text stays in post on every model.")
        }
        guard let exception else {
            return post("All exact on-screen text goes to post-compositing by default.")
        }
        if exception.isNewIn360 && !ProductionReferencePlanningRevisionV1.applies(revision) {
            return post("Exception \(exception.rawValue) belongs to knowledge 3.6.0; this project runs on \(revision.rawValue).")
        }
        if exception == .designedTypography {
            return post("Designed typography is a motion-design generation class; for a generative film shot the text goes to post.")
        }
        let family = ProductionVideoModelFamilyV1.classify(modelIdentity)
        if let families = exception.modelFamilies, !families.contains(family) {
            return post("Exception \(exception.rawValue) does not cover this model (\(family.rawValue)).")
        }
        guard !text.isEmpty, !text.contains(where: \.isNewline) else {
            return post("In-model text is limited to one static line.")
        }
        if exception == .imageReferenceRepair || exception == .promptStaticText {
            let words = text.split(whereSeparator: \.isWhitespace).count
            guard words <= testedShortTextMaximumWords else {
                return post("The evidence for exception \(exception.rawValue) covers short static text of at most "
                    + "\(testedShortTextMaximumWords) words; this text has \(words).")
            }
        }
        return .init(route: .inModel, exception: exception, requiresFrameByFrameCheck: true,
                     prohibitionKeepsNoText: exception != .promptStaticText,
                     reason: "Exception \(exception.rawValue) covers this short static text on this model; "
                        + "check every frame against the script before delivery.")
    }
}

/// A red or yellow element of renderability §2 that the planner declares as a shot risk.
public struct ProductionFailureClassV1: Codable, Sendable, Equatable {
    public let riskID: String
    public let element: String
    public let failure: String
    public let mitigations: [String]

    public init(riskID: String, element: String, failure: String, mitigations: [String]) {
        self.riskID = riskID
        self.element = element
        self.failure = failure
        self.mitigations = mitigations
    }
}

/// Shot risk IDs and failure classes for shot-list guidance (WP4/WP9 read these instead of hard-coding them).
public enum ProductionFailureClassCatalogV1 {
    public static let subtleActingRiskID = "subtle_acting"
    public static let emptyVehicleOrRoomRiskID = "empty_vehicle_or_room"

    /// The failure classes 3.6.0 adds. Empty for 3.1.1 projects.
    public static func addedClasses(revision: ProductionKnowledgeRevisionV1) -> [ProductionFailureClassV1] {
        guard ProductionReferencePlanningRevisionV1.applies(revision) else { return [] }
        return [
            .init(riskID: subtleActingRiskID,
                  element: "Subtle acting that carries a beat: a reaction pause, a realisation, the moment a gag lands.",
                  failure: "The body action renders, the pause and the change of thought do not; a text-only prompt cannot hold the beat.",
                  mitigations: [
                      "Give the beat its own take and cut on the reaction (physics/acting split).",
                      "Act it for real and re-skin it (performance-capture path).",
                      "Carry the realisation by a cut to the object's state and the character's still pose after it.",
                  ]),
            .init(riskID: emptyVehicleOrRoomRiskID,
                  element: "An empty vehicle, empty seats or an empty room in a take.",
                  failure: "The model fills the space with people nobody asked for.",
                  mitigations: [
                      "Attach the cast that belongs in the space.",
                      "State the occupancy positively in the beat (\"exactly one person in the car, alone on the back seat\").",
                      "Describe an intended empty vehicle by what fills it: the empty seats, the belt hanging loose.",
                  ]),
        ]
    }

    /// Every risk ID a shot may declare under the revision.
    public static func knownRiskIDs(revision: ProductionKnowledgeRevisionV1) -> [String] {
        RenderabilityRisk.allCases.map(\.rawValue) + addedClasses(revision: revision).map(\.riskID)
    }

    /// The risks a generated or AI-enhanced shot declares in its production plan (`execution.risks`), as
    /// the catalog IDs the renderability audit reads. 3.6.0: every declared risk must name a known class
    /// (`knownRiskIDs`); case, surrounding space and `-` versus `_` are normalized, so `Subtle-Acting` is
    /// stored as `subtle_acting`; an unknown risk blocks the plan, because the audit could not assess it.
    /// 3.1.1 projects keep their declared strings unchanged and unchecked.
    public static func declaredRiskIDs(_ risks: [String], shotID: String,
                                       revision: ProductionKnowledgeRevisionV1) throws -> [String] {
        guard ProductionReferencePlanningRevisionV1.applies(revision) else { return risks }
        let known = knownRiskIDs(revision: revision)
        let byCanonical = Dictionary(known.map { (ProductionIdentifierNormalizerV1.canonical($0), $0) },
                                     uniquingKeysWith: { first, _ in first })
        let unknown = risks.filter { byCanonical[ProductionIdentifierNormalizerV1.canonical($0)] == nil }
        guard unknown.isEmpty else {
            throw GateBlocked("Shot \(shotID) declares risks the renderability audit does not know: "
                + unknown.joined(separator: ", ") + ". Declare each risk by its ID: " + known.joined(separator: ", ")
                + ". A subtle-acting beat is `\(subtleActingRiskID)`, an empty vehicle or room is `\(emptyVehicleOrRoomRiskID)`.")
        }
        let ids = risks.compactMap { byCanonical[ProductionIdentifierNormalizerV1.canonical($0)] }
        guard Set(ids).count == ids.count else {
            throw GateBlocked("Shot \(shotID) declares the same risk more than once; name each risk once.")
        }
        return ids
    }
}

/// Renderability §5b: one lighting fragment, written once in the bible and pasted verbatim into every prompt;
/// direction words only, no whole-body brightness.
public enum ProductionLightingFragmentIssueV1: Codable, Sendable, Equatable {
    case wholeBodyBrightness(term: String)
    case noLightDirection

    public var message: String {
        switch self {
        case .wholeBodyBrightness(let term):
            "The lighting fragment uses the whole-body brightness word \"\(term)\", which overrides any light direction. "
                + "Describe which side is lit and which lies in shadow; name contrast only as the lit edge against the background."
        case .noLightDirection:
            "The lighting fragment names no light direction. Write the key's side, height and colour, the rim and the shadow side."
        }
    }
}

public enum ProductionLightingFragmentV1 {
    /// The whole-body brightness words renderability §5b names.
    public static let wholeBodyBrightnessTerms = ["bright", "fully lit", "luminous", "brightly glowing", "strong contrast"]
    /// Words that state a light direction, phase or partial shading.
    public static let directionTerms = [
        "side", "rim", "backlight", "backlit", "back light", "key light", "key from", "terminator", "half shadow",
        "phase", "lit side", "shadow side", "from the left", "from the right", "from above", "from behind", "low sun",
    ]

    /// The project's lighting fragment: the bible look guide's lighting text.
    public static func fragment(bible: Bible) -> String? {
        let value = bible.look.lighting.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    public static func lint(_ fragment: String) -> [ProductionLightingFragmentIssueV1] {
        let text = words(fragment)
        var issues = wholeBodyBrightnessTerms.filter { text.contains(words($0)) }.map {
            ProductionLightingFragmentIssueV1.wholeBodyBrightness(term: $0)
        }
        if !directionTerms.contains(where: { text.contains(words($0)) }) { issues.append(.noLightDirection) }
        return issues
    }

    /// Shots whose compiled prompt does not contain the fragment verbatim (whitespace runs count as one space).
    /// Empty for 3.1.1 projects.
    public static func shotsMissingVerbatimFragment(
        fragment: String,
        promptsByShotID: [String: String],
        revision: ProductionKnowledgeRevisionV1
    ) -> [String] {
        guard ProductionReferencePlanningRevisionV1.applies(revision) else { return [] }
        let expected = collapsed(fragment)
        guard !expected.isEmpty else { return [] }
        return promptsByShotID.keys.sorted().filter { !collapsed(promptsByShotID[$0] ?? "").contains(expected) }
    }

    public static func requireVerbatimFragment(
        fragment: String,
        promptsByShotID: [String: String],
        revision: ProductionKnowledgeRevisionV1
    ) throws {
        let missing = shotsMissingVerbatimFragment(fragment: fragment, promptsByShotID: promptsByShotID, revision: revision)
        guard missing.isEmpty else {
            throw GateBlocked("The film's lighting fragment is missing or rephrased in shot(s) \(missing.joined(separator: ", ")). "
                + "Paste the bible's lighting fragment verbatim into every prompt; never rephrase it per shot.")
        }
    }

    private static func words(_ value: String) -> String {
        let mapped = value.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Swift.Character($0) : Swift.Character(" ") }
        return " " + String(mapped).split(separator: " ").joined(separator: " ") + " "
    }

    private static func collapsed(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// What the 3.6.0 renderability audit reads beyond the production plan.
public struct ProductionRenderabilityContextV1: Sendable, Equatable {
    public let revision: ProductionKnowledgeRevisionV1
    /// The selected route's model identity per provider-video shot.
    public let modelIdentityByShotID: [String: String]
    public let lightingFragment: String?

    public init(revision: ProductionKnowledgeRevisionV1, modelIdentityByShotID: [String: String] = [:],
                lightingFragment: String? = nil) {
        self.revision = revision
        self.modelIdentityByShotID = modelIdentityByShotID
        self.lightingFragment = lightingFragment
    }
}

/// Sanity findings that ai-film-production 3.6.0 adds to the production-plan audit. Empty for 3.1.1.
public enum ProductionRenderabilityAuditV1 {
    public static func findings(projection: ProductionPlanProjectionV1,
                                context: ProductionRenderabilityContextV1) -> [Finding] {
        guard ProductionReferencePlanningRevisionV1.applies(context.revision) else { return [] }
        var out: [Finding] = []
        for shot in projection.shots where shot.sourceMode != .imported {
            out += findings(shot: shot, modelIdentity: context.modelIdentityByShotID[shot.id])
        }
        if let fragment = context.lightingFragment {
            out += ProductionLightingFragmentV1.lint(fragment).map {
                Finding(level: .warn, code: "LIGHTING_FRAGMENT_LINT", message: $0.message)
            }
        }
        return out
    }

    static func findings(shot: ExecutionShotV1, modelIdentity: String?) -> [Finding] {
        var out: [Finding] = []
        // Matched in canonical form, so a declaration reads the same whatever its case or separator.
        let risks = Set(shot.risks.map(ProductionIdentifierNormalizerV1.canonical))
        func declares(_ id: String) -> Bool { risks.contains(ProductionIdentifierNormalizerV1.canonical(id)) }
        if declares(ProductionFailureClassCatalogV1.subtleActingRiskID), shot.timedActionBeats.count > 1 {
            out.append(.init(level: .warn, code: "SUBTLE_ACTING_SHARED_TAKE", shotId: shot.id, message:
                "The subtle-acting beat shares its take with other action. Give the beat its own take and cut on the reaction, "
                + "act it for real and re-skin it, or carry it by a cut to the object's state and the still pose after it."))
        }
        if declares(ProductionFailureClassCatalogV1.emptyVehicleOrRoomRiskID), shot.blocking.isEmpty {
            out.append(.init(level: .warn, code: "EMPTY_SPACE_OCCUPANCY", shotId: shot.id, message:
                "The model fills an empty vehicle or room with people nobody asked for. Attach the cast that belongs in the space, "
                + "state the occupancy positively, or describe an intended empty space by what fills it."))
        }
        if declares(RenderabilityRisk.readableInFrameText.rawValue), let modelIdentity {
            switch ProductionVideoModelFamilyV1.classify(modelIdentity) {
            case .kling40, .geminiOmni:
                out.append(.init(level: .info, code: "IN_FRAME_TEXT_PROMPT_EXCEPTION", shotId: shot.id, message:
                    "This route may render short static text written in the prompt (exception e); check every frame before delivery, "
                    + "leave `no text` out of the prohibition sentence and keep `no subtitles`. Timed and changing text stays in post."))
            case .seedance25:
                out.append(.init(level: .info, code: "IN_FRAME_TEXT_IMAGE_REPAIR", shotId: shot.id, message:
                    "If generated text comes out misspelled, supply the exact text as an image reference (exception d) as a repair; "
                    + "the default stays post-compositing."))
            case .minimaxH3, .other:
                break
            }
        }
        return out
    }
}
