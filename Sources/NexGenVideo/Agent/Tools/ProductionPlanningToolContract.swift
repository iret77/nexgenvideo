import Foundation
import NexGenEngine

extension PipelineArtifactWriteContract {
    static var scriptV1Schema: [String: Any] { ProductionPlanningToolContract.script }
    static var storyboardBundleSchema: [String: Any] { ProductionPlanningToolContract.storyboard }
    static var shotPlanningDraftSchema: [String: Any] { ProductionPlanningToolContract.shotPlanning }
}

enum ProductionPlanningToolContract {
    private static var text: [String: Any] { ["type": "string", "minLength": 1] }
    private static var integer: [String: Any] { ["type": "integer", "minimum": 0, "maximum": Int(Int64.max)] }
    private static var positiveInteger: [String: Any] { ["type": "integer", "minimum": 1, "maximum": Int(Int64.max)] }
    private static var signedInteger: [String: Any] { ["type": "integer", "minimum": Int(Int64.min), "maximum": Int(Int64.max)] }
    private static var boolean: [String: Any] { ["type": "boolean"] }
    private static var origins: [String: Any] { enumeration(["agentProposal", "agentRevision"]) }
    private static var reference: [String: Any] { object([
        "id": text, "role": text, "path": text, "sha256": ["type": "string", "pattern": "^[a-f0-9]{64}$"],
    ], required: ["id", "role", "path", "sha256"]) }
    private static var timebase: [String: Any] { object([
        "ticksPerSecond": ["type": "integer", "minimum": 1, "maximum": ToolIntegerArgument.maximumFrame],
        "fpsNumerator": positiveInteger, "fpsDenominator": positiveInteger,
    ], required: ["ticksPerSecond", "fpsNumerator", "fpsDenominator"]) }
    private static func continuity(target: String, shot: Bool) -> [String: Any] {
        let appearance = object([
            "kind": enumeration(ContinuityRowV1.Kind.allCases.map(\.rawValue)), "entityID": text, "stateID": text,
            "holderEntityID": text, "holding": enumeration(ContinuityRowV1.Holding.allCases.map(\.rawValue)),
        ], required: ["kind", "entityID"])
        var change: [String: [String: Any]] = ["entityID": text, "causeBeatID": text, "reason": text]
        if shot { change["at"] = enumeration(ContinuityRowV1.Boundary.allCases.map(\.rawValue)) }
        var properties: [String: [String: Any]] = [
            "targetID": text, "shows": array(appearance), "changes": array(object(change, required: ["entityID", "causeBeatID", "reason"])),
        ]
        if shot { properties["ends"] = array(appearance) }
        var rows = array(object(properties, required: ["targetID", "shows"]))
        rows["description"] = "One continuity row per \(target), targetID = its ID. shows lists every character, ensemble, location and prop visible"
            + (shot ? " at the start of the shot, ends only what differs at its end" : "")
            + "; an empty list states that none is visible. entityID is the base Bible entity; stateID is the exact Bible entity that shows its outfit or prop state "
            + "(the base entity itself for the initial state of a prop with states). holderEntityID with holding names who holds or wears a prop or where it lies. "
            + "Every difference of state or holder to the last earlier appearance needs a changes entry whose causeBeatID is a Treatment beat visible since then. "
            + (shot ? "at start (default) explains the step into the shot, at end the step from shows to ends inside it; each needs its own entry. " : "")
            + "The host refuses generation of an unexplained change, an unnamed state or a state without its approved sheet."
        return rows
    }
    private static var framing: [String: Any] { object([
        "scale": text, "composition": text, "cameraView": text,
    ], required: ["scale", "composition", "cameraView"]) }

