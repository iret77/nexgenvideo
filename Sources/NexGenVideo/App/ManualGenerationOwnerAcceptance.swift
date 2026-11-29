import AppKit
import NexGenEngine

@MainActor
enum ManualGenerationOwnerAcceptance {
    static func run(output: URL, scale: Double) async throws -> [String: Any] {
        let name = "manual-generation-\(Int(scale * 100))"
        let directory = output.appendingPathComponent(name, isDirectory: true)
        let package = directory.appendingPathComponent("Generation.ngv", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        var timeline = Timeline()
        timeline.width = 320; timeline.height = 180; timeline.fps = 30; timeline.settingsConfigured = true
        try JSONEncoder().encode(timeline).write(to: package.appendingPathComponent(Project.timelineFilename))
        try JSONEncoder().encode(MediaManifest()).write(to: package.appendingPathComponent(Project.manifestFilename))
        try JSONEncoder().encode(GenerationLog()).write(to: package.appendingPathComponent(Project.generationLogFilename))
        let document = try await VideoProject.load(from: package, agentService: AgentService(refreshBackendStatusOnInit: false))
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers(); document.showWindows()
        defer { document.close() }
        guard let window = document.windowControllers.first?.window else { throw GateBlocked("The native generation project did not open.") }
        window.setContentSize(AppTheme.Window.projectMin); window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let geometry = ProductionVisualSourcesDriver(window: window, output: directory, name: "manual-generation-window")
        try await geometry.wait("actual manual generation viewport and scale") {
            window.contentView?.bounds.size == AppTheme.Window.projectMin
                && AppTheme.Typography.validatedScale(UserDefaults.standard.double(forKey: AppTheme.Typography.scaleKey)) == scale
        }
        try await ManualGenerationAcceptance.run(editor: document.editorViewModel, directory: directory)
        let progressURL = directory.appendingPathComponent("manual-generation.json")
        guard let progress = try JSONSerialization.jsonObject(with: Data(contentsOf: progressURL)) as? [String: Any],
              progress["failure"] is NSNull,
              let interactions = progress["interactions"] as? [[String: Any]],
              let images = progress["screenshots"] as? [String], !images.isEmpty,
              let viewport = window.contentView?.bounds.size, viewport == AppTheme.Window.projectMin,
              AppTheme.Typography.validatedScale(UserDefaults.standard.double(forKey: AppTheme.Typography.scaleKey)) == scale else {
            throw GateBlocked("Native generation did not produce complete interaction evidence.")
        }
        let observed = Set(interactions.compactMap { $0["kind"] as? String == "verified-state" ? $0["label"] as? String : nil })
        let nativeScenario = progress["failure"] is NSNull && !images.isEmpty && Set(["manual image generation uses the native reviewed request",
            "source-only offering and native library picker", "native rerun loss is explicit"]).isSubset(of: observed)
        return ["viewport": [viewport.width, viewport.height], "effectiveScale": AppTheme.Typography.validatedScale(UserDefaults.standard.double(forKey: AppTheme.Typography.scaleKey)),
                "backingScale": window.backingScaleFactor, "interactions": interactions,
                "screenshots": images.map { name + "/" + $0 }, "nativeScenario": nativeScenario,
                "liveProvider": false, "progress": name + "/manual-generation.json"]
    }
}
