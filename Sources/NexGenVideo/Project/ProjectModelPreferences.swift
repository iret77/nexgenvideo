import Foundation

/// The project's preferred model per production task, kept in its own package-root file.
struct ProjectModelPreferences: Sendable, Equatable {
    static let filename = "model-preferences.json"
    static let schema = 1

    private struct Stored: Codable {
        let schema: Int
        let preferred: [String: String]
    }

    /// Internal catalog model IDs keyed by `GenerationTask` raw value; keys this build doesn't know are kept.
    private(set) var entries: [String: String] = [:]
    /// Bytes this build can't read (a newer schema or damage), written back unchanged until the user replaces them.
    private(set) var unreadable: Data?
    /// The unreadable bytes the user agreed to replace with these preferences.
    private(set) var replaced: Data?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.entries == rhs.entries && lhs.unreadable == rhs.unreadable }

    init() {}

    init(_ preferred: [GenerationTask: String]) {
        for (task, id) in preferred where !id.isEmpty { entries[task.rawValue] = id }
    }

    var isUnreadable: Bool { unreadable != nil }

    func modelID(for task: GenerationTask) -> String? { entries[task.rawValue] }

    /// The first preferred model of a task that renders shots, nil while the project prefers none.
    var shotVideoModelID: String? {
        let tasks: [GenerationTask] = [.videoFromStartFrame, .videoFromFirstLastFrame, .videoFromReferences, .videoFromText,
                                       .videoExtend, .videoEdit]
        return tasks.lazy.compactMap { modelID(for: $0) }.first
    }

    /// Unreadable saved preferences stay; only `replacingUnreadable()` drops them, after the user agreed.
    mutating func setModelID(_ id: String?, for task: GenerationTask) {
        guard unreadable == nil else { return }
        entries[task.rawValue] = id.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Empty preferences in place of unreadable ones; readable ones unchanged.
    func replacingUnreadable() -> ProjectModelPreferences {
        guard let unreadable else { return self }
        var result = ProjectModelPreferences()
        result.replaced = unreadable
        return result
    }

    /// What a newer app saved since these were read, nil when they already account for it.
    func newerSaved(in root: URL) -> ProjectModelPreferences? {
        guard let saved = try? Self.read(in: root), let bytes = saved.unreadable, bytes != unreadable, bytes != replaced,
              ProjectFileFormat.isNewer(Self.filename, data: bytes) else { return nil }
        return saved
    }

    static func decode(_ data: Data) -> ProjectModelPreferences {
        var result = ProjectModelPreferences()
        if let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.schema == schema {
            result.entries = stored.preferred.filter { !$0.value.isEmpty }
        } else {
            result.unreadable = data
        }
        return result
    }

    /// `nil` when there is nothing to store, so a project without preferences keeps no file.
    func encoded() throws -> Data? {
        if let unreadable { return unreadable }
        guard !entries.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Stored(schema: Self.schema, preferred: entries))
    }

    /// A missing file means no preferences; a file that exists but can't be read fails like other package files.
    static func read(in root: URL) throws -> ProjectModelPreferences {
        let url = root.appendingPathComponent(filename)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              url.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent().path
                == root.standardizedFileURL.resolvingSymlinksInPath().path else { return ProjectModelPreferences() }
        return decode(try Data(contentsOf: url))
    }
}
