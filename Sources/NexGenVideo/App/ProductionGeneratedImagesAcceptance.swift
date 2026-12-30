import AppKit
import NexGenEngine

@MainActor
enum ProductionGeneratedImagesAcceptance {
    static func inspectQuestion(batchID: String, context: ProductionPlanningAcceptanceFixture.Context,
                                driver: ProductionVisualSourcesDriver, session: UUID) async throws {
        let editor = context.editor, window = driver.window
        try await ProductionV2PlanningAcceptance.selectPhase("bible", context: context, driver: driver)
        _ = try await ProductionStoryboardGenerationAcceptance.result("show_dialog", args: [
            "title": "Review seven location sheets", "imageBatchID": batchID,
            "intro": "Choose the images to keep or regenerate."], context: context, session: session)
        guard let dialog = editor.agentService.pendingDialog, let question = dialog.generatedImageQuestion,
              question.outputs.count == 7,
              question.outputs.map({ $0.subject?.name }) == ["Western main street", "Western main street", "Western main street", "Western main street",
                "Sheriff's office interior", "Sheriff's office interior", "Desert cliff at dusk"] else {
            throw GateBlocked("The question omitted or regrouped the exact seven completed outputs.")
        }
        try await driver.wait("seven images attached to the dialog") { driver.text("agent.dialog.images", in: window) == "7" }
        let titles = BiblePanelView.Section.allCases.map { $0 == .locations ? "Locations (7 pending)" : $0.rawValue }
        try await driver.choice("bible.section", title: "Locations (7 pending)", titles: titles, in: window)
        let pending = question.outputs.sorted {
            ($0.subject?.name ?? $0.image.group) < ($1.subject?.name ?? $1.image.group)
        }.map { "bible.pending.sheet." + $0.id }
        for output in question.outputs {
            let control = "bible.pending.sheet." + output.id
            try await driver.realizeLazyControl(control, order: pending, in: window)
            try await ProductionImageViewerAcceptance.inspect(control: control, image: output.image, driver: driver, in: window)
        }
        guard let first = question.outputs.first else { throw GateBlocked("The image strip is empty.") }
        try await ProductionImageViewerAcceptance.inspect(control: "agent.dialog.image." + first.id,
            image: first.image, driver: driver, in: window, checkPixels: true)
        try await driver.click("agent.dialog.image." + first.id, in: window)
        for output in question.outputs.dropFirst() {
            try driver.pressKey(124, characters: "\u{f703}", in: window)
            try await driver.wait("arrow reaches the next phase image") {
                driver.text("production.image.rendered", in: window)?.hasPrefix(output.id + "|") == true
                    && driver.state("production.image.rendered", in: window) == true
            }
        }
        try driver.pressKey(53, characters: "\u{1b}", in: window)
        try await driver.wait("Escape restores the pending decision") { driver.shown("agent.dialog.confirm", in: window) && driver.state("production.image.rendered", in: window) != true }
        let picked = [question.outputs[1].id, question.outputs[5].id]
        let toggles = question.reviewOrder.map { "agent.dialog.image.regenerate." + $0.id }
        for id in picked {
            try await driver.realizeLazyControl("agent.dialog.image.regenerate." + id, order: toggles, in: window)
            try await driver.click("agent.dialog.image.regenerate." + id, in: window)
        }
        try await driver.click("agent.dialog.confirm", in: window)
        try await driver.wait("selected image decision handed to the agent") {
            editor.agentService.pendingDialog == nil && !editor.agentService.isStreaming
                && editor.agentService.messages.contains { Set($0.userPresentation?.choiceRecord?.generatedImageDecision?.regenerate ?? []) == Set(picked) }
        }
        guard let selected = editor.agentService.messages.compactMap({ $0.userPresentation?.choiceRecord?.generatedImageDecision }).last,
              selected.batchID == batchID, Set(selected.regenerate) == Set(picked), selected.kept.count == 5 else {
            throw GateBlocked("Regeneration did not retain the exact two selected and five unselected image identities.")
        }
        var again = AgentDialog(id: UUID().uuidString, title: "Keep the seven location sheets",
            symbol: "photo", intro: nil, costHint: nil, confirmLabel: "Continue", textField: nil, sections: [], imageBatchID: batchID)
        again.generatedImageQuestion = try await GeneratedImageQuestion.load(editor: editor, batchID: batchID)
        try editor.agentService.presentDialog(again)
        try await driver.wait("same exact image question restored") { driver.text("agent.dialog.images", in: window) == "7" }
        try await settledImageQuestion(question, editor: editor, driver: driver, in: window)
        try await driver.clickButton("agent.dialog.confirm", title: String(localized: "Keep all \(question.outputs.count)"), in: window)
        try await driver.wait("keep all seven recorded") {
            editor.agentService.pendingDialog == nil && !editor.agentService.isStreaming
                && editor.agentService.messages.compactMap { $0.userPresentation?.choiceRecord?.generatedImageDecision }.last?.kept.count == 7
        }
        try driver.record("seven generated images visible and exact selection handed over", fields: [
            "batchID": batchID, "outputs": question.outputs.map(\.id), "regenerate": picked, "kept": selected.kept,
            "canonicalWriterUnchanged": true, "generationSubmittedByDialog": false])
    }

