import CryptoKit
import Foundation
import NexGenEngine

/// Downloads, verifies, and installs a catalog pack, then loads it through the
/// same gate as a startup pack.
///
/// The install is staged and atomic: the download is checksum-verified, unpacked
/// into a temp dir, and run through ALL non-executing gates (metadata, minAppVersion,
/// code signature) THERE — the working install on disk is only swapped once every
/// gate has passed. A bad bundle therefore can never overwrite a good one. Pack
/// URLs must be https (defense against a tampered catalog pointing at plaintext).
@MainActor
enum PluginInstaller {
    private static var inFlight: [String: Task<InstalledPluginRecord, Error>] = [:]

    enum InstallError: LocalizedError {
        case insecureURL(String)
        case download(String)
        case checksumMismatch(expected: String, actual: String)
        case unpack(String)
        case uninstallMismatch(id: String, version: String)
        case idMismatch(expected: String, found: String)
        case versionMismatch(expected: String, found: String)
        case schemaMismatch(expected: String, found: String)
        case versionCollision(String)
        case gate(PluginIncompatibility)

        var errorDescription: String? {
            switch self {
            case .insecureURL(let url):
                return "Refused an insecure pack URL — \(url). Packs must be served over HTTPS."
            case .download(let detail): return "Download failed — \(detail)."
            case .checksumMismatch:
                return "The download didn't match its checksum and was discarded."
            case .unpack(let detail): return "Couldn't unpack the pack — \(detail)."
            case .uninstallMismatch(let id, let version):
                return "The selected pack does not match \(id) \(version) and was not removed."
            case .idMismatch(let expected, let found):
                return "The pack identifies as \"\(found)\" but the catalog listed \"\(expected)\"."
            case .versionMismatch(let expected, let found):
                return "The pack is version \(found), but the catalog listed \(expected)."
            case .schemaMismatch(let expected, let found):
                return "The pack's project schema is \(found), but the catalog listed \(expected)."
            case .versionCollision(let version):
                return "Version \(version) is already installed with different contents. Install a different version."
            case .gate(let reason): return reason.reason
            }
        }
    }

    /// Install (or update) `entry` over the network. Thin wrapper over the staged
    /// pipeline with the real downloader injected.
    @discardableResult
    static func install(
        _ entry: PluginCatalog.Entry,
        appVersion: String? = AppVersion.marketing
    ) async throws -> InstalledPluginRecord {
        if let existing = inFlight[entry.id] {
            let record = try await existing.value
            if record.version == entry.version {
                return record
            }
            return try await install(entry, appVersion: appVersion)
        }
        let task = Task { @MainActor in
            defer { inFlight.removeValue(forKey: entry.id) }
            return try await install(
                entry,
                appVersion: appVersion,
                fetch: { try await download($0) }
            )
        }
        inFlight[entry.id] = task
        return try await task.value
    }

