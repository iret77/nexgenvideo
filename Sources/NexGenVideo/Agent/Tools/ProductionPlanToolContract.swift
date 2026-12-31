import Foundation
import NexGenEngine

enum ProductionPlanToolContract {
    private static var text: [String: Any] { ["type": "string", "minLength": 1] }
    private static var integer: [String: Any] { ["type": "integer", "minimum": 0, "maximum": Int(Int64.max)] }
    private static var positiveInteger: [String: Any] { ["type": "integer", "minimum": 1, "maximum": Int(Int64.max)] }
    private static var number: [String: Any] { ["type": "number", "minimum": 0] }
    private static var boolean: [String: Any] { ["type": "boolean"] }
    private static var strings: [String: Any] { array(text) }
    private static var hash: [String: Any] { ["type": "string", "pattern": "^[a-f0-9]{64}$"] }
    private static var reference: [String: Any] { object(["id": text, "role": text, "path": text, "sha256": hash], required: ["id", "role", "path", "sha256"]) }
    private static var timebase: [String: Any] { object(["ticksPerSecond": ["type": "integer", "minimum": 1, "maximum": ToolIntegerArgument.maximumFrame], "fpsNumerator": positiveInteger, "fpsDenominator": positiveInteger], required: ["ticksPerSecond", "fpsNumerator", "fpsDenominator"]) }

    static var prepareAssets: [String: Any] { object([
        "project_dir": text,
        "assets": array(object([
            "path": text, "modality": enumeration(AssetPhysicalModalityV1.allCases.map(\.rawValue)),
            "entity_id": text, "canon_ids": strings, "state_id": text, "view_id": text,
            "allowed_use_ids": strings, "duration_seconds": number,
        ], required: ["path", "modality", "allowed_use_ids"])),
    ], required: ["assets"]) }

    static var write: [String: Any] { object([
        "project_dir": text, "origin": enumeration(["agentProposal", "agentRevision"]),
        "proposal": object([
            "expectedDraftFingerprint": hash, "expectedAssetGraphFingerprint": hash,
            "musicvideoPlan": PipelineArtifactWriteContract.musicvideoProductionPlan,
            "sceneContinuity": sceneContinuity,
            "shots": array(object([
                "execution": execution,
                "nativeDurationTicks": described(positiveInteger, "Length to order for this shot's video. Omit it and generation_requirement.duration and the host sets both with the extra footage the Brief asks for."),
                "sourceInTicks": described(integer, "Where the visible part starts in the source or ordered video. 0 when nativeDurationTicks is omitted for a generated video."),
                "sourceInputRange": object(["shotID": text, "source": reference, "timebase": timebase,
                    "startTicks": integer, "durationTicks": positiveInteger], required: ["shotID", "source", "timebase", "startTicks", "durationTicks"]),
                "coreInputs": coreInputs, "referenceDemands": array(demand), "selectedModelID": text,
                "endFrameBoundary": object([
                    "characterCount": integer, "characterPositions": ["type": "string"], "gaze": ["type": "string"],
                    "visibleZones": strings, "framing": text, "cameraAngle": text, "cameraHeight": text,
                ], required: ["characterCount", "characterPositions", "gaze", "visibleZones"]),
                "selectedOffering": object([
                    "provider_id": text, "offering_id": text, "endpoint_id": text, "catalog_model_id": text,
                    "modality": enumeration(CapabilityModalityV1.allCases.map(\.rawValue)),
                ], required: ["provider_id", "offering_id", "endpoint_id", "catalog_model_id", "modality"]),
            ], required: ["execution", "sourceInTicks", "referenceDemands"]), minimum: 1),
        ], required: ["expectedDraftFingerprint", "expectedAssetGraphFingerprint", "shots"]),
    ], required: ["origin", "proposal"]) }

    static var sceneContinuity: [String: Any] {
        let extras = object(["count": positiveInteger, "place": text, "activity": text], required: ["count", "place", "activity"])
        let fixedSide = object([
            "subject_id": described(text, "Bible ID of the subject."),
            "detail": described(text, "The detail alone, for example the shoulder strap."),
            "side": described(enumeration(SceneFixedSideV1.BodySide.allCases.map(\.rawValue)), "The subject's own left or right, never a side of the frame."),
        ], required: ["subject_id", "detail", "side"])
        let line = object([
            "shot_id": text, "framing_size": enumeration(SceneFramingSizeV1.allCases.map(\.rawValue)),
            "camera_position": described(text, "Where the camera stands on the ground plan and what it looks toward."),
            "background": described(text, "What is behind the subject in this view."),
            "extras": described(array(extras), "Visible background people; empty when there are none."),
            "fixed_sides": array(fixedSide),
        ], required: ["shot_id", "framing_size", "camera_position", "background", "extras", "fixed_sides"])
        let scene = object([
            "scene_id": text,
            "ground_plan": described(text, "The place in words: landmarks, props, light sources, access, camera axis and routes."),
            "time_and_light": described(text, "Time of day, weather, key light and its direction."),
            "shots": described(array(line, minimum: 1), "One line per shot of the scene, in shot order."),
        ], required: ["scene_id", "ground_plan", "time_and_light", "shots"])
        let boundary = object([
            "outgoing_shot_id": text, "incoming_shot_id": text,
            "kind": described(enumeration(SceneBoundaryV1.Kind.allCases.map(\.rawValue)), "continuation only where Shot Planning chains the shots."),
            "changes_camera_angle": described(boolean, "True when the camera moves about 30° or more around the subject, or to another place."),
            "handover": described(text, "What carries over and which phase of the action resumes."),
            "directed_exception": described(text, "Only for a jump cut the director ordered at exactly this cut: the director's words. The Shot List shows it as a jump cut and its approval grants it. Omit it otherwise."),
        ], required: ["outgoing_shot_id", "incoming_shot_id", "kind", "changes_camera_angle", "handover"])
        return described(object(["scenes": array(scene), "boundaries": array(boundary)], required: ["scenes", "boundaries"]),
            "Production knowledge 3.8.2 only: one continuity plan per scene with generated or AI-enhanced shots, and one boundary for every pair of neighbouring shots.")
    }

