import Foundation
import NexGenEngine

@MainActor
enum PipelineStoryboardSketchGeneration {
    struct CompileSelection: Codable, Sendable, Equatable {
        let schema: String
        let projectKey: String
        let workflow: HostWorkflowKey
        let shotID: String
        let momentID: String
        let intentSHA256: String
        let framingSHA256: String
        let script: CanonicalArtifactReferenceV1
        let compiled: CanonicalArtifactReferenceV1
        /// Absent in compilations recorded before sketches carried a user-chosen model and a reference plan.
        var modelID: String? = nil
        var modelSource: PipelineStoryboardSketchModel.Source? = nil
        var references: [FrameReferenceBindingV1]? = nil
        var predecessorMomentIDs: [String]? = nil
        /// Who an otherwise ambiguous pronoun means, by pronoun.
        var pronounCharacters: [String: String]? = nil
        /// The shot's story steps at compilation; absent in compilations recorded before it.
        var actionsSHA256: String? = nil
        /// What the moment showed at compilation; absent before it was recorded or without rows.
        var shownSHA256: String? = nil
    }

    struct Compilation {
        let compiled: CompiledPrompt
        let receipt: CanonicalArtifactReferenceV1
        let plan: FrameReferencePlanV1
    }

    /// One moment with everything its request must state and reference, read from the current project.
    struct MomentPlan: Sendable {
        let board: StoryboardBundleSnapshot
        let shot: StoryboardTimingV1.PlannedShot
        let moment: StoryboardTimingV1.Moment
        let context: StoryboardSketchContext.Moment
        let references: [FrameReferenceBindingV1]
        let look: String
        let pronounCharacters: [String: String]
        let families: ContinuityFamiliesV1
    }

    struct GenerationReceipt: Codable, Sendable, Equatable {
        let schema: String
        let projectKey: String
        let shotID: String
        let momentID: String
        let intentSHA256: String
        let framingSHA256: String
        let selection: CanonicalArtifactReferenceV1
        let outputReceipt: CanonicalArtifactReferenceV1
        let image: CanonicalArtifactReferenceV1
        let compiled: CanonicalArtifactReferenceV1
        let inputs: [CanonicalArtifactReferenceV1]
    }

    static func momentPlan(shotID: String, momentID: String, expectedFingerprint: String,
                           pronounCharacters: [String: String] = [:], editor: EditorViewModel) throws -> MomentPlan {
        let access = try access(editor: editor)
        let board = try PlanningWriterIO.sketchedStoryboard(dataRoot: access.dataRoot)
        guard board.fingerprint == expectedFingerprint else { throw changed() }
        try PipelineStoryboardSketchAssignments.requireGeneratedReplacement(board, momentID: momentID, dataRoot: access.dataRoot)
        return try momentPlan(shotID: shotID, momentID: momentID, pronounCharacters: pronounCharacters, board: board,
            dataRoot: access.dataRoot)
    }

