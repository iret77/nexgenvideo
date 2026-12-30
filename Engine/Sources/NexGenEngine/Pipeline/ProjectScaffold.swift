import Foundation

/// Project folder layout for a fresh project. The generic mechanism; a pack
/// contributes its own subdirs via `extraDirs`. Port of `core/layout.py`. Reuses
/// `PipelineLayout` (core subdirs, user dirs) and the Gates / ProjectMeta artifact types.
public enum ProjectScaffold {
    public enum ScaffoldError: Swift.Error, Sendable, Equatable {
        /// `home` already contains a project. Port of the `FileExistsError` in `init_project`.
        case alreadyAProject(URL)
    }

    /// Files only a production writes. Exports and stray files beside them are no production.
    private static let productionFiles = [
        PipelineLayout.projectFile, PipelineLayout.gatesFile, PipelineLayout.briefFile, PipelineLayout.bibleFile,
        ScriptV1.currentPath, StoryboardV2.currentPath, ShotPlanningDraftV1.currentPath,
    ]

    /// Whether `base` holds production files, readable or not. A symbolic link in their place counts too.
    public static func holdsProductionFiles(in base: URL) -> Bool {
        let fm = FileManager.default
        if productionFiles.contains(where: {
            let path = base.appendingPathComponent($0).path
            return fm.fileExists(atPath: path) || (try? fm.destinationOfSymbolicLink(atPath: path)) != nil
        }) { return true }
        // The Shot List has no current file, only its revisions.
        let shotLists = (try? fm.contentsOfDirectory(atPath: base.appendingPathComponent("shotlist").path)) ?? []
        return shotLists.contains { ProductionPlanningLineageV2.projectionRevision(filename: $0) != nil }
    }

    /// Create each subdir under `base` and drop a `.gitkeep` in it. Port of
    /// `layout.py::_make_dirs`.
    private static func makeDirs(_ base: URL, _ subdirs: [String]) throws {
        for sub in subdirs {
            let dir = base.appendingPathComponent(sub)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let gitkeep = dir.appendingPathComponent(".gitkeep")
            if !FileManager.default.fileExists(atPath: gitkeep.path) {
                FileManager.default.createFile(atPath: gitkeep.path, contents: nil)
            }
        }
    }

    /// Create a fresh project below `home` and return its data root
    /// (`home/pipeline`). `extraDirs` are the active pack's subdirs. Fails if
    /// `home` already holds a project or its files. Port of `layout.py::init_project`.
    @discardableResult
    public static func initProject(
        home: URL, name: String, mode: Mode = .beat, budgetEur: Double = 50.0,
        extraDirs: [String] = [], today: () -> String = ProjectScaffold.todayISODate
    ) throws -> URL {
        let home = home.standardizedFileURL
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let dataRoot = home.appendingPathComponent(DataRootResolver.pipelineDirname)
        // Unreadable or incomplete production files are still a project; they are never overwritten.
        if holdsProductionFiles(in: dataRoot) || DataRootResolver.dataRoot(of: home) != nil {
            throw ScaffoldError.alreadyAProject(home)
        }

        try makeDirs(dataRoot, PipelineLayout.coreSubdirs + extraDirs)
        try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: dataRoot)

        let store = YAMLArtifactStore(dataRoot: dataRoot)
        try store.save(
            ProjectMeta(project: name, mode: mode, budgetEur: budgetEur, created: today()),
            to: PipelineLayout.projectFile
        )
        try store.save(Gates(project: name), to: PipelineLayout.gatesFile)
        return dataRoot
    }

    /// `date.today().isoformat()` — local calendar date as `YYYY-MM-DD`.
    public static func todayISODate() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }
}
