import Foundation
import NexGenEngine

/// The proven frame candidate an upscale request was bound to before it was paid.
struct FrameUpscaleSourceV1: Codable, Sendable, Equatable {
    let candidate: CanonicalArtifactReferenceV1
    let shotID: String
    let role: String
    let projectionSHA256: String
}

/// An upscaled frame keeps the prompt, model and references of its source; its own receipt adds the paid upscale.
enum PipelineProductionFrameUpscale {
    typealias Candidates = PipelineProductionFrameCandidates
    typealias Candidate = PipelineProductionFrameCandidates.Candidate

    private static let schema = "production-frame-upscale-receipt/v1"

    /// Set in Frames for a proven candidate; any other image is upscaled as a free request.
    @MainActor
    static func source(_ asset: MediaAsset, editor: EditorViewModel) -> FrameUpscaleSourceV1? {
        guard asset.type == .image, let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
              (try? PipelinePlanningWriteAccess(dataRoot: root, declaration: .init(packName: editor.declaredPluginName,
                binding: editor.declaredPluginBinding, productionContract: editor.declaredProductionContract), phase: "frames")) != nil
        else { return nil }
        return try? source(assetID: asset.id, dataRoot: root)
    }

    /// Nil when the image is no proven candidate of the current plan.
    static func source(assetID: String, dataRoot: URL) throws -> FrameUpscaleSourceV1? {
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot)
        for shot in projection.shots {
            for role in projection.requiredFrameRoles(for: shot.id) {
                let index = try Candidates.load(shotID: shot.id, role: role, project: projection.header.projectID, dataRoot: dataRoot)
                for reference in index.candidates {
                    let value = try Candidates.candidate(reference, index: index, dataRoot: dataRoot)
                    guard (value.receipt.crop?.output.id ?? value.receipt.generation.assetID) == assetID else { continue }
                    _ = try PipelineProductionFramesWriter.requireEvidence(receipt: value.receipt, usage: value.usage,
                        projection: projection, dataRoot: dataRoot)
                    return .init(candidate: reference, shotID: shot.id, role: role,
                        projectionSHA256: FileDigest.sha256(of: try PlanningWriterIO.json(projection)))
                }
            }
        }
        return nil
    }

    static func requireCurrent(_ source: FrameUpscaleSourceV1, references: [GenerationReferenceReceipt], dataRoot: URL) throws {
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot)
        let index = try Candidates.load(shotID: source.shotID, role: source.role, project: projection.header.projectID, dataRoot: dataRoot)
        guard source.projectionSHA256 == FileDigest.sha256(of: try PlanningWriterIO.json(projection)),
              index.candidates.contains(source.candidate) else { throw changed() }
        let original = try Candidates.candidate(source.candidate, index: index, dataRoot: dataRoot)
        _ = try PipelineProductionFramesWriter.requireEvidence(receipt: original.receipt, usage: original.usage,
            projection: projection, dataRoot: dataRoot)
        guard sends(original, references) else { throw changed() }
    }

    static func candidate(of original: Candidate, source: CanonicalArtifactReferenceV1, completed: GenerationOutputReceipt,
                          crop: FrameCropV1?, evidence: [CanonicalArtifactReferenceV1], output: String) throws -> Candidate {
        let old = original.receipt
        let frame = FrameEntry(role: old.role, path: output, prompt: old.frame.prompt, runwayModel: old.frame.runwayModel,
            providerPrompt: old.frame.providerPrompt, multiRefHints: old.frame.multiRefHints)
        return try Candidate(receipt: .init(schema: schema, shotID: old.shotID, role: old.role, projection: old.projection,
                compilation: old.compilation, generation: completed, crop: crop, inputs: old.inputs + [source] + evidence, frame: frame,
                upscaleSource: source),
            usage: .init(shotID: old.shotID, role: old.role, outputPath: output,
                outputSHA256: PipelineProductionFramesWriter.deliveredImage(generation: completed, crop: crop).sha256,
                modelID: original.usage.modelID, generationPackageID: original.usage.generationPackageID, plan: original.usage.plan))
    }

    static func requireEvidence(receipt: PipelineProductionFramesWriter.Receipt, source: CanonicalArtifactReferenceV1,
                                usage: FrameReferenceUsageV1, projection: ProductionPlanProjectionV1, dataRoot: URL) throws -> FrameEntry {
        let home = FrameInventory.projectHome(of: dataRoot)
        _ = try PipelineGenerationEvidenceSnapshot.requireExact(source.sha256, path: source.path, root: dataRoot)
        let original = try PlanningWriterIO.read(Candidate.self, at: source.path, dataRoot: dataRoot)
        guard try Candidates.reference(original) == source else { throw changed() }
        _ = try PipelineProductionFramesWriter.requireEvidence(receipt: original.receipt, usage: original.usage,
            projection: projection, dataRoot: dataRoot)
        let completed = try GenerationOutputReceipt.load(assetID: receipt.generation.assetID, home: home)
        let payload = try GenerationPackageV1.load(id: completed.package.id, home: home).payload
        let bound = FrameUpscaleSourceV1(candidate: source, shotID: receipt.shotID, role: receipt.role,
            projectionSHA256: FileDigest.sha256(of: try PlanningWriterIO.json(projection)))
        guard payload.operation == "upscale", payload.modality == "image", payload.outputCount == 1,
              payload.generationInput.frameUpscaleSource == bound, sends(original, payload.references) else { throw changed() }
        let output = try PlanningWriterIO.reference(GenerationOutputReceipt.path(assetID: completed.assetID),
            id: completed.assetID, role: "host.generation-output-receipt", dataRoot: home)
        let evidence = try PipelineGenerationEvidenceSnapshot.requireReferences(originals: [output, completed.package, completed.output],
            inputs: receipt.inputs, home: home, dataRoot: dataRoot, area: .frames)
        guard try candidate(of: original, source: source, completed: completed, crop: receipt.crop, evidence: evidence, output: receipt.frame.path)
                == Candidate(receipt: receipt, usage: usage) else { throw changed() }
        let image = try ProjectLocalFile.requireHash(usage.outputSHA256, at: receipt.frame.path, dataRoot: dataRoot)
        _ = try FrameRasterizer.loadImage(at: image)
        return receipt.frame
    }

    private static func sends(_ original: Candidate, _ references: [GenerationReferenceReceipt]) -> Bool {
        references.count == 1 && references[0].sourceSHA256 == original.usage.outputSHA256
            && references[0].submittedSHA256 == original.usage.outputSHA256
    }

    private static func changed() -> GateBlocked {
        GateBlocked("The upscaled frame no longer matches the frame candidate it was requested for. Upscale the current candidate again.")
    }
}
