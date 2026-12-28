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

    static var script: [String: Any] { object([
        "project_dir": text, "origin": origins, "summary": text,
        "scenes": array(object([
            "id": text, "title": text, "adaptation": text,
            "events": array(object([
                "id": text, "action": text, "dialogue": text,
                "treatmentBeatIDs": array(text, minimum: 1),
                "sourceAnchors": array(object([
                    "sourceID": text, "startByte": integer, "endByte": positiveInteger,
                    "excerptSHA256": ["type": "string", "pattern": "^[a-f0-9]{64}$"],
                ], required: ["sourceID", "startByte", "endByte", "excerptSHA256"])),
            ], required: ["id", "action", "treatmentBeatIDs", "sourceAnchors"]), minimum: 1),
        ], required: ["id", "title", "adaptation", "events"]), minimum: 1),
    ], required: ["origin", "summary", "scenes"]) }

    static var storyboard: [String: Any] { object([
        "project_dir": text, "origin": origins,
        "proposal": object([
            "summary": text,
            "steps": array(object([
                "id": text, "sceneID": text, "eventIDs": array(text, minimum: 1),
                "function": enumeration(StepFunction.allCases.map(\.rawValue)), "action": text,
            ], required: ["id", "sceneID", "eventIDs", "function", "action"]), minimum: 1),
            "bindings": array(object([
                "stepID": text, "beatIDs": array(text), "reason": text,
            ], required: ["stepID", "beatIDs", "reason"]), minimum: 1),
            "timebase": timebase, "mode": enumeration(["beat", "section", "multicam", "generic"]),
            "rangeStartTicks": integer, "rangeDurationTicks": positiveInteger,
            "audio": object(["source": reference, "offsetTicks": signedInteger, "durationTicks": positiveInteger],
                required: ["source", "offsetTicks", "durationTicks"]),
            "shots": array(object([
                "id": text, "primaryStepID": text, "additionalStepIDs": array(text),
                "startTicks": integer, "durationTicks": positiveInteger, "cameraID": text, "framing": framing,
                "moments": array(object([
                    "id": text, "offsetTicks": integer, "intent": text,
                    "asset": object(["image": reference, "proof": reference], required: ["image", "proof"]),
                ], required: ["id", "offsetTicks", "intent"])),
            ], required: ["primaryStepID", "additionalStepIDs", "startTicks", "durationTicks", "framing", "moments"]), minimum: 1),
            "continuity": continuity(target: "moment", shot: false),
            "unusedEvents": array(object(["eventID": text, "reason": text], required: ["eventID", "reason"])),
            "scriptNames": scriptNames,
        ], required: ["summary", "steps", "bindings", "timebase", "mode", "rangeStartTicks", "rangeDurationTicks", "shots"]),
    ], required: ["origin", "proposal"]) }

    static var shotPlanning: [String: Any] { object([
        "project_dir": text, "origin": origins,
        "shots": array(object([
            "shotID": text, "narrativeBeat": enumeration(NarrativeBeat.allCases.map(\.rawValue)), "sourceMode": enumeration(SourceMode.allCases.map(\.rawValue)),
            "source": reference, "sourceObligationID": text,
                "sourceInputRange": object(["source": reference, "timebase": timebase,
                    "startTicks": integer, "durationTicks": positiveInteger],
                    required: ["source", "timebase", "startTicks", "durationTicks"]),
            "camera": object([
                "framing": framing, "movement": enumeration(CameraMovement.allCases.map(\.rawValue)),
                "movementDetail": movementDetail, "blocking": array(text), "sceneReference": reference,
                "spatialState": reference, "spatialCameraID": text, "spatialDerivation": reference, "blockingReference": reference,
            ], required: ["framing", "movement", "blocking"]),
            "obligations": array(object([
                "id": text, "kind": enumeration(["characterIdentity", "locationAppearance", "prop", "look", "geometry", "sourceFootage", "stateVariant"]),
                "subject": text, "requirement": text, "required": boolean, "allowedSkipReason": text,
            ], required: ["id", "kind", "subject", "requirement", "required"])),
            "chainKind": enumeration(["none", "frameContinuation", "nativeExtension"]), "predecessorShotID": text,
        ], required: ["shotID", "sourceMode", "camera", "obligations", "chainKind"]), minimum: 1),
        "continuity": continuity(target: "planned shot", shot: true),
        "scriptNames": scriptNames, "objectContents": objectContents,
    ], required: ["origin", "shots"]) }

    private static var movementDetail: [String: Any] {
        var detail = text
        detail["description"] = "How the shot's one camera movement runs; never add a second camera movement."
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
            "description": "What is written or pictured on it, or \"\(StoryEvidenceV2.Content.blank)\". With userQuote, the user's own words from that quote."]
        let quote: [String: Any] = ["type": "string", "minLength": 1,
            "description": "The user's own words about it, copied word for word from the imported story, the lyrics, the Brief or a message of the user. Omit when there are none."]
        var rows = array(object(["entityID": text, "shows": shows, "userQuote": quote], required: ["entityID", "shows"]))
        rows["description"] = "One entry per object with writing or a picture on it (letter, poster, painting, photo, sign), by its base entityID. It holds for every state, "
            + "shot and image of the object; the host adds it to its obligations, so do not repeat it there. Entries given before stay, and an answer the user "
            + "gave in the app changes only with what they write later. When the user's imported story names the object and leaves its content open, the host "
            + "shows your entry to the user as an idea and asks once."
        return rows
    }

    private static func enumeration(_ values: [String]) -> [String: Any] { ["type": "string", "enum": values] }
    private static func array(_ items: [String: Any], minimum: Int = 0) -> [String: Any] {
        ["type": "array", "items": items, "minItems": minimum]
    }
    private static func object(_ properties: [String: [String: Any]], required: [String]) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }
}
