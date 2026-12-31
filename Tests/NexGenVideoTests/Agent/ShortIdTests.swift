import Foundation
import Testing
@testable import NexGenVideo

@MainActor
@Suite("short id round-trip")
struct ShortIdTests {
    private func uuid(_ first8: String) -> String {
        // A valid uppercase UUID whose first 8 chars are caller-controlled (for collision tests).
        "\(first8)-0000-0000-0000-000000000000"
    }

    @Test func emitsShortPrefixForFullUuid() async throws {
        let id = uuid("ABCD1234")
        let track = Fixtures.videoTrack(clips: [Fixtures.clip(id: id, start: 0, duration: 100)])
        let h = ToolHarness(timeline: Fixtures.timeline(tracks: [track]))

        let text = ToolHarness.textOf(await h.runRaw("get_timeline"))
        #expect(text.contains("ABCD1234"))
        #expect(!text.contains(id), "full uuid should not appear in output")
    }

    @Test func acceptsPrefixBackAsArgument() async throws {
        let id = uuid("ABCD1234")
        let track = Fixtures.videoTrack(clips: [Fixtures.clip(id: id, start: 0, duration: 100)])
        let h = ToolHarness(timeline: Fixtures.timeline(tracks: [track]))

        // The agent sends back the 8-char prefix it was given.
        let result = await h.runRaw("ripple_delete_ranges", args: ["clipId": "ABCD1234", "ranges": [[40, 50]]])
        #expect(result.isError == false)
        #expect(h.editor.timeline.tracks[0].clips.count == 2)
    }

    @Test func everyIdFieldOfAToolSchemaIsKnown() {
        // Names from the production plan or a provider; the app never shortens these.
        let neverShortened: Set<String> = [
            "additionalStepIDs", "affectedBeatIDs", "allowed_use_ids", "anchor_asset_id", "approved_additional_layer_ids",
            "approved_exception_role_ids", "assembly_role_id", "asset_id", "audible_voice_ids", "audio_timing_mode_id",
            "base_entity_id", "batchID", "beatID", "beatIDs", "cameraID", "canon_ids", "catalog_model_id", "causeBeatID",
            "choreography_beat_ids", "comparisonID", "directorID", "draftTakeId", "elementID", "elementIDs", "endpoint_id",
            "entityID", "entity_id", "entity_state_ids", "entryID", "eventID", "eventIDs", "excluded_pattern_ids",
            "exclusion_demand_ids", "firstBeatID", "first_frame_mode_id", "framing_id", "holderEntityID", "holder_entity_id",
            "identity_lock_asset_ids", "imageBatchID", "incoming_shot_id", "input_slot_id", "instrument_id", "introductionBeatID",
            "last_frame_mode_id", "location_id", "mediumID", "modality_id", "mode_id", "mode_ids", "moment_id", "motif_ids",
            "movement_id", "object_id", "obligationID", "offering_id", "outgoing_shot_id", "payoffBeatIDs", "performer_id", "performer_ids",
            "predecessorShotID", "predecessor_last_frame_mode_id", "preservation_scope_ids", "primaryStepID",
            "production_profile_requirement_ids", "provider_id", "rangeRef", "referenceShotID", "rejectionID", "reference_demand_ids",
            "requestID", "required_role_ids", "review_id", "role_id", "route_input_role_id", "sceneID", "scene_id", "secondBeatID",
            "section_id", "section_ids", "selectedModelID", "semantic_job_id", "setup_ids", "shotID", "shotId", "shot_id",
            "shot_ids", "signatureID", "sourceEntryID", "sourceID", "sourceObligationID", "source_asset_id",
            "source_video_asset_id", "source_video_mode_id", "spatialCameraID", "stateID", "state_id", "stepID", "subject_id", "take_id",
            "targetID", "target_id", "treatmentBeatIDs", "variant_entity_id", "view_id", "voiceCharacterId", "voice_id",
        ]
        var unknown: Set<String> = []
        func visit(_ schema: [String: Any], tool: ToolName) {
            for (key, value) in schema["properties"] as? [String: Any] ?? [:] {
                guard let field = value as? [String: Any] else { continue }
                let isID = key.wholeMatch(of: #/.*(Ids?|IDs?|_ids?|Refs?|_refs?)/#) != nil
                    || (field["description"] as? String)?.firstMatch(of: #/(?i)\b(asset|media|clip|track|folder|marker) id\b/#) != nil
                let list = field["type"] as? String == "array"
                let text = list ? (field["items"] as? [String: Any])?["type"] as? String == "string" : field["type"] as? String == "string"
                if isID, text, !neverShortened.contains(key),
                   !(list ? ToolExecutor.arrayIdKeys : ToolExecutor.scalarIdKeys).contains(key) {
                    unknown.insert("\(tool.rawValue).\(key)")
                }
                visit(field, tool: tool)
            }
            if let items = schema["items"] as? [String: Any] { visit(items, tool: tool) }
            for variant in schema["anyOf"] as? [[String: Any]] ?? [] { visit(variant, tool: tool) }
        }
        for tool in ToolDefinitions.all { visit(tool.inputSchema, tool: tool.name) }
        #expect(unknown.isEmpty, "\(unknown.sorted())")
    }

    @Test func aSketchIsAssignedByItsShortId() throws {
        let id = uuid("ABCD1234")
        let h = ToolHarness(timeline: Fixtures.timeline(tracks: [Fixtures.videoTrack(clips: [Fixtures.clip(id: id, start: 0, duration: 100)])]))
        let args = try h.executor.expandingIdPrefixes(in: ["media_ref": "ABCD1234", "moment_id": "ABCD1234"], editor: h.editor)
        #expect(args["media_ref"] as? String == id)
        #expect(args["moment_id"] as? String == "ABCD1234")
    }

    @Test func fullUuidStillResolves() async throws {
        let id = uuid("ABCD1234")
        let track = Fixtures.videoTrack(clips: [Fixtures.clip(id: id, start: 0, duration: 100)])
        let h = ToolHarness(timeline: Fixtures.timeline(tracks: [track]))

        let result = await h.runRaw("ripple_delete_ranges", args: ["clipId": id, "ranges": [[40, 50]]])
        #expect(result.isError == false)
    }

    @Test func ambiguousPrefixIsRejected() async throws {
        // Two ids share the first 8 chars, so the shared prefix can't pick one — resolve must refuse.
        let a = uuid("ABCD1234")
        let b = "ABCD1234-FFFF-0000-0000-000000000000"
        let track = Fixtures.videoTrack(clips: [
            Fixtures.clip(id: a, start: 0, duration: 100),
            Fixtures.clip(id: b, start: 200, duration: 100),
        ])
        let h = ToolHarness(timeline: Fixtures.timeline(tracks: [track]))

        let result = await h.runRaw("ripple_delete_ranges", args: ["clipId": "ABCD1234", "ranges": [[40, 50]]])
        #expect(result.isError == true)
        #expect(ToolHarness.textOf(result).localizedCaseInsensitiveContains("ambiguous"))
    }

    @Test func prefixExtendsPastSharedRun() {
        let a = uuid("ABCD1234")
        let b = "ABCD1234-FFFF-0000-0000-000000000000"
        let map = ToolExecutor.shortIdMap([a, b])
        // They share 8 chars, so each prefix must extend past the shared run to stay distinct.
        #expect(map[a] != map[b])
        #expect(map[a]!.count > 8)
    }

    @Test func unsharedIdGetsFloorLength() {
        let id = uuid("ABCD1234")
        #expect(ToolExecutor.shortIdMap([id, uuid("EEEE9999")])[id] == "ABCD1234")
    }
}
