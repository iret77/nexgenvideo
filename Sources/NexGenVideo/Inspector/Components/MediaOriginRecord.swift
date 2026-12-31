import Foundation
import NexGenEngine

/// The one origin of a media item: its own generation record, or the receipt of the assembly that placed it.
struct MediaOriginRecord: Sendable {
    struct Identity: Equatable, Sendable {
        let assetID: String
        let input: GenerationInput?
        let home: URL?
        let url: URL
        let production: ProductionObjectNavigation.Context?
        let expectsProduction: Bool

        @MainActor
        init(_ asset: MediaAsset, editor: EditorViewModel) {
            assetID = asset.id
            input = asset.generationInput
            home = editor.workingRoot
            url = asset.url
            production = ProductionObjectNavigation.Context(editor)
            expectsProduction = editor.usesProductionPlanningV2
        }
    }

    /// File digests by file identity, size and change time, so an unchanged file is hashed once.
    private static let digests = FileDigestReadinessCache()

    let identity: Identity
    let input: GenerationInput?
    let package: GenerationPackageV1?
    let failure: String?
    var projectReferences: [GenerationPackageInputs.ProjectReferenceStatus?] = []

    static func load(_ identity: Identity) async -> Self {
        let work = Task.detached(priority: .utility) { () -> Self in
            do { return try read(identity) }
            catch { return .init(identity: identity, input: identity.input, package: nil, failure: error.localizedDescription) }
        }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    private static func read(_ identity: Identity) throws -> Self {
        try Task.checkCancellation()
        if identity.expectsProduction, identity.production == nil {
            throw GateBlocked("The production project context is unavailable. Reopen this project before inspecting its source provenance.")
        }
        var input = identity.input
        var package: GenerationPackageV1?
        if input == nil, let context = identity.production,
           let root = DataRootResolver.dataRoot(of: context.home),
           FileManager.default.fileExists(atPath: root.appendingPathComponent(PipelineProductionAssemblyWriter.receiptPath).path) {
            let receipt = try PlanningWriterIO.read(PipelineProductionAssemblyWriter.Receipt.self,
                at: PipelineProductionAssemblyWriter.receiptPath, dataRoot: root)
            if receipt.media.contains(where: { $0.mediaID == identity.assetID }) {
                let origin = try ProductionObjectNavigation.verifiedOrigin(mediaID: identity.assetID, context: context)
                input = origin?.input; package = origin?.package
            }
        }
        guard let input else { return .init(identity: identity, input: nil, package: nil, failure: nil) }
        try requireRecordedOutput(identity)
        guard let id = input.generationPackageID, let home = identity.home else {
            return .init(identity: identity, input: input, package: nil, failure: nil)
        }
        let verified = try package ?? GenerationPackageV1.load(id: id, home: home)
        guard AssetProvenanceEvidence.matches(verified, input: input) else {
            throw GateBlocked("The stored generation receipt no longer matches this source revision.")
        }
        let projectReferences = verified.payload.references.map {
            GenerationPackageInputs.projectReferenceStatus($0, package: verified, home: home)
        }
        try Task.checkCancellation()
        return .init(identity: identity, input: input, package: verified, failure: nil, projectReferences: projectReferences)
    }

    /// A generated item relinked to another file, or replaced at its own path, no longer shows what was generated.
    private static func requireRecordedOutput(_ identity: Identity) throws {
        guard let home = identity.home, FileManager.default.fileExists(atPath: identity.url.path) else { return }
        let path = GenerationOutputReceipt.path(assetID: identity.assetID)
        guard FileManager.default.fileExists(atPath: home.appendingPathComponent(path).path) else { return }
        let receipt = try JSONDecoder().decode(GenerationOutputReceipt.self,
            from: Data(contentsOf: ProjectLocalFile.resolve(path, dataRoot: home)))
        let sha256 = try FileDigest.$readinessCache.withValue(digests) { try FileDigest.sha256(of: identity.url) }
        guard sha256 == receipt.output.sha256 else {
            throw GateBlocked("This file is not the one that was generated.")
        }
    }

    var origin: MediaInspectorOrigin {
        if let input { return .generated(modelID: input.model, verified: failure == nil) }
        return failure == nil ? .imported : .unavailable
    }

    var prompt: String? {
        let text = package?.payload.prompt ?? input?.prompt ?? ""
        return text.isEmpty ? nil : text
    }
}
