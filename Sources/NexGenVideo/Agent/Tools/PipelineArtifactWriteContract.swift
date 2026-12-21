import Foundation
import NexGenEngine

enum PipelineArtifactWriteContract {
    static let measuredAnalysisSchemaVersion = "analysis/v3"

    static var analysisInterpretationSchema: [String: Any] { object(
        [
            "project_dir": projectDir,
            "tempo_multiplier": number,
            "section_labels": array(object(
                [
                    "index": integer,
                    "label": string,
                    "confidence": confidence,
                    "note": string,
                ],
                required: ["index", "label", "confidence"]
            ), minimum: 1),
            "anomalies": array(object(
                [
                    "kind": string,
                    "time": number,
                    "detail": string,
                ],
                required: ["kind", "detail"]
            )),
            "overall_character": string,
        ],
        required: [
            "tempo_multiplier",
            "section_labels",
            "anomalies",
            "overall_character",
        ]
    ) }

    static var productionDesignSchema: [String: Any] { object(
        [
            "project_dir": projectDir,
            "visual_medium": enumeration(VisualMedium.allCases.map(\.rawValue)),
            "visual_medium_notes": string,
            "refs": array(object(
                [
                    "path": string,
                    "note": string,
                ],
                required: ["path"]
            )),
            "color_script": keyValueArray(key: "section", value: "description"),
            "lighting_anchor": string,
            "style_selection": object([
                "directorID": string,
                "signatureID": string,
                "signatureDimensions": array(enumeration(ProductionStyleDimensionV1.allCases.map(\.rawValue))),
                "overrides": array(object([
                    "dimension": enumeration(ProductionStyleDimensionV1.allCases.map(\.rawValue)),
                    "value": string,
                    "reason": string,
                    "sourceEntryID": string,
                    "verification": object([
                        "scope": enumeration(["frame", "shot", "sequence", "project"]),
                        "evidenceKind": enumeration(["image", "video", "audio", "audiovisual"]),
                        "criterion": nonEmptyString,
                    ], required: ["scope", "evidenceKind", "criterion"]),
                ], required: ["dimension", "value", "reason", "verification"])),
            ], required: ["directorID", "signatureDimensions", "overrides"]),
            "clear_style": ["type": "boolean"],
            "notes": string,
        ],
        required: ["visual_medium", "refs", "color_script"]
    ) }

    static var treatmentSchema: [String: Any] { object(
        [
            "project_dir": projectDir,
            "origin": enumeration(TreatmentOrigin.allCases.map(\.rawValue)),
            "summary_oneline": string,
            "title": string,
            "notes": string,
            "body_markdown": string,
            "causality_plan": ["oneOf": [causalitySchema, treatmentCausalityV2Schema]],
        ],
        required: ["origin", "summary_oneline", "body_markdown", "causality_plan"]
    ) }

    static var causalitySchema: [String: Any] { object([
        "mode": enumeration(["narrative", "hybrid", "performance", "abstract", "documentary", "other"]),
        "applicationReason": nonEmptyString,
        "beats": array(object([
            "id": nonEmptyString, "sceneID": nonEmptyString, "excerpt": nonEmptyString,
            "elementIDs": stringArray, "causalException": nonEmptyString,
        ], required: ["id", "sceneID", "excerpt", "elementIDs"]), minimum: 1),
        "chronology": stringArray,
        "edges": array(object([
            "cause": nonEmptyString, "consequence": nonEmptyString,
            "relation": enumeration(["therefore", "but"]), "reason": nonEmptyString,
        ], required: ["cause", "consequence", "relation", "reason"])),
        "elements": array(object([
            "id": nonEmptyString, "label": nonEmptyString, "introductionBeatID": nonEmptyString,
            "payoffBeatIDs": stringArray, "noPayoffReason": nonEmptyString,
        ], required: ["id", "label", "introductionBeatID", "payoffBeatIDs"])),
        "stateChanges": array(object([
            "elementID": nonEmptyString, "beatID": nonEmptyString, "causeBeatID": nonEmptyString,
            "before": nonEmptyString, "after": nonEmptyString, "excerpt": nonEmptyString,
        ], required: ["elementID", "beatID", "causeBeatID", "before", "after", "excerpt"])),
        "unresolvedDecisions": array(object([
            "id": nonEmptyString, "affectedBeatIDs": stringArray,
            "question": nonEmptyString, "alternatives": stringArray,
        ], required: ["id", "affectedBeatIDs", "question", "alternatives"])),
        "changeReview": object([
            "reviewer": nonEmptyString, "upstreamCause": nonEmptyString,
            "downstreamConsequence": nonEmptyString, "affectedBeatIDs": stringArray,
            "checks": array(object([
                "question": enumeration(StoryCausalityDraftV1.ReviewQuestion.allCases.map(\.rawValue)),
                "verdict": enumeration(["satisfied", "concern", "notApplicable"]),
                "explanation": nonEmptyString,
            ], required: ["question", "verdict", "explanation"])),
        ], required: ["reviewer", "upstreamCause", "downstreamConsequence", "affectedBeatIDs", "checks"]),
    ], required: ["mode", "applicationReason", "beats", "chronology", "edges", "elements", "stateChanges", "unresolvedDecisions", "changeReview"]) }

