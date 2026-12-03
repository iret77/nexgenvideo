import Foundation

struct ProjectEntry: Codable, Identifiable, Sendable {
    let id: UUID
    var url: URL
    var createdDate: Date
    var lastOpenedDate: Date

    var name: String { url.deletingPathExtension().lastPathComponent }
    var isAccessible: Bool { FileManager.default.fileExists(atPath: url.path) }
}

@Observable
@MainActor
final class ProjectRegistry {
    static let shared = ProjectRegistry()

    private(set) var entries: [ProjectEntry] = []

    var sortedEntries: [ProjectEntry] {
        entries.sorted { $0.lastOpenedDate > $1.lastOpenedDate }
    }

    private var fileURL: URL
    private let disk: ProjectRegistryDisk
    private var isLoading = false
    private var pendingMutations: [(inout [ProjectEntry]) -> Void] = []

    private init() {
        // App state, not project data: the registry lives in Application Support (Apple's guidance),
        // never in the user's projects folder. Migrate a legacy in-folder registry on first run.
        let appStateURL = AppPaths.applicationSupport.appendingPathComponent(Project.registryFilename)
        Self.migrateLegacyRegistry(to: appStateURL)
        fileURL = appStateURL
        disk = ProjectRegistryDisk(trash: ProjectRegistryDisk.moveToTrash)
        load()
    }

    /// One-time move of `project-registry.json` out of the projects folder into Application Support.
    private nonisolated static func migrateLegacyRegistry(to newURL: URL) {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: newURL.path) else { return }
        let legacy = Project.storageDirectory.appendingPathComponent(Project.registryFilename)
        guard fm.fileExists(atPath: legacy.path) else { return }
        AppPaths.ensure(AppPaths.applicationSupport)
        try? fm.moveItem(at: legacy, to: newURL)
    }

    init(fileURL: URL, trash: @escaping @Sendable (URL) throws -> Void = ProjectRegistryDisk.moveToTrash) {
        self.fileURL = fileURL
        disk = ProjectRegistryDisk(trash: trash)
        entries = Self.deduped(Self.loadEntries(from: fileURL))
    }

    // MARK: - Identity

    /// Canonical identity for dedupe. Comparing URLs directly treats `…/Debug.ngv` and
    /// `…/Debug.ngv/` as different projects — save panels return the file form while package
    /// documents carry the directory form — so the same project showed up twice on Home.
    private nonisolated static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Collapse entries that point at the same file under different URL spellings (heals
    /// registries that already contain such duplicates). Keeps first-seen order, the newest
    /// lastOpenedDate (and its URL spelling), and the earliest createdDate.
    private nonisolated static func deduped(_ entries: [ProjectEntry]) -> [ProjectEntry] {
        var indexByPath: [String: Int] = [:]
        var result: [ProjectEntry] = []
        for entry in entries {
            let key = canonicalPath(entry.url)
            if let i = indexByPath[key] {
                result[i].createdDate = min(result[i].createdDate, entry.createdDate)
                if entry.lastOpenedDate > result[i].lastOpenedDate {
                    result[i].lastOpenedDate = entry.lastOpenedDate
                    result[i].url = entry.url
                }
            } else {
                indexByPath[key] = result.count
                result.append(entry)
            }
        }
        return result
    }

    // MARK: - Mutations

    func register(_ url: URL) {
        let key = Self.canonicalPath(url)
        let resolved = url.standardizedFileURL
        mutate { entries in
            if let index = entries.firstIndex(where: { Self.canonicalPath($0.url) == key }) {
                entries[index].lastOpenedDate = Date()
            } else {
                entries.append(ProjectEntry(id: UUID(), url: resolved, createdDate: Date(), lastOpenedDate: Date()))
            }
        }
    }

    func remove(_ url: URL) {
        let key = Self.canonicalPath(url)
        mutate { entries in
            entries.removeAll { Self.canonicalPath($0.url) == key }
        }
    }

    func delete(_ url: URL) async throws {
        // Read identity while the package still exists — once trashed, its UUID is unreadable.
        let key = ProjectIdentity.existingKey(for: url)
        try await disk.trashIfPresent(url)
        remove(url)
        // Retire the project's working copy now instead of waiting for the age sweep.
        if let key {
            ProjectWorkingCopy.discard(key: key)
        }
    }

    func updateURL(from oldURL: URL, to newURL: URL) {
        let oldKey = Self.canonicalPath(oldURL)
        let resolvedNew = newURL.standardizedFileURL
        mutate { entries in
            if let index = entries.firstIndex(where: { Self.canonicalPath($0.url) == oldKey }) {
                entries[index].url = resolvedNew
                entries[index].lastOpenedDate = Date()
            }
        }
    }

    // MARK: - Persistence

    private func load() {
        isLoading = true
        Task { [weak self] in
            guard let self else { return }
            let loaded = await self.disk.load(from: self.fileURL)
            self.finishLoading(loaded)
        }
    }

    private func save() {
        Self.saveEntries(entries, to: fileURL)
    }

    private func mutate(_ apply: @escaping (inout [ProjectEntry]) -> Void) {
        guard !isLoading else {
            pendingMutations.append(apply)
            return
        }
        apply(&entries)
        save()
        NotificationCenter.default.post(name: .projectRegistryChanged, object: self)
    }

    private func finishLoading(_ loaded: [ProjectEntry]) {
        let cleaned = Self.deduped(loaded)
        entries = cleaned
        isLoading = false
        guard !pendingMutations.isEmpty else {
            // Heal a registry that already carried same-file duplicates on disk.
            if cleaned.count != loaded.count { save() }
            NotificationCenter.default.post(name: .projectRegistryChanged, object: self)
            return
        }

        let mutations = pendingMutations
        pendingMutations.removeAll()
        for mutation in mutations {
            mutation(&entries)
        }
        save()
        NotificationCenter.default.post(name: .projectRegistryChanged, object: self)
    }

    fileprivate nonisolated static func loadEntries(from fileURL: URL) -> [ProjectEntry] {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([ProjectEntry].self, from: data) else { return [] }
        return decoded
    }

    fileprivate nonisolated static func saveEntries(_ entries: [ProjectEntry], to fileURL: URL) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

actor ProjectRegistryDisk {
    nonisolated static func moveToTrash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    private let trash: @Sendable (URL) throws -> Void

    init(trash: @escaping @Sendable (URL) throws -> Void) {
        self.trash = trash
    }

    func load(from fileURL: URL) -> [ProjectEntry] {
        AppPaths.ensure(fileURL.deletingLastPathComponent())
        return ProjectRegistry.loadEntries(from: fileURL)
    }

    func trashIfPresent(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try trash(url)
    }
}
