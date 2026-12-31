import Foundation

/// Every finding the production plan check and the Frames approval can report, with its level and one plain sentence.
public enum SanityFindingCodeV1: String, Codable, Sendable, CaseIterable {
    // Song tempo and shot length
    case shotOverTempoCap = "SHOT_OVER_TEMPO_CAP"
    case pacingTooManyBreakers = "PACING_TOO_MANY_BREAKERS"
    case pacingDrift = "PACING_DRIFT"
    case shotPacingImplausible = "SHOT_PACING_IMPLAUSIBLE"
    // Picture variety and cuts
    case postEstablishingNoVariation = "POST_ESTABLISHING_NO_VARIATION"
    case sectionNoArc = "SECTION_NO_ARC"
    case visualRedundancy = "VISUAL_REDUNDANCY"
    case framingMonokultur = "FRAMING_MONOKULTUR"
    case consecutiveSameLocationWide = "CONSECUTIVE_SAME_LOCATION_WIDE"
    case jumpCutSameFraming = "JUMP_CUT_SAME_FRAMING"
    case noEstablishingAtSectionStart = "NO_ESTABLISHING_AT_SECTION_START"
    case patternDrift = "PATTERN_DRIFT"
    case cutWithoutChange = "CUT_WITHOUT_CHANGE"
    case repeatedCoverage = "REPEATED_COVERAGE"
    // Coverage and mode
    case uncoveredGap = "UNCOVERED_GAP"
    case uncoveredTail = "UNCOVERED_TAIL"
    case shotOverlap = "SHOT_OVERLAP"
    case modeMismatch = "MODE_MISMATCH"
    case sourceModeCoverage = "SOURCE_MODE_COVERAGE"
    // Bible, references and blocking
    case noFrontSheet = "NO_FRONT_SHEET"
    case scene3dPovsUnrecorded = "SCENE3D_POVS_UNRECORDED"
    case scene3dViewWithoutReverse = "SCENE3D_VIEW_WITHOUT_REVERSE"
    case scene3dSheetNotInPovSet = "SCENE3D_SHEET_NOT_IN_POV_SET"
    case proportionAnchorUnknown = "PROPORTION_ANCHOR_UNKNOWN"
    case proportionAnchorMismatch = "PROPORTION_ANCHOR_MISMATCH"
    case multiViewLocation = "MULTI_VIEW_LOCATION"
    case missingBibleAnchorForT2V = "MISSING_BIBLE_ANCHOR_FOR_T2V"
    case requiredReferenceMissing = "REQUIRED_REFERENCE_MISSING"
    case undefinedGroup = "UNDEFINED_GROUP"
    case blockingAnchorMissing = "BLOCKING_ANCHOR_MISSING"
    case noBlockingAtT0 = "NO_BLOCKING_AT_T0"
    case continuityLocksMissing = "CONTINUITY_LOCKS_MISSING"
    // The bound model
    case productionRouteMissing = "PRODUCTION_ROUTE_MISSING"
    case sceneVideoModelsMixed = "SCENE_VIDEO_MODELS_MIXED"
    case ratioNotSupported = "RATIO_NOT_SUPPORTED"
    case shotUnderModelMinimum = "SHOT_UNDER_SEEDANCE_MIN"
    case longTakeRiskUndeclared = "LONG_TAKE_RISK_UNDECLARED"
    case tooManyVisibleCharacters = "TOO_MANY_VISIBLE_CHARACTERS"
    case tooManyCharacters = "TOO_MANY_CHARACTERS"
    case referenceCapacityExceeded = "REFERENCE_CAPACITY_EXCEEDED"
    case expandingCameraNeedsEndFrame = "EXPANDING_CAMERA_NEEDS_END_FRAME"
    case expandingCameraNoEndKeyframeSupport = "EXPANDING_CAMERA_NO_END_KEYFRAME_SUPPORT"
    case blockingRiskMultiCharacter = "BLOCKING_RISK_MULTI_CHARACTER"
    case stillOnlyLiveActionWithCharacters = "STILL_ONLY_FORBIDDEN_LIVE_ACTION_WITH_CHARS"
    // Renderability
    case rescueCutMissing = "RESCUE_CUT_MISSING"
    case subtleActingSharedTake = "SUBTLE_ACTING_SHARED_TAKE"
    case emptySpaceOccupancy = "EMPTY_SPACE_OCCUPANCY"
    case inFrameTextPromptException = "IN_FRAME_TEXT_PROMPT_EXCEPTION"
    case inFrameTextImageRepair = "IN_FRAME_TEXT_IMAGE_REPAIR"
    case inFrameTextQuotedChannel = "IN_FRAME_TEXT_QUOTED_CHANNEL"
    case inFrameTextPost = "IN_FRAME_TEXT_POST"
    case lightingFragmentLint = "LIGHTING_FRAGMENT_LINT"
    // Story structure
    case narrativeBeatMissing = "NARRATIVE_BEAT_MISSING"
    case narrativeActionMissing = "NARRATIVE_ACTION_MISSING"
    case narrativeContextMissing = "NARRATIVE_CONTEXT_MISSING"
    case narrativeConsequenceMissing = "NARRATIVE_CONSEQUENCE_MISSING"
    // Images at the approval of Frames
    case frameRatioMismatch = "FRAME_RATIO_MISMATCH"
    case briefAspectUnresolved = "BRIEF_ASPECT_UNRESOLVED"
    case frameTooSmall = "FRAME_TOO_SMALL"