    /// The rules the engine's planning validators enforce, stated where the agent fills in the field.
    enum Rule {
        static let identifier = "Only A-Z, a-z, 0-9, '-', '.' and '_'."
        static let sceneID = "Unique within the Script. " + identifier
        static let eventID = "Unique within the whole Script, not only its scene. " + identifier
        static let scriptBeats = "Beats of the approved Treatment. Together the events cover every Treatment beat."
        static let anchors = "Exact quotes of the imported story, or empty. sourceID is a bound source; startByte (from 0) to endByte (exclusive) is a UTF-8 byte range inside it that cuts through no character; excerptSHA256 is the SHA-256 of exactly these bytes."
        static let stepID = "Unique within the Storyboard. " + identifier
        static let stepEvents = "Events of this step's own scene in the approved Script."
        static let bindings = "Exactly one per step. beatIDs name only beats of the events of that step; a step with function story binds at least one. Together the bindings cover every beat of the Script."
        static let timebase = "One frame is a whole number of ticks: ticksPerSecond × fpsDenominator is divisible by fpsNumerator."
        static let range = "In ticks. Copy timebase, rangeStartTicks and rangeDurationTicks from the selected playback range when the workflow has one; multicam starts at 0 and spans the full song."
        static let audio = "Omit when the workflow has a selected playback range; the host binds the song. Otherwise durationTicks is greater than 0; multicam needs offsetTicks 0 and the full rangeDurationTicks."
        static let shots = "At least one, ordered by startTicks. Together the shots show every step."
        static let shotSteps = "Further steps of this shot, each once and without primaryStepID."
        static let startTicks = "Ticks on the timeline, not before rangeStartTicks and not before the previous shot; 0 in multicam."
        static let durationTicks = "Greater than 0. startTicks + durationTicks does not pass rangeStartTicks + rangeDurationTicks; in multicam it ends exactly there."
        static let cameraID = "Only in mode multicam, and required there: each camera has exactly one shot. " + identifier
        static let moments = "The planned sketches in time order; the approval needs at least one per shot. offsetTicks counts from the start of this shot, not from the timeline: the first moment has offsetTicks 0, each further one a greater value, and every one is less than the durationTicks of the shot."
        static let momentID = "Unique within the whole Storyboard, not only its shot. " + identifier
        static let offsetTicks = "Ticks from the start of the shot. The first moment is 0; then strictly increasing and less than durationTicks."
        static let plannedShots = "Every Storyboard shot exactly once, in Storyboard order."
        static let framing = "Exactly the scale, composition and cameraView of this shot in the approved Storyboard."
        static let movementDetail = "Required when movement is other."
        static let sourceMode = "generated has no source, sourceObligationID, sourceInputRange or required sourceFootage obligation. Every other mode has either source or sourceObligationID, which names a required sourceFootage obligation of the same shot, and no chain."
        static let spatial = "spatialState and spatialCameraID belong together and need sceneReference; spatialDerivation and blockingReference need all three. Copy confirmed selections unchanged."
        static let obligations = "IDs are unique within the shot. A required obligation has no allowedSkipReason; an optional one needs it."
        static let chain = "none: omit predecessorShotID. Otherwise predecessorShotID names another shot of this plan, both are generated, and the chain has a first shot."
    }

    private static func described(_ schema: [String: Any], _ description: String) -> [String: Any] {
        schema.merging(["description": description]) { $1 }
    }

    static var script: [String: Any] { object([
        "project_dir": text, "origin": origins, "summary": text,
        "scenes": array(object([
            "id": described(text, Rule.sceneID), "title": text, "adaptation": text,
            "events": array(object([
                "id": described(text, Rule.eventID), "action": text, "dialogue": text,
                "treatmentBeatIDs": described(array(text, minimum: 1), Rule.scriptBeats),
                "sourceAnchors": described(array(object([
                    "sourceID": text, "startByte": integer, "endByte": positiveInteger,
                    "excerptSHA256": ["type": "string", "pattern": "^[a-f0-9]{64}$"],
                ], required: ["sourceID", "startByte", "endByte", "excerptSHA256"])), Rule.anchors),
            ], required: ["id", "action", "treatmentBeatIDs", "sourceAnchors"]), minimum: 1),
        ], required: ["id", "title", "adaptation", "events"]), minimum: 1),
    ], required: ["origin", "summary", "scenes"]) }