    /// The grid's thumbnails load after the dialog appears and SwiftUI rebuilds the confirm button meanwhile; click it
    /// only once every tile on screen is decoded, no image is selected (the label reads Keep all) and the button stopped moving.
    private static func settledImageQuestion(_ question: GeneratedImageQuestion, editor: EditorViewModel, driver: ProductionVisualSourcesDriver,
                                             in window: NSWindow) async throws {
        func loadedPaths(in view: NSView) -> Set<String> {
            var paths: Set<String> = []
            if let probe = view as? AppRelaunchClickProbeView, probe.identifier?.rawValue == "preview.reference.image",
               probe.acceptanceState == true, let path = probe.acceptanceText { paths.insert(path) }
            for child in view.subviews { paths.formUnion(loadedPaths(in: child)) }
            return paths
        }
        func settled() -> Bool {
            // The lazy grid also builds the next tile below the fold, whose image loads only once it scrolls into view.
            let shown = question.outputs.filter {
                ProductionImageViewerAcceptance.probe("agent.dialog.image." + $0.id, window)?.visibleRect.isEmpty == false
            }
            guard let first = shown.first,
                  let grid = ProductionImageViewerAcceptance.probe("agent.dialog.image." + first.id, window)?.enclosingScrollView?.documentView,
                  (editor.agentService.dialogChoiceSelections[GeneratedImageQuestion.selectionKey] ?? []).isEmpty
            else { return false }
            return Set(shown.map(\.image.path)).isSubset(of: loadedPaths(in: grid))
        }
        try await driver.wait("every review tile on screen decoded", settled)
        try await driver.waitForPresentation(of: window, control: "agent.dialog.confirm", ready: settled)
    }

    static func inspectAssigned(context: ProductionPlanningAcceptanceFixture.Context,
                                driver: ProductionVisualSourcesDriver) async throws {
        let editor = context.editor, window = driver.window
        guard let home = editor.workingRoot, let bible = editor.bible,
              let location = bible.locations.first(where: { $0.id == "owner_viewer_location_0" }), location.sheets.count == 4 else {
            throw GateBlocked("Keep all did not leave four Western main street sheets available for canonical assignment.")
        }
        try await driver.choice("bible.section", title: "Locations", titles: BiblePanelView.Section.allCases.map(\.rawValue), in: window)
        let reference = BibleEntityRef(kind: .location, id: location.id)
        let images = location.sheets.map { ProductionImage.bibleSheet($0, entity: location, reference: reference, home: home, root: context.dataRoot) }
        for (index, image) in images.enumerated() {
            let view = location.sheets[index].key
            try await ProductionImageViewerAcceptance.inspect(control: "bible.sheet.location.\(location.id).\(view)",
                image: image, driver: driver, in: window)
            try await ProductionImageViewerAcceptance.inspect(control: "bible.inspector.sheet.location.\(location.id).\(view)",
                image: image, driver: driver, in: window)
        }
        guard let first = images.first else { throw GateBlocked("The assigned location has no images.") }
        let oldSize = window.contentView?.bounds.size ?? window.frame.size
        let oldScale = UserDefaults.standard.double(forKey: AppTheme.Typography.scaleKey)
        let oldSidebar = editor.mediaPanelVisible, oldInspector = editor.inspectorPanelVisible
        editor.mediaPanelVisible = true; editor.inspectorPanelVisible = true
        defer {
            editor.mediaPanelVisible = oldSidebar; editor.inspectorPanelVisible = oldInspector
            UserDefaults.standard.set(oldScale, forKey: AppTheme.Typography.scaleKey)
            window.setContentSize(oldSize)
        }
        UserDefaults.standard.set(AppTheme.Typography.largestScale, forKey: AppTheme.Typography.scaleKey)
        window.setContentSize(NSSize(width: 960, height: oldSize.height))
        try await driver.waitForPresentation(of: window, control: "bible.section", requiredViewport: NSSize(width: 960, height: oldSize.height)) {
            editor.isSidebarPresented && editor.isInspectorPresented
        }
        try await ProductionImageViewerAcceptance.inspect(control: "bible.sheet.location.\(location.id).\(location.sheets[0].key)",
            image: first, driver: driver, in: window, checkPixels: true)
        try await driver.click("bible.sheet.location.\(location.id).\(location.sheets[0].key)", in: window)
        try await driver.click("production.image.compare", in: window)
        try await driver.wait("four equally tall, visible comparison images") {
            let heights = images.compactMap { ProductionImageViewerAcceptance.probe("production.image.comparison." + $0.id, window)?.bounds.height }
            return heights.count == 4 && (heights.max() ?? 0) - (heights.min() ?? 0) <= 1
        }
        try driver.visible(images.map { "production.image.comparison." + $0.id }, in: window)
        try driver.capture("location-views-same-height", target: window)
        try driver.pressKey(53, characters: "\u{1b}", in: window)
        try await driver.wait("comparison returns to references") { driver.state("production.image.rendered", in: window) != true }
        guard editor.isSidebarPresented, editor.isInspectorPresented else {
            throw GateBlocked("The narrow image viewer was not inspected with both side columns open.")
        }
        try await ProductionMediaImageAcceptance.run(context: context, driver: driver)
        try driver.record("image viewer 960pt at 150 percent", fields: ["widthPt": 960, "interfaceScale": 1.5,
            "fourAssignedSheets": true, "bothSideColumns": true])
    }
}