    public var level: Level { entry.level }
    /// Reads after a list of shots and on its own.
    public var sentence: String { entry.sentence }

    private var entry: (level: Level, sentence: String) {
        switch self {
        case .shotOverTempoCap: (.warn, "long for the tempo of the song.")
        case .pacingTooManyBreakers: (.warn, "many shots are long for the tempo of the song.")
        case .pacingDrift: (.warn, "the average shot is long for the tempo of the song.")
        case .shotPacingImplausible: (.warn, "the action does not fit the length.")
        case .postEstablishingNoVariation: (.warn, "no closer shot follows the wide one.")
        case .sectionNoArc: (.info, "this part stays at one distance.")
        case .visualRedundancy: (.warn, "the same picture again: same place, same size.")
        case .framingMonokultur: (.warn, "the same shot size again and again.")
        case .consecutiveSameLocationWide: (.warn, "two wide shots of the same place in a row.")
        case .jumpCutSameFraming: (.warn, "the cut will jump: same place, same size, same angle.")
        case .noEstablishingAtSectionStart: (.info, "a new place starts without a wide shot.")
        case .patternDrift: (.warn, "shot sizes or lengths differ from the chosen director pattern.")
        case .cutWithoutChange: (.error, "the cut changes neither the shot size nor the camera angle.")
        case .repeatedCoverage: (.error, "the same view of the same action again.")
        case .uncoveredGap: (.warn, "part of the timeline has no picture.")
        case .uncoveredTail: (.warn, "the end of the timeline has no picture.")
        case .shotOverlap: (.warn, "overlap in time.")
        case .modeMismatch: (.error, "the plan uses another mode than the Brief.")
        case .sourceModeCoverage: (.info, "the plan combines generated shots with own footage.")
        case .noFrontSheet: (.warn, "a character has no front view.")
        case .scene3dPovsUnrecorded: (.warn, "a place has a panorama, but its views are not recorded.")
        case .scene3dViewWithoutReverse: (.warn, "a place has a view without its opposite side.")
        case .scene3dSheetNotInPovSet: (.warn, "a place has a picture that does not come from its panorama.")
        case .proportionAnchorUnknown: (.warn, "a place takes its proportions from a shot that is not in the plan.")
        case .proportionAnchorMismatch: (.warn, "meant to set the proportions of a place that is not visible here.")
        case .multiViewLocation: (.info, "the same place is seen from several sides.")
        case .missingBibleAnchorForT2V: (.warn, "no picture shows the model the people, places or props.")
        case .requiredReferenceMissing: (.warn, "a visible person has no reference picture.")
        case .undefinedGroup: (.warn, "the action names a crowd that the Bible does not define.")
        case .blockingAnchorMissing: (.error, "the plan does not say where people stand in the set.")
        case .noBlockingAtT0: (.warn, "the plan does not say what people do at the first moment.")
        case .continuityLocksMissing: (.warn, "nothing says what must stay the same.")
        case .productionRouteMissing: (.error, "no model is chosen.")
        case .sceneVideoModelsMixed: (.warn, "the shots of one scene use different video models.")
        case .ratioNotSupported: (.error, "the video would not have the picture format of the Brief.")
        case .shotUnderModelMinimum: (.info, "shorter than the chosen model can make; the rest is cut off.")
        case .longTakeRiskUndeclared: (.error, "longer than the chosen model can make.")
        case .tooManyVisibleCharacters: (.error, "more people than the chosen model can show.")
        case .tooManyCharacters: (.warn, "more people than the chosen model can keep apart.")
        case .referenceCapacityExceeded: (.warn, "more references than the chosen model takes.")
        case .expandingCameraNeedsEndFrame: (.warn, "the camera shows new space, but there is no end frame for it.")
        case .expandingCameraNoEndKeyframeSupport: (.info, "the camera shows new space, but the chosen model takes no end frame.")
        case .blockingRiskMultiCharacter: (.warn, "the model may refuse a picture with several characters.")
        case .stillOnlyLiveActionWithCharacters: (.error, "a moving still does not work for people in live action.")
        case .rescueCutMissing: (.error, "risky, and there is no alternative cut.")
        case .subtleActingSharedTake: (.warn, "a quiet acting moment shares its take with other action.")
        case .emptySpaceOccupancy: (.warn, "the model may put people into the empty space.")
        case .inFrameTextPromptException: (.info, "check the text in the picture frame by frame.")
        case .inFrameTextImageRepair: (.info, "misspelled text in the picture can be repaired with a picture of the text.")
        case .inFrameTextQuotedChannel: (.info, "short text in quotation marks can work here; check it frame by frame.")
        case .inFrameTextPost: (.info, "add exact text after generation; the chosen model does not render it reliably.")
        case .lightingFragmentLint: (.warn, "the lighting text of the Bible needs a clear light direction.")
        case .narrativeBeatMissing: (.error, "no story step is set.")
        case .narrativeActionMissing: (.warn, "this part has no visible action.")
        case .narrativeContextMissing: (.warn, "the action starts without an introduction.")
        case .narrativeConsequenceMissing: (.warn, "no reaction follows the action.")
        case .frameRatioMismatch: (.error, "the frame does not have the picture format of the Brief.")
        case .briefAspectUnresolved: (.error, "the Brief has no clear picture format.")
        case .frameTooSmall: (.warn, "the frame is small for the chosen model; faces can change.")
        }
    }

    /// One line for a rule and the shots it concerns, for example "Shots 4 and 5: the cut will jump …".
    public func line(shotNumbers: [Int]) -> String {
        let numbers = Set(shotNumbers).sorted()
        guard let last = numbers.last else { return sentence.prefix(1).uppercased() + sentence.dropFirst() }
        guard numbers.count > 1 else { return "Shot \(last): " + sentence }
        return "Shots " + numbers.dropLast().map(String.init).joined(separator: ", ") + " and \(last): " + sentence
    }
}

extension Finding {
    /// `relatedShotIds` are the further shots the rule concerns, such as the predecessor of a jump cut.
    init(_ code: SanityFindingCodeV1, shotId: String? = nil, relatedShotIds: [String] = [], message: String) {
        self.init(level: code.level, code: code.rawValue, shotId: shotId, relatedShotIds: relatedShotIds, message: message)
    }
}
