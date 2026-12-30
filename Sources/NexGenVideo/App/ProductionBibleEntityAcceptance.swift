import AppKit
import NexGenEngine

@MainActor
enum ProductionBibleEntityAcceptance {
    static let performerID = "owner_performer"
    static let ensembleID = "owner_ensemble"
    static let propID = "owner_prop"
    private static func locationID(_ index: Int) -> String { "owner_viewer_location_\(index)" }

    static func prepareAndInspect(context: ProductionPlanningAcceptanceFixture.Context,
                                  generation: ProductionV2GenerationAcceptance,
                                  driver: ProductionVisualSourcesDriver) async throws {
        let editor = context.editor, root = context.dataRoot, window = driver.window, output = driver.output
        guard editor.projectState?.nextPhaseName == "bible", let home = editor.workingRoot,
              let session = editor.agentService.currentSessionId,
              let projectKey = editor.projectId, !projectKey.isEmpty else { throw failed("The actual Bible phase and conversation must be current.") }
        let original = try await Task.detached {
            let bytes = try Data(contentsOf: ProjectLocalFile.resolve(PipelineLayout.bibleFile, dataRoot: root))
            try bytes.write(to: output.appendingPathComponent("bible-typed-before.yaml"))
            return try decodedBible(bytes)
        }.value
        let sheet = try await generateSheet(context: context, generation: generation, driver: driver, session: session)
        var assigned: [String: CanonicalArtifactReferenceV1] = [:]
        for id in OwnerFlowData.typedEntityIDs {
            let path = try OwnerFlowData.typedSheetPath(id, dataRoot: root)
            try await ProductionPlanningAcceptanceFixture.run("copy_project_file", args: ["media": sheet.id, "to": path], in: context)
            assigned[id] = .init(id: sheet.id, role: sheet.role, path: path, sha256: sheet.sha256)
        }
        var candidate = try OwnerFlowData.typedEntities(adding: assigned.mapValues(\.path), to: original)
        if let question = editor.generatedImageQuestion {
            for (index, name) in OwnerFlowData.locationNames.enumerated() {
                var sheets: [String: String] = [:]
                for output in question.outputs where output.subject?.name == name {
                    guard let view = output.subject?.view else { throw failed("The generated sheet lost its typed view.") }
                    let path = try ProductionOutputNamespace.outputPath(area: "bible", leaf: "location-\(index)-" + view + ".png", dataRoot: root)
                    try await ProductionPlanningAcceptanceFixture.run("copy_project_file", args: ["media": output.id, "to": path], in: context)
                    sheets[view] = path
                }
                candidate.locations.append(try Location(id: locationID(index), name: name,
                    visualPrompt: "Controlled location-sheet navigation fixture.", referenceImages: sheets.keys.sorted().compactMap { sheets[$0] }, sheets: sheets))
            }
        }
        try ImageVerdictFixture.saveMatches(path: sheet.path, subjects: [
            .init(kind: .character, entityID: performerID, name: "Reference performer", view: "front"),
            .init(kind: .ensemble, entityID: ensembleID, name: "Reference ensemble", view: "group_wide"),
            .init(kind: .prop, entityID: propID, name: "Reference prop", view: "front")], dataRoot: root)
        try await ProductionPlanningAcceptanceFixture.run("write_bible", args: ProductionBibleToolFixture.arguments(candidate), in: context)
        let stored = try await Task.detached {
            let value = try decodedBible(Data(contentsOf: ProjectLocalFile.resolve(PipelineLayout.bibleFile, dataRoot: root)))
            try PipelineProductionAssetEvidence.requireBible(value, dataRoot: root)
            return value
        }.value
        guard stored.characters == candidate.characters, stored.ensembles == candidate.ensembles,
              stored.props == candidate.props, stored.locations == candidate.locations,
              Array(stored.locations.prefix(original.locations.count)) == original.locations,
              stored.look == original.look, stored.notes == original.notes else { throw failed("The canonical writer changed typed entities or the existing Look.") }
        try await ProductionV2PlanningAcceptance.selectPhase("bible", context: context, driver: driver)
        let previousMenu = NSApp.mainMenu
        defer { NSApp.mainMenu = previousMenu }
        NSApp.mainMenu = MainMenuBuilder.buildMenu()
        var entities: [[String: Any]] = []
        for (section, kind, id, view) in [("Characters", BibleEntityKind.character, performerID, "front"),
                                         ("Ensembles", .ensemble, ensembleID, "group_wide"),
                                         ("Props", .prop, propID, "front")] {
            try await driver.choice("bible.section", title: section, titles: BiblePanelView.Section.allCases.map(\.rawValue), in: window)
            if editor.inspectorPanelVisible { try await AppNativeMenuAcceptance.choose(["View", "Inspector"], in: window, driver: driver) }
            try await driver.wait("Inspector hidden before typed selection") { !editor.inspectorPanelVisible }
            guard let sheet = assigned[id] else { throw failed("The typed sheet has no canonical assignment.") }
            let ref = BibleEntityRef(kind: kind, id: id)
            let inspectorBefore = editor.inspectorPanelVisible
            try await driver.click("bible.entity.select." + kind.rawValue + "." + id, in: window)
            try await driver.wait("typed Bible entity inspected") { editor.inspectedObject == .entity(ref) && editor.inspectorPanelVisible && editor.bible?.entity(ref) != nil }
            let inspectorAfter = editor.inspectorPanelVisible
            let probe = "bible.sheet." + kind.rawValue + "." + id + "." + view
            try await driver.reveal(probe, in: window)
            guard driver.text(probe, in: window) == sheet.path else { throw failed("The visible sheet points at a different canonical image.") }
            let image = ProductionImage(id: ref.compositeID + "/" + view, home: home, root: root,
                path: sheet.path, title: "Reference", group: ref.compositeID, sha256: sheet.sha256, object: .entity(ref))
            try await ProductionImageViewerAcceptance.inspect(control: probe, image: image, driver: driver,
                in: window, checkPixels: kind == .character, captureLabel: "typed-bible-" + kind.rawValue)
            guard editor.inspectedObject == .entity(ref) else { throw failed("Source traversal lost the typed originating entity.") }
            let retainedImage = "bible-typed-source-" + kind.rawValue + ".png"
            try await Task.detached {
                try Data(contentsOf: ProjectLocalFile.requireHash(sheet.sha256, at: sheet.path, dataRoot: root))
                    .write(to: output.appendingPathComponent(retainedImage), options: .atomic)
            }.value
            entities.append(["retainedImage": retainedImage, "kind": kind.rawValue, "id": id, "view": view, "path": sheet.path, "sha256": sheet.sha256,
                "previewID": image.id, "inspectorVisibleBefore": inspectorBefore, "inspectorVisibleAfter": inspectorAfter])
        }
        try await ProductionGeneratedImagesAcceptance.inspectAssigned(context: context, driver: driver)
        // The inspection restored the window size and text scale just now; the section control moves until the panel has settled.
        try await driver.waitForPresentation(of: window, control: "bible.section") { !editor.agentService.isStreaming }
        try await driver.choice("bible.section", title: "Look", titles: BiblePanelView.Section.allCases.map(\.rawValue), in: window)
        if editor.inspectorPanelVisible { try await AppNativeMenuAcceptance.choose(["View", "Inspector"], in: window, driver: driver) }
        try await driver.wait("Inspector hidden before Look selection") { !editor.inspectorPanelVisible }
        let lookInspectorBefore = editor.inspectorPanelVisible
        try await driver.click("bible.look.select", in: window)
        try await driver.wait("Look selection opens its actual Inspector") { editor.inspectedObject == .look && editor.inspectorPanelVisible }
        let lookInspectorAfter = editor.inspectorPanelVisible
        try driver.capture("typed-bible-look", target: window)
        let bibleBytes = try await Task.detached { try Data(contentsOf: ProjectLocalFile.resolve(PipelineLayout.bibleFile, dataRoot: root)) }.value
        let evidence: [String: Any] = ["schema": "nexgenvideo/bible-typed-native-evidence/1", "status": "source-only-pending", "entities": entities,
            "bibleSHA256": FileDigest.sha256(of: bibleBytes), "bibleFile": "bible-typed-source.yaml",
            "beforeSHA256": try FileDigest.sha256(of: output.appendingPathComponent("bible-typed-before.yaml")),
            "look": try ProductionPlanningAcceptanceFixture.object(stored.look), "lookInspectorVisibleBefore": lookInspectorBefore, "lookInspectorVisibleAfter": lookInspectorAfter,
            "referenceImage": "bible-typed-reference.png", "provider": "isolated HTTP through real compile/package/output receipt",
            "humanIdentityQualityClaim": false, "projectKey": projectKey, "imageQuestionBatch": true]
        try bibleBytes.write(to: driver.output.appendingPathComponent("bible-typed-source.yaml"))
        try await Task.detached {
            try Data(contentsOf: ProjectLocalFile.requireHash(sheet.sha256, at: sheet.path, dataRoot: root))
                .write(to: output.appendingPathComponent("bible-typed-reference.png"))
        }.value
        try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys])
            .write(to: driver.output.appendingPathComponent("bible-typed-evidence.json"))
        try driver.record("native typed Bible entities and source traversal", fields: evidence)
    }

    private static func generateSheet(context: ProductionPlanningAcceptanceFixture.Context,
        generation: ProductionV2GenerationAcceptance, driver: ProductionVisualSourcesDriver, session: UUID) async throws -> CanonicalArtifactReferenceV1 {
        let editor = context.editor, root = context.dataRoot, output = driver.output
        guard let home = editor.workingRoot else { throw failed("The source project closed.") }
        try await generation.discoverImages(driver: driver)
        let model = "fal-ai/flux/schnell"
        let bytes = try await Task.detached {
            let design = try YAMLArtifactStore(dataRoot: root).load(ProductionDesign.self, at: PipelineLayout.productionDesignFile)
            guard let ref = design.refs.first else { throw failed("The controlled image fixture is missing.") }
            return try Data(contentsOf: ProjectLocalFile.resolve(ref.path, dataRoot: root))
        }.value
        guard bytes.starts(with: Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) else { throw failed("The controlled image fixture must be an actual PNG.") }
        // The sheet differs from the look by one pixel, so each reference of a shot proves its own upload.
        let sheetBytes = try OwnerFlowData.distinctImage(from: bytes)
        let subjects: [(String, String)] = [
            ("Western main street", "wide"), ("Western main street", "reverse"),
            ("Western main street", "porch"), ("Western main street", "entrance"),
            ("Sheriff's office interior", "wide"), ("Sheriff's office interior", "desk"),
            ("Desert cliff at dusk", "wide")]
        let planned = try await Task.detached { try StoryContext.load(dataRoot: root).draft }.value
        guard let shot = planned.shots.first(where: { shot in
            OwnerFlowData.locationObligations.allSatisfy { wanted in
                shot.obligations.contains { $0.id == wanted.id && $0.kind == wanted.kind && $0.subject == wanted.subject && $0.required == wanted.required
                    && $0.allowedSkipReason == wanted.allowedSkipReason && StoryEvidenceV2.ownRequirement($0.requirement) == wanted.requirement }
            }
        }) else {
            throw failed("The approved Shot Planning does not ask for the controlled location sheets.")
        }
        try MusicvideoGenerationHTTP.installCover(endpoint: model, output: sheetBytes, count: subjects.count)
        var requests: [[String: Any]] = []
        var prompts: [String] = []
        for (name, view) in subjects {
            guard let obligation = shot.obligations.first(where: { $0.subject == name }) else { throw failed("No obligation asks for \(name).") }
            let compiled = try await ProductionStoryboardGenerationAcceptance.object("compile_prompt", args: ["intent":
                "A controlled red geometric shape reference on a pale plane for \(name), \(view); navigation fixture, not a location-quality claim.",
                "shotId": "none", "model": model, "referenceShotID": shot.shotID, "obligationID": obligation.id], context: context, session: session)
            guard let prompt = compiled["compiledPrompt"] as? String, let token = compiled["compileToken"] as? String else {
                throw failed("The actual image compiler returned no token.")
            }
            let isStreet = name == OwnerFlowData.locationNames[0]
            guard ["reads \"SALOON\"", "reads \"SHERIFF\""].allSatisfy({
                prompt.contains($0) == isStreet && obligation.requirement.contains($0) == isStreet
            }) else {
                throw failed("The plan and the prompt for \(name) do not carry exactly its planned signs.")
            }
            prompts.append(prompt)
            requests.append(["tool": "generate_image",
                "request": ["prompt": prompt, "compileToken": token, "shotId": "none", "model": model,
                    "expected": name + " · " + view, "referenceShotID": shot.shotID, "obligationID": obligation.id,
                    "referenceSubject": ["kind": "location", "name": name, "view": view],
                    "aspectRatio": "16:9", "numImages": 1, "name": name + " · " + view]])
        }
        _ = try await ProductionStoryboardGenerationAcceptance.result("prepare_generation_batch",
            args: ["requestID": UUID().uuidString, "items": requests], context: context, session: session)
        guard let batch = editor.generationBatchCoordinator.pending, batch.payload.phase == "bible",
              batch.payload.items.count == 7, MusicvideoGenerationHTTP.requests.isEmpty else { throw failed("The Bible images submitted before native approval.") }
        try await driver.wait("Bible image native approval") { driver.state("generation-batch.approve", in: driver.window) == true }
        try await driver.reveal("generation-batch.approve", in: driver.window)
        try driver.visible(["generation-batch.decline", "generation-batch.approve", "generation-batch.cost"], in: driver.window)
        try driver.capture("typed-bible-generation-approval", target: driver.window)
        try await driver.click("generation-batch.approve", in: driver.window)
        try await driver.wait("Bible image actual completion", seconds: 60) {
            guard let executions = try? GenerationBatchStore.load(id: batch.id, home: home).journal.executions else { return false }
            return executions.count == 7 && executions.allSatisfy { [.complete, .blocked, .failed, .canceled].contains($0.state) }
                && editor.generationBatchCoordinator.activeBatchID == nil && !editor.agentService.isStreaming
        }
        // The batch suspended this chat turn; the Bible phase settles only after the host follow-up turn.
        let followUpPrefix = "Host generation result: Generation batch " + batch.id + " "
        var followUpMessageID: UUID?
        try await driver.wait("Bible host follow-up turn finished", seconds: 30) {
            let service = editor.agentService
            guard service.currentSessionId == session else { return false }
            followUpMessageID = service.messages.last(where: { message in
                message.role == .user && message.hidden && message.blocks.contains { block in
                    if case .text(let text) = block { return text.hasPrefix(followUpPrefix) }
                    return false
                }
            })?.id
            return followUpMessageID != nil && !service.isStreaming
        }
        let loaded = try GenerationBatchStore.load(id: batch.id, home: home)
        let submitted = try MusicvideoGenerationHTTP.requests.filter { $0.method == "POST" }.map { request -> String in
            guard request.url == "https://queue.fal.run/" + model,
                  let body = try JSONSerialization.jsonObject(with: request.body) as? [String: Any],
                  let prompt = body["prompt"] as? String else { throw failed("Missing submitted image prompt.") }
            return prompt
        }
        guard loaded.journal.executions.count == 7, loaded.journal.executions.allSatisfy({ $0.state == .complete }),
              let id = loaded.journal.executions.first?.outputAssetIDs.first,
              submitted == prompts, MusicvideoGenerationHTTP.unexpectedRequests.isEmpty else { throw failed("The approved image did not complete through its actual adapter.") }
        let receipt = try GenerationOutputReceipt.load(assetID: id, home: home)
        guard receipt.package.id == batch.payload.items.first?.package.id, receipt.output.sha256 == FileDigest.sha256(of: sheetBytes) else { throw failed("The Bible image lacks its actual package/output binding.") }
        let path = try ProductionOutputNamespace.outputPath(area: "bible", leaf: "typed-reference.png", dataRoot: root)
        try await ProductionPlanningAcceptanceFixture.run("copy_project_file", args: ["media": id, "to": path], in: context)
        try await Task.detached {
            try FileManager.default.copyItem(at: ProjectLocalFile.resolve(GenerationOutputReceipt.path(assetID: id), dataRoot: home),
                to: output.appendingPathComponent("bible-typed-generation-receipt.json"))
            try FileManager.default.copyItem(at: ProjectLocalFile.requireHash(receipt.package.sha256, at: receipt.package.path, dataRoot: home),
                to: output.appendingPathComponent("bible-typed-generation-package.json"))
            try PlanningWriterIO.json(loaded.batch).write(to: output.appendingPathComponent("bible-typed-generation-batch.json"))
            try PlanningWriterIO.json(loaded.journal).write(to: output.appendingPathComponent("bible-typed-generation-journal.json"))
        }.value
        let httpRequests = MusicvideoGenerationHTTP.requests.map { ["method": $0.method, "url": $0.url, "bodyBase64": $0.body.base64EncodedString()] }
        try JSONSerialization.data(withJSONObject: httpRequests, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("bible-typed-http.json"))
        try driver.record("actual generated Bible reference", fields: ["assetID": id, "batchID": batch.id,
            "packageID": receipt.package.id, "imageSHA256": receipt.output.sha256, "path": path,
            "hostFollowUpMessageID": followUpMessageID?.uuidString ?? "", "liveProvider": false])
        try await ImageVerdictFixture.recordMatches(try zip(subjects, loaded.journal.executions).map { subject, execution -> (media: String, subject: ImageVerdictV1.Subject) in
            guard let media = execution.outputAssetIDs.first, let index = OwnerFlowData.locationNames.firstIndex(of: subject.0) else {
                throw failed("A requested location sheet has no output.")
            }
            return (media, ImageVerdictV1.Subject(kind: .location, entityID: locationID(index), name: subject.0, view: subject.1))
        }, in: context)
        try await ProductionGeneratedImagesAcceptance.inspectQuestion(batchID: batch.id, context: context,
            driver: driver, session: session)
        try await ProductionGeneratedImagesAcceptance.walkBatchPictures(batchID: batch.id, context: context, driver: driver)
        return .init(id: id, role: "bible.reference", path: path, sha256: receipt.output.sha256)
    }

    static func captureBeforeSave(editor: EditorViewModel, output: URL) async throws {
        guard let home = editor.workingRoot, let root = DataRootResolver.dataRoot(of: home),
              let projectKey = editor.projectId, !projectKey.isEmpty else { throw failed("The Bible has no current data root and identity before Save.") }
        try await Task.detached {
            let bytes = try Data(contentsOf: ProjectLocalFile.resolve(PipelineLayout.bibleFile, dataRoot: root))
            let inspected = try decodedBible(Data(contentsOf: output.appendingPathComponent("bible-typed-source.yaml")))
            let current = try decodedBible(bytes)
            guard sameTypedContent(current, inspected) else { throw failed("The inspected typed Bible changed before Save. Inspect the current assignments again.") }
            try bytes.write(to: output.appendingPathComponent("bible-typed-pre-save.yaml"))
            try JSONSerialization.data(withJSONObject: ["projectKey": projectKey, "bibleSHA256": FileDigest.sha256(of: bytes)], options: [.sortedKeys])
                .write(to: output.appendingPathComponent("bible-typed-pre-save.json"))
        }.value
    }

    static func requireReopened(editor: EditorViewModel, output: URL) async throws {
        guard let home = editor.workingRoot, let root = DataRootResolver.dataRoot(of: home),
              let projectKey = editor.projectId, !projectKey.isEmpty else { throw failed("The reopened Bible has no actual data root and project identity.") }
        let references = [BibleEntityRef(kind: .character, id: performerID),
                          .init(kind: .ensemble, id: ensembleID), .init(kind: .prop, id: propID)]
        let bytes = try await Task.detached {
            let before = try Data(contentsOf: output.appendingPathComponent("bible-typed-pre-save.yaml"))
            let expected = try JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("bible-typed-pre-save.json"))) as? [String: String]
            guard expected?["projectKey"] == projectKey, expected?["bibleSHA256"] == FileDigest.sha256(of: before) else { throw failed("The exact pre-Save project/Bible binding changed.") }
            let after = try Data(contentsOf: ProjectLocalFile.resolve(PipelineLayout.bibleFile, dataRoot: root))
            guard after == before else { throw failed("Save and reopen changed the typed canonical Bible.") }
            let bible = try decodedBible(after)
            try PipelineProductionAssetEvidence.requireBible(bible, dataRoot: root)
            let inspected = try decodedBible(Data(contentsOf: output.appendingPathComponent("bible-typed-source.yaml")))
            guard sameTypedContent(bible, inspected) else { throw failed("The reopened Bible differs from the inspected typed assignments.") }
            let imageSHA = try FileDigest.sha256(of: output.appendingPathComponent("bible-typed-reference.png"))
            for reference in references {
                let sheets: [String: String]
                switch (reference.kind, bible.lookupId(reference.id)) {
                case (.character, .character(let value)?): sheets = value.sheets
                case (.ensemble, .ensemble(let value)?): sheets = value.sheets
                case (.prop, .prop(let value)?): sheets = value.sheets
                default: throw failed("The reopened Bible lost a typed entity.")
                }
                guard !sheets.isEmpty else { throw failed("The reopened typed entity lost its sheet.") }
                for path in sheets.values { _ = try ProjectLocalFile.requireHash(imageSHA, at: path, dataRoot: root) }
            }
            try after.write(to: output.appendingPathComponent("bible-typed-reopened.yaml"))
            return after
        }.value
        try JSONSerialization.data(withJSONObject: ["projectKey": projectKey, "bibleSHA256": FileDigest.sha256(of: bytes),
            "file": "bible-typed-reopened.yaml"], options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("bible-typed-reopened.json"))
    }

    nonisolated private static func decodedBible(_ bytes: Data) throws -> Bible {
        guard let yaml = String(data: bytes, encoding: .utf8) else { throw failed("The retained Bible is not UTF-8 YAML.") }
        return try YAMLCoding.decode(Bible.self, from: yaml)
    }

    nonisolated private static func sameTypedContent(_ value: Bible, _ expected: Bible) -> Bool {
        value.characters == expected.characters && value.ensembles == expected.ensembles && value.props == expected.props
            && value.locations == expected.locations && value.look == expected.look && value.notes == expected.notes
    }

    nonisolated private static func failed(_ text: String) -> GateBlocked { GateBlocked("Typed Bible acceptance: " + text) }
}
