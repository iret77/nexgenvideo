import CryptoKit
import Darwin
import Foundation

/// Applies several files and folders of a working copy as one step. Renaming the staged change to `name` decides it;
/// a change the app was interrupted in is completed on the next access, an undecided one never takes effect.
/// A change that can't be installed while the app runs is taken back completely.
/// No step replaces a file a newer app wrote; every write of the app's own files into an open working copy passes here.
enum WorkingCopyCommit {
    static let name = ".ngv-commit"
    /// A decided change that is being taken back.
    static let revertName = ".ngv-commit.revert"
    private static let recordName = "commit.json"
    private static let lock = NSRecursiveLock()
    /// Working copies whose decided change failed to install in this process. Guarded by `lock`.
    nonisolated(unsafe) private static var abandoned: Set<String> = []

    enum CommitError: LocalizedError {
        /// The record or the content it names is damaged, so neither state can be proven complete.
        case unrecoverable

        var errorDescription: String? { "The last change to this project was interrupted and can't be completed." }
        var recoverySuggestion: String? { "The saved project is unchanged." }
    }

    struct Change {
        /// `nil` removes the file.
        var files: [(name: String, data: Data?)] = []
        /// Each closure creates the folder's new content at the URL it is given.
        var folders: [(path: String, fill: (URL) throws -> Void)] = []
        /// Contents of a newer app that the user agreed to replace.
        var replaceable: [Data] = []
    }

    struct Staged {
        fileprivate let root: URL
        fileprivate let directory: URL
        fileprivate let replaceable: Set<String>

        func discard() { try? FileManager.default.removeItem(at: directory) }
    }

    private struct Record: Codable {
        struct Item: Codable {
            let path: String
            let item: String
            /// Of the new content; nil removes what is at `path`.
            let digest: String?
            /// Of the content the change replaces; nil when there was none.
            var previous: String?
        }

        var items: [Item] = []
    }

    static func isInternal(_ component: String) -> Bool { component.hasPrefix(name) }

    static func perform(_ change: Change, in root: URL, beforeInstall: () throws -> Void = {}) throws {
        let staged = try stage(change, in: root)
        do {
            try lock.withLock {
                try decide(staged)
                let decided = root.appendingPathComponent(name, isDirectory: true)
                do {
                    try beforeInstall()
                    for item in try record(in: decided).items { try install(item, from: decided, in: root) }
                    try retire(decided, in: root)
                } catch {
                    abandoned.insert(root.standardizedFileURL.path)
                    try? finishInterrupted(in: root)
                    throw error
                }
            }
        } catch {
            staged.discard()
            throw error
        }
    }