    static var treatmentCausalityV2Schema: [String: Any] {
        var schema = causalitySchema
        var properties = schema["properties"] as? [String: Any] ?? [:]
        properties.removeValue(forKey: "chronology")
        properties["temporalRelations"] = array(object([
            "firstBeatID": nonEmptyString, "secondBeatID": nonEmptyString,
            "kind": enumeration(["before", "parallel", "unknown"]), "reason": nonEmptyString,
        ], required: ["firstBeatID", "secondBeatID", "kind", "reason"]))
        // Skill 3.6.0 rule 16: projects pinned to 3.6.0 record who wrote each new or changed beat.
        // Omitted beats belong to the author of the change (agent_* origins: the agent).
        var beatAuthors = array(object([
            "beatID": nonEmptyString, "author": enumeration(["director", "agent"]), "directorQuote": nonEmptyString,
        ], required: ["beatID", "author"]))
        beatAuthors["description"] = "Projects on production knowledge 3.6.0: who wrote each new or changed beat. "
            + "Omitted beats belong to the author of the change. author director needs directorQuote, verbatim from the "
            + "director's imported story; beats the agent writes, including beats built on its own story variants, are agent beats. "
            + "The causal change lint blocks only the agent's own beats; the director's material gets one note."
        properties["beatAuthors"] = beatAuthors
        schema["properties"] = properties
        schema["required"] = ((schema["required"] as? [String]) ?? []).filter { $0 != "chronology" } + ["temporalRelations"]
        return schema
    }

    static var storyboardSchema: [String: Any] { object(
        [
            "project_dir": projectDir,
            "origin": enumeration([
                "agent_proposal",
                "agent_revision",
                "user_supplied",
                "user_revision",
            ]),
            "summary_oneline": string,
            "notes": string,
            "sections": array(storyboardSection),
            "planned_location_ids": plannedLocationIDs,
            "causality_bindings": array(object([
                "stepID": nonEmptyString, "beatIDs": stringArray, "reason": nonEmptyString,
            ], required: ["stepID", "beatIDs", "reason"])),
        ],
        required: ["origin", "summary_oneline", "planned_location_ids", "sections"]
    ) }

    private static var plannedLocationIDs: [String: Any] {
        var id = nonEmptyString
        id["pattern"] = "^[a-z0-9]+(_[a-z0-9]+)*$"
        var values = array(id, minimum: 1)
        values["uniqueItems"] = true
        return values
    }

    static var bibleSchema: [String: Any] { object(
        [
            "project_dir": projectDir,
            "look": lookGuide,
            "characters": array(character),
            "ensembles": array(ensemble),
            "props": array(prop),
            "locations": array(location),
            "identity_variants": array(object(
                [
                    "base_entity_id": nonEmptyString,
                    "variant_entity_id": nonEmptyString,
                    "changed_attributes": keyValueArray(
                        key: "attribute",
                        value: "value"
                    ),
                    "inherited_identity_paths": stringArray,
                ],
                required: [
                    "base_entity_id",
                    "variant_entity_id",
                    "changed_attributes",
                    "inherited_identity_paths",
                ]
            )),
            "entity_states": array(object(
                [
                    "state_id": nonEmptyString,
                    "entity_id": nonEmptyString,
                    "description": nonEmptyString,
                    "condition": nonEmptyString,
                    "holder_entity_id": nonEmptyString,
                ],
                required: ["state_id", "entity_id", "description", "condition"]
            )),
            "notes": string,
        ],
        required: ["look", "characters", "ensembles", "props", "locations"]
    ) }

    static var shotlistSchema: [String: Any] { object(
        [
            "project_dir": projectDir,
            "shots": array(shot, minimum: 1),
            "execution_shots": array(executionShot, minimum: 1),
            "spatial_plan": spatialProductionPlan,
            "musicvideo_plan": musicvideoProductionPlan,
            "notes": string,
        ],
        required: ["shots", "execution_shots"]
    ) }

