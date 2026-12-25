import Foundation

/// A project's stable identity — a UUID stored inside the package (`ngv.json`, alongside the active
/// format). Everything per-project keys off THIS, not the file path: the working copy, the caches,
/// telemetry. Because it travels inside the package, moving or renaming the `.ngv` keeps the same
/// identity, while a brand-new project (even one saved to a path a deleted project once occupied) gets
/// a fresh UUID — so their pipeline data can never cross-wire. Pre-UUID projects are migrated on first
/// access (a UUID is generated and written). See `docs/PROJECT_STORAGE.md`.
enum ProjectIdentity {
    private static let idKey = "id"
    private static let originsKey = "copiedFrom"

    /// The project's UUID, generating + persisting one on first access (migration for older packages).
    static func uuid(for packageURL: URL) throws -> String {
        if let existing = read(packageURL) { return existing }
        let fresh = UUID().uuidString
        try write(fresh, to: packageURL)
        return fresh
    }

    /// The filesystem key for this project's per-project stores (working copy, caches): `p-<uuid>`.
    static func key(for packageURL: URL) throws -> String {
        "p-" + (try uuid(for: packageURL))
    }

    /// The store key IF the package already carries an identity — without minting one. Use where a
    /// missing id should read as "not a known project" (e.g. the sweep's keep-set), not trigger a write.
    static func existingKey(for packageURL: URL) -> String? { read(packageURL).map { "p-" + $0 } }

    static func existingUUID(for packageURL: URL) -> String? { read(packageURL) }

    /// Whether evidence recorded under `uuid` belongs to this project: its own, or that of a project it was copied from.
    /// Never use this for spending: approvals and generation requests need the project's own `existingUUID`.
    static func recognizesEvidence(of uuid: String, in packageURL: URL) -> Bool {
        guard UUID(uuidString: uuid) != nil, let json = settings(packageURL), let id = validID(json) else { return false }
        return uuid == id || origins(json).contains(uuid)
    }

    private static func settings(_ packageURL: URL) -> [String: Any]? {
        let url = packageURL.appendingPathComponent(ProjectPluginSettings.filename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func validID(_ json: [String: Any]) -> String? {
        guard let id = json[idKey] as? String, UUID(uuidString: id) != nil else { return nil }
        return id
    }

    private static func origins(_ json: [String: Any]) -> [String] { json[originsKey] as? [String] ?? [] }

    private static func read(_ packageURL: URL) -> String? { settings(packageURL).flatMap(validID) }

    private static func write(_ id: String, to packageURL: URL) throws {
        let url = packageURL.appendingPathComponent(ProjectPluginSettings.filename)
        var json: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            guard let existing = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            json = existing
        }
        if let previous = validID(json) { json[originsKey] = origins(json) + [previous] }
        json[idKey] = id
        let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        try data.write(to: url, options: .atomic)
        guard read(packageURL) == id else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Force a new identity onto a package — used when a Save As / duplicate creates a distinct project
    /// from an existing one (the copied `ngv.json` would otherwise carry the source's UUID). The source's UUID stays
    /// recorded, so the evidence copied along keeps its proven owner.
    @discardableResult
    static func regenerate(at packageURL: URL) throws -> String {
        let id = UUID().uuidString
        try write(id, to: packageURL)
        return id
    }
}
