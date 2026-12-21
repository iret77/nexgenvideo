import Foundation

/// The ai-film-production source revision that a project's production knowledge comes from.
///
/// A project without a pin runs on `legacy` (3.1.1, the revision every project used before pins
/// existed). New projects pin `current` when their pipeline is created. Opening a project never
/// rewrites its pin.
public enum ProductionKnowledgeRevisionV1: String, Codable, Sendable, CaseIterable {
    case v3_1_1 = "3.1.1"
    case v3_6_0 = "3.6.0"
    case v3_8_2 = "3.8.2"

    /// The revision of every project that has no pin.
    public static let legacy: Self = .v3_1_1
    /// The revision new projects pin.
    public static let current: Self = .v3_8_2

    /// The source repository commit the bundled libraries of this revision were built from.
    /// The archives of 3.6.0 and 3.8.2 are identical to their upstream tags at these commits.
    public var sourceCommit: String {
        switch self {
        case .v3_1_1: return "0333751214c7af17977dd33f0ba88ba9c352421e"
        case .v3_6_0: return "46a02f2038df1944ff58ff435fb406010f76b3e8"
        case .v3_8_2: return "d2b403dd01d8ebe5d51b25cffb836dbc404aa806"
        }
    }

    /// SHA256 of the supplied skill archive, when the revision was supplied as one.
    public var sourceArchiveSHA256: String? {
        switch self {
        case .v3_1_1: return nil
        case .v3_6_0: return "f962bc5b419c68a99046c04f328090d320bb82a4929914bedea0891d4abc29d4"
        case .v3_8_2: return "aa90da709b973d60e10fa7b9d8faffe0cacd586779a2337a4f15c5e1b18e3e98"
        }
    }

    /// True when prompts follow the economy doctrine: plan directives enter a prompt only with a
    /// recorded reason instead of being projected into every prompt.
    public var appliesEconomyDoctrine: Bool {
        self != .v3_1_1
    }

    /// True when a scene is planned as one continuity plan before motion, and stills, takes and cuts
    /// are accepted only on evidence for each requirement (skill 3.8.2 rules 1 and 8, B7, W5, W10).
    public var appliesEvidenceDoctrine: Bool {
        switch self {
        case .v3_1_1, .v3_6_0: return false
        case .v3_8_2: return true
        }
    }
}

/// The project's knowledge pin, stored in the engine data root.
public struct ProductionKnowledgePinV1: Codable, Sendable, Equatable {
    public static let schemaVersion = "production-knowledge-pin/v1"
    public static let filename = "production-knowledge-pin.json"

    public let schema: String
    public let revision: ProductionKnowledgeRevisionV1
    public let sourceCommit: String
    public let sourceArchiveSHA256: String?

    public init(revision: ProductionKnowledgeRevisionV1) {
        schema = Self.schemaVersion
        self.revision = revision
        sourceCommit = revision.sourceCommit
        sourceArchiveSHA256 = revision.sourceArchiveSHA256
    }

    func validate() throws {
        guard schema == Self.schemaVersion,
              sourceCommit == revision.sourceCommit,
              sourceArchiveSHA256 == revision.sourceArchiveSHA256 else {
            throw ProductionKnowledgeErrorV1.invalidValue(
                path: Self.filename,
                reason: "the pin does not match the bundled \(revision.rawValue) knowledge"
            )
        }
    }
}

/// Reads and writes the project's knowledge pin.
public enum ProductionKnowledgePinStoreV1 {
    public static func url(dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent(ProductionKnowledgePinV1.filename, isDirectory: false)
    }