    private static var string: [String: Any] { ["type": "string"] }
    private static var nonEmptyString: [String: Any] {
        ["type": "string", "minLength": 1, "pattern": #"\S"#]
    }
    private static var singleProductionDirective: [String: Any] {
        [
            "type": "string",
            "minLength": 1,
            "maxLength": ShotProductionPlan.singleDirectiveMaximumLength,
            "pattern": ShotProductionPlan.singleDirectiveSchemaPattern,
        ]
    }
    private static var setAnchorString: [String: Any] {
        [
            "type": "string",
            "minLength": 1,
            "pattern": #"^(?!\s*(?:(?:[Ss][Cc][Rr][Ee][Ee][Nn]|[Cc][Aa][Mm][Ee][Rr][Aa]|[Ff][Rr][Aa][Mm][Ee])[\s_-]*)?(?:[Ll][Ee][Ff][Tt]|[Rr][Ii][Gg][Hh][Tt]|[Cc][Ee][Nn][Tt](?:[Ee][Rr]|[Rr][Ee]))\s*$).*\S.*$"#,
        ]
    }
    private static var publicKeyString: [String: Any] {
        [
            "type": "string",
            "minLength": 1,
            "pattern": #"^(?!__ngv_internal\.).+"#,
        ]
    }
    private static var number: [String: Any] { ["type": "number"] }
    private static var integer: [String: Any] {
        [
            "type": "integer",
            "minimum": 0,
            "maximum": ToolIntegerArgument.maximumFrame,
        ]
    }
    private static var boolean: [String: Any] { ["type": "boolean"] }
    private static var confidence: [String: Any] {
        [
            "type": "number",
            "minimum": 0,
            "maximum": 1,
        ]
    }
    private static var projectDir: [String: Any] {
        [
            "type": "string",
            "description": "The project's pipeline data root. Omit to use the open project.",
        ]
    }

    private static var storyboardSection: [String: Any] { object(
        [
            "id": string,
            "label": string,
            "time_start": number,
            "time_end": number,
            "energy": enumeration(["low", "mid", "high", "drop"]),
            "function": enumeration(["aufbau", "refrain", "kontrast", "aufloesung"]),
            "pattern_override": string,
            "steps": array(storyboardStep, minimum: 4, maximum: 12),
        ],
        required: [
            "id",
            "label",
            "time_start",
            "time_end",
            "energy",
            "function",
            "steps",
        ]
    ) }

    private static var storyboardStep: [String: Any] {
        [
            "anyOf": SourceMode.allCases.map {
                storyboardStepVariant(sourceMode: $0)
            },
        ]
    }

    private static func storyboardStepVariant(
        sourceMode: SourceMode
    ) -> [String: Any] {
        var properties = storyboardStepProperties
        properties["source_mode"] = enumeration([sourceMode.rawValue])
        properties["character_blocking"] = array(storyboardBlocking(
            requiresSetAnchor: sourceMode == .generated
        ))
        return object(properties, required: storyboardStepRequired)
    }

    private static var storyboardStepProperties: [String: [String: Any]] {
        [
            "id": string,
            "function": enumeration(StepFunction.allCases.map(\.rawValue)),
            "subject": string,
            "camera": string,
            "setting_hint": string,
            "location_view_request": string,
            "character_view_request": keyValueArray(key: "character", value: "view"),
            "prop_request": stringArray,
            "framing": enumeration(Framing.allCases.map(\.rawValue)),
            "visible_zones": stringArray,
            "zone_introduces": stringArray,
            "camera_setup": cameraSetup,
            "character_blocking": array(storyboardBlocking(requiresSetAnchor: false)),
            "notes": string,
        ]
    }

    private static var storyboardStepRequired: [String] {
        [
            "id",
            "function",
            "source_mode",
            "subject",
            "camera",
            "setting_hint",
            "location_view_request",
            "character_view_request",
            "prop_request",
            "framing",
            "visible_zones",
            "zone_introduces",
            "camera_setup",
            "character_blocking",
        ]
    }

    private static func storyboardBlocking(
        requiresSetAnchor: Bool
    ) -> [String: Any] {
        let properties = [
            "character_ref": string,
            "position": string,
            "pose": string,
            "gaze": string,
            "relation_to_set": requiresSetAnchor ? nonEmptyString : string,
            "set_anchor": requiresSetAnchor ? setAnchorString : nonEmptyString,
        ]
        var required = [
            "character_ref", "position", "pose", "gaze", "relation_to_set",
        ]
        if requiresSetAnchor { required.append("set_anchor") }
        return object(properties, required: required)
    }

    private static var lookGuide: [String: Any] {
        object([
            "style": string,
            "palette": string,
            "lighting": string,
            "lens": string,
            "film_stock": string,
            "grain": string,
            "motion_style": string,
            "additional": string,
            "lighting_anchor": string,
        ])
    }

    private static var character: [String: Any] {
        object(
            entityProperties,
            required: entityRequired
        )
    }

    private static var ensemble: [String: Any] { object(
        entityProperties.merging([
            "member_count": integer,
            "members_description": string,
        ]) { _, new in new },
        required: entityRequired + ["member_count", "members_description"]
    ) }

    private static var prop: [String: Any] {
        object(
            entityProperties,
            required: entityRequired
        )
    }

    private static var location: [String: Any] { object(
        entityProperties.merging([
            "view_purpose": keyValueArray(key: "view", value: "purpose"),
            "storyboard_settings": array(nonEmptyString),
            "floorplan": string,
            "zones": array(zone),
            "proportion_anchor_shot": string,
            "scene3d": scene3d,
        ]) { _, new in new },
        required: entityRequired + ["view_purpose", "zones", "scene3d"]
    ) }

    private static var entityProperties: [String: [String: Any]] {
        [
            "id": string,
            "name": string,
            "visual_prompt": string,
            "attributes": keyValueArray(key: "key", value: "value"),
            "reference_images": stringArray,
            "sheets": keyValueArray(key: "view", value: "path"),
        ]
    }

    private static let entityRequired = [
        "id",
        "name",
        "visual_prompt",
        "attributes",
        "reference_images",
        "sheets",
    ]

    private static var zone: [String: Any] { object(
        [
            "id": string,
            "description": string,
            "status": enumeration(ZoneStatus.allCases.map(\.rawValue)),
            "bible_assets": stringArray,
            "established_by_shot": string,
        ],
        required: ["id", "description", "status", "bible_assets"]
    ) }

    private static var scene3d: [String: Any] { object(
        [
            "panorama": string,
            "provider": string,
            "povs": array(object(
                [
                    "name": string,
                    "yaw": number,
                    "pitch": number,
                    "fov": number,
                ],
                required: ["name", "yaw", "pitch", "fov"]
            )),
        ],
        required: ["panorama", "provider", "povs"]
    ) }

    private static var shot: [String: Any] {
        [
            "anyOf": [
                shotVariant(sourceMode: .generated, requiresProductionPlan: true),
                shotVariant(sourceMode: .aiEnhanced, requiresProductionPlan: true),
                shotVariant(sourceMode: .imported, requiresProductionPlan: false),
            ],
        ]
    }

    private static var executionShot: [String: Any] {
        [
            "anyOf": [
                generatedExecutionShot,
                aiEnhancedExecutionShot,
                importedExecutionShot,
            ],
        ]
    }

    private static var generatedExecutionShot: [String: Any] {
        object(
            executionShotCommonProperties.merging([
                "source_mode": enumeration([ExecutionSourceModeV1.generated.rawValue]),
                "camera_placement": nonEmptyString,
                "camera_endpoint": nonEmptyString,
                "generation_requirement": executionGenerationRequirement,
                "core_inputs": generatedCoreInputs,
                "reference_demands": array(executionReferenceDemand),
                "conditioning": generatedConditioning,
            ]) { _, new in new },
            required: executionShotCommonRequired + [
                "generation_requirement",
                "core_inputs",
                "reference_demands",
                "conditioning",
            ]
        )
    }

    private static var aiEnhancedExecutionShot: [String: Any] {
        object(
            executionShotCommonProperties.merging([
                "source_mode": enumeration([ExecutionSourceModeV1.aiEnhanced.rawValue]),
                "camera_placement": nonEmptyString,
                "camera_endpoint": nonEmptyString,
                "generation_requirement": executionGenerationRequirement,
                "core_inputs": aiEnhancedCoreInputs,
                "reference_demands": array(executionReferenceDemand),
                "conditioning": nativeExtensionConditioning,
            ]) { _, new in new },
            required: executionShotCommonRequired + [
                "generation_requirement",
                "core_inputs",
                "conditioning",
            ]
        )
    }

    private static var importedExecutionShot: [String: Any] {
        object(
            executionShotCommonProperties.merging([
                "source_mode": enumeration([ExecutionSourceModeV1.imported.rawValue]),
                "primary_action": nonEmptyString,
                "camera": executionCamera,
                "continuity_locks": stringArray,
                "transition_intent": nonEmptyString,
                "renderability": enumeration([
                    ExecutionRenderabilityV1.green.rawValue,
                    ExecutionRenderabilityV1.yellow.rawValue,
                    ExecutionRenderabilityV1.red.rawValue,
                ]),
                "risks": stringArray,
                "rescue": nonEmptyString,
            ]) { _, new in new },
            required: executionShotCommonRequired + [
                "primary_action",
                "camera",
                "continuity_locks",
                "renderability",
                "risks",
            ]
        )
    }

    private static var executionShotCommonProperties: [String: [String: Any]] {
        [
            "id": nonEmptyString,
            "storyboard_step_ids": array(nonEmptyString, minimum: 1),
            "source_mode": enumeration(ExecutionSourceModeV1.allCases.map(\.rawValue)),
            "start_state": executionStartState,
            "end_state": executionState,
            "blocking": array(executionBlocking),
            "timed_action_beats": array(executionTimedActionBeat),
            "acceptance": array(executionAcceptance, minimum: 1),
        ]
    }

    private static var executionShotCommonRequired: [String] {
        [
            "id",
            "source_mode",
            "start_state",
            "end_state",
            "blocking",
            "timed_action_beats",
            "acceptance",
        ]
    }

    private static var executionStartState: [String: Any] { object(
        ["summary": nonEmptyString, "entity_state_ids": stringArray, "spatial_state": nonEmptyString],
        required: ["summary", "entity_state_ids"]
    ) }

    private static var executionState: [String: Any] { object(
        [
            "summary": nonEmptyString,
            "entity_state_ids": stringArray,
            "spatial_state": nonEmptyString,
            "frame_boundary": object([
                "characterCount": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame],
                "characterPositions": ["type": "string"],
                "gaze": ["type": "string"],
                "visibleZones": stringArray,
                "framing": nonEmptyString,
                "cameraAngle": nonEmptyString,
                "cameraHeight": nonEmptyString,
            ], required: ["characterCount", "characterPositions", "gaze", "visibleZones"]),
        ],
        required: ["summary", "entity_state_ids"]
    ) }

