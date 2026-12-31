import AppKit
import NexGenEngine

@MainActor
enum ModelChoiceOwnerAcceptance {
    static let recommended = "fal-ai/nano-banana-2/edit"
    static let current = "fal-ai/gpt-image-2.5/flare/edit"
    static let reason = "It preserves the subject while changing the lighting."

    static func entries() -> [CatalogEntry] {
        let caps = ImageCaps(resolutions: nil, aspectRatios: ["1:1"], qualities: nil,
            supportsImageReference: true, requiresImageReference: true, maxImages: 1)
        let models = [(recommended, "Nano Banana 2"), (current, "GPT Image 2.5 Flare"),
            ("fal-ai/flux-pro/kontext", "FLUX Kontext"),
            ("fal-ai/gpt-image-2.5/sunburst/edit", "GPT Image 2.5 Sunburst"),
            ("fal-ai/gemini-25-flash-image/edit", "Nano Banana Edit"), ("fal-ai/nano-banana-pro/edit", "Nano Banana Edit")]
        return models.map { id, name in
            CatalogEntry(id: id, kind: .image, displayName: name, allowedEndpoints: [id], responseShape: .images,
                uiCapabilities: .image(caps), creditsPerImage: id == recommended ? ["standard": 4, "large": 8] : nil,
                offers: [ProviderOffer(provider: .fal, providerRef: id)])
        }
    }