    /// The stored pin, or nil when the project has none.
    public static func load(dataRoot: URL) throws -> ProductionKnowledgePinV1? {
        let url = url(dataRoot: dataRoot)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ProductionKnowledgeErrorV1.missingResource(ProductionKnowledgePinV1.filename)
        }
        let pin: ProductionKnowledgePinV1
        do {
            pin = try JSONDecoder().decode(ProductionKnowledgePinV1.self, from: data)
        } catch {
            throw ProductionKnowledgeErrorV1.invalidValue(
                path: ProductionKnowledgePinV1.filename,
                reason: "unreadable or unknown knowledge revision; a newer NexGenVideo may have written it"
            )
        }
        try pin.validate()
        return pin
    }

    /// The revision the project runs on: its pin, or `legacy` when it has none.
    public static func revision(dataRoot: URL) throws -> ProductionKnowledgeRevisionV1 {
        try load(dataRoot: dataRoot)?.revision ?? .legacy
    }

    /// Pin a newly created project. Call only right after its pipeline was created; an existing
    /// pin is returned unchanged and never overwritten.
    @discardableResult
    public static func pinNewProject(
        dataRoot: URL,
        revision: ProductionKnowledgeRevisionV1 = .current
    ) throws -> ProductionKnowledgePinV1 {
        if let existing = try load(dataRoot: dataRoot) { return existing }
        let pin = ProductionKnowledgePinV1(revision: revision)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(pin)
        data.append(0x0A)
        try data.write(to: url(dataRoot: dataRoot), options: [.atomic])
        return pin
    }
}

final class ProductionKnowledgeRevisionCatalogCache: @unchecked Sendable {
    private let lock = NSLock()
    private var catalogs: [ProductionKnowledgeRevisionV1: ProductionKnowledgeCatalogV1] = [:]

    func load(
        _ revision: ProductionKnowledgeRevisionV1,
        _ loader: () throws -> ProductionKnowledgeCatalogV1
    ) rethrows -> ProductionKnowledgeCatalogV1 {
        lock.lock()
        defer { lock.unlock() }
        if let catalog = catalogs[revision] { return catalog }
        let loaded = try loader()
        catalogs[revision] = loaded
        return loaded
    }
}

private let revisionCatalogCache = ProductionKnowledgeRevisionCatalogCache()

extension EngineProductionKnowledgeResourcesV1 {
    /// Directory of a non-legacy revision's libraries, below the knowledge root.
    public static func revisionRootURL(_ revision: ProductionKnowledgeRevisionV1) throws -> URL {
        try rootURL()
            .appendingPathComponent("versions", isDirectory: true)
            .appendingPathComponent(revision.rawValue, isDirectory: true)
    }

    /// The catalog of one knowledge revision. `legacy` is the catalog `loadCatalog()` returns.
    /// Any other revision keeps the profiles and NGV libraries and replaces every
    /// `film-production-*` library with that revision's libraries.
    public static func loadCatalog(revision: ProductionKnowledgeRevisionV1) throws -> ProductionKnowledgeCatalogV1 {
        if revision == .legacy { return try loadCatalog() }
        return try revisionCatalogCache.load(revision) {
            let base = try loadCatalog()
            let overlay = try ProductionKnowledgeLoaderV1(rootURL: revisionRootURL(revision)).load()
            guard overlay.profiles.isEmpty, !overlay.libraries.isEmpty,
                  overlay.libraries.allSatisfy({
                      $0.version.rawValue == revision.rawValue
                          && $0.id.rawValue.hasPrefix(sourceLibraryPrefix)
                          && $0.provenance.sourceCommit == revision.sourceCommit
                  }) else {
                throw ProductionKnowledgeErrorV1.invalidValue(
                    path: "versions/\(revision.rawValue)/manifest.json",
                    reason: "a revision may only contain its own \(sourceLibraryPrefix)* libraries"
                )
            }
            let kept = base.libraries.filter { !$0.id.rawValue.hasPrefix(sourceLibraryPrefix) }
            return try ProductionKnowledgeCatalogV1(profiles: base.profiles, libraries: kept + overlay.libraries)
        }
    }

    /// The catalog of the project's pinned revision (`legacy` when it has no pin).
    public static func loadCatalog(dataRoot: URL) throws -> ProductionKnowledgeCatalogV1 {
        try loadCatalog(revision: ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot))
    }

    /// Library ID prefix of the libraries built from the ai-film-production source.
    public static let sourceLibraryPrefix = "film-production-"
}
