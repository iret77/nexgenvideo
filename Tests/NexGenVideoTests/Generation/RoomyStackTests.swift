import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Generation records are coded with enough stack")
struct RoomyStackTests {
    /// The stack a cooperative or dispatch thread has.
    static let poolStack = 512 << 10

    private final class Outcome<Value>: @unchecked Sendable { var result: Result<Value, any Error>? }

    static func onPoolSizedThread<Value: Sendable>(_ body: @escaping @Sendable () throws -> Value) throws -> Value {
        let outcome = Outcome<Value>(), finished = DispatchSemaphore(value: 0)
        let thread = Thread {
            outcome.result = Result(catching: body)
            finished.signal()
        }
        thread.stackSize = poolStack
        thread.start()
        finished.wait()
        return try #require(outcome.result).get()
    }

    private final class Measured: @unchecked Sendable { var stack = 0 }

    private struct Probe: Encodable {
        let measured: Measured
        func encode(to encoder: Encoder) throws { measured.stack = RoomyStack.remaining }
    }

    private struct Stop: Error {}
    private struct ProbeDecoder: Decoder {
        let measured: Measured
        var codingPath: [any CodingKey] { [] }
        var userInfo: [CodingUserInfoKey: Any] { [:] }
        func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
            measured.stack = RoomyStack.remaining
            throw Stop()
        }
        func unkeyedContainer() throws -> any UnkeyedDecodingContainer { throw Stop() }
        func singleValueContainer() throws -> any SingleValueDecodingContainer { throw Stop() }
    }

    @Test func packageCodingLeavesTheSmallStackOfItsCaller() throws {
        let decoded = Measured(), encoded = Measured(), written = Measured()
        try Self.onPoolSizedThread {
            #expect(RoomyStack.remaining < Self.poolStack + (64 << 10))
            #expect(throws: Stop.self) { try GenerationPackageV1(from: ProbeDecoder(measured: decoded)) }
            _ = try? GenerationPackageV1.canonicalData([Probe(measured: encoded)])
            _ = try? PlanningWriterIO.json([Probe(measured: written)])
        }
        #expect(decoded.stack >= RoomyStack.required)
        #expect(encoded.stack >= RoomyStack.required)
        #expect(written.stack >= RoomyStack.required)
    }

    @Test func workStaysInPlaceWhereTheStackIsLargeAndErrorsComeBack() throws {
        try Self.onPoolSizedThread {
            let caller = pthread_self()
            try RoomyStack.run {
                let roomy = pthread_self()
                #expect(pthread_equal(caller, roomy) == 0)
                try RoomyStack.run { #expect(pthread_equal(roomy, pthread_self()) != 0) }
            }
            #expect(throws: Stop.self) { try RoomyStack.run { () throws -> Void in throw Stop() } }
        }
    }

    @MainActor
    @Test func aRoutedPackageKeepsItsBytesAndHashOnASmallStack() async throws {
        let editor = EditorViewModel()
        let (_, image) = try await GenerationPackageFixture.prepare(editor: editor, model: "fixture-model")
        var input = PipelineProductionRoutingTests.generationInput(requirement: PipelineProductionRoutingTests.requirement())
        input.prompt = image.payload.prompt
        input.referenceReceipts = image.payload.generationInput.referenceReceipts
        let routing = try #require(input.productionRouting)
        let parameters = try PreparedProviderParameters(parameters: .video(.init(prompt: input.prompt, duration: .seconds(5),
            aspectRatio: "16:9", resolution: "720p", generateAudio: true)), referenceSlots: [])
        let package = try GenerationPackageV1(payload: .init(
            target: image.payload.target, modality: "video", operation: "generate_video", intent: image.payload.intent,
            prompt: input.prompt, promptRevisionID: image.payload.promptRevisionID, generationInput: input,
            binding: image.payload.binding, compilerInputsSHA256: image.payload.compilerInputsSHA256,
            recipe: image.payload.recipe, repairPlanID: nil, destination: image.payload.destination, outputCount: 1,
            references: image.payload.references, referenceRoles: image.payload.referenceRoles,
            requestParametersJSON: GenerationPackageV1.requestJSON(parameters: parameters, references: []),
            routing: routing,
            routeReceipt: .init(target: image.payload.target, checks: image.payload.routeReceipt.checks,
                capabilitySnapshot: routing.route.capabilitySnapshot),
            estimate: image.payload.estimate, pricingFailure: nil))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(package)
        let fields = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(Set(fields.keys) == ["schema", "id", "renderID", "payload"])
        #expect(package.id == FileDigest.sha256(of: try encoder.encode(package.payload)))

        let (read, written) = try Self.onPoolSizedThread {
            let read = try JSONDecoder().decode(GenerationPackageV1.self, from: bytes)
            return (read, try GenerationPackageV1.canonicalData(read))
        }
        #expect(read == package)
        #expect(written == bytes)
    }
}