    private static func momentPlan(shotID: String, momentID: String, pronounCharacters: [String: String],
                                   board: StoryboardBundleSnapshot, dataRoot: URL) throws -> MomentPlan {
        guard let shot = board.timing.shots.first(where: { $0.id == shotID }),
              let moment = shot.moments.first(where: { $0.id == momentID }) else { throw changed() }
        let bible = try loadBible(dataRoot: dataRoot)
        let entities = bible.map(StoryboardSketchContext.entities) ?? []
        let variants = try BibleIdentityVariantStoreV1.loadIfPresent(dataRoot: dataRoot)?.variants ?? []
        let variantIDs = Set(variants.map(\.variantEntityID))
        let script = try PlanningWriterIO.script(dataRoot: dataRoot)
        // Throws with the named deficits while the moment's continuity is unexplained.
        let continuity = try PipelineContinuityStore.requirements(for: .moment(momentID), board: board, dataRoot: dataRoot)
        let moments: [StoryboardSketchContext.Moment]
        if continuity.isEnforced, let rows = try PipelineContinuityStore.context(board: board, dataRoot: dataRoot).moments {
            moments = StoryboardSketchContext.moments(storyboard: board.storyboard, timing: board.timing, script: script,
                entities: entities, rows: rows, variantIDs: variantIDs, meant: [momentID: pronounCharacters])
        } else {
            moments = StoryboardSketchContext.moments(storyboard: board.storyboard, timing: board.timing, script: script,
                entities: entities, variantIDs: variantIDs, planned: try plannedSubjects(board: board, dataRoot: dataRoot),
                meant: [momentID: pronounCharacters])
        }
        guard var context = moments.first(where: { $0.momentID == momentID }) else { throw changed() }
        context.stateText = continuity.stateText
        if let predecessor = continuity.predecessor, let continued = predecessor.momentID {
            context.predecessors.removeAll { $0.momentID == continued }
            context.predecessors.insert(.init(shotID: predecessor.shotID, momentID: continued), at: 0)
        }
        if bible != nil, !context.issues.isEmpty {
            throw GateBlocked("This sketch cannot be compiled yet. " + context.issues.joined(separator: " ")
                + " For a pronoun, pass pronoun_characters with the Bible id of the character meant; otherwise correct that Storyboard moment.")
        }
        let mentioned = StoryboardSketchContext.mentionedExclusions(context)
        if !mentioned.isEmpty {
            context.notes.append("The moment may show what the Bible excludes: " + mentioned.joined(separator: "; ")
                + ". If it does, ask the user which one is right before generating.")
        }
        let excluded = StoryboardSketchContext.exclusions(context)
        if !excluded.isEmpty { context.notes.append("Bible exclusions are not part of the image prompt; check them in the result: " + excluded.joined(separator: "; ") + ".") }
        let previous = try previousSketches(context, board: board)
        return MomentPlan(board: board, shot: shot, moment: moment, context: context,
            references: try StoryboardSketchReferences.wanted(context, previous: previous, dataRoot: dataRoot),
            look: try projectLook(bible: bible, dataRoot: dataRoot), pronounCharacters: pronounCharacters,
            families: ContinuityFamiliesV1(variants: variants))
    }

    /// The accepted sketches this moment continues. An open one blocks the moment, so it can never be sent before them.
    static func previousSketches(_ context: StoryboardSketchContext.Moment,
                                 board: StoryboardBundleSnapshot) throws -> [StoryboardSketchReferences.PreviousSketch] {
        var open: [String] = []
        var accepted: [StoryboardSketchReferences.PreviousSketch] = []
        for predecessor in context.predecessors {
            guard let index = board.timing.shots.firstIndex(where: { $0.id == predecessor.shotID }),
                  let moment = board.timing.shots[index].moments.first(where: { $0.id == predecessor.momentID }) else { throw changed() }
            if let asset = moment.asset, board.sketchProblems[moment.id] == nil {
                accepted.append(.init(predecessor: predecessor, label: "Previous sketch, shot \(index + 1)", image: asset.image))
            } else {
                open.append("\(moment.id) in shot \(index + 1) (\(predecessor.shotID))")
            }
        }
        guard open.isEmpty else {
            throw GateBlocked("This moment continues an earlier sketch that is not accepted yet: " + open.joined(separator: "; ")
                + ". Generate, inspect and assign that sketch first, then compile this moment. Moments that continue no open sketch can run now.")
        }
        return accepted
    }