    static func stage(_ change: Change, in root: URL) throws -> Staged {
        let fm = FileManager.default
        let staged = Staged(root: root, directory: root.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true),
                            replaceable: Set(change.replaceable.map { Data(SHA256.hash(data: $0)).base64EncodedString() }))
        try fm.createDirectory(at: staged.directory, withIntermediateDirectories: false)
        do {
            var record = Record()
            for (index, folder) in change.folders.enumerated() {
                let item = "folder-\(index)"
                let content = staged.directory.appendingPathComponent(item, isDirectory: true)
                try folder.fill(content)
                guard let digest = try digest(of: content) else { throw CocoaError(.fileNoSuchFile) }
                record.items.append(.init(path: folder.path, item: item, digest: digest))
            }
            for (index, file) in change.files.enumerated() {
                let item = "file-\(index)"
                let content = staged.directory.appendingPathComponent(item)
                try file.data?.write(to: content)
                record.items.append(.init(path: file.name, item: item, digest: try digest(of: content)))
            }
            try JSONEncoder().encode(record).write(to: staged.directory.appendingPathComponent(recordName), options: .atomic)
            return staged
        } catch {
            staged.discard()
            throw error
        }
    }

    /// From here on the change survives an interruption.
    static func decide(_ staged: Staged) throws {
        try lock.withLock {
            try finishInterrupted(in: staged.root)
            var decided = try record(in: staged.directory)
            decided.items = try decided.items.compactMap { entry -> Record.Item? in
                var entry = entry
                let destination = staged.root.appendingPathComponent(entry.path)
                entry.previous = try digest(of: destination)
                guard let previous = entry.previous, previous != entry.digest, !staged.replaceable.contains(previous),
                      ProjectFileFormat.isNewer(entry.path, at: destination) else { return entry }
                try requireIndependent(entry)
                return nil
            }
            try JSONEncoder().encode(decided).write(to: staged.directory.appendingPathComponent(recordName), options: .atomic)
            try FileManager.default.moveItem(at: staged.directory, to: staged.root.appendingPathComponent(name, isDirectory: true))
        }
    }

    /// Repeatable at every point: content is recognized by its digest, never by where an earlier run stopped.
    /// Nothing is moved unless every item is accounted for.
    static func finishInterrupted(in root: URL) throws {
        try lock.withLock {
            let fm = FileManager.default
            let decided = root.appendingPathComponent(name, isDirectory: true)
            let reverting = root.appendingPathComponent(revertName, isDirectory: true)
            let key = root.standardizedFileURL.path
            if fm.fileExists(atPath: decided.path), abandoned.contains(key) {
                try fm.moveItem(at: decided, to: reverting)
            }
            abandoned.remove(key)
            if fm.fileExists(atPath: reverting.path) {
                let items = try record(in: reverting).items
                let isOvertaken = try items.contains {
                    try ProjectFileFormat.required.contains($0.path) && isNewer(root.appendingPathComponent($0.path), than: $0)
                }
                let installed = try items.filter { try needsTakingBack($0, from: reverting, in: root, isOvertaken: isOvertaken) }
                for item in installed.reversed() { try takeBack(item, into: reverting, in: root) }
                try retire(reverting, in: root)
            }
            guard fm.fileExists(atPath: decided.path) else { return }
            let items = try record(in: decided).items
            let newer = try items.filter { try isNewer(root.appendingPathComponent($0.path), than: $0) }
            func takeBackAll() throws {
                try fm.moveItem(at: decided, to: reverting)
                try finishInterrupted(in: root)
            }
            if newer.contains(where: { ProjectFileFormat.required.contains($0.path) }) {
                // A newer app went on from the finished change, or the change never got that far.
                let isInstalled = try items.allSatisfy { item in
                    try newer.contains { $0.path == item.path } || digest(of: root.appendingPathComponent(item.path)) == item.digest
                }
                return try isInstalled ? retire(decided, in: root) : takeBackAll()
            }
            let pending = try items.filter { item in
                if newer.contains(where: { $0.path == item.path }) { return false }
                let current = try digest(of: root.appendingPathComponent(item.path))
                guard current != item.digest else { return false }
                guard let expected = item.digest else { return true }
                guard try digest(of: decided.appendingPathComponent(item.item)) == expected else { throw CommitError.unrecoverable }
                return true
            }
            do {
                for item in pending { try install(item, from: decided, in: root) }
            } catch ProjectWorkingCopy.PersistError.newerProjectFiles {
                return try takeBackAll()
            }
            try retire(decided, in: root)
        }
    }

    /// Whether a change is neither installed nor taken back, after one more attempt.
    static func isUnsettled(_ root: URL) -> Bool {
        do {
            try finishInterrupted(in: root)
            return false
        } catch {
            Log.project.error("working-copy change is not settled: \(error.localizedDescription)")
            return true
        }
    }

    /// Keeps changes from being installed while `work` replaces the whole working copy.
    static func exclusively<Output>(_ work: () throws -> Output) rethrows -> Output { try lock.withLock(work) }

    /// Leftovers of changes that were never decided or are already applied.
    static func removeLeftovers(in root: URL) {
        lock.withLock {
            let fm = FileManager.default
            for item in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            where item.lastPathComponent.hasPrefix(name + "-") {
                try? fm.removeItem(at: item)
            }
        }
    }

    private static func record(in directory: URL) throws -> Record {
        let url = directory.appendingPathComponent(recordName)
        guard FileManager.default.fileExists(atPath: url.path) else { throw CommitError.unrecoverable }
        let data = try Data(contentsOf: url)
        guard let record = try? JSONDecoder().decode(Record.self, from: data) else { throw CommitError.unrecoverable }
        return record
    }

    // Renamed first, so a half-deleted change is never read as a decided one.
    private static func retire(_ directory: URL, in root: URL) throws {
        let finished = root.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.moveItem(at: directory, to: finished)
        try? FileManager.default.removeItem(at: finished)
    }

    /// Puts the new content in place and keeps the previous one with the change.
    private static func install(_ entry: Record.Item, from directory: URL, in root: URL) throws {
        let fm = FileManager.default
        let item = directory.appendingPathComponent(entry.item), destination = root.appendingPathComponent(entry.path)
        let exists = fm.fileExists(atPath: destination.path)
        // Checked on the content that was moved out, so nothing can be written between the check and the exchange.
        if entry.digest == nil {
            guard exists else { return }
            try move(destination, to: item)
            if try isNewer(item, than: entry) {
                try move(item, to: destination)
                try requireIndependent(entry)
            }
        } else if exists {
            try exchange(destination, item)
            if try isNewer(item, than: entry) {
                try exchange(destination, item)
                try requireIndependent(entry)
            }
        } else {
            do { try move(item, to: destination) } catch let error as POSIXError where error.code == .EEXIST {
                guard try isNewer(destination, than: entry) else { throw error }
                try requireIndependent(entry)
            }
        }
    }

    /// Content a newer app wrote, other than what the change replaces or installs.
    private static func isNewer(_ url: URL, than entry: Record.Item) throws -> Bool {
        guard ProjectFileFormat.isVersioned(entry.path), let current = try digest(of: url),
              current != entry.digest, current != entry.previous else { return false }
        return ProjectFileFormat.isNewer(entry.path, at: url)
    }

    /// Only a file the rest of the change doesn't depend on may stay as a newer app wrote it.
    private static func requireIndependent(_ entry: Record.Item) throws {
        if ProjectFileFormat.required.contains(entry.path) { throw ProjectWorkingCopy.PersistError.newerProjectFiles }
    }

    /// Throws when the previous content is neither in place nor kept with the change.
    /// In a copy a newer app went on with (`isOvertaken`), everything but the change itself is that app's.
    private static func needsTakingBack(_ entry: Record.Item, from directory: URL, in root: URL, isOvertaken: Bool) throws -> Bool {
        let current = try digest(of: root.appendingPathComponent(entry.path))
        guard current != entry.previous else { return false }
        if isOvertaken, current != entry.digest { return false }
        if try isNewer(root.appendingPathComponent(entry.path), than: entry) { return false }
        let kept = try digest(of: directory.appendingPathComponent(entry.item))
        if current == entry.digest, kept == entry.previous { return true }
        // Never installed, and written to since by something else.
        if current != nil, current != entry.digest, kept == entry.digest { return false }
        throw CommitError.unrecoverable
    }

    private static func takeBack(_ entry: Record.Item, into directory: URL, in root: URL) throws {
        let item = directory.appendingPathComponent(entry.item), destination = root.appendingPathComponent(entry.path)
        if entry.digest == nil {
            do { try move(item, to: destination) } catch let error as POSIXError where error.code == .EEXIST {
                guard try isNewer(destination, than: entry) else { throw error }
            }
        } else if entry.previous == nil {
            try move(destination, to: item)
            if try isNewer(item, than: entry) { try move(item, to: destination) }
        } else {
            try exchange(destination, item)
            if try isNewer(item, than: entry) { try exchange(destination, item) }
        }
    }

    /// Never replaces what is at `destination`.
    private static func move(_ source: URL, to destination: URL) throws {
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else { throw failure() }
    }

    private static func exchange(_ first: URL, _ second: URL) throws {
        guard renameatx_np(AT_FDCWD, first.path, AT_FDCWD, second.path, UInt32(RENAME_SWAP)) == 0 else { throw failure() }
    }

    /// Content of a file or folder; nil when nothing is there.
    private static func digest(of url: URL) throws -> String? {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
        guard isDirectory.boolValue else { return try sha256(of: url) }
        var lines: [String] = []
        for path in try fm.subpathsOfDirectory(atPath: url.path).sorted() where (path as NSString).lastPathComponent != ".DS_Store" {
            let child = url.appendingPathComponent(path)
            var isFolder: ObjCBool = false
            guard fm.fileExists(atPath: child.path, isDirectory: &isFolder) else { throw CocoaError(.fileReadNoSuchFile) }
            let content = try isFolder.boolValue ? "" : sha256(of: child)
            lines.append(path + "\0" + content)
        }
        return Data(SHA256.hash(data: Data(lines.joined(separator: "\n").utf8))).base64EncodedString()
    }

    // Neither cached nor cancellable: a cancelled task must still be able to take a change back.
    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { hasher.update(data: data) }
        return Data(hasher.finalize()).base64EncodedString()
    }

    private static func failure() -> POSIXError { POSIXError(.init(rawValue: errno) ?? .EIO) }
}
