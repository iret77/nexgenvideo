import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Compiled prompt records are immutable")
struct ProductionCompiledPromptStoreTests {
    @Test func concurrentIdenticalPublishersReuseOneCompleteRecord() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: root)
        let ir = Data("compiler input".utf8)
        let compiled = CompiledPrompt(text: "compiled scene", token: "storage-test", notes: [],
            binding: PromptBinding(projectKey: "project", shotId: "shot", shotFingerprint: "fingerprint",
                promptIRSHA256: FileDigest.sha256(of: ir)), sourceIRData: ir)
        let references = try await withThrowingTaskGroup(of: CanonicalArtifactReferenceV1.self) { group in
            for _ in 0..<16 {
                group.addTask {
                    try ProductionCompiledPromptStore.record(compiled, modelID: "model", modality: "image",
                        projectID: "project", dataRoot: root)
                }
            }
            var values: [CanonicalArtifactReferenceV1] = []
            for try await reference in group { values.append(reference) }
            return values
        }
        let reference = try #require(references.first)
        #expect(references.count == 16 && references.allSatisfy { $0 == reference })
        let url = try ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: root)
        let bytes = try Data(contentsOf: url)
        let record = try JSONDecoder().decode(ProductionCompiledPromptStore.Record.self, from: bytes)
        #expect(record.sourceIR == ir && record.binding == compiled.binding && record.text == compiled.text)
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
            == [url.lastPathComponent])
        #expect(throws: GateBlocked.self) {
            try ProductionCompiledPromptStore.record(compiled, modelID: "model", modality: "image",
                projectID: "different-project", dataRoot: root)
        }
        #expect(try Data(contentsOf: url) == bytes)
    }

    /// An image prompt states its whole payload: its text, its compiler input and its stored record are fixed bytes,
    /// without the fields of a video prompt's projection. The compiler input's keys follow `JSONSerialization.sortedKeys`,
    /// which ignores case: "negatives" comes before "nShots".
    @Test @MainActor func anImagePromptAndItsRecordKeepTheirBytes() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("image-prompt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try ProjectScaffold.initProject(home: home, name: "project")
        let composed = try await PromptComposer.compose(intent: "a red ceramic cup on a grey table", modality: .image,
            modelId: "openai/gpt-image-2", aspectRatio: "16:9", projectDir: home, setting: "an empty studio",
            lighting: "soft key from the left", style: "matte clay render", capturesImageIR: true)
        #expect(composed.projection == nil)
        #expect(composed.text == """
            Scene:
            an empty studio

            Subject:
            a red ceramic cup on a grey table

            Important details:
            soft key from the left Style: matte clay render

            Use case:
            video keyframe (end-position anchor frame)
            """)
        let ir = try #require(composed.sourceIRData)
        #expect(String(decoding: ir, as: UTF8.self) == #"{"aspectRatio":"16:9","camera":"","composition":"","directives":[],"isStartFrame":false,"light":"soft key from the left","multiRefHints":[],"negatives":[],"nShots":1,"schema":"image-prompt-ir/v1","setting":"an empty studio","sheetView":"","style":"matte clay render","subject":"a red ceramic cup on a grey table","temporalStructure":""}"#)
        let compiled = CompiledPrompt(text: composed.text, token: "image-bytes", notes: [],
            binding: PromptBinding(projectKey: "project", shotId: "none", shotFingerprint: "none",
                promptIRSHA256: try #require(composed.sourceIRSHA256)), sourceIRData: ir)
        let reference = try ProductionCompiledPromptStore.record(compiled, modelID: "openai/gpt-image-2", modality: "image",
            projectID: "project", dataRoot: root)
        let bytes = try Data(contentsOf: root.appendingPathComponent(reference.path))
        #expect(String(decoding: bytes, as: UTF8.self) == #"{"binding":{"capabilitiesSHA256":"none","compilerInputsSHA256":"none","frameReferencePlanSHA256":"none","orderedBindingsSHA256":"none","projectKey":"project","promptDialectID":"none","promptDialectVersion":0,"promptIRSHA256":"04b5d625414d97b7194539daee9db974b1f3f70d44e59afe6eb783a829a96ec3","referencePlanSHA256":"none","requirementSHA256":"none","routeArtifactSHA256":"none","routeSHA256":"none","shotFingerprint":"none","shotId":"none","styleFingerprint":"none"},"modality":"image","modelID":"openai/gpt-image-2","projectID":"project","schema":"production-compiled-prompt/v1","shotID":"none","sourceIR":"eyJhc3BlY3RSYXRpbyI6IjE2OjkiLCJjYW1lcmEiOiIiLCJjb21wb3NpdGlvbiI6IiIsImRpcmVjdGl2ZXMiOltdLCJpc1N0YXJ0RnJhbWUiOmZhbHNlLCJsaWdodCI6InNvZnQga2V5IGZyb20gdGhlIGxlZnQiLCJtdWx0aVJlZkhpbnRzIjpbXSwibmVnYXRpdmVzIjpbXSwiblNob3RzIjoxLCJzY2hlbWEiOiJpbWFnZS1wcm9tcHQtaXIvdjEiLCJzZXR0aW5nIjoiYW4gZW1wdHkgc3R1ZGlvIiwic2hlZXRWaWV3IjoiIiwic3R5bGUiOiJtYXR0ZSBjbGF5IHJlbmRlciIsInN1YmplY3QiOiJhIHJlZCBjZXJhbWljIGN1cCBvbiBhIGdyZXkgdGFibGUiLCJ0ZW1wb3JhbFN0cnVjdHVyZSI6IiJ9","text":"Scene:\nan empty studio\n\nSubject:\na red ceramic cup on a grey table\n\nImportant details:\nsoft key from the left Style: matte clay render\n\nUse case:\nvideo keyframe (end-position anchor frame)"}"#)
        #expect(try ProductionCompiledPromptStore.load(reference, dataRoot: root).text == composed.text)

        // Without its knowledge pin the project neither reads, records nor composes an image prompt.
        let missing = ProductionKnowledgeErrorV1.missingResource(ProductionKnowledgePinV1.filename)
        try FileManager.default.removeItem(at: root.appendingPathComponent(ProductionKnowledgePinV1.filename))
        #expect(throws: missing) { try ProductionCompiledPromptStore.load(reference, dataRoot: root) }
        #expect(throws: missing) {
            try ProductionCompiledPromptStore.record(compiled, modelID: "openai/gpt-image-2", modality: "image",
                projectID: "project", dataRoot: root)
        }
        await #expect(throws: missing) {
            _ = try await PromptComposer.compose(intent: "a red ceramic cup on a grey table", modality: .image,
                modelId: "openai/gpt-image-2", projectDir: home)
        }
    }
}