    static func run(output: URL, scale: Double) async throws -> [String: Any] {
        guard WorkspaceUIAcceptance.isRequested else { throw GateBlocked("Explicit native model acceptance is required.") }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let catalog = ModelCatalog(); catalog.load(entries: entries()); catalog.setDiscovered([.fal: entries()])
        let runtime = Runtime()
        let service = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeAdapterFactory: { _ in runtime }, runtimeReadinessOverride: { nil },
            runtimeHostContextOverride: { .hostOwned(tools: []) }, toolExecutorFactory: { editor in
                executor(editor: editor, catalog: catalog)
            })
        var result: [String: Any] = [:]
        let context = try await ProductionPlanningAcceptanceFixture.makeScript(agentService: service,
            beforeBriefApproval: { context in
                result = try await exercise(context: context, service: service, runtime: runtime, catalog: catalog, output: output, scale: scale)
            })
        defer { context.document.close(); service.cancel() }
        return result
    }

    private static func exercise(context: ProductionPlanningAcceptanceFixture.Context, service: AgentService,
                                 runtime: Runtime, catalog: ModelCatalog, output: URL, scale: Double) async throws -> [String: Any] {
        let editor = context.editor
        NSDocumentController.shared.addDocument(context.document); context.document.showWindows()
        guard let window = context.document.windowControllers.first?.window else { throw GateBlocked("The actual Production window did not open.") }
        window.setContentSize(AppTheme.Window.projectMin); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        editor.revealReviewSurface(for: "brief")
        editor.inspectorPanelVisible = true; editor.mediaPanelVisible = true
        editor.setPreferredModel(current, for: .imageEdit)
        guard let sessionID = service.currentSessionId else {
            throw GateBlocked("The project did not create its model-choice session.")
        }
        let executor = executor(editor: editor, catalog: catalog)
        let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "native-model-choice")
        do {
            let viewport = try ProductionV2OwnerAcceptance.actualViewport(window)
            guard viewport["textScale"] == scale else { throw GateBlocked("The native model picker uses a different interface scale.") }
            let briefScreenshot = try await captureBriefQuestion(context: context, window: window, output: output, session: sessionID)
            func propose(_ model: String) throws -> AgentDialog {
                _ = try executor.proposeModel(editor, ["task": "image_edit", "model": ModelCatalog.deriveLogicalId(model), "reason": reason], origin: .inAppChat(sessionID: sessionID))
                guard let dialog = service.pendingDialog else { throw GateBlocked("propose_model did not present its actual dialog.") }
                return dialog
            }
            try await executor.awaitModelIndex()
            let dialog = try propose(recommended)
            try await driver.wait("native model shortlist") { driver.text("agent.model.row." + recommended, in: window) != nil }
            guard let content = window.contentView else { throw GateBlocked("The model choice has no document content.") }
            let panels = WorkspaceUIAcceptance.visiblePanelFrames(in: content)
            guard WorkspaceUIAcceptance.narrowProductionWidthsAreValid(panels) else {
                throw GateBlocked("The model shortlist must be usable with both side columns visible.")
            }
            let firstTurn = runtime.turns.count
            guard case .modelChoice(_, let rows, let shortlist) = dialog.sections[0].kind,
                  shortlist.count == 4, shortlist.first == recommended,
                  Set(rows.map(\.title)).count == entries().count,
                  let alternate = rows.first(where: { !shortlist.contains($0.id) && $0.title.hasPrefix("Nano Banana Edit") }),
                  let currentRow = rows.first(where: { $0.id == current }), currentRow.title.hasSuffix("(current)") else {
                throw GateBlocked("The actual model dialog lost its bounded recommendation, current marker or unique full list.")
            }
            let recommendation = driver.text("agent.model.row." + recommended, in: window) ?? ""
            guard recommendation.contains("Recommended"), recommendation.contains(reason),
                  recommendation.contains("from 4 credits per image"),
                  let strength = rows.first(where: { $0.id == recommended })?.strength, !strength.isEmpty,
                  recommendation.contains(strength) else { throw GateBlocked("The recommendation omitted its reason, catalog strength or unit price.") }
            let shortlistRows = renderedRows(in: window)
            guard shortlistRows.count == 4, shortlistRows.first?["id"] == recommended else {
                throw GateBlocked("The rendered shortlist is not four rows beginning with the recommendation.")
            }
            let before = try await savedPreferences(context)
            try before.write(to: output.appendingPathComponent("preferences-before.json"))
            try await driver.reveal("agent.model.row." + recommended, in: window)
            try driver.capture("shortlist", target: window)
            try await driver.click("agent.model.all", in: window, enabled: false)
            try await driver.wait("complete grouped model list") { renderedRows(in: window).count == entries().count }
            let fullRows = renderedRows(in: window)
            let families = renderedFamilies(in: window)
            guard families.count >= 3 else { throw GateBlocked("The full model list did not render its family disclosures.") }
            guard Set(fullRows.compactMap { $0["title"] }).count == entries().count,
                  fullRows.first(where: { $0["id"] == current })?["title"]?.hasSuffix("(current)") == true else {
                throw GateBlocked("The rendered full list repeats a title or loses the independent current marker.")
            }
            try driver.capture("full-list", target: window)
            try await driver.fill("agent.model.search", value: "Nano Banana Edit", in: window)
            // The still selected recommendation stays above the matches.
            try await driver.wait("unique searchable family rows") {
                renderedRows(in: window).count == 3
                    && driver.text("agent.model.row." + alternate.id, in: window) != nil
            }
            try await driver.reveal("agent.model.row." + alternate.id, in: window)
            guard driver.text("agent.model.row." + alternate.id, in: window)?.contains("Price unknown") == true else {
                throw GateBlocked("A runnable model with no price lost its explicit unknown-price label.")
            }
            let searchRows = renderedRows(in: window)
            guard searchRows.count == 3, searchRows.first?["id"] == recommended,
                  searchRows.dropFirst().allSatisfy({ $0["title"]?.hasPrefix("Nano Banana Edit") == true }) else {
                throw GateBlocked("Searching did not show the selected model and only the two distinct Nano Banana variants.")
            }
            try driver.capture("search", target: window)
            try await driver.click("agent.dialog.choice.model." + alternate.id, in: window, enabled: false)
            let selectedFullListID = service.dialogChoiceSelections["model"]?.first
            guard service.dialogChoiceSelections["model"] == [alternate.id], try editor.projectModelPreferences.encoded() == before else {
                throw GateBlocked("Selecting a full-list row committed a preference before confirmation.")
            }
            try await driver.fill("agent.model.search", value: "", in: window)
            try await driver.wait("current marker after model selection") { renderedRows(in: window).count == entries().count }
            let currentTitleAfterSelection = renderedRows(in: window).first { $0["id"] == current }?["title"]
            guard currentTitleAfterSelection == currentRow.title else { throw GateBlocked("Selecting a model moved the project's current marker.") }
            try await driver.reveal("agent.dialog.confirm", in: window)
            try driver.visible(["agent.dialog.confirm"], in: window)
            let oneTimeScope = driver.text("agent.dialog.choice.scope.this_time", in: window)
            try await driver.click("agent.dialog.confirm", in: window)
            try await driver.wait("one-time full-list model answer") { service.pendingDialog == nil && !service.isStreaming }
            let model = ModelCatalog.deriveLogicalId(alternate.id)
            guard runtime.turns.count == firstTurn + 1,
                  runtime.turns.last?.contains("Use model \(model) for this image_edit generation only.") == true else {
                throw GateBlocked("The full-list choice did not send one turn naming the one-time model.")
            }
            guard try editor.projectModelPreferences.encoded() == before,
                  service.oneTimeModelChoices.contains(where: { $0.modelID == alternate.id && $0.sessionID == sessionID }) else {
                throw GateBlocked("The full-list one-time answer changed the project model or failed to bind the generation.")
            }
            try await savedPreferences(context).write(to: output.appendingPathComponent("preferences-once.json"))
            let oneTimeIDs = service.oneTimeModelChoices.filter { $0.sessionID == sessionID && $0.task == .imageEdit }.map(\.modelID)
            let secondDialog = try propose(alternate.id)
            guard case .modelChoice(_, _, let secondShortlist) = secondDialog.sections[0].kind,
                  let otherID = secondShortlist.first(where: { $0 != alternate.id }) else {
                throw GateBlocked("The second dialog has no independent selection to change.")
            }
            try await driver.wait("same model in recommendation") { driver.text("agent.model.row." + alternate.id, in: window) != nil }
            try await driver.reveal("agent.dialog.choice.model." + otherID, in: window)
            try await driver.click("agent.dialog.choice.model." + otherID, in: window, enabled: false)
            try await driver.wait("shortlist changed away from recommendation") { service.dialogChoiceSelections["model"] == [otherID] }
            try await driver.reveal("agent.dialog.choice.model." + alternate.id, in: window)
            try await driver.click("agent.dialog.choice.model." + alternate.id, in: window, enabled: false)
            try await driver.wait("native shortlist selection") {
                service.dialogChoiceSelections["model"] == [alternate.id]
                    && driver.text("agent.dialog.choice.model." + alternate.id, in: window) == "selected"
            }
            let selectedShortlistID = service.dialogChoiceSelections["model"]?.first
            try await driver.reveal("agent.dialog.choice.scope.always", in: window)
            try await driver.click("agent.dialog.choice.scope.always", in: window, enabled: false)
            try await driver.reveal("agent.dialog.confirm", in: window)
            try driver.visible(["agent.dialog.confirm"], in: window)
            let alwaysScope = driver.text("agent.dialog.choice.scope.always", in: window)
            try driver.capture("project-scope", target: window)
            try await driver.click("agent.dialog.confirm", in: window)
            try await driver.wait("shortlisted project model answer") { service.pendingDialog == nil && !service.isStreaming }
            guard runtime.turns.count == firstTurn + 2,
                  runtime.turns.last?.contains("Model \(model) is now this project's preferred model for image_edit") == true else {
                throw GateBlocked("The shortlist choice did not send one turn naming the project model.")
            }
            guard editor.projectModelPreferences.modelID(for: .imageEdit) == alternate.id else {
                throw GateBlocked("Confirming the same model from the shortlist did not apply project scope.")
            }
            let preferences = try await savedPreferences(context)
            try preferences.write(to: output.appendingPathComponent("model-preferences.json"))
            var result: [String: Any] = ["scale": scale, "viewport": viewport, "catalogCount": rows.count,
                "briefQuestionScreenshot": briefScreenshot,
                "shortlistIDs": shortlist, "titles": rows.map(\.title),
                "shortlistRows": shortlistRows, "fullRows": fullRows, "searchRows": searchRows, "families": families, "recommendedText": recommendation,
                "selectedFullListID": selectedFullListID ?? "missing", "selectedShortlistID": selectedShortlistID ?? "missing",
                "currentTitleAfterSelection": currentTitleAfterSelection ?? "missing", "otherShortlistID": otherID,
                "oneTimeScope": oneTimeScope ?? "missing", "alwaysScope": alwaysScope ?? "missing", "oneTimeIDs": oneTimeIDs,
                "projectModel": editor.projectModelPreferences.modelID(for: .imageEdit) ?? "",
                "answerTurns": Array(runtime.turns.dropFirst(firstTurn)), "panelWidths": panels.mapValues { $0.width },
                "catalogSource": "Controlled runnable provider offers; no network or paid generation."]
            result.merge(driver.result()) { _, new in new }
            try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("model-choice-result.json"))
            return result
        } catch { driver.failure(error); throw error }
    }

    private static func captureBriefQuestion(context: ProductionPlanningAcceptanceFixture.Context, window: NSWindow,
                                             output: URL, session: UUID) async throws -> String {
        let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "brief-question")
        let editor = context.editor
        editor.showsAgentActivity = true
        let title = "Image model and director pattern"
        let sections: [[String: Any]] = [
            ["id": "image", "type": "choices", "label": "Image model for character sheets and keyframes", "allowsCustom": true,
             "options": [["id": "nano", "label": "Nano Banana 3"], ["id": "gpt", "label": "GPT Image 2.6"], ["id": "flux", "label": "Flux 3.1"]]],
            ["id": "pattern", "type": "choices", "label": "Director pattern as a style backbone",
             "options": [["id": "none", "label": "None"], ["id": "tartakovsky", "label": "Tartakovsky"], ["id": "reference", "label": "My own reference"]]],
        ]
        let shown = await context.executor.execute(name: "show_dialog", args: ["title": title, "sections": sections],
                                                   origin: .inAppChat(sessionID: session))
        guard !shown.isError, shown.turnDisposition == .suspendTurn else { throw GateBlocked("The structured Brief question was refused.") }
        try await driver.waitForPresentation(of: window, control: "agent.dialog.confirm", requiredViewport: AppTheme.Window.projectMin) {
            guard let content = window.contentView else { return false }
            return driver.text("agent.dialog.title", in: window) == title
                && WorkspaceUIAcceptance.narrowProductionWidthsAreValid(WorkspaceUIAcceptance.visiblePanelFrames(in: content))
        }
        for id in ["agent.dialog.choice.image.nano", "agent.dialog.choice.pattern.none"] {
            try await driver.reveal(id, in: window)
            try await driver.click(id, in: window, enabled: false)
        }
        try await driver.reveal("agent.dialog.choice.image.nano", in: window)
        try await driver.wait("two answers selected before confirmation") {
            driver.text("agent.dialog.choice.image.nano", in: window) == "selected"
                && driver.text("agent.dialog.choice.pattern.none", in: window) == "selected"
                && driver.state("agent.dialog.confirm", in: window) == true
        }
        try driver.capture("image-model-and-director-pattern", target: window)
        try await driver.click("agent.dialog.confirm", in: window)
        try await driver.wait("Brief answers reach the current chat") {
            editor.agentService.pendingDialog == nil && !editor.agentService.isStreaming
                && editor.agentService.messages.contains { message in
                    guard let record = message.userPresentation?.choiceRecord else { return false }
                    return record.dialogTitle == title && record.selections.contains { $0.questionKey == "image" && $0.values == ["Nano Banana 3"] }
                        && record.selections.contains { $0.questionKey == "pattern" && $0.values == ["None"] }
                }
        }
        guard let screenshot = driver.screenshots.first else { throw GateBlocked("The structured Brief capture is missing.") }
        return screenshot
    }

    private static func savedPreferences(_ context: ProductionPlanningAcceptanceFixture.Context) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            context.document.save(to: context.packageURL, ofType: VideoProject.typeIdentifier, for: .saveOperation) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        let bytes = try Data(contentsOf: context.packageURL.appendingPathComponent(ProjectModelPreferences.filename))
        guard ProjectModelPreferences.decode(bytes) == context.editor.projectModelPreferences else {
            throw GateBlocked("The saved project model preferences differ from the confirmed decision.")
        }
        return bytes
    }

    private static func renderedFamilies(in window: NSWindow) -> [String] {
        guard let root = window.contentView else { return [] }
        func collect(_ view: NSView) -> [String] {
            var names: [String] = []
            if let probe = view as? AppRelaunchClickProbeView,
               let id = probe.identifier?.rawValue, id.hasPrefix("agent.model.family."), !probe.isHiddenOrHasHiddenAncestor {
                names.append(String(id.dropFirst("agent.model.family.".count)))
            }
            return names + view.subviews.flatMap(collect)
        }
        return collect(root)
    }

    private static func renderedRows(in window: NSWindow) -> [[String: String]] {
        guard let root = window.contentView else { return [] }
        func collect(_ view: NSView) -> [(CGFloat, [String: String])] {
            var rows: [(CGFloat, [String: String])] = []
            if let probe = view as? AppRelaunchClickProbeView,
               let id = probe.identifier?.rawValue, id.hasPrefix("agent.model.row."),
               !probe.isHiddenOrHasHiddenAncestor, let text = probe.acceptanceText {
                let frame = probe.convert(probe.bounds, to: root)
                let top = root.isFlipped ? frame.minY : -frame.maxY
                rows.append((top, ["id": String(id.dropFirst("agent.model.row.".count)),
                    "title": text.components(separatedBy: "\n").first ?? "", "text": text]))
            }
            return rows + view.subviews.flatMap(collect)
        }
        return collect(root).sorted { $0.0 < $1.0 }.map { $0.1 }
    }

    private static func executor(editor: EditorViewModel, catalog: ModelCatalog) -> ToolExecutor {
        ToolExecutor(editor: editor, enforceHardGates: false,
            providerActivation: { ProviderActivation(active: [.init(provider: .fal, transport: .api)]) },
            modelCatalog: catalog, catalogReadiness: { false }, catalogDiscoveryProgress: { .idle },
            isModelEnabled: { _ in true }, modelSetupChoices: { ModelSetupChoices() })
    }

    private final class Runtime: AgentRuntimeAdapter {
        let descriptor = AgentBackend.claudeCode.runtimeDescriptor(toolNames: [], providerExtensions: [])
        private(set) var state: AgentRuntimeState = .idle
        private(set) var turns: [String] = []
        func start(_ request: AgentRuntimeSessionRequest) throws { state = .ready(sessionID: request.sessionID) }
        func resume(_ request: AgentRuntimeSessionRequest) throws { try start(request) }
        func send(_ request: AgentRuntimeTurnRequest) throws -> AsyncStream<AgentRuntimeEventEnvelope> {
            turns.append(request.currentMessage.content.compactMap { if case .text(let value) = $0 { value } else { nil } }.joined(separator: "\n"))
            state = .ready(sessionID: request.sessionID)
            return AsyncStream { continuation in
                continuation.yield(.init(sessionID: request.sessionID, turnID: request.turnID,
                    event: .text(messageID: nil, value: "Model choice recorded.", isDelta: false)))
                continuation.yield(.init(sessionID: request.sessionID, turnID: request.turnID, event: .terminal(.completed(.endTurn))))
                continuation.finish()
            }
        }
        func cancel(sessionID: UUID) { state = .ready(sessionID: sessionID) }
        func end(sessionID: UUID) { state = .ended(sessionID: sessionID) }
    }
}