    private static func plannedSubjects(board: StoryboardBundleSnapshot, dataRoot: URL) throws -> [String: [String]] {
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(ShotPlanningDraftV1.currentPath).path),
              let draft = try? ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: board) else { return [:] }
        return Dictionary(draft.shots.map { ($0.shotID, $0.obligations.map(\.subject)) }, uniquingKeysWith: { first, _ in first })
    }

    /// The approved look in words: rendering medium, its concrete note, then the Bible's look guide.
    static func projectLook(bible: Bible?, dataRoot: URL) throws -> String {
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        let design = try store.load(ProductionDesign.self, at: PipelineLayout.productionDesignFile)
        let medium: String = switch design.visualMedium {
        case .liveActionRealistic: "realistic live action"
        case .liveActionStylized: "stylized live action"
        case .cg3d: "3D computer animation"
        case .animation2d: "2D animation"
        case .illustration: "illustration"
        case .stopMotion: "stop motion"
        case .mixed: "mixed media"
        case .other: ""
        }
        var parts: [String] = []
        for part in [medium, design.visualMediumNotes, bible?.look.style ?? "", bible?.look.palette ?? ""] {
            let value = PromptComposer.normalize(part)
            if !value.isEmpty, !parts.contains(where: { $0.localizedCaseInsensitiveContains(value) }) { parts.append(value) }
        }
        return parts.joined(separator: "; ")
    }

    static func compile(_ plan: MomentPlan, model: ImageModelConfig, source: PipelineStoryboardSketchModel.Source,
                        editor: EditorViewModel, catalog: ModelCatalog) async throws -> Compilation {
        let access = try access(editor: editor)
        guard let projectKey = ProjectIdentity.existingUUID(for: FrameInventory.projectHome(of: access.dataRoot)),
              editor.projectId == projectKey, catalog.image.contains(where: { $0.id == model.id }) else { throw changed() }
        let references = StoryboardSketchReferences.plan(shotID: plan.shot.id, wanted: plan.references, capacity: model.maxReferenceImages)
        let image = try await compiledImage(plan, references: references, model: model, dataRoot: access.dataRoot,
            editor: editor, catalog: catalog)
        try access.revalidate()
        let current = try PlanningWriterIO.storyboard(dataRoot: access.dataRoot, requireVisuals: false)
        guard current.fingerprint == plan.board.fingerprint else { throw changed() }
        let board = plan.board
        let record = try ProductionCompiledPromptStore.record(image, modelID: model.id, modality: "image",
            projectID: board.storyboard.header.projectID, dataRoot: access.dataRoot)
        guard let script = board.storyboard.header.inputs.first(where: { $0.path.hasPrefix("script/v") }) else { throw changed() }
        let selection = CompileSelection(schema: "storyboard-sketch-compilation/v1", projectKey: projectKey,
            workflow: access.workflow, shotID: plan.shot.id, momentID: plan.moment.id,
            intentSHA256: FileDigest.sha256(of: Data(plan.moment.intent.utf8)), framingSHA256: try plan.shot.framing.fingerprint(),
            script: script, compiled: record, modelID: model.id, modelSource: source, references: plan.references,
            predecessorMomentIDs: plan.context.predecessors.map(\.momentID),
            pronounCharacters: plan.pronounCharacters.isEmpty ? nil : plan.pronounCharacters,
            actionsSHA256: try PipelineStoryboardSketchAssignments.actionsSHA256(plan.shot, in: board),
            shownSHA256: try PipelineStoryboardSketchAssignments.shownSHA256(momentID: plan.moment.id, board: board, dataRoot: access.dataRoot))
        let bytes = try PlanningWriterIO.json(selection)
        let identity = FileDigest.sha256(of: bytes)
        let path = "storyboard/sketch-compilations/\(identity).v1.json"
        let candidate = access.dataRoot.appendingPathComponent(path)
        if FileManager.default.fileExists(atPath: candidate.path) {
            guard try Data(contentsOf: ProjectLocalFile.resolve(path, dataRoot: access.dataRoot)) == bytes else { throw changed() }
        } else {
            try access.publishSupporting([(path, bytes)]) {
                _ = try requireSelection(path: path, editor: editor)
            }
        }
        return Compilation(compiled: image, receipt: PlanningWriterIO.reference(path, id: identity,
            role: "host.storyboard-sketch-compilation", bytes: bytes), plan: references)
    }

    /// Full Bible text first; shorter wording only when the model's prompt limit rejects it.
    private static func compiledImage(_ plan: MomentPlan, references: FrameReferencePlanV1, model: ImageModelConfig, dataRoot: URL,
                                      editor: EditorViewModel, catalog: ModelCatalog) async throws -> CompiledPrompt {
        let style = try ProductionStyleStoreV1.load(dataRoot: dataRoot)
        let resolved = [style?.value(.character), style?.value(.color)].compactMap { $0 }.joined(separator: " ")
        // The image builders leave the style line out when the subject itself mentions style.
        let subjectHidesStyle = plan.moment.intent.localizedCaseInsensitiveContains("style")
        let statedLook = !resolved.isEmpty || subjectHidesStyle
            ? [plan.look, subjectHidesStyle ? resolved : ""].filter { !$0.isEmpty }.joined(separator: "; ") : ""
        let lettering = StoryContext.lettering(shotID: plan.shot.id, momentID: plan.moment.id,
            workflow: try PipelineProductionPromptCompiler.workflow(editor: editor), dataRoot: dataRoot)
        for detail in StoryboardSketchContext.Detail.allCases {
            do {
                return try await PromptCompiler.compile(intent: plan.moment.intent, modelId: model.id, modality: .image,
                    editor: editor,
                    setting: StoryboardSketchContext.setting(plan.context, framing: plan.shot.framing, look: statedLook,
                        hasReferences: !references.bindings.isEmpty, detail: detail),
                    style: resolved.isEmpty ? StoryboardSketchContext.shortened(plan.look, detail: detail == .names ? .minimal : detail) : "",
                    medium: detail == .names ? "Storyboard sketch." : "Storyboard sketch, simply rendered in the project's own look.",
                    shotId: "none", modelCatalog: catalog, referencePlan: references,
                    subjects: StoryboardSketchContext.ledgerSubjects(plan.context, families: plan.families),
                    content: lettering?.directive)
            } catch PromptComposer.ComposeError.tooLong(_, _, _) where detail != .names {
                continue
            }
        }
        throw changed()
    }

    /// The host record behind a sketch request. Its model and references bind the request, not what the agent passes.
    static func selection(path: String, editor: EditorViewModel) throws -> CompileSelection {
        let selection = try requireSelection(path: path, editor: editor).0
        guard selection.modelID != nil, selection.references != nil else { throw changed() }
        return selection
    }

    static func requireCompileForGeneration(path: String, compiled: (text: String, token: String, binding: PromptBinding)?,
                                            modelID: String, plan: FrameReferencePlanV1?, editor: EditorViewModel) throws {
        let (selection, record) = try requireSelection(path: path, editor: editor)
        try requireCurrentRequest(path: path, plan: plan, editor: editor)
        guard let compiled, let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
              compiled.binding.projectKey == selection.projectKey, compiled.binding.shotId == "none",
              compiled.binding.styleFingerprint == record.binding.styleFingerprint,
              compiled.binding.compilerInputsSHA256 == record.binding.compilerInputsSHA256 else { throw changed() }
        let actualPath = try ProductionCompiledPromptStore.path(binding: compiled.binding, modelID: modelID, text: compiled.text)
        let actualRef = try PlanningWriterIO.reference(actualPath, id: "sketch-current-compiler", role: "host.production-compiled-prompt", dataRoot: root)
        let actual = try ProductionCompiledPromptStore.load(actualRef, dataRoot: root)
        guard try isSameRequest(record, actual, plan: plan), actual.binding == compiled.binding,
              actual.text == compiled.text, actual.modelID == modelID else { throw changed() }
    }

    /// The request still matches its moment: no image chosen by the user since, and the same accepted references.
    static func requireCurrentRequest(path: String, plan: FrameReferencePlanV1?, editor: EditorViewModel) throws {
        let selection = try selection(path: path, editor: editor)
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
              let wanted = selection.references, let plan,
              plan == StoryboardSketchReferences.plan(shotID: selection.shotID, wanted: wanted, capacity: plan.maxReferenceImages) else {
            throw changed()
        }
        let board = try PlanningWriterIO.sketchedStoryboard(dataRoot: root)
        try PipelineStoryboardSketchAssignments.requireGeneratedReplacement(board, momentID: selection.momentID, dataRoot: root)
        guard try momentPlan(shotID: selection.shotID, momentID: selection.momentID,
            pronounCharacters: selection.pronounCharacters ?? [:], board: board, dataRoot: root).references == wanted else {
            throw GateBlocked("A reference of this sketch changed after it was prepared. Compile the moment again.")
        }
    }

    /// Another model may take fewer references, so its hints follow its own plan; every other compiler input stays equal.
    nonisolated private static func isSameRequest(_ desired: ProductionCompiledPromptStore.Record,
                                                  _ actual: ProductionCompiledPromptStore.Record,
                                                  plan: FrameReferencePlanV1?) throws -> Bool {
        guard let plan else { return desired.sourceIR == actual.sourceIR }
        return try ProductionCompiledPromptStore.imageIRWithoutReferences(desired.sourceIR)
            == ProductionCompiledPromptStore.imageIRWithoutReferences(actual.sourceIR)
            && ProductionCompiledPromptStore.imageReferenceText(actual.sourceIR) == PromptComposer.sketchReferenceText(plan.bindings)
    }

    nonisolated private static func submittedPlan(_ input: GenerationInput, selection: CompileSelection) throws -> FrameReferencePlanV1? {
        guard let wanted = selection.references else { return nil }
        guard let plan = input.frameReferencePlan, plan.isExecutable,
              plan == StoryboardSketchReferences.plan(shotID: selection.shotID, wanted: wanted, capacity: plan.maxReferenceImages) else {
            throw changed()
        }
        return plan
    }

    static func assign(media: MediaAsset, compilationPath: String, expectedFingerprint: String,
                       editor: EditorViewModel) throws -> StoryboardBundleSnapshot {
        let access = try access(editor: editor)
        let root = access.dataRoot
        let home = FrameInventory.projectHome(of: root)
        let (selection, desired) = try requireSelection(path: compilationPath, editor: editor)
        let board = try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false)
        guard board.fingerprint == expectedFingerprint, media.type == .image, media.generationStatus == .none,
              editor.mediaAssets.contains(where: { $0 === media }), let input = media.generationInput,
              let packageID = input.generationPackageID else { throw changed() }
        try PipelineStoryboardSketchAssignments.requireGeneratedReplacement(
            PlanningWriterIO.sketchedStoryboard(dataRoot: root), momentID: selection.momentID, dataRoot: root)
        let completed = try GenerationOutputReceipt.load(assetID: media.id, home: home)
        try requireGeneratedAfterBibleApproval(completed, dataRoot: root)
        let package = try GenerationPackageV1.load(id: packageID, home: home)
        guard completed.input == GenerationPackageV1.normalized(input), completed.modality == "image",
              package.payload.modality == "image", package.payload.outputCount == 1,
              package.payload.binding.projectKey == selection.projectKey, package.payload.binding.shotId == "none" else { throw changed() }
        guard let generatedFor = completed.input.storyboardCompileReceipt else { throw changed() }
        try requireSameMoment(recordedSelection(path: generatedFor, dataRoot: root), selection, isAssigned: false)
        let plan = try submittedPlan(completed.input, selection: selection)
        let actualPath = try ProductionCompiledPromptStore.path(binding: package.payload.binding,
            modelID: package.payload.target.modelId, text: package.payload.prompt)
        let actualRef = try PlanningWriterIO.reference(actualPath, id: "sketch-compiled-image",
            role: "host.production-compiled-prompt", dataRoot: root)
        let actual = try ProductionCompiledPromptStore.load(actualRef, dataRoot: root)
        guard try isSameRequest(desired, actual, plan: plan), actual.modality == "image", actual.binding.projectKey == selection.projectKey,
              actual.text == package.payload.prompt, actual.modelID == package.payload.target.modelId else { throw changed() }
        let source = try ProjectLocalFile.requireHash(completed.output.sha256, at: completed.output.path, dataRoot: home)
        guard source.standardizedFileURL == media.url.standardizedFileURL else { throw changed() }
        _ = try FrameRasterizer.loadImage(at: source)
        try ImageVerdictReview.load(dataRoot: root).requireSketch(sha256: completed.output.sha256, mediaID: media.id,
            shotID: selection.shotID, momentID: selection.momentID)
        let imageBytes = try Data(contentsOf: source)
        let imagePath = try ProductionOutputNamespace.outputPath(area: "storyboard/sketches",
            leaf: UUID().uuidString.lowercased() + "." + source.pathExtension.lowercased(), dataRoot: root)
        let image = PlanningWriterIO.reference(imagePath, id: "sketch-" + completed.output.sha256,
            role: "core.storyboard-sketch", bytes: imageBytes)
        let selectionRef = try PlanningWriterIO.reference(compilationPath, id: (compilationPath as NSString).lastPathComponent,
            role: "host.storyboard-sketch-compilation", dataRoot: root)
        let outputReceipt = try PlanningWriterIO.reference(GenerationOutputReceipt.path(assetID: media.id),
            id: "generated-output-" + media.id, role: "host.generation-output-receipt", dataRoot: home)
        let promptBytes = Data(actual.text.utf8)
        let promptPath = "storyboard/compiled-prompts/" + FileDigest.sha256(of: promptBytes) + ".txt"
        let promptRef = PlanningWriterIO.reference(promptPath, id: "sketch-prompt-" + FileDigest.sha256(of: promptBytes),
            role: "core.compiled-image-prompt", bytes: promptBytes)
        let evidence = try PipelineGenerationEvidenceSnapshot.capture(completed: completed, receipt: outputReceipt, home: home, area: .storyboard)
        let inputs = [selectionRef, selection.script, selection.compiled, actualRef] + evidence.references
        let receipt = GenerationReceipt(schema: "storyboard-sketch-generation/v1", projectKey: selection.projectKey,
            shotID: selection.shotID, momentID: selection.momentID, intentSHA256: selection.intentSHA256,
            framingSHA256: selection.framingSHA256, selection: selectionRef, outputReceipt: evidence.outputReceipt,
            image: image, compiled: actualRef, inputs: inputs)
        let receiptBytes = try PlanningWriterIO.json(receipt)
        let receiptID = FileDigest.sha256(of: receiptBytes)
        let receiptPath = "storyboard/sketch-generation-receipts/\(receiptID).v1.json"
        let receiptRef = PlanningWriterIO.reference(receiptPath, id: receiptID,
            role: "host.storyboard-sketch-generation", bytes: receiptBytes)
        let proof = StoryboardSketchProofV1(projectID: board.storyboard.header.projectID,
            shotID: selection.shotID, momentID: selection.momentID, intentSHA256: selection.intentSHA256,
            framingSHA256: selection.framingSHA256, image: image,
            source: .generated(modelID: actual.modelID, compiledPrompt: promptRef,
                providerRequestID: completed.providerRequestID, generationEventID: media.id,
                generationReceipt: receiptRef, inputs: inputs))
        let proofBytes = try PlanningWriterIO.json(proof)
        let proofPath = try StoryboardSketchProofV1.path(id: FileDigest.sha256(of: proofBytes))
        let asset = StoryboardTimingV1.SketchAsset(image: image, proof: PlanningWriterIO.reference(proofPath,
            id: proofIDPrefix + receiptID, role: "core.storyboard-sketch-proof", bytes: proofBytes))
        var files: [(path: String, bytes: Data)] = [(imagePath, imageBytes), (receiptPath, receiptBytes), (proofPath, proofBytes)] + (try evidence.unpublishedFiles(dataRoot: root))
        if FileManager.default.fileExists(atPath: root.appendingPathComponent(promptPath).path) {
            _ = try ProjectLocalFile.requireHash(promptRef.sha256, at: promptPath, dataRoot: root)
        } else { files.append((promptPath, promptBytes)) }
        return try PipelineStoryboardSketchAssignments.publish(shotID: selection.shotID, momentID: selection.momentID,
            asset: asset, files: files, expectedFingerprint: expectedFingerprint, access: access)
    }

    /// An image made before the current Bible approval has no approved anchors, even with an identical prompt.
    private static func requireGeneratedAfterBibleApproval(_ completed: GenerationOutputReceipt, dataRoot: URL) throws {
        let gates = try YAMLArtifactStore(dataRoot: dataRoot).load(Gates.self, at: PipelineLayout.gatesFile)
        guard let approvedAt = gates.get("bible").approvedAt.flatMap({ ISO8601DateFormatter().date(from: $0) }),
              let submitted = completed.spendEvents.first(where: { $0.kind == .submitted })?.createdAt, submitted >= approvedAt else {
            throw GateBlocked("This image was generated before the current Bible approval. Generate the sketch again with the approved Bible.")
        }
    }

    /// The generation receipt a generated sketch's proof is named after; nil for a proof of another origin.
    nonisolated static func generationReceipt(ofProofID id: String, dataRoot: URL) -> GenerationReceipt? {
        guard id.hasPrefix(proofIDPrefix) else { return nil }
        let receiptID = String(id.dropFirst(proofIDPrefix.count))
        guard receiptID.count == 64, receiptID.allSatisfy(\.isHexDigit) else { return nil }
        return try? PlanningWriterIO.read(GenerationReceipt.self,
            at: "storyboard/sketch-generation-receipts/\(receiptID).v1.json", dataRoot: dataRoot)
    }

    nonisolated private static let proofIDPrefix = "sketch-proof-"

    /// Returns the request that made the sketch.
    @discardableResult
    nonisolated static func requireGenerated(_ proof: StoryboardSketchProofV1, dataRoot: URL) throws -> GenerationInput {
        guard case .generated(let model, let prompt, let request, let event, let receiptRef, let inputs) = proof.source else { throw changed() }
        let receipt = try PlanningWriterIO.read(GenerationReceipt.self, at: receiptRef.path, dataRoot: dataRoot)
        _ = try ProjectLocalFile.requireHash(receiptRef.sha256, at: receiptRef.path, dataRoot: dataRoot)
        let home = FrameInventory.projectHome(of: dataRoot)
        guard receiptRef.path == "storyboard/sketch-generation-receipts/" + FileDigest.sha256(of: try PlanningWriterIO.json(receipt)) + ".v1.json",
              receipt.schema == "storyboard-sketch-generation/v1", ProjectIdentity.recognizesEvidence(of: receipt.projectKey, in: home),
              receipt.shotID == proof.shotID, receipt.momentID == proof.momentID,
              receipt.intentSHA256 == proof.intentSHA256, receipt.framingSHA256 == proof.framingSHA256,
              receipt.image == proof.image, receipt.inputs == inputs,
              inputs.contains(receipt.selection), inputs.contains(receipt.outputReceipt), inputs.contains(receipt.compiled) else { throw changed() }
        for reference in inputs { _ = try ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: dataRoot) }
        let selection = try PlanningWriterIO.read(CompileSelection.self, at: receipt.selection.path, dataRoot: dataRoot)
        guard receipt.selection.path == "storyboard/sketch-compilations/" + FileDigest.sha256(of: try PlanningWriterIO.json(selection)) + ".v1.json",
              inputs.contains(selection.compiled), inputs.contains(selection.script) else { throw changed() }
        let desired = try ProductionCompiledPromptStore.load(selection.compiled, dataRoot: dataRoot)
        let actual = try ProductionCompiledPromptStore.load(receipt.compiled, dataRoot: dataRoot)
        let completed = try GenerationOutputReceipt.load(assetID: event, home: home)
        if let generatedFor = completed.input.storyboardCompileReceipt {
            try requireSameMoment(recordedSelection(path: generatedFor, dataRoot: dataRoot), selection, isAssigned: true)
        }
        guard selection.schema == "storyboard-sketch-compilation/v1", selection.projectKey == receipt.projectKey,
              selection.shotID == proof.shotID, selection.momentID == proof.momentID,
              selection.intentSHA256 == proof.intentSHA256, selection.framingSHA256 == proof.framingSHA256,
              try isSameRequest(desired, actual, plan: submittedPlan(completed.input, selection: selection)), actual.modelID == model, completed.providerRequestID == request,
              completed.input.prompt == actual.text, completed.input.model == model,
              completed.output.sha256 == proof.image.sha256,
              try Data(contentsOf: ProjectLocalFile.requireHash(prompt.sha256, at: prompt.path, dataRoot: dataRoot)) == Data(actual.text.utf8) else { throw changed() }
        let originalReceipt = try PlanningWriterIO.reference(GenerationOutputReceipt.path(assetID: event),
            id: "generated-output-" + event, role: "host.generation-output-receipt", dataRoot: home)
        let evidence = try PipelineGenerationEvidenceSnapshot.requireReferences(originals: [originalReceipt, completed.package, completed.output],
            inputs: inputs, home: home, dataRoot: dataRoot, area: .storyboard)
        let package = try GenerationPackageV1.load(id: completed.package.id, home: home)
        guard package.payload.binding == actual.binding, package.payload.generationInput == completed.input,
              package.payload.binding.projectKey == receipt.projectKey, package.payload.modality == "image",
              receipt.outputReceipt == evidence[0] else { throw changed() }
        return completed.input
    }

    /// The same image request can serve two moments; an output belongs only to the moment and story steps it was generated for.
    nonisolated static func requireSameMoment(_ generated: CompileSelection, _ target: CompileSelection, isAssigned: Bool) throws {
        // Compilations recorded before story steps were part of them prove only their moment: enough for a sketch that was
        // already assigned with one, not for a new assignment.
        let sameActions = generated.actionsSHA256 == target.actionsSHA256 || (isAssigned && generated.actionsSHA256 == nil)
        // A value without the resolved holder is not comparable; the request text decides there.
        let resolved = [generated.shownSHA256, target.shownSHA256].compactMap { $0 }.filter(PipelineStoryboardSketchAssignments.isResolved)
        guard generated.projectKey == target.projectKey, generated.shotID == target.shotID, generated.momentID == target.momentID,
              sameActions, resolved.count < 2 || resolved[0] == resolved[1] else {
            throw GateBlocked("This image was generated for another Storyboard moment or story action. Generate this moment's own sketch, then assign it.")
        }
    }

    nonisolated static func recordedSelection(path: String, dataRoot: URL) throws -> CompileSelection {
        let value = try PlanningWriterIO.read(CompileSelection.self, at: path, dataRoot: dataRoot)
        guard path == "storyboard/sketch-compilations/" + FileDigest.sha256(of: try PlanningWriterIO.json(value)) + ".v1.json" else { throw changed() }
        return value
    }

    /// A compilation of an earlier build that lacks one of these values is compiled again before it is sent or assigned.
    nonisolated static func requestIsCurrent(_ value: CompileSelection, actionsSHA256: String, shownSHA256: String?) -> Bool {
        value.actionsSHA256 == actionsSHA256 && value.shownSHA256 == shownSHA256
    }

    private static func requireSelection(path: String, editor: EditorViewModel) throws -> (CompileSelection, ProductionCompiledPromptStore.Record) {
        let access = try access(editor: editor)
        let value = try PlanningWriterIO.read(CompileSelection.self, at: path, dataRoot: access.dataRoot)
        let bytes = try PlanningWriterIO.json(value)
        guard path == "storyboard/sketch-compilations/" + FileDigest.sha256(of: bytes) + ".v1.json",
              value.schema == "storyboard-sketch-compilation/v1", value.workflow == access.workflow,
              value.projectKey == editor.projectId, value.projectKey == ProjectIdentity.existingUUID(for: FrameInventory.projectHome(of: access.dataRoot)) else { throw changed() }
        let board = try PlanningWriterIO.storyboard(dataRoot: access.dataRoot, requireVisuals: false)
        guard let shot = board.timing.shots.first(where: { $0.id == value.shotID }),
              let moment = shot.moments.first(where: { $0.id == value.momentID }),
              FileDigest.sha256(of: Data(moment.intent.utf8)) == value.intentSHA256,
              try shot.framing.fingerprint() == value.framingSHA256,
              try requestIsCurrent(value, actionsSHA256: PipelineStoryboardSketchAssignments.actionsSHA256(shot, in: board),
                shownSHA256: PipelineStoryboardSketchAssignments.shownSHA256(momentID: moment.id, board: board, dataRoot: access.dataRoot)),
              board.storyboard.header.inputs.contains(value.script) else { throw changed() }
        let record = try ProductionCompiledPromptStore.load(value.compiled, dataRoot: access.dataRoot)
        guard record.modality == "image", record.binding.projectKey == value.projectKey, record.shotID == "none" else { throw changed() }
        return (value, record)
    }

    private static func access(editor: EditorViewModel) throws -> PipelinePlanningWriteAccess {
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { throw changed() }
        return try PipelinePlanningWriteAccess(dataRoot: root, declaration: .init(packName: editor.declaredPluginName,
            binding: editor.declaredPluginBinding, productionContract: editor.declaredProductionContract), phase: "shotlist")
    }

    nonisolated private static func changed() -> GateBlocked {
        GateBlocked("Compile the current Storyboard moment, generate its approved image request, then assign that exact completed output. The shot, framing, source or request changed.")
    }
}