    private static var executionBlocking: [String: Any] { object(
        [
            "entity_id": nonEmptyString,
            "anchor_demand_id": nonEmptyString,
            "performance": nonEmptyString,
        ],
        required: ["entity_id", "performance"]
    ) }

    private static var executionTimedActionBeat: [String: Any] { object(
        [
            "time_seconds": ["type": "number", "minimum": 0],
            "action": nonEmptyString,
        ],
        required: ["time_seconds", "action"]
    ) }

    private static var executionAcceptance: [String: Any] { object(
        [
            "id": nonEmptyString,
            "requirement": nonEmptyString,
            "severity": nonEmptyString,
        ],
        required: ["id", "requirement", "severity"]
    ) }

    private static var executionCamera: [String: Any] { object(
        [
            "movement_id": nonEmptyString,
            "movement_detail": nonEmptyString,
            "framing_id": nonEmptyString,
            "placement": nonEmptyString,
            "endpoint": nonEmptyString,
        ],
        required: ["movement_id"]
    ) }

    private static var executionGenerationRequirement: [String: Any] { object(
        [
            "modality_id": enumeration([CapabilityModalityV1.video.rawValue]),
            "mode_ids": array(nonEmptyString, minimum: 1),
            "duration": executionDuration,
            "requires_output_audio": boolean,
            "quality_target": nonEmptyString,
            "maximum_cost": ["type": "number", "minimum": 0],
            "maximum_latency_seconds": ["type": "number", "exclusiveMinimum": 0],
        ],
        required: [
            "modality_id",
            "mode_ids",
            "duration",
            "requires_output_audio",
        ]
    ) }

