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
            "origin": enumeration(["agent_proposal", "agent_revision", "user_supplied", "user_revision"]),
            "summary_oneline": string,
            "title": string,
            "notes": string,
            "body_markdown": string,
            "causality_plan": causalitySchema,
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
        "temporalRelations": array(object([
            "firstBeatID": nonEmptyString, "secondBeatID": nonEmptyString,
            "kind": enumeration(["before", "parallel", "unknown"]), "reason": nonEmptyString,
        ], required: ["firstBeatID", "secondBeatID", "kind", "reason"])),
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
        "beatAuthors": beatAuthors,
    ], required: ["mode", "applicationReason", "beats", "temporalRelations", "edges", "elements", "stateChanges", "unresolvedDecisions", "changeReview"]) }

    private static var beatAuthors: [String: Any] {
        var schema = array(object([
            "beatID": nonEmptyString, "author": enumeration(["director", "agent"]), "directorQuote": nonEmptyString,
        ], required: ["beatID", "author"]))
        schema["description"] = "Projects on production knowledge 3.6.0: who wrote each new or changed beat. "
            + "Omitted beats belong to the author of the change. author director needs directorQuote, verbatim from the "
            + "director's imported story; beats the agent writes, including beats built on its own story variants, are agent beats. "
            + "The causal change lint blocks only the agent's own beats; the director's material gets one note."
        return schema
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

    private static var string: [String: Any] { ["type": "string"] }
    private static var nonEmptyString: [String: Any] {
        ["type": "string", "minLength": 1, "pattern": #"\S"#]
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

    private static func array(
        _ items: [String: Any],
        minimum: Int? = nil
    ) -> [String: Any] {
        var schema: [String: Any] = [
            "type": "array",
            "items": items,
        ]
        if let minimum {
            schema["minItems"] = minimum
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
