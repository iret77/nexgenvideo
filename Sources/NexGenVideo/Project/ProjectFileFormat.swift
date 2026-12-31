import Foundation

/// The files the app writes as a whole into a project and that name their own format version.
enum ProjectFileFormat {
    private struct Header: Decodable {
        let version: Int?
        let schema: Int?

        private enum CodingKeys: String, CodingKey { case version, schema }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            version = try? values.decode(Int.self, forKey: .version)
            schema = try? values.decode(Int.self, forKey: .schema)
        }
    }

    /// Without one of these in a readable format, this build can't continue the project.
    static let required = [Project.manifestFilename, Project.generationLogFilename]
    /// A newer one stays as it is while the rest of the project is written.
    private static let independent = [ProjectModelPreferences.filename, ProjectEditorState.filename]

    static func isVersioned(_ name: String) -> Bool { required.contains(name) || independent.contains(name) }

    static func isNewer(_ name: String, at url: URL) -> Bool {
        guard isVersioned(name), let data = try? Data(contentsOf: url) else { return false }
        return isNewer(name, data: data)
    }

    static func isNewer(_ name: String, data: Data) -> Bool {
        guard isVersioned(name), let header = try? JSONDecoder().decode(Header.self, from: data) else { return false }
        switch name {
        case Project.manifestFilename: return (header.version ?? 0) > MediaManifest.currentVersion
        case Project.generationLogFilename: return (header.version ?? 0) > GenerationSpendLedger.settledLogVersion
        case ProjectModelPreferences.filename: return (header.schema ?? 0) > ProjectModelPreferences.schema
        case ProjectEditorState.filename: return (header.schema ?? 0) > ProjectEditorState.schema
        default: return false
        }
    }
}