    private static var executionDuration: [String: Any] { object(
        [
            "minimum_seconds": ["type": "number", "exclusiveMinimum": 0],
            "maximum_seconds": ["type": "number", "exclusiveMinimum": 0],
            "allows_automatic": boolean,
        ],
        required: ["allows_automatic"]
    ) }

    private static var generatedCoreInputs: [String: Any] { object([
        "first_frame_mode_id": nonEmptyString,
        "last_frame_mode_id": nonEmptyString,
        "predecessor_last_frame_mode_id": nonEmptyString,
        "audio_timing_mode_id": nonEmptyString,
    ]) }

    private static var aiEnhancedCoreInputs: [String: Any] { object(
        [
            "first_frame_mode_id": nonEmptyString,
            "last_frame_mode_id": nonEmptyString,
            "predecessor_last_frame_mode_id": nonEmptyString,
            "source_video_mode_id": nonEmptyString,
            "audio_timing_mode_id": nonEmptyString,
        ],
        required: ["source_video_mode_id"]
    ) }

    private static var executionReferenceDemand: [String: Any] { object(
        [
            "id": nonEmptyString,
            "asset_path": nonEmptyString,
            "modality": enumeration(AssetPhysicalModalityV1.allCases.map(\.rawValue)),
            "semantic_job_id": PipelineExecutionIdentifierContract.roleSchema,
            "is_required": boolean,
            "priority": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame],
            "preservation_scope_ids": stringArray,
            "exclusion_demand_ids": stringArray,
            "input_slot_id": PipelineExecutionIdentifierContract.schema("Exact compatible input slot from list_models.production_routes.input_slots, e.g. core.input.reference-image for an image anchor. Do not guess an entity kind or provider parameter name."),
            "mode_id": nonEmptyString,
            "identity_lock": boolean,
            "entity_id": nonEmptyString,
            "canon_ids": stringArray,
            "state_id": nonEmptyString,
            "view_id": nonEmptyString,
        ],
        required: [
            "id",
            "asset_path",
            "modality",
            "semantic_job_id",
            "is_required",
            "priority",
            "preservation_scope_ids",
            "exclusion_demand_ids",
            "input_slot_id",
            "mode_id",
            "identity_lock",
            "canon_ids",
        ]
    ) }

    private static var spatialProductionPlan: [String: Any] { object(
        [
            "activation": object([
                "vertical_geography": boolean,
                "axis_ids": array(nonEmptyString, minimum: 1),
                "documented_spatial_drift": boolean,
                "rationale": nonEmptyString,
            ], required: [
                "vertical_geography", "axis_ids", "documented_spatial_drift", "rationale",
            ]),
            "setups": array(cameraSetupPlanItem, minimum: 1),
            "shots": array(plannedGenerationShot, minimum: 1),
            "states": array(productionState, minimum: 1),
            "layouts": array(spatialLayout, minimum: 1),
            "shapes": array(blockoutShape, minimum: 1),
            "panels": array(lookFreePanel),
            "blockout": blockoutRequest,
        ],
        required: [
            "activation", "setups", "shots", "states", "layouts", "shapes",
            "panels", "blockout",
        ]
    ) }

    static var musicvideoProductionPlan: [String: Any] { object(
        [
            "performance_segments": array(musicPerformanceSegment),
            "final_mix": object([
                "original_song_timeline_start_seconds": ["type": "number", "const": 0],
                "original_song_occurrences": ["type": "integer", "const": 1],
                "provider_song_audio_muted": ["type": "boolean", "const": true],
                "approved_additional_layer_ids": stringArray,
                "credit_and_usage_note": nonEmptyString,
            ], required: [
                "original_song_timeline_start_seconds", "original_song_occurrences",
                "provider_song_audio_muted", "approved_additional_layer_ids",
            ]),
            "visual_arc": object([
                "concept": nonEmptyString,
                "motifs": array(object([
                    "id": nonEmptyString,
                    "description": nonEmptyString,
                    "setup_ids": stringArray,
                ], required: ["id", "description", "setup_ids"]), minimum: 1),
                "sections": array(musicArcSection, minimum: 1),
            ], required: ["concept", "motifs", "sections"]),
            "coverage": array(musicCoverageItem),
        ],
        required: ["performance_segments", "final_mix", "visual_arc", "coverage"]
    ) }

    private static var musicPerformanceSegment: [String: Any] { object(
        [
            "id": nonEmptyString,
            "shot_ids": array(nonEmptyString, minimum: 1),
            "source_start_sample": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame],
            "source_end_sample": ["type": "integer", "minimum": 1, "maximum": ToolIntegerArgument.maximumFrame],
            "sample_rate": ["type": "integer", "minimum": 8000, "maximum": 192000],
            "timeline_start_seconds": ["type": "number", "minimum": 0],
            "purpose": enumeration(MusicPerformancePurposeV1.allCases.map(\.rawValue)),
            "performer_ids": stringArray,
            "audible_voice_ids": stringArray,
            "mouth_ownership": array(object([
                "performer_id": nonEmptyString,
                "voice_id": nonEmptyString,
                "timeline_start_seconds": ["type": "number", "minimum": 0],
                "timeline_end_seconds": ["type": "number", "exclusiveMinimum": 0],
            ], required: [
                "performer_id", "voice_id", "timeline_start_seconds", "timeline_end_seconds",
            ])),
            "lyrics_alignment_path": nonEmptyString,
            "lyrics_alignment_sha256": ["type": "string", "pattern": "^[0-9a-fA-F]{64}$"],
            "route_input_role_id": nonEmptyString,
            "phrase_boundary_evidence": nonEmptyString,
        ],
        required: [
            "id", "shot_ids", "source_start_sample", "source_end_sample", "sample_rate",
            "timeline_start_seconds", "purpose", "performer_ids", "audible_voice_ids",
            "mouth_ownership", "route_input_role_id", "phrase_boundary_evidence",
        ]
    ) }

    private static var musicArcParameter: [String: Any] { object(
        [
            "kind": enumeration(MusicArcParameterKindV1.allCases.map(\.rawValue)),
            "target_id": nonEmptyString,
            "value": nonEmptyString,
            "rationale": nonEmptyString,
        ],
        required: ["kind", "target_id", "value", "rationale"]
    ) }

    private static var musicArcSection: [String: Any] { object(
        [
            "section_id": nonEmptyString,
            "musical_function": nonEmptyString,
            "visual_function": nonEmptyString,
            "motif_ids": array(nonEmptyString, minimum: 1),
            "shot_ids": array(nonEmptyString, minimum: 1),
            "constants": array(musicArcParameter),
            "variations": array(musicArcParameter),
            "lyrics_relation": enumeration(MusicArcRelationV1.allCases.map(\.rawValue)),
            "change_explanation": nonEmptyString,
        ],
        required: [
            "section_id", "musical_function", "visual_function", "motif_ids", "shot_ids",
            "constants", "variations", "lyrics_relation", "change_explanation",
        ]
    ) }

    private static var musicCoverageEvidence: [String: Any] { object(
        [
            "role_id": nonEmptyString,
            "shot_ids": array(nonEmptyString, minimum: 1),
            "performer_ids": stringArray,
            "setup_ids": stringArray,
            "shows_full_body": boolean,
            "shows_floor_contact": boolean,
            "instrument_id": nonEmptyString,
            "shows_hands_and_orientation": boolean,
            "minimum_continuous_seconds": ["type": "number", "exclusiveMinimum": 0],
            "assembly_role_id": nonEmptyString,
            "reference_demand_ids": stringArray,
        ],
        required: [
            "role_id", "shot_ids", "performer_ids", "setup_ids", "shows_full_body",
            "shows_floor_contact", "shows_hands_and_orientation", "minimum_continuous_seconds",
            "assembly_role_id", "reference_demand_ids",
        ]
    ) }

    private static var musicCoverageItem: [String: Any] { object(
        [
            "id": nonEmptyString,
            "section_ids": array(nonEmptyString, minimum: 1),
            "kind": enumeration(MusicCoverageKindV1.allCases.map(\.rawValue)),
            "required_role_ids": array(nonEmptyString, minimum: 1),
            "evidence": array(musicCoverageEvidence),
            "approved_exception_role_ids": stringArray,
            "choreography_beat_ids": stringArray,
            "risk": nonEmptyString,
            "rescue": nonEmptyString,
        ],
        required: [
            "id", "section_ids", "kind", "required_role_ids", "evidence",
            "approved_exception_role_ids", "choreography_beat_ids",
        ]
    ) }

    private static var spatialVector: [String: Any] { object(
        ["x": number, "y": number, "z": number],
        required: ["x", "y", "z"]
    ) }

    private static var cameraSetupPlanItem: [String: Any] { object(
        [
            "id": nonEmptyString,
            "location_id": nonEmptyString,
            "position": spatialVector,
            "orientation_degrees": spatialVector,
            "axis_id": nonEmptyString,
            "axis_side": enumeration(CameraAxisSideV1.allCases.map(\.rawValue)),
            "height_meters": ["type": "number", "minimum": 0],
            "focal_length_mm": ["type": "number", "exclusiveMinimum": 0],
            "horizontal_fov_degrees": ["type": "number", "exclusiveMinimum": 0, "exclusiveMaximum": 180],
            "look_target": nonEmptyString,
            "path": array(object([
                "time_seconds": ["type": "number", "minimum": 0],
                "position": spatialVector,
                "look_at": spatialVector,
            ], required: ["time_seconds", "position", "look_at"])),
            "deviation_reason": nonEmptyString,
        ],
        required: [
            "id", "location_id", "position", "orientation_degrees", "axis_id", "axis_side",
            "height_meters", "focal_length_mm", "horizontal_fov_degrees", "look_target", "path",
        ]
    ) }

    private static var plannedGenerationShot: [String: Any] { object(
        [
            "shot_id": nonEmptyString,
            "generation_id": nonEmptyString,
            "setup_id": nonEmptyString,
            "internal_start_seconds": ["type": "number", "minimum": 0],
            "internal_end_seconds": ["type": "number", "exclusiveMinimum": 0],
            "cut_after": enumeration(PlannedCutKindV1.allCases.map(\.rawValue)),
            "start_state_id": nonEmptyString,
            "end_state_id": nonEmptyString,
            "continuity_in": stringArray,
            "continuity_out": stringArray,
            "timed_references": array(object([
                "role_id": nonEmptyString,
                "demand_id": nonEmptyString,
                "time_seconds": ["type": "number", "minimum": 0],
            ], required: ["role_id", "demand_id", "time_seconds"])),
        ],
        required: [
            "shot_id", "generation_id", "setup_id", "internal_start_seconds",
            "internal_end_seconds", "cut_after", "start_state_id", "end_state_id",
            "continuity_in", "continuity_out", "timed_references",
        ]
    ) }

    private static var productionState: [String: Any] { object(
        [
            "id": nonEmptyString,
            "entity_id": nonEmptyString,
            "version": ["type": "integer", "minimum": 1, "maximum": ToolIntegerArgument.maximumFrame],
            "description": nonEmptyString,
            "cause_beat_id": nonEmptyString,
            "state_sheet_path": nonEmptyString,
            "state_sheet_sha256": ["type": "string", "pattern": "^[0-9a-fA-F]{64}$"],
        ],
        required: ["id", "entity_id", "version", "description", "cause_beat_id"]
    ) }

    private static var spatialLayout: [String: Any] { object(
        [
            "location_id": nonEmptyString,
            "width_meters": ["type": "number", "exclusiveMinimum": 0],
            "depth_meters": ["type": "number", "exclusiveMinimum": 0],
            "height_meters": ["type": "number", "exclusiveMinimum": 0],
            "setup_ids": array(nonEmptyString, minimum: 1),
        ],
        required: [
            "location_id", "width_meters", "depth_meters", "height_meters", "setup_ids",
        ]
    ) }

    private static var lookFreePanel: [String: Any] { object(
        [
            "id": nonEmptyString,
            "setup_id": nonEmptyString,
            "path": nonEmptyString,
            "sha256": ["type": "string", "pattern": "^[0-9a-fA-F]{64}$"],
            "look_free": boolean,
        ],
        required: ["id", "setup_id", "path", "sha256", "look_free"]
    ) }

    private static var blockoutShape: [String: Any] { object(
        [
            "id": nonEmptyString,
            "entity_id": nonEmptyString,
            "entity_state_ids": array(nonEmptyString, minimum: 1),
            "location_id": nonEmptyString,
            "primitive": enumeration(BlockoutShapePrimitiveV1.allCases.map(\.rawValue)),
            "center": spatialVector,
            "size": spatialVector,
            "heading_degrees": number,
        ],
        required: [
            "id", "entity_id", "entity_state_ids", "location_id", "primitive",
            "center", "size", "heading_degrees",
        ]
    ) }

    private static var blockoutRequest: [String: Any] {
        ["anyOf": [
            blockoutVariant(.none),
            blockoutVariant(.native),
            blockoutVariant(
                .imported,
                extra: ["imported_clip_path": nonEmptyString],
                required: ["imported_clip_path"]
            ),
        ]]
    }

    private static func blockoutVariant(
        _ mode: BlockoutSourceModeV1,
        extra: [String: [String: Any]] = [:],
        required extraRequired: [String] = []
    ) -> [String: Any] {
        object([
            "mode": enumeration([mode.rawValue]),
            "width": ["type": "integer", "minimum": 64, "maximum": 16_384],
            "height": ["type": "integer", "minimum": 64, "maximum": 16_384],
            "fps": ["type": "integer", "minimum": 1, "maximum": 960],
            "duration_seconds": ["type": "number", "exclusiveMinimum": 0, "maximum": 86_400],
        ].merging(extra) { _, new in new }, required: [
            "mode", "width", "height", "fps", "duration_seconds",
        ] + extraRequired)
    }

    private static var generatedConditioning: [String: Any] {
        ["anyOf": [
            conditioningVariant(
                .referenceAnchor,
                extra: ["anchor_demand_ids": array(nonEmptyString, minimum: 1)],
                required: ["anchor_demand_ids"]
            ),
            conditioningVariant(.twoStateInterpolation),
            conditioningVariant(
                .frameContinuation,
                extra: ["predecessor_shot_id": nonEmptyString],
                required: ["predecessor_shot_id"]
            ),
            conditioningVariant(.firstFrame),
        ]]
    }

    private static var nativeExtensionConditioning: [String: Any] {
        conditioningVariant(
            .nativeExtension,
            extra: [
                "source_shot_id": nonEmptyString,
                "direction": enumeration(NativeExtensionDirectionV1.allCases.map(\.rawValue)),
                "boundary_state_id": nonEmptyString,
                "original_reference_demand_ids": stringArray,
            ],
            required: [
                "source_shot_id",
                "direction",
                "boundary_state_id",
                "original_reference_demand_ids",
            ]
        )
    }

    private static func conditioningVariant(
        _ strategy: ConditioningStrategyKindV1,
        extra: [String: [String: Any]] = [:],
        required extraRequired: [String] = []
    ) -> [String: Any] {
        object([
            "strategy": enumeration([strategy.rawValue]),
            "rationale": nonEmptyString,
            "mode_ids": array(nonEmptyString, minimum: 1),
        ].merging(extra) { _, new in new }, required: [
            "strategy",
            "rationale",
            "mode_ids",
        ] + extraRequired)
    }

    private static func shotVariant(
        sourceMode: SourceMode,
        requiresProductionPlan: Bool
    ) -> [String: Any] {
        var properties = shotProperties
        properties["source_mode"] = enumeration([sourceMode.rawValue])
        properties["character_blocking"] = array(characterBlocking(
            requiresRelationToSet: sourceMode == .generated
        ))
        var required = shotRequired
        if requiresProductionPlan {
            properties["production_plan"] = productionPlan
            required.append("production_plan")
        }
        if sourceMode == .aiEnhanced {
            properties["source_path"] = nonEmptyString
            required.append("source_path")
        }
        return object(properties, required: required)
    }

    private static var shotProperties: [String: [String: Any]] {
        [
            "id": string,
            "section": string,
            "time_start": number,
            "time_end": number,
            "duration_s": number,
            "type": enumeration(ShotType.allCases.map(\.rawValue)),
            "description": string,
            "visual_prompt": string,
            "motion": string,
            "mood": string,
            "lyrics_excerpt": string,
            "character_refs": stringArray,
            "character_views": keyValueArray(key: "character", value: "view"),
            "location_ref": string,
            "location_view": string,
            "model_suggestion": enumeration(ModelSuggestion.allCases.map(\.rawValue)),
            "keyframe_strategy": enumeration(KeyframeStrategy.allCases.map(\.rawValue)),
            "framing": enumeration(Framing.allCases.map(\.rawValue)),
            "visible_zones": stringArray,
            "zone_introduces": stringArray,
            "camera_setup": cameraSetup,
            "character_blocking": array(characterBlocking(requiresRelationToSet: false)),
            "prop_refs": stringArray,
            "prop_views": publicKeyValueArray(key: "prop", value: "view"),
            "camera_id": string,
            "camera_label": string,
            "redo": boolean,
            "scene_video_provider": enumeration(SceneVideoProvider.allCases.map(\.rawValue)),
            "seedance_input_mode": enumeration(SeedanceInputMode.allCases.map(\.rawValue)),
            "reference_image_refs": stringArray,
            "chain_with_previous_end": boolean,
            "transition_in": enumeration(TransitionType.allCases.map(\.rawValue)),
            "transition_out": enumeration(TransitionType.allCases.map(\.rawValue)),
            "notes": string,
            "source_path": string,
        ]
    }

    private static var shotRequired: [String] {
        [
            "id",
            "time_start",
            "time_end",
            "duration_s",
            "type",
            "source_mode",
            "description",
            "visual_prompt",
            "mood",
            "character_refs",
            "character_views",
            "keyframe_strategy",
            "visible_zones",
            "zone_introduces",
            "character_blocking",
            "prop_refs",
            "prop_views",
            "redo",
            "scene_video_provider",
            "seedance_input_mode",
            "reference_image_refs",
            "chain_with_previous_end",
            "transition_in",
            "transition_out",
        ]
    }

    private static var productionPlan: [String: Any] { object(
        [
            "primary_action": singleProductionDirective,
            "camera_movement": enumeration(CameraMovement.allCases.map(\.rawValue)),
            "camera_movement_detail": singleProductionDirective,
            "narrative_beat": enumeration(NarrativeBeat.allCases.map(\.rawValue)),
            "renderability": enumeration(RenderabilityRating.allCases.map(\.rawValue)),
            "risks": array(enumeration(RenderabilityRisk.allCases.map(\.rawValue))),
            "rescue_cut": string,
            "match_action_cue": string,
            "continuity_locks": stringArray,
            "blocking_anchors": array(object(
                [
                    "character_ref": nonEmptyString,
                    "set_anchor": setAnchorString,
                ],
                required: ["character_ref", "set_anchor"]
            )),
        ],
        required: [
            "primary_action",
            "camera_movement",
            "renderability",
            "risks",
            "continuity_locks",
            "blocking_anchors",
        ]
    ) }

    private static var cameraSetup: [String: Any] { object(
        [
            "height": enumeration(CameraHeight.allCases.map(\.rawValue)),
            "angle": enumeration(CameraAngle.allCases.map(\.rawValue)),
            "lens_hint": enumeration(LensHint.allCases.map(\.rawValue)),
            "note": string,
        ],
        required: ["height", "angle", "lens_hint"]
    ) }

    private static func characterBlocking(
        requiresRelationToSet: Bool
    ) -> [String: Any] {
        let properties: [String: [String: Any]] = [
            "character_ref": string,
            "position": string,
            "pose": string,
            "gaze": string,
            "relation_to_set": requiresRelationToSet ? nonEmptyString : string,
        ]
        let required = [
            "character_ref", "position", "pose", "gaze", "relation_to_set",
        ]
        return object(properties, required: required)
    }

    private static var stringArray: [String: Any] {
        ["type": "array", "items": string]
    }

    private static func enumeration(_ values: [String]) -> [String: Any] {
        ["type": "string", "enum": values]
    }

    private static func keyValueArray(key: String, value: String) -> [String: Any] {
        array(object(
            [
                key: string,
                value: string,
            ],
            required: [key, value]
        ))
    }

    private static func publicKeyValueArray(key: String, value: String) -> [String: Any] {
        array(object(
            [
                key: publicKeyString,
                value: string,
            ],
            required: [key, value]
        ))
    }

    private static func array(
        _ items: [String: Any],
        minimum: Int? = nil,
        maximum: Int? = nil
    ) -> [String: Any] {
        var schema: [String: Any] = [
            "type": "array",
            "items": items,
        ]
        if let minimum {
            schema["minItems"] = minimum
        }
        if let maximum {
            schema["maxItems"] = maximum
        }
        return schema
    }

    private static func object(
        _ properties: [String: [String: Any]],
        required: [String] = []
    ) -> [String: Any] {
        var schema: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "properties": properties,
        ]
        if !required.isEmpty {
            schema["required"] = required
        }
        return schema
    }
}