    /// The staged install pipeline: https-guard → catalog gate → fetch → checksum → unpack → gate the
    /// STAGED copy → atomically swap into place → load (only when this id isn't already
    /// resident). `fetch` is injected so the checksum/gate/swap ordering is testable
    /// offline. Throws `InstallError` with a user-facing reason; on any failure the
    /// prior install is left intact.
    @discardableResult
    static func install(
        _ entry: PluginCatalog.Entry,
        appVersion: String?,
        fetch: @MainActor (URL) async throws -> Data
    ) async throws -> InstalledPluginRecord {
        // Finding 5: reject non-https pack URLs before any network access.
        guard isHTTPS(entry.url) else {
            throw InstallError.insecureURL(entry.url.absoluteString)
        }
        if let reason = PluginManager.catalogIncompatibility(entry, appVersion: appVersion) {
            throw InstallError.gate(reason)
        }

        let data = try await fetch(entry.url)

        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual.caseInsensitiveCompare(entry.sha256) == .orderedSame else {
            throw InstallError.checksumMismatch(expected: entry.sha256, actual: actual)
        }

        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("ngvpack-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let zipURL = work.appendingPathComponent("pack.zip")
        try data.write(to: zipURL)
        let extractDir = work.appendingPathComponent("x", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        try await unzip(zipURL, into: extractDir)

        guard let unpacked = firstBundle(in: extractDir) else {
            throw InstallError.unpack("no .ngvpack inside the archive")
        }
        let expectedTree = try localBundleFingerprint(unpacked)
        guard let info = PluginBundleInfo(bundleURL: unpacked) else {
            throw InstallError.gate(.malformedMetadata("its Info.plist is missing or unreadable"))
        }
        guard info.id == entry.id else {
            throw InstallError.idMismatch(expected: entry.id, found: info.id)
        }
        guard info.version == entry.version else {
            throw InstallError.versionMismatch(expected: entry.version, found: info.version)
        }
        guard info.projectSchema == entry.projectSchema else {
            throw InstallError.schemaMismatch(
                expected: entry.projectSchema,
                found: info.projectSchema
            )
        }
        guard Set(info.migratesFrom) == Set(entry.migratesFrom) else {
            throw InstallError.schemaMismatch(
                expected: entry.migratesFrom.joined(separator: ", "),
                found: info.migratesFrom.joined(separator: ", ")
            )
        }

        return try installValidatedBundle(unpacked, info: info, appVersion: appVersion,
                                          preserveVersion: false, expectedTree: expectedTree)
    }

    @discardableResult
    static func installLocal(
        at source: URL,
        appVersion: String? = AppVersion.marketing
    ) throws -> InstalledPluginRecord {
        guard source.isFileURL, source.pathExtension == PluginPaths.bundleExtension,
              try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
              try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw InstallError.unpack("choose a .ngvpack bundle from disk")
        }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("ngvpack-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let staged = work.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        let expected = try localBundleFingerprint(source)
        try FileManager.default.copyItem(at: source, to: staged)
        guard try localBundleFingerprint(staged) == expected else {
            throw InstallError.unpack("the pack changed while it was being copied; select it again")
        }
        guard let info = PluginBundleInfo(bundleURL: staged) else {
            throw InstallError.gate(.malformedMetadata("its Info.plist is missing or unreadable"))
        }
        guard inFlight[info.id] == nil else {
            throw InstallError.unpack("finish the current pack download before installing another version")
        }
        return try installValidatedBundle(staged, info: info, appVersion: appVersion,
                                          preserveVersion: true, expectedTree: expected)
    }

    private static func installValidatedBundle(
        _ unpacked: URL,
        info: PluginBundleInfo,
        appVersion: String?,
        preserveVersion: Bool,
        expectedTree: String
    ) throws -> InstalledPluginRecord {
        guard PluginPaths.isValidID(info.id), PluginPaths.isValidVersion(info.version) else {
            throw InstallError.unpack("the pack id or version is invalid")
        }
        if let reason = PluginGate.evaluate(info: info, appVersion: appVersion) {
            throw InstallError.gate(reason)
        }
        do {
            _ = try PhaseContractBundleLoader.prepare(
                identity: PhaseContractBundleIdentity(
                    id: info.id,
                    version: info.version,
                    engineContract: info.engineContract,
                    pipelineContractVersion: info.pipelineContractVersion,
                    resourceRoot: info.resourceRoot
                ),
                bundleURL: unpacked
            )
        } catch {
            throw InstallError.gate(
                .malformedMetadata(error.localizedDescription)
            )
        }
        if let reason = PluginSignature.verify(bundleURL: unpacked, host: PluginSignature.hostSigningState()) {
            throw InstallError.gate(reason)
        }
        guard try localBundleFingerprint(unpacked) == expectedTree else {
            throw InstallError.unpack("the pack changed during validation; select it again")
        }

        // Capture "already resident this process" BEFORE the swap. A dylib for this id can't be
        // unloaded, so the new code can't go live until relaunch. Use RESIDENCY (was the code ever
        // mapped in?), not registration — a pack that loaded but failed to register (a broken build)
        // is still resident, so its update also needs a restart rather than re-showing "Damaged".
        let alreadyLoaded = PluginLoader.isResident(info.id)

        // All gates passed — now atomically swap the validated bundle into place.
        _ = try installDirectoryIdentities(id: info.id, create: false)
        var existing = preserveVersion ? PluginPaths.installedBundle(id: info.id, version: info.version) : nil
        var replacesDamaged = false
        if let installed = existing {
            try validateInstalledLocation(installed)
            if try localBundleFingerprint(installed) != localBundleFingerprint(unpacked) {
                if PluginSignature.verify(bundleURL: installed, host: PluginSignature.hostSigningState()) != nil {
                    replacesDamaged = true
                    existing = nil
                } else if try contentFingerprint(installed) != contentFingerprint(unpacked) {
                    throw InstallError.versionCollision(info.version)
                }
            }
        }
        let dest: URL
        if let existing {
            dest = existing
        } else {
            try commitValidatedBundle(unpacked, id: info.id, version: info.version,
                                      replaceExisting: !preserveVersion || replacesDamaged, expectedTree: expectedTree)
            dest = PluginPaths.installURL(id: info.id, version: info.version)
        }
        PluginLoader.clearRuntimeRejection(
            id: info.id,
            version: info.version
        )

        if alreadyLoaded {
            if existing != nil,
               PluginLoader.liveBinding(id: info.id)?.version == info.version,
               let record = PluginLoader.installed.first(where: { $0.id == info.id && $0.version == info.version }) {
                return record
            }
            return PluginLoader.markUpdatePendingRestart(info, bundleURL: dest)
        }

        guard let binding = ProjectPackBinding(
            id: info.id,
            version: info.version,
            projectSchema: info.projectSchema
        ), let record = PluginLoader.activate(binding, appVersion: appVersion) else {
            throw InstallError.unpack("the installed pack didn't reappear in the library")
        }
        if let reason = record.incompatibility { throw InstallError.gate(reason) }
        return record
    }

    static func localBundleFingerprint(_ root: URL) throws -> String {
        try fingerprint(root, ignoringSignature: false)
    }

    /// Two builds of the same pack version differ only in when they were signed.
    static func contentFingerprint(_ root: URL) throws -> String {
        try fingerprint(root, ignoringSignature: true)
    }

    private static func fingerprint(_ root: URL, ignoringSignature: Bool) throws -> String {
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        var digest = SHA256()
        func visit(_ url: URL, relative: String) throws {
            if ignoringSignature, url.lastPathComponent == "_CodeSignature" { return }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolved == base || resolved.hasPrefix(base + "/") else {
                throw InstallError.unpack("the pack contains a link outside its bundle")
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let type = attributes[.type] as? FileAttributeType,
                  let mode = attributes[.posixPermissions] as? NSNumber else {
                throw InstallError.unpack("the pack contains an unreadable file")
            }
            let payload: String
            switch type {
            case .typeDirectory: payload = ""
            case .typeRegular where ignoringSignature:
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                payload = SHA256.hash(data: unsignedCode(data) ?? data).map { String(format: "%02x", $0) }.joined()
            case .typeRegular:
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                var fileDigest = SHA256()
                while let block = try handle.read(upToCount: 1024 * 1024), !block.isEmpty { fileDigest.update(data: block) }
                payload = fileDigest.finalize().map { String(format: "%02x", $0) }.joined()
            case .typeSymbolicLink:
                payload = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
            default: throw InstallError.unpack("the pack contains an unsupported file")
            }
            digest.update(data: Data([relative, type.rawValue, mode.stringValue, payload].joined(separator: "\0").utf8))
            digest.update(data: Data([0]))
            if type == .typeDirectory {
                for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                    .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    try visit(child, relative: relative + "/" + child.lastPathComponent)
                }
            }
        }
        try visit(root, relative: "")
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// A 64-bit Mach-O file without its trailing signature and the fields that describe it; nil for anything else.
    nonisolated static func unsignedCode(_ file: Data) -> Data? {
        let data = Data(file)
        func value(_ offset: Int) -> Int? {
            guard offset >= 0, offset + 4 <= data.count else { return nil }
            return (0..<4).reduce(0) { (sum: Int, index: Int) -> Int in sum | (Int(data[offset + index]) << (8 * index)) }
        }
        guard value(0) == 0xFEED_FACF, let count = value(16) else { return nil }
        var offset = 32
        var signature: (command: Int, start: Int)?
        var linkEdit: Int?
        for _ in 0..<count {
            guard let command = value(offset), let size = value(offset + 4), size >= 8, offset + size <= data.count else { return nil }
            if command == 0x1D {
                guard size >= 16, let start = value(offset + 8), let length = value(offset + 12), start + length == data.count else { return nil }
                signature = (offset, start)
            } else if command == 0x19, size >= 56,
                      data[(offset + 8)..<(offset + 24)].prefix(while: { $0 != 0 }).elementsEqual("__LINKEDIT".utf8) {
                linkEdit = offset
            }
            offset += size
        }
        guard let signature, let linkEdit, signature.start >= offset else { return nil }
        var code = Data(data.prefix(signature.start))
        // Signature length, then the size of the segment that holds it, in memory and on disk.
        for range in [(signature.command + 12)..<(signature.command + 16), (linkEdit + 32)..<(linkEdit + 40), (linkEdit + 48)..<(linkEdit + 56)] {
            code.resetBytes(in: range)
        }
        return code
    }

    /// Whether `url`'s scheme is https (case-insensitive) — the only scheme a pack
    /// (or badge) may be fetched over. Pure (no actor state) → `nonisolated` so the
    /// synchronous unit tests can call it without a MainActor hop.
    nonisolated static func isHTTPS(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https"
    }

    /// Remove one immutable installed version. Already-loaded code stays live until
    /// relaunch, but every other side-by-side version remains available.
    static func uninstall(
        id: String,
        version: String,
        bundleURL: URL,
        installDirectory: URL = PluginPaths.installDirectory
    ) throws {
        guard PluginPaths.isValidID(id), PluginPaths.isValidVersion(version) else {
            throw InstallError.unpack("the pack id or version is invalid")
        }
        let versionDirectory = installDirectory.appendingPathComponent(id, isDirectory: true)
        let versioned = versionDirectory
            .appendingPathComponent(version)
            .appendingPathExtension(PluginPaths.bundleExtension)
            .standardizedFileURL
        let selected = bundleURL.standardizedFileURL
        // Directory enumeration adds a trailing slash; URL equality treats it as a different URL.
        guard versioned.path == selected.path,
              isContainedInstall(selected, in: installDirectory),
              let selectedInfo = PluginBundleInfo(bundleURL: selected),
              selectedInfo.id == id,
              selectedInfo.version == version else {
            throw InstallError.uninstallMismatch(id: id, version: version)
        }
        try FileManager.default.removeItem(at: versioned)
        if let remaining = try? FileManager.default.contentsOfDirectory(
            at: versionDirectory,
            includingPropertiesForKeys: nil
        ), remaining.isEmpty {
            try FileManager.default.removeItem(at: versionDirectory)
        }
    }

    private static func isContainedInstall(_ bundle: URL, in directory: URL) -> Bool {
        let root = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let resolved = bundle.resolvingSymlinksInPath().standardizedFileURL.path
        let relative = bundle.standardizedFileURL.path.dropFirst(directory.standardizedFileURL.path.count)
        return resolved == root + String(relative)
    }

    // MARK: - Steps

    private static func download(_ url: URL) async throws -> Data {
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 120
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw InstallError.download("HTTP \(http.statusCode)")
            }
            guard !data.isEmpty else { throw InstallError.download("empty response") }
            return data
        } catch let error as InstallError {
            throw error
        } catch {
            throw InstallError.download(error.localizedDescription)
        }
    }

    private static func unzip(_ zip: URL, into dir: URL) async throws {
        let outcome = await Task.detached(priority: .utility) {
            () -> (status: Int32?, launchError: String?) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", zip.path, dir.path]
            do {
                try process.runCoordinated()
            } catch {
                return (status: Int32?.none, launchError: error.localizedDescription)
            }
            process.waitUntilExit()
            return (status: Optional(process.terminationStatus), launchError: String?.none)
        }.value
        if let launchError = outcome.launchError {
            throw InstallError.unpack(launchError)
        }
        guard outcome.status == 0 else {
            throw InstallError.unpack("archive extraction failed")
        }
    }

    private static func firstBundle(in dir: URL) -> URL? {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil)) ?? []
        return entries.first { $0.pathExtension == PluginPaths.bundleExtension }
    }

    /// Atomically place an immutable version beside every other installed version.
    static func commitValidatedBundle(
        _ unpacked: URL,
        id: String,
        version: String,
        replaceExisting: Bool = true,
        expectedTree: String
    ) throws {
        guard PluginPaths.isValidID(id), PluginPaths.isValidVersion(version) else {
            throw InstallError.unpack("the pack id or version is invalid")
        }
        let directory = PluginPaths.versionDirectory(id: id)
        let dest = PluginPaths.installURL(id: id, version: version)
        let identities = try installDirectoryIdentities(id: id, create: true)
        let staging = directory
            .appendingPathComponent(".staging-\(UUID().uuidString).\(PluginPaths.bundleExtension)")
        do {
            guard try installDirectoryIdentities(id: id, create: false) == identities else {
                throw InstallError.unpack("the installation folder changed; try again")
            }
            try FileManager.default.copyItem(at: unpacked, to: staging)
            guard try installDirectoryIdentities(id: id, create: false) == identities,
                  try localBundleFingerprint(staging) == expectedTree else {
                throw InstallError.unpack("the staged pack or installation folder changed; try again")
            }
            try validateInstalledLocation(staging)
            if FileManager.default.fileExists(atPath: dest.path) {
                try validateInstalledLocation(dest)
                guard replaceExisting else { throw InstallError.versionCollision(version) }
                _ = try FileManager.default.replaceItemAt(dest, withItemAt: staging)
            } else {
                try FileManager.default.moveItem(at: staging, to: dest)
            }
        } catch {
            if (try? installDirectoryIdentities(id: id, create: false)) == identities {
                try? FileManager.default.removeItem(at: staging)
            }
            if let error = error as? InstallError { throw error }
            throw InstallError.unpack(error.localizedDescription)
        }
    }

    private static func installDirectoryIdentities(id: String, create: Bool) throws -> [String: String] {
        let root = PluginPaths.installDirectory.standardizedFileURL
        let support = root.deletingLastPathComponent().deletingLastPathComponent()
        if create { try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true) }
        let base = support.resolvingSymlinksInPath().standardizedFileURL.path
        let paths = [(support, base), (root.deletingLastPathComponent(), base + "/NexGenVideo"),
                     (root, base + "/NexGenVideo/Plugins"),
                     (PluginPaths.versionDirectory(id: id), base + "/NexGenVideo/Plugins/" + id)]
        var result: [String: String] = [:]
        for (url, expected) in paths {
            if create, !FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            }
            let attributes: [FileAttributeKey: Any]
            do { attributes = try FileManager.default.attributesOfItem(atPath: url.path) }
            catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
                continue
            }
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                  url.resolvingSymlinksInPath().standardizedFileURL.path == expected,
                  let volume = attributes[.systemNumber] as? NSNumber,
                  let file = attributes[.systemFileNumber] as? NSNumber else {
                throw InstallError.unpack("the installation folder is not a regular directory")
            }
            result[url.standardizedFileURL.path] = volume.stringValue + ":" + file.stringValue
        }
        return result
    }

    private static func validateInstalledLocation(_ url: URL) throws {
        let root = PluginPaths.installDirectory.standardizedFileURL
        let prefix = root.path + "/"
        guard url.standardizedFileURL.path.hasPrefix(prefix) else {
            throw InstallError.unpack("the installed pack is outside the plugin library")
        }
        let relative = String(url.standardizedFileURL.path.dropFirst(prefix.count))
        let expected = root.resolvingSymlinksInPath().standardizedFileURL.path + "/" + relative
        guard url.resolvingSymlinksInPath().standardizedFileURL.path == expected,
              try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw InstallError.unpack("the installed pack is not a regular bundle directory")
        }
    }
}
