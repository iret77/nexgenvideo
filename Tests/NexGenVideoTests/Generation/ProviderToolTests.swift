import Testing
import Foundation
import MCP

@testable import NexGenVideo

@Suite("run_provider_tool — capability tool-calls, both gates held (M4)")
struct ProviderToolTests {

    private func tool(_ name: String, _ schema: String) throws -> MCPProviderClient.DiscoveredTool {
        .init(name: name, description: "", inputSchema: try JSONDecoder().decode(Value.self, from: Data(schema.utf8)))
    }

    private let removeBackground = #"{"type":"object","properties":{"params":{"type":"object","properties":{"media_id":{"type":"string"},"media_type":{"type":"string","enum":["image","video"]},"run_id":{"type":"string"}},"required":["media_id","media_type"],"additionalProperties":false}},"required":["params"]}"#

    @Test func onlyACheckedOperationWithItsCheckedSchemaRuns() throws {
        #expect(ProviderOperation.runnable([try tool("remove_background", removeBackground)], provider: .higgsfield).map(\.name) == ["remove_background"])
        // Same name, but the provider now takes a prompt, requires another field or changed a type.
        for changed in [
            removeBackground.replacingOccurrences(of: #""run_id":{"#, with: #""text":{"type":"string"},"run_id":{"#),
            removeBackground.replacingOccurrences(of: #"["media_id","media_type"]"#, with: #"["media_id","media_type","run_id"]"#),
            removeBackground.replacingOccurrences(of: #""media_id":{"type":"string"}"#, with: #""media_id":{"type":"array"}"#),
            removeBackground.replacingOccurrences(of: #"["image","video"]"#, with: #"["image","video","scene"]"#),
        ] {
            #expect(changed != removeBackground)
            #expect(ProviderOperation.runnable([try tool("remove_background", changed)], provider: .higgsfield).isEmpty)
        }
        #expect(ProviderOperation.runnable([try tool("remove_background", removeBackground)], provider: .openart).isEmpty)
        #expect(ProviderOperation.runnable([try tool("make_scene", #"{"type":"object","properties":{}}"#)], provider: .higgsfield).isEmpty)
    }

    @Test func publishedUploadSchemasStayRunnable() throws {
        #expect(ProviderOperation.runnable(HiggsfieldMCPSurface.mediaUploadTools, provider: .higgsfield).map(\.name)
            == ["media_upload", "media_confirm"])
    }

    @Test func argumentsOutsideTheCheckedShapeAreRefused() throws {
        let operation = try #require(ProviderOperation.all.first { $0.name == "remove_background" })
        let sent = try operation.arguments(["params": #"{"media_id":"m1","media_type":"image"}"#])
        #expect(sent == ["params": .object(["media_id": .string("m1"), "media_type": .string("image")])])
        #expect(try operation.arguments(["params": ["media_id": "m1", "media_type": "image"]]) == sent)
        for refused in [[:], ["params": ["media_id": "m1"]], ["params": ["media_id": "m1", "media_type": "scene"]],
                                       ["params": ["media_id": "m1", "media_type": "image", "instructions": "a neon city"]]] as [[String: Any]] {
            #expect(throws: ToolError.self) { try operation.arguments(refused) }
        }
    }
}
