import Foundation
import NexGenEngine
import UniformTypeIdentifiers

/// Resolves versioned installs and legacy flat bundles.
enum PluginPaths {
    static let bundleExtension = "ngvpack"
    static let typeIdentifier = "de.h5ventures.nexgenvideo.format-pack"
    static var contentType: UTType {
        UTType(typeIdentifier) ?? UTType(filenameExtension: bundleExtension, conformingTo: .package) ?? .package
    }

    /// `~/Library/Application Support/NexGenVideo/Plugins`. Created on demand.
    static var installDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("NexGenVideo", isDirectory: true)
            .appendingPathComponent("Plugins", isDirectory: true)
    }

    /// The legacy install location used before project version pinning.
    static func installURL(id: String) -> URL {
        installDirectory.appendingPathComponent(id).appendingPathExtension(bundleExtension)
    }

    static func versionDirectory(id: String) -> URL {
        installDirectory.appendingPathComponent(id, isDirectory: true)
    }

    static func installURL(id: String, version: String) -> URL {
        versionDirectory(id: id)
            .appendingPathComponent(version)
            .appendingPathExtension(bundleExtension)
    }

    struct CatalogReceipt: Codable {
        let archiveSHA256: String
        let bundleFileNumber: UInt64

        static func url(for destination: URL) -> URL {
            destination.deletingLastPathComponent().appendingPathComponent(destination.lastPathComponent + ".catalog.json")
        }

        static func fileNumber(_ url: URL) -> UInt64? {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeDirectory else { return nil }
            return (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        }

        static func read(for destination: URL) -> Self? {
            guard let data = try? Data(contentsOf: url(for: destination)) else { return nil }
            return try? JSONDecoder().decode(Self.self, from: data)
        }
    }

    static func pendingURL(for destination: URL) -> URL {
        destination.deletingLastPathComponent().appendingPathComponent(".pending-" + destination.lastPathComponent)
    }

    // The directory's identity follows it through the atomic swap, so the old copy never becomes pending.
    static func preferredBundle(for destination: URL) -> URL {
        let pending = pendingURL(for: destination)
        guard let number = CatalogReceipt.fileNumber(pending),
              CatalogReceipt.read(for: destination)?.bundleFileNumber == number else { return destination }
        return pending
    }

    static func matchesCatalog(_ entry: PluginCatalog.Entry) -> Bool {
        guard isValidID(entry.id), isValidVersion(entry.version) else { return false }
        let destination = installURL(id: entry.id, version: entry.version)
        guard let receipt = CatalogReceipt.read(for: destination),
              receipt.archiveSHA256.caseInsensitiveCompare(entry.sha256) == .orderedSame,
              CatalogReceipt.fileNumber(preferredBundle(for: destination)) == receipt.bundleFileNumber else { return false }
        return true
    }

    static func installedBundle(id: String, version: String) -> URL? {
        let versioned = installURL(id: id, version: version)
        if FileManager.default.fileExists(atPath: versioned.path) { return preferredBundle(for: versioned) }
        let legacy = installURL(id: id)
        guard let info = PluginBundleInfo(bundleURL: legacy),
              info.id == id, info.version == version else { return nil }
        return legacy
    }

    /// Every installed `.ngvpack`, including legacy flat bundles, sorted by path.
    static func installedBundles() -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: installDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var bundles = entries.filter { $0.pathExtension == bundleExtension }
        for directory in entries where directory.pathExtension.isEmpty {
            let versions = (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            bundles.append(contentsOf: versions.filter { $0.pathExtension == bundleExtension }.map { preferredBundle(for: $0) })
        }
        return bundles.sorted { $0.path < $1.path }
    }

    /// A pack id safe to use as a path component: lowercase alphanumerics, `-`,
    /// `_`; non-empty; no separators or dots. Guards the catalog against a
    /// malicious `id` traversing out of the install directory.
    static func isValidID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 64 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_")
        return id.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func isValidVersion(_ version: String) -> Bool {
        SemanticVersion(version) != nil && !version.contains("/")
    }
}
