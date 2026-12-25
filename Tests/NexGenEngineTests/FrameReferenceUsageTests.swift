import Foundation
import Testing
@testable import NexGenEngine

@Suite("Frame semantic reference provenance")
struct FrameReferenceUsageTests {
    @Test("a stored proof loads unchanged and a non-canonical one is refused")
    func canonicalProof() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("frame-reference-usage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent("pipeline")
        let plan = FrameReferencePlanV1(
            shotID: "s001",
            maxReferenceImages: 1,
            bindings: [
                FrameReferenceBindingV1(
                    path: "bible/ari-front.png",
                    sha256: String(repeating: "b", count: 64),
                    role: "character",
                    entityID: "ari",
                    viewID: "front",
                    purpose: "identity",
                    requirementIDs: ["character:ari"],
                    isRequired: true,
                    priority: 1_000
                ),
            ]
        )
        let usage = FrameReferenceUsageV1(
            shotID: "s001",
            role: "start",
            outputPath: "media/s001-start.jpg",
            outputSHA256: String(repeating: "c", count: 64),
            modelID: "image/model",
            generationPackageID: String(repeating: "a", count: 64),
            plan: plan
        )
        let url = root.appendingPathComponent(FrameReferenceUsageStoreV1.path(shotID: "s001", role: "start"))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = try FrameReferenceUsageStoreV1.encode(usage)
        try bytes.write(to: url)
        #expect(try FrameReferenceUsageStoreV1.load(shotID: "s001", role: "start", dataRoot: root) == usage)

        try (bytes + Data("\n".utf8)).write(to: url)
        #expect(throws: GateBlocked.self) {
            try FrameReferenceUsageStoreV1.load(shotID: "s001", role: "start", dataRoot: root)
        }
    }
}