    static var storyboard: [String: Any] { object([
        "project_dir": text, "origin": origins,
        "proposal": object([
            "summary": text,
            "steps": array(object([
                "id": described(text, Rule.stepID), "sceneID": text, "eventIDs": described(array(text, minimum: 1), Rule.stepEvents),
                "function": enumeration(StepFunction.allCases.map(\.rawValue)), "action": text,
            ], required: ["id", "sceneID", "eventIDs", "function", "action"]), minimum: 1),
            "bindings": described(array(object([
                "stepID": text, "beatIDs": array(text), "reason": text,
            ], required: ["stepID", "beatIDs", "reason"]), minimum: 1), Rule.bindings),
            "timebase": described(timebase, Rule.timebase), "mode": enumeration(["beat", "section", "multicam", "generic"]),
            "rangeStartTicks": described(integer, Rule.range), "rangeDurationTicks": positiveInteger,
            "audio": described(object(["source": reference, "offsetTicks": signedInteger, "durationTicks": positiveInteger],
                required: ["source", "offsetTicks", "durationTicks"]), Rule.audio),
            "shots": described(array(storyboardShot, minimum: 1), Rule.shots),
            "continuity": continuity(target: "moment", shot: false),
            "unusedEvents": array(object(["eventID": text, "reason": text], required: ["eventID", "reason"])),
            "scriptNames": scriptNames,
        ], required: ["summary", "steps", "bindings", "timebase", "mode", "rangeStartTicks", "rangeDurationTicks", "shots"]),
        "correction": described(object([
            "rejectionID": text,
            "shots": array(object(["position": positiveInteger, "shot": storyboardShot], required: ["position", "shot"]), minimum: 1),
        ], required: ["rejectionID", "shots"]), "Instead of proposal, only after a rejection that named a rejectionID: the corrected shots, each complete, by their number in the rejected proposal. The host checks the whole Storyboard again."),
    ], required: ["origin"]) }

    private static var storyboardShot: [String: Any] { object([
        "id": text, "primaryStepID": text, "additionalStepIDs": described(array(text), Rule.shotSteps),
        "startTicks": described(integer, Rule.startTicks), "durationTicks": described(positiveInteger, Rule.durationTicks),
        "cameraID": described(text, Rule.cameraID), "framing": framing,
        "moments": described(array(object([
            "id": described(text, Rule.momentID), "offsetTicks": described(integer, Rule.offsetTicks), "intent": text,
            "asset": object(["image": reference, "proof": reference], required: ["image", "proof"]),
        ], required: ["id", "offsetTicks", "intent"])), Rule.moments),
    ], required: ["primaryStepID", "additionalStepIDs", "startTicks", "durationTicks", "framing", "moments"]) }

    static var shotPlanning: [String: Any] { object([
        "project_dir": text, "origin": origins,
        "shots": described(array(object([
            "shotID": text, "narrativeBeat": enumeration(NarrativeBeat.allCases.map(\.rawValue)),
            "sourceMode": described(enumeration(SourceMode.allCases.map(\.rawValue)), Rule.sourceMode),
            "source": reference, "sourceObligationID": text,
                "sourceInputRange": object(["source": reference, "timebase": timebase,
                    "startTicks": integer, "durationTicks": positiveInteger],
                    required: ["source", "timebase", "startTicks", "durationTicks"]),
            "camera": described(object([
                "framing": described(framing, Rule.framing), "movement": enumeration(CameraMovement.allCases.map(\.rawValue)),
                "movementDetail": movementDetail, "blocking": array(text), "sceneReference": reference,
                "spatialState": reference, "spatialCameraID": text, "spatialDerivation": reference, "blockingReference": reference,
            ], required: ["framing", "movement", "blocking"]), Rule.spatial),
            "obligations": described(array(object([
                "id": described(text, Rule.identifier), "kind": enumeration(["characterIdentity", "locationAppearance", "prop", "look", "geometry", "sourceFootage", "stateVariant"]),
                "subject": text, "requirement": text, "required": boolean, "allowedSkipReason": text,
            ], required: ["id", "kind", "subject", "requirement", "required"])), Rule.obligations),
            "chainKind": described(enumeration(["none", "frameContinuation", "nativeExtension"]), Rule.chain), "predecessorShotID": text,
        ], required: ["shotID", "sourceMode", "camera", "obligations", "chainKind"]), minimum: 1), Rule.plannedShots),
        "continuity": continuity(target: "planned shot", shot: true),
        "scriptNames": scriptNames, "objectContents": objectContents,
    ], required: ["origin", "shots"]) }

