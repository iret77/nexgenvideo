import Foundation
import NexGenEngine

enum ProductionCompiledPromptStore {
    struct Record: Codable, Sendable, Equatable {
        let schema: String
        let projectID: String
        let shotID: String
        let modelID: String
        let modality: String
        let text: String
        let binding: PromptBinding
        let sourceIR: Data
        /// Knowledge revision and steering of a video prompt compiled under the economy doctrine
        /// (schema v2). Legacy records omit both and keep their v1 bytes.
        var knowledgeRevision: ProductionKnowledgeRevisionV1? = nil
        var steering: [PromptSteeringV1]? = nil
        /// The technique the v2 prompt was laid out in, and `true` for a technique-candidate compile
        /// (the director's draft-batch test), which never counts as a production compile.
        var technique: ProductionTechniqueV1? = nil
        var techniqueCandidate: Bool? = nil
        /// Schema v2 only: the prompt-package revision of the Render ID (`P<nn>`). 1 for the shot's
        /// first recorded prompt on this model, the next number for each further distinct prompt.
        var promptRevision: Int? = nil
    }

    static let legacySchema = "production-compiled-prompt/v1"
    static let economySchema = "production-compiled-prompt/v2"

    static func imageIR(payload: PromptPayload) throws -> Data {
        var value: [String: Any] = ["schema": "image-prompt-ir/v1", "subject": payload.subject,
            "setting": payload.setting, "composition": payload.composition, "camera": payload.camera,
            "style": payload.style, "light": payload.light, "negatives": payload.negatives,
            "sheetView": payload.sheetView, "isStartFrame": payload.isStartFrame, "aspectRatio": payload.aspectRatio,
            "nShots": payload.nShots, "multiRefHints": payload.multiRefHints, "directives": payload.directives,
            "temporalStructure": payload.temporalStructure]
        if let duration = payload.durationS { value["durationS"] = duration }
        return try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// A sketch compile's input without its reference text, which follows the reference limit of the model it ran on.
    static func imageIRWithoutReferences(_ data: Data) throws -> Data {
        var payload = try JSONDecoder().decode(ImageIR.self, from: data).payload
        payload.directives.removeAll { $0.hasPrefix(PromptComposer.sketchReferencePrefix) }
        return try imageIR(payload: payload)
    }

    static func imageReferenceText(_ data: Data) throws -> String {
        try JSONDecoder().decode(ImageIR.self, from: data).directives.last { $0.hasPrefix(PromptComposer.sketchReferencePrefix) } ?? ""
    }

    /// The compile identity of a 3.6.0 video prompt's projection: the fields its record keeps
    /// (revision, canonical steering, technique, technique-candidate status). Nil for legacy and
    /// non-video compiles, so their bindings, tokens and addresses keep their bytes.
    static func projectionSHA256(_ projection: VideoPromptProjectionV1?) throws -> String? {
        guard let projection, projection.appliesEconomy else { return nil }
        return try projectionSHA256(revision: projection.revision, steering: projection.steering,
                                    technique: projection.technique, techniqueCandidate: projection.techniqueCandidate)
    }

    private static func projectionSHA256(
        revision: ProductionKnowledgeRevisionV1, steering: [PromptSteeringV1],
        technique: ProductionTechniqueV1?, techniqueCandidate: Bool
    ) throws -> String {
        struct Identity: Encodable {
            let schema = "video-prompt-projection-identity/v1"
            let revision: ProductionKnowledgeRevisionV1
            let steering: [PromptSteeringV1]
            let technique: ProductionTechniqueV1?
            let techniqueCandidate: Bool
        }
        return FileDigest.sha256(of: try PlanningWriterIO.json(Identity(
            revision: revision, steering: steering, technique: technique, techniqueCandidate: techniqueCandidate)))
    }

    /// The projection identity `record` was compiled under, from its own v2 fields.
    private static func projectionSHA256(of record: Record) throws -> String? {
        guard record.schema == economySchema, let revision = record.knowledgeRevision else { return nil }
        return try projectionSHA256(revision: revision, steering: record.steering ?? [],
                                    technique: record.technique, techniqueCandidate: record.techniqueCandidate == true)
    }

    /// The record's address: the binding (with its v2 projection identity), model and text.
    static func path(binding: PromptBinding, modelID: String, text: String) throws -> String {
        struct Key: Encodable { let binding: PromptBinding; let model: String; let text: String }
        return "execution/compiled-prompts/" + FileDigest.sha256(of: try PlanningWriterIO.json(Key(binding: binding, model: modelID, text: text))) + ".v1.json"
    }

    static func record(_ compiled: CompiledPrompt, modelID: String, modality: String,
                       projectID: String, dataRoot: URL) throws -> CanonicalArtifactReferenceV1 {
        let projection = compiled.projection
        guard let ir = compiled.sourceIRData, FileDigest.sha256(of: ir) == compiled.binding.promptIRSHA256 else {
            throw GateBlocked("The production prompt has no exact compiler input record.")
        }
        let pinned = try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot)
        guard (modality == "video") == (projection != nil),
              (projection?.revision ?? .legacy) == (modality == "video" ? pinned : .legacy) else {
            throw GateBlocked("The production prompt was not compiled for this project's knowledge revision.")
        }
        let economy = projection?.appliesEconomy == true
        var value = Record(schema: economy ? economySchema : legacySchema, projectID: projectID, shotID: compiled.binding.shotId,
            modelID: modelID, modality: modality, text: compiled.text, binding: compiled.binding, sourceIR: ir,
            knowledgeRevision: economy ? projection?.revision : nil,
            steering: economy ? projection?.steering : nil,
            technique: economy ? projection?.technique : nil,
            techniqueCandidate: economy && projection?.techniqueCandidate == true ? true : nil)
        // The v2 identity binds the address: a technique-candidate and a production compile of the
        // same text are two records, never one overwriting the other.
        let identity = try projectionSHA256(of: value)
        guard compiled.binding.projectionSHA256 == identity else {
            throw GateBlocked("The compiled prompt is not bound to the projection it was compiled under.")
        }
        let relative = try path(binding: compiled.binding, modelID: modelID, text: compiled.text)
        let candidate = dataRoot.appendingPathComponent(relative)
        if economy {
            // A rerun of the same prompt keeps its recorded revision; a new prompt takes the next one.
            if FileManager.default.fileExists(atPath: candidate.path) {
                let existing = try Data(contentsOf: ProjectLocalFile.resolve(relative, dataRoot: dataRoot))
                value.promptRevision = try JSONDecoder().decode(Record.self, from: existing).promptRevision
            } else {
                value.promptRevision = try nextPromptRevision(for: value, dataRoot: dataRoot)
            }
        }
        let bytes = try PlanningWriterIO.json(value)
        if FileManager.default.fileExists(atPath: candidate.path) {
            guard try Data(contentsOf: ProjectLocalFile.resolve(relative, dataRoot: dataRoot)) == bytes else {
                throw GateBlocked("A compiled production prompt cannot overwrite its recorded inputs.")
            }
        } else {
            let directory = try ProjectLocalFile.ensureDirectory("execution/compiled-prompts", dataRoot: dataRoot)
            let staged = directory.appendingPathComponent(".compiled-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: staged) }
            try bytes.write(to: staged, options: .atomic)
            do { try FileManager.default.linkItem(at: staged, to: candidate) }
            catch {
                guard FileManager.default.fileExists(atPath: candidate.path) else { throw error }
                guard try Data(contentsOf: ProjectLocalFile.resolve(relative, dataRoot: dataRoot)) == bytes else {
                    throw GateBlocked("A compiled production prompt cannot overwrite its recorded inputs.")
                }
            }
        }
        return PlanningWriterIO.reference(relative, id: "compiled-prompt." + compiled.binding.promptIRSHA256,
            role: "host.production-compiled-prompt", bytes: bytes)
    }

    static func load(_ reference: CanonicalArtifactReferenceV1, dataRoot: URL) throws -> Record {
        let bytes = try Data(contentsOf: ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: dataRoot))
        let record = try JSONDecoder().decode(Record.self, from: bytes)
        let economy = record.schema == economySchema
        let pinned = try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot)
        guard economy || record.schema == legacySchema,
              economy == (record.knowledgeRevision?.appliesEconomyDoctrine == true),
              economy || (record.steering == nil && record.technique == nil && record.techniqueCandidate == nil),
              record.techniqueCandidate != false,
              economy ? (record.promptRevision ?? 0) >= 1 : record.promptRevision == nil,
              (record.knowledgeRevision ?? .legacy) == (record.modality == "video" ? pinned : .legacy),
              record.shotID == record.binding.shotId,
              record.binding.promptIRSHA256 == FileDigest.sha256(of: record.sourceIR),
              try record.binding.projectionSHA256 == projectionSHA256(of: record),
              try path(binding: record.binding, modelID: record.modelID, text: record.text) == reference.path,
              try PlanningWriterIO.json(record) == bytes else { throw GateBlocked("The production prompt record changed.") }
        try requireCompilerOutput(record, dataRoot: dataRoot)
        return record
    }

    /// The next prompt-package revision for `record`'s shot and model: one above the highest recorded
    /// v2 revision of the same project, shot, model and modality, or 1 for the first.
    static func nextPromptRevision(for record: Record, dataRoot: URL) throws -> Int {
        let directory = dataRoot.appendingPathComponent("execution/compiled-prompts", isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return 1 }
        var highest = 0
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path)
        where name.hasSuffix(".v1.json") && !name.hasPrefix(".") {
            let bytes = try Data(contentsOf: ProjectLocalFile.resolve("execution/compiled-prompts/" + name, dataRoot: dataRoot))
            guard let other = try? JSONDecoder().decode(Record.self, from: bytes), other.schema == economySchema,
                  other.projectID == record.projectID, other.shotID == record.shotID,
                  other.modelID == record.modelID, other.modality == record.modality,
                  // Technique-candidate compiles number apart: they never take a production P<nn>.
                  other.techniqueCandidate == record.techniqueCandidate,
                  let revision = other.promptRevision else { continue }
            highest = max(highest, revision)
        }
        return highest + 1
    }

    /// The validated record of this exact compiled prompt, or nil when it was never recorded (a prompt
    /// compiled outside the production store). Its v2 fields carry the Render Slate's steering and P.
    static func recorded(binding: PromptBinding, modelID: String, text: String, dataRoot: URL) throws -> Record? {
        let relative = try path(binding: binding, modelID: modelID, text: text)
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(relative).path) else { return nil }
        let bytes = try Data(contentsOf: ProjectLocalFile.resolve(relative, dataRoot: dataRoot))
        let reference = PlanningWriterIO.reference(relative, id: "compiled-prompt." + binding.promptIRSHA256,
            role: "host.production-compiled-prompt", bytes: bytes)
        return try load(reference, dataRoot: dataRoot)
    }

    private struct ImageIR: Decodable {
        let schema: String
        let subject: String
        let setting: String
        let composition: String
        let camera: String
        let style: String
        let light: String
        let negatives: [String]
        let sheetView: String
        let isStartFrame: Bool
        let durationS: Double?
        let aspectRatio: String
        let nShots: Int
        let multiRefHints: [String]
        let directives: [String]
        let temporalStructure: String

        var payload: PromptPayload { .init(subject: subject, setting: setting, composition: composition,
            camera: camera, style: style, light: light, negatives: negatives, sheetView: sheetView,
            isStartFrame: isStartFrame, durationS: durationS, aspectRatio: aspectRatio,
            nShots: nShots, multiRefHints: multiRefHints, directives: directives, temporalStructure: temporalStructure) }
    }

    private static func requireCompilerOutput(_ value: Record, dataRoot: URL) throws {
        let actual: String
        if value.modality == "image" {
            let input = try JSONDecoder().decode(ImageIR.self, from: value.sourceIR)
            guard input.schema == "image-prompt-ir/v1", try imageIR(payload: input.payload) == value.sourceIR else {
                throw GateBlocked("The image compiler input record is not canonical.")
            }
            actual = try PromptGenerator.buildImagePrompt(modelID: PromptComposer.engineModelID(value.modelID), payload: input.payload)
        } else if value.modality == "video" {
            let ir = try JSONDecoder().decode(VideoPromptIRV1.self, from: value.sourceIR)
            var endpoint: String?
            if value.shotID != "none" {
                let promotion = try PlanningWriterIO.read(ShotPlanningPromotionV1.self,
                    at: ShotPlanningPromotionV1.currentPath, dataRoot: dataRoot)
                let reference: CanonicalArtifactReferenceV1
                if let planned = promotion.routes.first(where: { $0.shotID == value.shotID })?.route,
                   planned.sha256 == value.binding.routeArtifactSHA256 { reference = planned }
                else {
                    let bundle = try PipelineProductionInputMaterializer.requireCurrent(shotID: value.shotID, dataRoot: dataRoot)
                    guard bundle.receipt.route.sha256 == value.binding.routeArtifactSHA256 else { throw GateBlocked("The compiled prompt route changed.") }
                    reference = bundle.receipt.route
                }
                let route = try PlanningWriterIO.read(ProductionRouteV1.self, at: reference.path, dataRoot: dataRoot)
                _ = try ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: dataRoot)
                endpoint = route.offering.endpointID
            }
            let dialect = try PromptDialectRegistry.requireVideoDialect(modelID: value.modelID, endpointID: endpoint, modeID: ir.modeID,
                revision: value.knowledgeRevision ?? .legacy)
            guard dialect.id == value.binding.promptDialectID, dialect.version == value.binding.promptDialectVersion,
                  try VideoPromptCanonicalCodecV1.encode(ir) == value.sourceIR else { throw GateBlocked("The video compiler dialect or IR changed.") }
            let projection = try VideoPromptProjectionV1(revision: value.knowledgeRevision ?? .legacy,
                                                         steering: value.steering ?? [],
                                                         technique: value.technique,
                                                         techniqueCandidate: value.techniqueCandidate == true)
            actual = try PromptGenerator.buildVideoPrompt(ir: ir, dialect: dialect, projection: projection)
        } else { throw GateBlocked("The production prompt has no supported visual compiler.") }
        guard actual == value.text else { throw GateBlocked("The recorded prompt does not match its actual compiler inputs.") }
    }
}
