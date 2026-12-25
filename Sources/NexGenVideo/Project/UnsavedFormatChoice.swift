import Foundation

/// The format packs the user chose since the last save, recorded outside the project. After a crash this record,
/// not the Recovery copy itself, proves that the copy's format is the user's own choice.
enum UnsavedFormatChoice {
    private struct Record: Codable {
        /// The saved project's format when the choices were made; nil without a format pack.
        let saved: ProjectPackBinding?
        var chosen: [ProjectPackBinding]
    }

    static let keyPrefix = "NGVUnsavedFormatChoice."

    /// Recorded before it is written, so a crash in between leaves a record without effect, never an unproven format.
    static func choose(_ binding: ProjectPackBinding, workingCopy: URL, packageURL: URL, key: String) throws {
        let saved: ProjectPackBinding?
        switch ProjectPluginSettings.bindingResolution(projectURL: packageURL) {
        case .absent: saved = nil
        case .bound(let value): saved = value
        case .unreadable: throw ProjectFormatSettingsUnavailableError()
        }
        var record = load(key: key).flatMap { $0.saved == saved ? $0 : nil } ?? Record(saved: saved, chosen: [])
        if !record.chosen.contains(binding) { record.chosen.append(binding) }
        UserDefaults.standard.set(try JSONEncoder().encode(record), forKey: keyPrefix + key)
        try ProjectPluginSettings.setActivePlugin(binding, projectURL: workingCopy)
    }

    static func clear(key: String) {
        UserDefaults.standard.removeObject(forKey: keyPrefix + key)
    }

    /// The recorded choice the Recovery copy at `recoveryURL` was left with, if the saved project has not changed since.
    static func recovered(from recoveryURL: URL, packageURL: URL, key: String) -> ProjectPackBinding? {
        guard ProjectIdentity.existingKey(for: packageURL) == key, ProjectIdentity.existingKey(for: recoveryURL) == key,
              let record = load(key: key) else { return nil }
        let saved: ProjectPluginSettings.BindingResolution = record.saved.map { .bound($0) } ?? .absent
        guard ProjectPluginSettings.bindingResolution(projectURL: packageURL) == saved,
              case .bound(let binding) = ProjectPluginSettings.bindingResolution(projectURL: recoveryURL) else { return nil }
        return record.chosen.first { $0 == binding }
    }

    private static func load(key: String) -> Record? {
        UserDefaults.standard.data(forKey: keyPrefix + key).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
    }
}