    private static var movementDetail: [String: Any] {
        var detail = text
        detail["description"] = "How the shot's one camera movement runs; never add a second camera movement. " + Rule.movementDetail
        return detail
    }

    private static var scriptNames: [String: Any] {
        var rows = array(object(["entityID": text, "passage": text, "word": text], required: ["entityID", "passage", "word"]))
        rows["description"] = "One entry per element the Script calls by another word or in another language. entityID is its base entity, passage is copied word for "
            + "word from the Script, word is the word in that passage that names the element. Entries given before stay. An element the Script only implies has no "
            + "such word and is not planned."
        return rows
    }

    private static var objectContents: [String: Any] {
        let shows: [String: Any] = ["type": "string", "minLength": 1, "maxLength": StoryContentClaim.maximumLength,
            "description": "What is written or pictured on it, or \"\(StoryEvidenceV2.Content.blank)\"; lettering has its own field. With userQuote, the user's own words from that quote."]
        let quote: [String: Any] = ["type": "string", "minLength": 1,
            "description": "The user's own words about it, copied word for word from the imported story, the lyrics, the Brief or a message of the user. Omit when there are none."]
        var rows = array(object(["entityID": text, "shows": shows, "lettering": lettering, "blankBecause": blankBecause, "blankReason": blankReason,
            "userQuote": quote], required: ["entityID"]))
        rows["description"] = "One entry per location, and one per object with writing or a picture on it (letter, poster, painting, photo, sign, newspaper), by its base "
            + "entityID. Every location gives lettering or blankBecause; so does every sign, newspaper, headline, label or signpost. It holds for every state, "
            + "shot and image; the host adds it to the obligations, so do not repeat it there. Entries given before stay, and an answer the user "
            + "gave in the app changes only with what they write later. When the user's imported story names the object and leaves its content open, the host "
            + "shows your entry to the user as an idea and asks once."
        return rows
    }

    /// The readable words of a thing or place, also a field of compile_prompt.
    static var lettering: [String: Any] {
        let quote: [String: Any] = ["type": "string", "minLength": 1,
            "description": "The user's own words that contain this text, word for word. Always give it when the user named the text; it then decides."]
        let item = object(["text": ["type": "string", "minLength": 1, "maxLength": StoryContentClaim.maximumTextLength,
                "description": "The exact text as it stands there, without quotation marks: SHERIFF."],
            "place": ["type": "string", "minLength": 1, "maxLength": StoryContentClaim.maximumTextLength,
                "description": "Where it stands: the sign above the porch."],
            "userQuote": quote], required: ["text", "place"])
        return ["type": "array", "items": item, "minItems": 1, "maxItems": StoryContentClaim.maximumTexts,
            "description": "The readable text that belongs to it: the signs a place is known by (SALOON, SHERIFF, BANK, a station or street name), the name and headline "
                + "of a newspaper, the place names on a signpost. The ordinary sign of a named place is no invented story element. The text follows the language and era "
                + "of the setting. As little as needed: small print stays indistinct, and other text in the background is left out."]
    }

    static var blankBecause: [String: Any] {
        var value = enumeration(StoryEvidenceV2.Content.BlankReason.allCases.map(\.rawValue))
        value["description"] = "Why a location, sign, newspaper or label has no readable text, instead of lettering. saidSo: the Script or the user says its signs are blank. "
            + "notVisible: the signs of this location are never in the picture. nothingToRead: nothing readable belongs there, such as a desert or a living room; "
            + "not for a place or thing people recognize by its words."
        return value
    }

    static var blankReason: [String: Any] {
        ["type": "string", "minLength": 10, "maxLength": StoryContentClaim.maximumLength,
            "description": "With blankBecause: why, in one sentence. For saidSo the Script passage that says so, word for word; omit it when userQuote says so."]
    }

    private static func enumeration(_ values: [String]) -> [String: Any] { ["type": "string", "enum": values] }
    private static func array(_ items: [String: Any], minimum: Int = 0) -> [String: Any] {
        ["type": "array", "items": items, "minItems": minimum]
    }
    private static func object(_ properties: [String: [String: Any]], required: [String]) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }
}
