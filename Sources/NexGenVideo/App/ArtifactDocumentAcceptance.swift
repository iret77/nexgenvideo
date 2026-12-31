import AppKit
import NexGenEngine

@MainActor
enum ArtifactDocumentAcceptance {
    static func run(context: ProductionPlanningAcceptanceFixture.Context, output: URL, scale: Double) async throws -> [String: Any] {
        guard WorkspaceUIAcceptance.isRequested,
              let window = context.document.windowControllers.first?.window else {
            throw GateBlocked("Artifact document acceptance requires an actual Production window.")
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let editor = context.editor
        let previousSize = window.contentView?.bounds.size ?? AppTheme.Window.projectMin
        let previousSidebar = editor.mediaPanelVisible, previousInspector = editor.inspectorPanelVisible
        defer {
            window.setContentSize(previousSize)
            editor.mediaPanelVisible = previousSidebar; editor.inspectorPanelVisible = previousInspector
            editor.revealCockpit(.script)
        }
        window.setContentSize(AppTheme.Window.projectMin)
        editor.mediaPanelVisible = true; editor.inspectorPanelVisible = true
        editor.setWorkspaceFocus(.production)
        let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "artifact-document")
        do {
            let root = context.dataRoot
            let treatmentBytes = try Data(contentsOf: root.appendingPathComponent("treatment/v1.md"))
            let briefBytes = try Data(contentsOf: root.appendingPathComponent("brief.yaml"))
            let planBytes = try Data(contentsOf: root.appendingPathComponent(TreatmentCausalityV2.versionPath(1)))
            try treatmentBytes.write(to: output.appendingPathComponent("treatment.md"))
            try briefBytes.write(to: output.appendingPathComponent("brief.yaml"))
            try planBytes.write(to: output.appendingPathComponent("review.json"))
            try Data(contentsOf: root.appendingPathComponent("analysis/Document track.json"))
                .write(to: output.appendingPathComponent("analysis.json"))
            try Data(contentsOf: root.appendingPathComponent("audio/Document track.wav"))
                .write(to: output.appendingPathComponent("track.wav"))
            try await driver.wait("minimum Production document viewport") {
                window.contentView?.bounds.size == AppTheme.Window.projectMin && editor.isSidebarPresented && editor.isInspectorPresented
            }
            // The resized window lays out its phase list asynchronously; click only a control presented in the settled layout.
            try await driver.waitForPresentation(of: window, control: "pipeline.overview.select.treatment",
                                                 requiredViewport: AppTheme.Window.projectMin)
            try await driver.click("pipeline.overview.select.treatment", in: window, enabled: false)
            let expectedPremise = "Two contrasting compositions in light and shadow."
            let expectedSections = [ProductionPlanningAcceptanceFixture.actions[0], ProductionPlanningAcceptanceFixture.actions[1],
                                    "Preserve contrast and silence through the ending."]
            try await driver.wait("Treatment summary with collapsed prose and no open points in the document") {
                driver.text("treatment.document", in: window) == ProductionPlanningAcceptanceFixture.documentTreatment
                    && driver.text("treatment.version", in: window) == "1"
                    && driver.text("treatment.premise", in: window) == expectedPremise
                    && expectedSections.indices.allSatisfy { driver.text("treatment.section.\($0)", in: window) == expectedSections[$0] }
                    && driver.text("treatment.look", in: window) == "Hard side light and a pale background."
                    && driver.text("treatment.full", in: window) == "collapsed"
                    && driver.text("treatment.open-points", in: window) == nil
                    && driver.text("treatment.document.block.8", in: window) == nil
            }
            for id in ["treatment.premise", "treatment.section.0", "treatment.section.1", "treatment.full"] {
                try await driver.reveal(id, in: window)
                try driver.visible([id], in: window)
            }
            try driver.capture("summary", target: window)
            try await driver.click("treatment.full", in: window, enabled: false)
            try await driver.wait("expanded full Treatment") {
                driver.text("treatment.full", in: window) == "expanded"
                    && driver.text("treatment.document.block.8", in: window) == ProductionPlanningAcceptanceFixture.actions[1]
            }
            try await driver.reveal("treatment.document.block.8", in: window)
            try driver.visible(["treatment.document.block.8"], in: window)
            try driver.capture("full-document-passage", target: window)
            try await driver.reveal("treatment.document.block.12", in: window)
            try driver.visible(["treatment.document.block.12"], in: window)
            try driver.capture("full-document-ending", target: window)
            let expectedTimes = ["4": "0:00.00 – 0:06.00", "7": "0:06.00 – 0:12.00"]
            for id in expectedTimes.keys.sorted() {
                let probe = "treatment.document.time." + id
                try await driver.reveal(probe, in: window)
                try driver.visible([probe], in: window)
                guard driver.text(probe, in: window) == expectedTimes[id],
                      driver.text("treatment.document.time.11", in: window) == nil else {
                    throw GateBlocked("The document time chip does not match its recorded audio section and planned passage.")
                }
                try driver.capture("timed-section-" + id, target: window)
            }
            try await driver.click("pipeline.overview.select.brief", in: window, enabled: false)
            // Production detail and notes sit behind disclosure in the Brief card.
            for disclosure in ["brief.production.open", "brief.notes.open"] {
                try await driver.reveal(disclosure, in: window)
                try await driver.click(disclosure, in: window)
            }
            let expectedRows = ["Frame images": "Nano Banana 3", "Reference images": "Nano Banana 3"]
            try await driver.wait("Brief display values, unchanged mission and mode") {
                driver.text("brief.field.Mission", in: window) == "Single release"
                    && driver.text("brief.menu.Mode", in: window) == "Standard"
            }
            var shownRows: [String: String] = [:]
            for label in expectedRows.keys.sorted() {
                let id = "brief.row." + label
                try await driver.reveal(id, in: window)
                try driver.visible([id], in: window)
                guard let shown = driver.text(id, in: window), shown == expectedRows[label] else {
                    throw GateBlocked("The Brief did not show the chosen model for " + label + ".")
                }
                shownRows[label] = shown
            }
            try driver.capture("brief-models", target: window)
            try await driver.reveal("brief.notes.block.1", in: window)
            try driver.visible(["brief.notes.block.1"], in: window)
            // SwiftUI text is visible only to a public accessibility client, which starts from the AX window element.
            var notesRead: (snapshot: NativeButtonAccessibility.Snapshot?, evidence: [String: Any]) = (nil, [:])
            var notesHeadings: [NativeButtonAccessibility.Node] = []
            var notesComplete = false, notesReadable = false, notesBlockRead = false, notesReads = 0
            // The just revealed Notes text is in the read when one of its text elements lies inside the block's own frame.
            func notesBlockShown(_ snapshot: NativeButtonAccessibility.Snapshot) -> Bool {
                guard let screen = NSScreen.screens.first else { return false }
                return snapshot.nodes.contains { node in
                    guard NativeButtonAccessibility.textRoles.contains(node.role ?? ""), let frame = node.frame, frame.valid else { return false }
                    let rect = NSRect(x: frame.x, y: screen.frame.maxY - frame.y - frame.height, width: frame.width, height: frame.height)
                    return driver.probeFraction(ofScreenRect: rect, "brief.notes.block.1", in: window) != nil
                }
            }
            let notesDeadline = ProcessInfo.processInfo.systemUptime + 10 * NativeAcceptancePatience.factor
            repeat {
                try Task.checkCancellation()
                notesRead = await driver.publicAccessibility(of: window)
                notesReads += 1
                notesComplete = notesRead.snapshot.map(NativeButtonAccessibility.qualified) ?? false
                notesReadable = notesRead.snapshot.map(NativeButtonAccessibility.staticTextsReadable) ?? false
                notesBlockRead = notesRead.snapshot.map(notesBlockShown) ?? false
                // Only an unusable or early read is repeated; the first complete, readable read with the block decides the count.
                if notesComplete && notesReadable && notesBlockRead {
                    // Notes is the Brief card's disclosure: one button, and no second static "Notes" beside it.
                    if let snapshot = notesRead.snapshot {
                        let buttons = NativeButtonAccessibility.buttons(snapshot, title: "Notes", inside: snapshot.request.windowFrame)
                        let texts = NativeButtonAccessibility.staticTexts(snapshot, text: "Notes").filter { node in
                            guard let parent = node.parent, snapshot.nodes.indices.contains(parent) else { return true }
                            let owner = snapshot.nodes[parent]
                            return !(owner.role == kAXButtonRole && [owner.title, owner.label].contains("Notes"))
                        }
                        // Exactly one Notes disclosure; a lone static "Notes" without its button does not count.
                        notesHeadings = buttons.count == 1 ? buttons + texts : []
                    }
                    break
                }
                try await Task.sleep(for: .milliseconds(50))
            } while ProcessInfo.processInfo.systemUptime < notesDeadline
            let notesFound = notesComplete && notesReadable && notesBlockRead && notesHeadings.count == 1
            var notesFields: [String: Any] = ["count": notesHeadings.count, "matches": notesHeadings.map(\.evidence),
                "visited": notesRead.snapshot?.nodes.count ?? 0, "complete": notesComplete,
                "staticTextsReadable": notesReadable, "notesBlockInRead": notesBlockRead, "reads": notesReads, "found": notesFound,
                "failure": notesRead.evidence["readerFailure"] ?? notesRead.evidence["failure"] ?? NSNull()]
            if let snapshot = notesRead.snapshot { notesFields["readSeconds"] = snapshot.finished - snapshot.started }
            if !notesFound { notesFields["reader"] = notesRead.evidence }
            try driver.record("Brief Notes heading", fields: notesFields)
            guard notesFound else {
                throw GateBlocked("The actual Brief accessibility tree does not contain exactly one Notes disclosure.")
            }
            try driver.capture("brief-notes", target: window)
            let viewport = try ProductionV2OwnerAcceptance.actualViewport(window)
            guard try Data(contentsOf: root.appendingPathComponent("treatment/v1.md")) == treatmentBytes,
                  try Data(contentsOf: root.appendingPathComponent("brief.yaml")) == briefBytes,
                  editor.storyPanelDrafts.editedMission == .listed("single_release"),
                  editor.storyPanelDrafts.editedMode == "generic" else {
                throw GateBlocked("Reading the documents or displaying the Brief changed its stored values or drafts.")
            }
            let result: [String: Any] = ["scale": scale, "viewport": viewport, "shownModels": shownRows,
                "mission": "Single release", "mode": "Standard", "notesHeadings": notesHeadings.count,
                "premise": expectedPremise, "sections": expectedSections, "openPointsShown": false, "shownTimes": expectedTimes,
                "treatmentSHA256": FileDigest.sha256(of: treatmentBytes), "briefSHA256": FileDigest.sha256(of: briefBytes),
                "reviewSHA256": FileDigest.sha256(of: planBytes), "native": driver.result()]
            try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted])
                .write(to: output.appendingPathComponent("result.json"), options: .atomic)
            return result
        } catch { driver.failure(error); throw error }
    }
}