    private static var state: [String: Any] { object([
        "summary": text, "entity_state_ids": strings, "spatial_state": text,
    ], required: ["summary", "entity_state_ids"]) }

    private static var execution: [String: Any] { object([
        "id": text, "source_mode": enumeration(ExecutionSourceModeV1.allCases.map(\.rawValue)), "source_asset_id": text,
        "start_state": state, "end_state": state, "primary_action": text,
        "camera": object(["movement_id": text, "movement_detail": text, "framing_id": text,
            "placement": text, "endpoint": text], required: ["movement_id"]),
        "blocking": array(object(["entity_id": text, "anchor_asset_id": text, "relation": text, "performance": text],
            required: ["entity_id", "relation"])),
        "timed_action_beats": array(object(["time_seconds": described(number, "Seconds from the start of the visible shot."), "action": text], required: ["time_seconds", "action"])),
        "continuity_locks": strings, "transition_intent": text,
        "renderability": enumeration(["green", "yellow", "red"]), "risks": strings, "rescue": text,
        "acceptance": array(object(["id": text, "requirement": text, "severity": text], required: ["id", "requirement", "severity"]), minimum: 1),
        "generation_requirement": requirement,
    ], required: ["id", "source_mode", "start_state", "end_state", "primary_action", "camera", "blocking", "timed_action_beats", "continuity_locks", "renderability", "risks", "acceptance"]) }

    private static var requirement: [String: Any] { object([
        "modality_id": enumeration([CapabilityModalityV1.image.rawValue, CapabilityModalityV1.video.rawValue]), "mode_ids": array(text, minimum: 1),
        "visible_entity_count": integer, "identity_lock_asset_ids": strings, "reference_demand_ids": strings,
        "requires_first_frame": boolean, "requires_last_frame": boolean, "source_video_asset_id": text,
        "duration": object(["preferred_seconds": number, "minimum_seconds": number, "maximum_seconds": number,
            "allows_automatic": boolean], required: ["allows_automatic"]),
        "resolution": described(text, "Omit it for a video: the host orders the resolution of the Brief and refuses another one."), "aspect_ratio": described(text, "Omit it: the host orders the picture format of the Brief and refuses another one."), "requires_output_audio": boolean,
        "production_profile_requirement_ids": strings, "quality_target": text, "maximum_latency_seconds": number,
    ], required: ["modality_id", "mode_ids", "visible_entity_count", "identity_lock_asset_ids", "reference_demand_ids", "requires_first_frame", "requires_last_frame", "requires_output_audio", "production_profile_requirement_ids"]) }

    private static var coreInputs: [String: Any] { object([
        "first_frame_mode_id": text, "last_frame_mode_id": text, "predecessor_last_frame_mode_id": text,
        "source_video_mode_id": text, "audio_timing_mode_id": text,
    ], required: []) }

    private static var demand: [String: Any] { object([
        "id": text, "asset_id": text, "modality": enumeration(AssetPhysicalModalityV1.allCases.map(\.rawValue)),
        "semantic_job_id": PipelineExecutionIdentifierContract.roleSchema, "is_required": boolean, "priority": integer,
        "preservation_scope_ids": strings, "exclusion_demand_ids": strings, "input_slot_id": text, "mode_id": text,
        "duration_seconds": number,
    ], required: ["id", "asset_id", "modality", "semantic_job_id", "is_required", "priority", "preservation_scope_ids", "exclusion_demand_ids", "input_slot_id", "mode_id"]) }

    private static func described(_ schema: [String: Any], _ text: String) -> [String: Any] { schema.merging(["description": text]) { $1 } }
    private static func enumeration(_ values: [String]) -> [String: Any] { ["type": "string", "enum": values] }
    private static func array(_ items: [String: Any], minimum: Int = 0) -> [String: Any] { ["type": "array", "items": items, "minItems": minimum] }
    private static func object(_ properties: [String: [String: Any]], required: [String]) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }
}
