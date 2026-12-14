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
            try await driver.click("pipeline.overview.select.treatment", in: window, enabled: false)
            let expectedConcerns = "The blue square needs a deliberate arrival.\nThe ending needs a visible turn."
            try await driver.wait("separate Treatment prose and both recorded review findings") {
                driver.text("treatment.document", in: window) == ProductionPlanningAcceptanceFixture.documentTreatment
                    && driver.text("treatment.version", in: window) == "1"
                    && driver.text("treatment.open-points", in: window) == expectedConcerns
            }
            try await driver.reveal("treatment.finding.coincidenceDirection.beat-red", in: window)
            try driver.capture("open-points", target: window)
            try await driver.click("treatment.finding.endingTurn.beat-blue", in: window, enabled: false)
            try await driver.wait("review passage scroll reaches the blue square") {
                driver.text("treatment.document.block.8", in: window) == ProductionPlanningAcceptanceFixture.actions[1]
                    && (try? driver.visible(["treatment.document.block.8"], in: window)) != nil
            }
            try driver.visible(["treatment.document.block.8"], in: window)
            guard let target = WorkspaceUIAcceptance.probeFrame(identifier: "treatment.document.block.8", in: window) else {
                throw GateBlocked("The review link did not expose its actual Treatment passage.")
            }
            try driver.capture("linked-passage", target: window)
            try await driver.reveal("treatment.document.block.12", in: window)
            try driver.visible(["treatment.document.block.12"], in: window)
            try driver.capture("full-document-ending", target: window)
            let expectedTimes = ["4": "0:00–0:06 · Red circle", "7": "0:06–0:12 · Blue square"]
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
            let expectedRows = ["Video model": "Seedance 2.5", "Frame images": "Nano Banana 3",
                "Reference images": "Nano Banana 3", "Composite images": "Nano Banana 3"]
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
            guard let content = window.contentView else { throw GateBlocked("The Brief window disappeared.") }
            let notesHeadings = notesElements(in: content)
            guard notesHeadings.matches.count == 1 else {
                try driver.record("Brief Notes headings", fields: ["count": notesHeadings.matches.count,
                    "matches": notesHeadings.matches, "visited": notesHeadings.visited])
                throw GateBlocked("The actual Brief accessibility tree does not contain exactly one Notes heading.")
            }
            try driver.capture("brief-notes", target: window)
            let viewport = try ProductionV2OwnerAcceptance.actualViewport(window)
            guard try Data(contentsOf: root.appendingPathComponent("treatment/v1.md")) == treatmentBytes,
                  try Data(contentsOf: root.appendingPathComponent("brief.yaml")) == briefBytes,
                  editor.storyPanelDrafts.editedMission == "single_release",
                  editor.storyPanelDrafts.editedMode == "generic" else {
                throw GateBlocked("Reading the documents or displaying the Brief changed its stored values or drafts.")
            }
            let result: [String: Any] = ["scale": scale, "viewport": viewport, "shownModels": shownRows,
                "mission": "Single release", "mode": "Standard", "notesHeadings": notesHeadings.matches.count,
                "findings": expectedConcerns.components(separatedBy: "\n"), "shownTimes": expectedTimes,
                "clickedPassage": ProductionPlanningAcceptanceFixture.actions[1],
                "passageFrame": ["x": target.minX, "y": target.minY, "width": target.width, "height": target.height],
                "treatmentSHA256": FileDigest.sha256(of: treatmentBytes), "briefSHA256": FileDigest.sha256(of: briefBytes),
                "reviewSHA256": FileDigest.sha256(of: planBytes), "native": driver.result()]
            try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted])
                .write(to: output.appendingPathComponent("result.json"), options: .atomic)
            return result
        } catch { driver.failure(error); throw error }
    }

    private static func notesElements(in root: NSView) -> (matches: [[String: Any]], visited: Int) {
        var pending: [any NSAccessibilityProtocol] = [root], visited = Set<ObjectIdentifier>(), matches: [[String: Any]] = []
        while let item = pending.popLast(), visited.count < 8192 {
            guard visited.insert(ObjectIdentifier(item)).inserted else { continue }
            if item.accessibilityRole() == .staticText {
                let text = item.accessibilityValue() as? String ?? item.accessibilityLabel() ?? item.accessibilityTitle() ?? ""
                if text.caseInsensitiveCompare("Notes") == .orderedSame {
                    let frame = item.accessibilityFrame()
                    matches.append(["text": text, "class": String(describing: type(of: item)),
                        "screenFrame": [Double(frame.minX), Double(frame.minY), Double(frame.width), Double(frame.height)],
                        "parentClass": item.accessibilityParent().map { String(describing: type(of: $0)) } ?? "none"])
                }
            }
            pending += (item.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
        }
        return (matches, visited.count)
    }
}
