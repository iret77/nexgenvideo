import AppKit
import NexGenEngine

@MainActor
enum ProductionVisualSourcesAcceptance {
    private static let scales = [1.0, 1.25, 1.5]

    static func storyboard(context: ProductionPlanningAcceptanceFixture.Context, output: URL, sourceVideo: URL) async throws -> [[String: Any]] {
        let defaults = UserDefaults.standard
        let oldScale = defaults.object(forKey: AppTheme.Typography.scaleKey)
        defer { if let oldScale { defaults.set(oldScale, forKey: AppTheme.Typography.scaleKey) } else { defaults.removeObject(forKey: AppTheme.Typography.scaleKey) } }
        let sourceSHA = try await Task.detached { try FileDigest.sha256(of: sourceVideo) }.value
        let external = context.dataRoot.appendingPathComponent("production_design/refs/lighting.png")
        let externalSHA = try FileDigest.sha256(of: external)
        let window = try documentWindow(context)
        var results: [[String: Any]] = []
        for scale in scales {
            defaults.set(scale, forKey: AppTheme.Typography.scaleKey)
            let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "visual-source-\(Int(scale * 100))")
            do {
                try await requireViewport(window, driver: driver)
                context.editor.setWorkspaceFocus(.production); context.editor.revealCockpit(.storyboard)
                let board = try await readBoard(context)
                guard let shot = board.timing.shots.first, let moment = shot.moments.first else { throw failed("Storyboard fixture has no moments.") }
                let prefix = "storyboard.native-sketch."
                func open(_ mode: String, _ title: String) async throws -> NSWindow {
                    let current = try await readBoard(context)
                    let control = "storyboard.sketch.sources." + moment.id
                    guard current.timing.shots.first(where: { $0.id == shot.id })?.moments.contains(where: { $0.id == moment.id }) == true else {
                        throw failed("The sketch moment no longer belongs to the selected shot.")
                    }
                    func ready() -> Bool {
                        window.isKeyWindow && window.attachedSheet == nil && driver.state(control, in: window) == true
                            && driver.text("storyboard.v2.workspace", in: window) == current.fingerprint
                    }
                    try await driver.revealStoryboardMoment(control, momentID: moment.id, tiles: ProductionVisualSourcesDriver.storyboardTiles(current.timing.shots),
                                                            fingerprint: current.fingerprint)
                    try await driver.waitForPresentation(of: window, control: control, ready: ready)
                    try await driver.contextMenu(control, path: [title], in: window, preDown: ready)
                    let sheet = try await driver.sheet(prefix + "sheet")
                    try await driver.wait("native sketch mode " + mode) { driver.text(prefix + "sheet", in: sheet) == mode }
                    try driver.visible([prefix + "choose", prefix + "cancel", prefix + "confirm"], in: sheet)
                    guard driver.state(prefix + "confirm", in: sheet) == false else { throw failed("An empty sketch sheet permits assignment.") }
                    return sheet
                }
                func close(_ sheet: NSWindow) async throws {
                    try await driver.click(prefix + "cancel", in: sheet)
                    try await driver.wait("cancel native sketch sheet") { window.attachedSheet == nil && window.isKeyWindow }
                }
                var sheet = try await open("sourceFrame", "Capture source video frame…")
                try await driver.chooseFile(nil, in: sheet)
                let panelCancelled = driver.interactions.contains { $0["kind"] as? String == "file-panel-cancel" }
                try await close(sheet)
                let filePanelCancel = try await readBoard(context).fingerprint == board.fingerprint && panelCancelled
                guard filePanelCancel else { throw failed("File-panel cancellation changed the Storyboard.") }

                sheet = try await open("sourceFrame", "Capture source video frame…")
                try await driver.chooseFile(sourceVideo, in: sheet)
                let sourceFilePanel = driver.interactions.contains {
                    $0["kind"] as? String == "file-panel" && $0["path"] as? String == sourceVideo.lastPathComponent && $0["selectedURLVerified"] as? Bool == true
                }
                try await driver.fill(prefix + "source-seconds", value: "1.001", in: sheet)
                try await driver.click(prefix + "preview-frame", in: sheet)
                try await driver.wait("decoded source frame preview", seconds: 30) { driver.state(prefix + "confirm", in: sheet) == true && driver.text(prefix + "image", in: sheet)?.count == 64 }
                try await driver.reveal(prefix + "image", in: sheet)
                try driver.visible([prefix + "image", prefix + "cancel", prefix + "confirm"], in: sheet)
                let sourcePreviewSHA = driver.text(prefix + "image", in: sheet)
                try driver.capture("source-preview", target: sheet)
                try await driver.inspect(prefix + "inspect", in: sheet)
                try await driver.fill(prefix + "source-seconds", value: "0", in: sheet)
                try await driver.wait("source time edit revokes preview") { driver.state(prefix + "confirm", in: sheet) == false && driver.text(prefix + "image", in: sheet) == nil }
                let changedTimeRevokesPreview = driver.state(prefix + "confirm", in: sheet) == false && driver.text(prefix + "image", in: sheet) == nil
                try await driver.fill(prefix + "source-seconds", value: "1.001", in: sheet)
                try await driver.click(prefix + "preview-frame", in: sheet)
                try await driver.wait("new exact source preview", seconds: 30) { driver.state(prefix + "confirm", in: sheet) == true && driver.text(prefix + "image", in: sheet) == sourcePreviewSHA }
                try await driver.click(prefix + "confirm", in: sheet)
                try await driver.wait("source assignment closes sheet") { window.attachedSheet == nil }
                let sourceProof = try await assignedProof(context, shotID: shot.id, momentID: moment.id)
                guard case .sourceFrame(let video, let clock, let tick, _, _) = sourceProof.source,
                      video.sha256 == sourceSHA, sourceProof.image.sha256 == sourcePreviewSHA,
                      abs(clock.seconds(for: tick) - 1.001) < 0.000001 else { throw failed("Assigned source proof differs from the native preview or selected time.") }
                let sourcePreviewAndAssignment = video.sha256 == sourceSHA && sourceProof.image.sha256 == sourcePreviewSHA
                try await driver.wait("source image in Storyboard") { WorkspaceUIAcceptance.probeText(identifier: "storyboard.moment." + moment.id, in: window) == sourceProof.image.sha256 }
                try driver.capture("source-assigned", target: window)
                try await driver.inspect("storyboard.sketch.inspect." + moment.id, contextItem: "Inspect sketch", in: window)

                var sourcePreparedCancelUnchanged = false, sourceStaleAssignmentUnchanged = false
                for stale in [false, true] {
                    sheet = try await open("sourceFrame", "Capture source video frame…")
                    try await driver.chooseFile(sourceVideo, in: sheet)
                    try await driver.fill(prefix + "source-seconds", value: "1.001", in: sheet)
                    try await driver.click(prefix + "preview-frame", in: sheet)
                    try await driver.wait("source candidate for cancellation or stale edit", seconds: 30) {
                        driver.state(prefix + "confirm", in: sheet) == true && driver.text(prefix + "image", in: sheet) == sourcePreviewSHA
                    }
                    let current = try await readBoard(context)
                    if stale {
                        _ = try await PipelineStoryboardEditor.apply(.setMomentIntent(shotID: shot.id, momentID: moment.id,
                            intent: moment.intent + " Source revision \(Int(scale * 100))."), expectedFingerprint: current.fingerprint, editor: context.editor)
                        await context.editor.refreshEngineState()
                        let changed = try await readBoard(context).fingerprint
                        guard changed != current.fingerprint else { throw failed("The stale source-frame fixture did not change its target.") }
                        try await driver.click(prefix + "confirm", in: sheet)
                        try await driver.wait("stale source-frame assignment reported") { !(driver.text(prefix + "failure", in: sheet) ?? "").isEmpty }
                        let staleUnchanged = try await readBoard(context).fingerprint == changed
                        guard window.attachedSheet === sheet, staleUnchanged else { throw failed("A stale source frame changed the new Storyboard revision.") }
                        sourceStaleAssignmentUnchanged = staleUnchanged
                        try await driver.reveal(prefix + "failure", in: sheet)
                        try driver.capture("source-stale", target: sheet)
                    } else { try driver.capture("source-preview-cancel", target: sheet) }
                    let beforeDismiss = try await readBoard(context).fingerprint
                    try await close(sheet)
                    let dismissUnchanged = try await readBoard(context).fingerprint == beforeDismiss
                    guard dismissUnchanged else { throw failed("Cancelling the source-frame candidate changed its Storyboard assignment.") }
                    if !stale { sourcePreparedCancelUnchanged = dismissUnchanged }
                }

                let beforeCancel = try await readBoard(context).fingerprint
                sheet = try await open("external", "Import external sketch…")
                try await driver.chooseFile(external, in: sheet)
                try await driver.wait("external image without author") { driver.text(prefix + "image", in: sheet) == externalSHA && driver.state(prefix + "confirm", in: sheet) == false }
                try await driver.fill(prefix + "source-description", value: "Native acceptance external artwork", in: sheet)
                try await driver.wait("external author enables confirmation") { driver.state(prefix + "confirm", in: sheet) == true }
                try await driver.inspect(prefix + "inspect", in: sheet)
                try driver.capture("external-preview-cancel", target: sheet)
                try await close(sheet)
                let preparedCancelUnchanged = try await readBoard(context).fingerprint == beforeCancel
                guard preparedCancelUnchanged else { throw failed("Cancelling a prepared external sketch changed the Storyboard.") }

                sheet = try await open("external", "Import external sketch…")
                try await driver.chooseFile(external, in: sheet)
                let author = "Independent external artwork at scale \(Int(scale * 100))"
                try await driver.fill(prefix + "source-description", value: author, in: sheet)
                try await driver.wait("external candidate ready") { driver.state(prefix + "confirm", in: sheet) == true }
                try await driver.click(prefix + "confirm", in: sheet)
                try await driver.wait("external assignment closes sheet") { window.attachedSheet == nil }
                let externalProof = try await assignedProof(context, shotID: shot.id, momentID: moment.id)
                guard case .externalConfirmed(let original, _) = externalProof.source,
                      original.sha256 == externalSHA, externalProof.image.sha256 == externalSHA else { throw failed("External confirmation did not publish the exact preview bytes.") }
                let root = context.dataRoot
                let confirmedAuthor = try await Task.detached {
                    let references = try PipelineStoryboardNativeMedia.references(externalProof, dataRoot: root)
                    guard let receipt = references.first(where: { $0.role == "host.storyboard-external-confirmation" }),
                          let value = try JSONSerialization.jsonObject(with: Data(contentsOf: ProjectLocalFile.requireHash(receipt.sha256, at: receipt.path, dataRoot: root))) as? [String: Any],
                          let description = value["sourceDescription"] as? String else { throw GateBlocked("The native external confirmation receipt is missing.") }
                    return description
                }.value
                guard confirmedAuthor == author else { throw failed("The external confirmation did not persist the text typed into its exact native field.") }
                let externalPreviewAndAssignment = original.sha256 == externalSHA && externalProof.image.sha256 == externalSHA && confirmedAuthor == author
                try driver.capture("external-assigned", target: window)

                sheet = try await open("external", "Import external sketch…")
                try await driver.chooseFile(external, in: sheet)
                try await driver.fill(prefix + "source-description", value: "Prepared before another canonical edit", in: sheet)
                try await driver.wait("external candidate before stale edit") { driver.state(prefix + "confirm", in: sheet) == true }
                let current = try await readBoard(context)
                _ = try await PipelineStoryboardEditor.apply(.setMomentIntent(shotID: shot.id, momentID: moment.id,
                    intent: moment.intent + " Framing revision \(Int(scale * 100))."), expectedFingerprint: current.fingerprint, editor: context.editor)
                await context.editor.refreshEngineState()
                let changed = try await readBoard(context).fingerprint
                guard changed != current.fingerprint else { throw failed("The stale candidate fixture did not create a new canonical revision.") }
                try await driver.click(prefix + "confirm", in: sheet)
                try await driver.wait("stale external candidate reported") { !(driver.text(prefix + "failure", in: sheet) ?? "").isEmpty }
                let staleAssignmentUnchanged = try await readBoard(context).fingerprint == changed
                guard window.attachedSheet === sheet, staleAssignmentUnchanged else { throw failed("Stale external assignment changed the newer Storyboard.") }
                try await driver.reveal(prefix + "failure", in: sheet)
                try driver.capture("external-stale", target: sheet)
                try await close(sheet)
                let observed = try observedViewport(window)
                var result = driver.result()
                let inspections = driver.interactions.filter { $0["kind"] as? String == "pointer" && $0["id"] as? String == "production.image-inspection.close" }.count
                result.merge(["scale": scale, "requestedViewport": viewportValue(requestedViewport),
                    "viewport": viewportValue(observed), "sourceFilePanel": sourceFilePanel, "sourcePreviewAndAssignment": sourcePreviewAndAssignment,
                    "changedTimeRevokesPreview": changedTimeRevokesPreview, "externalPreviewAndAssignment": externalPreviewAndAssignment,
                    "nativeImageInspection": inspections >= 3, "imageInspections": inspections,
                    "filePanelCancel": filePanelCancel, "preparedCancelUnchanged": preparedCancelUnchanged, "staleAssignmentUnchanged": staleAssignmentUnchanged,
                    "sourcePreparedCancelUnchanged": sourcePreparedCancelUnchanged, "sourceStaleAssignmentUnchanged": sourceStaleAssignmentUnchanged,
                    "sourceSHA256": sourceSHA, "sourceImageSHA256": sourceProof.image.sha256, "externalSHA256": externalSHA]) { _, new in new }
                results.append(result)
            } catch { driver.failure(error); throw error }
        }
        return results
    }

    static func bible(context: ProductionPlanningAcceptanceFixture.Context, output: URL,
                      scene: SpatialSceneHead, cameraID: String, locationID: String) async throws -> [[String: Any]] {
        let defaults = UserDefaults.standard
        let oldScale = defaults.object(forKey: AppTheme.Typography.scaleKey)
        defer { if let oldScale { defaults.set(oldScale, forKey: AppTheme.Typography.scaleKey) } else { defaults.removeObject(forKey: AppTheme.Typography.scaleKey) } }
        let window = try documentWindow(context)
        let root = context.dataRoot
        let revision = try await Task.detached { try SpatialSceneStore.load(scene, in: root) }.value
        guard let camera = revision.snapshot.cameras.first(where: { $0.id == cameraID }) else { throw failed("The saved native camera is missing.") }
        var results: [[String: Any]] = []
        for scale in scales {
            defaults.set(scale, forKey: AppTheme.Typography.scaleKey)
            let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "visual-bible-\(Int(scale * 100))")
            let prefix = "bible.spatial."
            var selections: [[String: Any]] = [], hashCancelled = false, loadingCancelled = false
            do {
                try await requireViewport(window, driver: driver)
                context.editor.setWorkspaceFocus(.production); context.editor.revealCockpit(.bible)
                try await driver.choice("bible.section", title: "Locations",
                    titles: ["Characters", "Ensembles", "Props", "Locations", "Look", "Shot references"], in: window)
                try await driver.wait("Bible locations section") { driver.text("bible.section", in: window) == "Locations" }
                func open() async throws -> NSWindow {
                    try await driver.click(prefix + "open." + locationID, in: window)
                    let sheet = try await driver.sheet(prefix + "sheet")
                    try await driver.waitForSpatialLocations(scene, prefix: prefix, in: sheet)
                    try driver.visible([prefix + "cancel", prefix + "assign"], in: sheet)
                    guard driver.state(prefix + "assign", in: sheet) == false else { throw failed("The unrendered Bible sheet allows assignment.") }
                    return sheet
                }
                func close(_ sheet: NSWindow) async throws {
                    try await driver.click(prefix + "cancel", in: sheet)
                    try await driver.wait("cancel Bible sheet") { window.attachedSheet == nil && window.isKeyWindow }
                }
                func prepare(_ sheet: NSWindow, view: String, cancelWhileHashing: Bool = false) async throws -> String? {
                    try await driver.chooseSpatialCamera(scene: scene, cameraID: camera.id, cameraTitle: camera.name, prefix: prefix, locationControl: "scene", in: sheet)
                    try await driver.fill(prefix + "view-id", value: view, in: sheet)
                    if driver.text(prefix + "purpose", in: sheet) != "" { try await driver.fill(prefix + "purpose", value: "", in: sheet) }
                    let renderWithoutPurpose = driver.state(prefix + "render", in: sheet)
                    guard renderWithoutPurpose == false else { throw failed("A Bible view without a purpose can render.") }
                    try await driver.fill(prefix + "purpose", value: "Show the complete room and its cube at \(Int(scale * 100)) percent.", in: sheet)
                    try await driver.wait("Bible render enabled") { driver.state(prefix + "render", in: sheet) == true }
                    selections.append(["view": view, "sceneID": driver.text(prefix + "scene", in: sheet) ?? "",
                        "cameraID": driver.text(prefix + "camera", in: sheet) ?? "",
                        "renderEnabledWithoutPurpose": renderWithoutPurpose as Any? ?? NSNull(),
                        "renderEnabledWithPurpose": driver.state(prefix + "render", in: sheet) as Any? ?? NSNull()])
                    try await driver.reveal(prefix + "render", in: sheet)
                    try driver.visible([prefix + "render", prefix + "cancel", prefix + "assign"], in: sheet)
                    try driver.capture("before-render", target: sheet)
                    let gate = try cancelWhileHashing ? BpyNativeHashGate(file: ProjectLocalFile.resolve(
                        SpatialSceneStore.revisionPath(scene: scene.id, revision: scene.revision) + "/scene.blend", dataRoot: root)) : nil
                    defer { gate?.release() }
                    try await driver.click(prefix + "render", in: sheet)
                    if let gate {
                        try await driver.wait("Bible caller hashing started", seconds: 30) { gate.sample != nil }
                        guard let sample = gate.sample, !sample.context.isCancelled() else { throw failed("The Bible hash was not active before Cancel.") }
                        try await driver.click(prefix + "cancel", in: sheet)
                        try await driver.wait("Bible caller token cancelled") { sample.context.isCancelled() }
                        gate.release()
                        func cancelProbes() -> [String: Any] {
                            ["render": driver.state(prefix + "render", in: sheet) as Any? ?? NSNull(),
                             "assign": driver.state(prefix + "assign", in: sheet) as Any? ?? NSNull(),
                             "cancelled": driver.text(prefix + "cancelled", in: sheet) as Any? ?? NSNull(),
                             "failure": driver.text(prefix + "failure", in: sheet) as Any? ?? NSNull(),
                             "gateTimedOut": gate.timedOut]
                        }
                        // The re-enabled control and the newly inserted notice are separate probe views; wait for both.
                        do {
                            try await driver.wait("Bible ready after user cancellation", seconds: 30) {
                                driver.text(prefix + "failure", in: sheet) != nil
                                    || (driver.state(prefix + "render", in: sheet) == true && driver.text(prefix + "cancelled", in: sheet) != nil)
                            }
                        } catch {
                            try? driver.observe("Bible cancel probes at timeout", fields: cancelProbes())
                            throw error
                        }
                        guard !gate.timedOut, driver.text(prefix + "failure", in: sheet) == nil,
                              driver.text(prefix + "cancelled", in: sheet) == "The render was cancelled. References were not changed.",
                              driver.state(prefix + "assign", in: sheet) == false else {
                            try? driver.observe("Bible cancel probes at failure", fields: cancelProbes())
                            try? await Task.sleep(for: .milliseconds(200))
                            try? driver.observe("Bible cancel probes 200 ms after failure", fields: cancelProbes())
                            throw failed("User cancellation was displayed as a Bible render failure.")
                        }
                        try driver.capture("cancelled-during-hash", target: sheet)
                        hashCancelled = sample.context.isCancelled()
                        try driver.record("Bible cancel during actual caller hash", fields: ["operation": sample.context.id.uuidString,
                            "bytes": sample.progress.bytes, "hashedBytes": sample.progress.hashedBytes, "callerCancelled": sample.context.isCancelled()])
                        return nil
                    }
                    try await driver.wait("actual Bible render preview", seconds: 130) { driver.state(prefix + "assign", in: sheet) == true && driver.text(prefix + "image", in: sheet)?.count == 64 }
                    try await driver.reveal(prefix + "image", in: sheet)
                    try driver.visible([prefix + "image", prefix + "cancel", prefix + "assign"], in: sheet)
                    guard let digest = driver.text(prefix + "image", in: sheet) else { throw failed("The actual Bible preview has no image identity.") }
                    try driver.capture("rendered-preview", target: sheet)
                    try await driver.inspect(prefix + "inspect", in: sheet)
                    return digest
                }
                let beforeCancel = try await bibleDigest(context)
                do {
                    let gate = try BpyNativeHashGate(file: ProjectLocalFile.resolve(
                        SpatialSceneStore.revisionPath(scene: scene.id, revision: scene.revision) + "/scene.blend", dataRoot: root))
                    defer { gate.release() }
                    try await driver.click(prefix + "open." + locationID, in: window)
                    let loading = try await driver.sheet(prefix + "sheet")
                    try await driver.wait("Bible loading hash started", seconds: 30) { gate.sample != nil }
                    guard let sample = gate.sample, !sample.context.isCancelled() else { throw failed("The Bible loading hash was not active.") }
                    try await close(loading)
                    try await driver.wait("Bible closed loading token cancelled") { sample.context.isCancelled() }
                    guard !gate.timedOut else { throw failed("The Bible loading hash gate expired.") }
                    gate.release()
                    loadingCancelled = sample.context.isCancelled()
                    try driver.record("Bible close during loading", fields: ["operation": sample.context.id.uuidString,
                        "bytes": sample.progress.bytes, "hashedBytes": sample.progress.hashedBytes, "callerCancelled": sample.context.isCancelled()])
                }
                let afterLoadingClose = try await bibleDigest(context)
                guard afterLoadingClose == beforeCancel else { throw failed("Closing Bible preparation changed its assignment.") }
                var sheet = try await open()
                guard try await prepare(sheet, view: "interrupted_\(Int(scale * 100))", cancelWhileHashing: true) == nil else {
                    throw failed("The cancelled Bible render returned a preview.")
                }
                let afterHashCancel = try await bibleDigest(context)
                guard afterHashCancel == beforeCancel else { throw failed("Cancel during hashing changed the Bible.") }
                try await close(sheet)
                sheet = try await open()
                _ = try await prepare(sheet, view: "cancel_\(Int(scale * 100))")
                try await close(sheet)
                let afterPreparedCancel = try await bibleDigest(context)
                guard afterPreparedCancel == beforeCancel else { throw failed("Cancelling the actual rendered Bible preview changed its assignment.") }

                sheet = try await open()
                let viewID = "native_\(Int(scale * 100))"
                guard let preview = try await prepare(sheet, view: viewID) else { throw failed("The Bible preview was cancelled unexpectedly.") }
                try await driver.click(prefix + "assign", in: sheet)
                try await driver.wait("Bible assignment closes sheet") { window.attachedSheet == nil }
                let assigned = try await Task.detached { () throws -> (String, Bool) in
                    let bible = try YAMLArtifactStore(dataRoot: root).load(Bible.self, at: PipelineLayout.bibleFile)
                    try PipelineProductionAssetEvidence.requireBible(bible, dataRoot: root)
                    guard let location = bible.locations.first(where: { $0.id == locationID }), let path = location.sheets[viewID],
                          let references = try PipelineSpatialDerivationWriter.bibleViewReferences(location: location, viewID: viewID, dataRoot: root),
                          references.contains(where: { $0.role == "core.spatial-derivation" }) else { throw GateBlocked("The native Bible assignment lost its actual render proof.") }
                    let url = try ProjectLocalFile.resolve(path, dataRoot: root)
                    return (try FileDigest.sha256(of: url), NSImage(contentsOf: url)?.isValid == true)
                }.value
                guard assigned.0 == preview else { throw failed("Bible assignment differs from the inspected preview.") }
                try driver.capture("assigned", target: window)

                sheet = try await open()
                _ = try await prepare(sheet, view: "stale_\(Int(scale * 100))")
                let old = try await bibleDigest(context)
                let bible = try YAMLArtifactStore(dataRoot: context.dataRoot).load(Bible.self, at: PipelineLayout.bibleFile)
                guard var look = try ProductionPlanningAcceptanceFixture.object(bible.look) as? [String: Any] else { throw failed("The canonical Look could not be staged.") }
                look["style"] = bible.look.style + " Revision \(Int(scale * 100))."
                var arguments = try ProductionBibleToolFixture.arguments(bible)
                arguments["look"] = look
                try await ProductionPlanningAcceptanceFixture.run("write_bible", args: arguments, in: context)
                let changed = try await bibleDigest(context)
                guard changed != old else { throw failed("The stale Bible fixture did not publish another canonical revision.") }
                try await driver.click(prefix + "assign", in: sheet)
                try await driver.wait("stale Bible assignment reported") { !(driver.text(prefix + "failure", in: sheet) ?? "").isEmpty }
                let staleError = driver.text(prefix + "failure", in: sheet) ?? ""
                let afterStaleAssign = try await bibleDigest(context)
                guard window.attachedSheet === sheet, afterStaleAssign == changed else { throw failed("A stale native Bible assignment changed the newer revision.") }
                try await driver.reveal(prefix + "failure", in: sheet)
                try driver.capture("stale", target: sheet)
                try await driver.click(prefix + "reload", in: sheet)
                try await driver.wait("stale Bible reloaded") {
                    driver.state(prefix + "scene", in: sheet) == true && driver.text(prefix + "scene", in: sheet) == ""
                        && driver.state(prefix + "assign", in: sheet) == false && driver.text(prefix + "failure", in: sheet) == nil
                }
                let recoveredID = "recovered_\(Int(scale * 100))"
                guard let recoveredSHA = try await prepare(sheet, view: recoveredID) else { throw failed("The recovered Bible preview was cancelled unexpectedly.") }
                try await driver.click(prefix + "assign", in: sheet)
                try await driver.wait("reloaded Bible assignment closes sheet") { window.attachedSheet == nil }
                let recoveredAssigned = try await Task.detached { () throws -> String in
                    let bible = try YAMLArtifactStore(dataRoot: root).load(Bible.self, at: PipelineLayout.bibleFile)
                    try PipelineProductionAssetEvidence.requireBible(bible, dataRoot: root)
                    guard let path = bible.locations.first(where: { $0.id == locationID })?.sheets[recoveredID] else {
                        throw GateBlocked("The reloaded Bible preview was not assigned.")
                    }
                    let digest = try FileDigest.sha256(of: ProjectLocalFile.resolve(path, dataRoot: root))
                    guard digest == recoveredSHA else { throw GateBlocked("The reloaded Bible preview was not assigned exactly.") }
                    guard BpyRuntimeSelfTest.recordsSceneEditing else { return digest }
                    guard let location = bible.locations.first(where: { $0.id == locationID }) else { throw SpatialSceneError.changed }
                    let current = try PlanningWriterIO.reference(PipelineLayout.bibleFile, id: "assigned-bible",
                        role: "core.assigned-bible", dataRoot: root)
                    for id in [viewID, recoveredID] {
                        guard let references = try PipelineSpatialDerivationWriter.bibleViewReferences(location: location,
                            viewID: id, dataRoot: root) else { throw SpatialSceneError.changed }
                        try BpyRuntimeSelfTest.retainAssignment([current] + references, label: "bible-" + id, root: root, output: output)
                    }
                    return digest
                }.value
                try driver.capture("reloaded-assigned", target: window)
                let observed = try observedViewport(window)
                var result = driver.result()
                let inspected = driver.interactions.contains { $0["kind"] as? String == "pointer" && $0["id"] as? String == "production.image-inspection.close" }
                let cancelDigests = [afterLoadingClose, afterHashCancel, afterPreparedCancel]
                result.merge(["scale": scale, "requestedViewport": viewportValue(requestedViewport),
                    "viewport": viewportValue(observed), "cameraSelections": selections,
                    "nativeSceneAndCameraSelection": selections.count == 5 && selections.allSatisfy {
                        $0["sceneID"] as? String == scene.id.uuidString && $0["cameraID"] as? String == camera.id },
                    "requiredPurpose": selections.count == 5 && selections.allSatisfy {
                        $0["renderEnabledWithoutPurpose"] as? Bool == false && $0["renderEnabledWithPurpose"] as? Bool == true },
                    "realRenderedPreview": preview.count == 64 && assigned.1, "nativeImageInspection": inspected,
                    "exactPreviewAssigned": assigned.0 == preview,
                    "preparedCancelUnchanged": cancelDigests.allSatisfy { $0 == beforeCancel },
                    "staleAssignmentUnchanged": changed != old && afterStaleAssign == changed,
                    "reloadAndAssign": recoveredAssigned == recoveredSHA,
                    "cancelDuringHash": hashCancelled, "closeDuringLoading": loadingCancelled,
                    "previewSHA256": preview, "imageSHA256": assigned.0, "imageDecoded": assigned.1, "viewID": viewID, "recoveredViewID": recoveredID,
                    "recoveredImageSHA256": recoveredSHA, "recoveredAssignedSHA256": recoveredAssigned,
                    "bibleSHA256BeforeCancel": beforeCancel, "bibleSHA256AfterLoadingClose": afterLoadingClose,
                    "bibleSHA256AfterHashCancel": afterHashCancel, "bibleSHA256AfterPreparedCancel": afterPreparedCancel,
                    "bibleSHA256BeforeStale": old, "bibleSHA256StaleTarget": changed, "bibleSHA256AfterStaleAssign": afterStaleAssign,
                    "staleError": staleError]) { _, new in new }
                results.append(result)
            } catch { driver.failure(error); throw error }
        }
        return results
    }

    private static func documentWindow(_ context: ProductionPlanningAcceptanceFixture.Context) throws -> NSWindow {
        if context.document.windowControllers.isEmpty { context.document.makeWindowControllers() }
        guard let window = context.document.windowControllers.compactMap({ $0 as? EditorWindowController }).first?.window else {
            throw failed("The real document window is unavailable.")
        }
        window.setContentSize(requestedViewport); window.center(); window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return window
    }
    private static func requireViewport(_ window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        try await driver.wait("minimum document viewport") {
            window.contentView?.layoutSubtreeIfNeeded()
            return window.contentView?.bounds.size == requestedViewport
        }
    }
    private static let requestedViewport = NSSize(width: 960, height: 640)
    private static func observedViewport(_ window: NSWindow) throws -> NSSize {
        guard let size = window.contentView?.bounds.size else { throw failed("The real document window has no content.") }
        return size
    }
    private static func viewportValue(_ size: NSSize) -> [Double] { [Double(size.width), Double(size.height)] }
    private static func readBoard(_ context: ProductionPlanningAcceptanceFixture.Context) async throws -> StoryboardBundleSnapshot {
        let root = context.dataRoot
        return try await Task.detached { try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false) }.value
    }
    private static func assignedProof(_ context: ProductionPlanningAcceptanceFixture.Context, shotID: String, momentID: String) async throws -> StoryboardSketchProofV1 {
        let root = context.dataRoot
        return try await Task.detached {
            let board = try PlanningWriterIO.storyboard(dataRoot: root)
            guard let proof = board.timing.shots.first(where: { $0.id == shotID })?.moments.first(where: { $0.id == momentID })?.asset?.proof else {
                throw GateBlocked("The native Storyboard assignment has no proof.")
            }
            let value = try PlanningWriterIO.read(StoryboardSketchProofV1.self, at: proof.path, dataRoot: root)
            try PipelineStoryboardNativeMedia.requireCurrent(value, dataRoot: root)
            return value
        }.value
    }
    private static func bibleDigest(_ context: ProductionPlanningAcceptanceFixture.Context) async throws -> String {
        let root = context.dataRoot
        return try await Task.detached { try FileDigest.sha256(of: ProjectLocalFile.resolve(PipelineLayout.bibleFile, dataRoot: root)) }.value
    }
    private static func failed(_ message: String) -> GateBlocked { GateBlocked("Native visual sources: " + message) }
}
