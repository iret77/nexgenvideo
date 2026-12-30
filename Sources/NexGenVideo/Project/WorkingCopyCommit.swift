import Darwin
import Foundation

/// Applies several files and folders of a working copy as one step. Renaming the staged change to `name` decides it;
/// a change the app was interrupted in is completed on the next access, an undecided one never takes effect.
enum WorkingCopyCommit {
    static let name = ".ngv-commit"
    private static let recordName = "commit.json"
    private static let lock = NSRecursiveLock()

    struct Change {
        /// `nil` removes the file.
        var files: [(name: String, data: Data?)] = []
        /// Each closure creates the folder's new content at the URL it is given.
        var folders: [(path: String, fill: (URL) throws -> Void)] = []
    }

    struct Staged {
        fileprivate let root: URL
        fileprivate let directory: URL

        func discard() { try? FileManager.default.removeItem(at: directory) }
    }

    private struct Record: Codable {
        struct File: Codable {
            let name: String
            let item: String
        }

        struct Folder: Codable {
            let path: String
            let item: String
            let fileNumber: UInt64
        }

        var files: [File] = []
        var removed: [String] = []
        var folders: [Folder] = []
    }

    static func isInternal(_ component: String) -> Bool { component.hasPrefix(name) }

    static func perform(_ change: Change, in root: URL) throws {
        let staged = try stage(change, in: root)
        do {
            try decide(staged)
        } catch {
            staged.discard()
            throw error
        }
        do {
            try finishInterrupted(in: root)
        } catch {
            // Already decided: the next access completes it or reports why it can't.
            Log.project.error("working-copy change is waiting to be completed: \(error.localizedDescription)")
        }
    }

    static func stage(_ change: Change, in root: URL) throws -> Staged {
        let fm = FileManager.default
        let staged = Staged(root: root, directory: root.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true))
        try fm.createDirectory(at: staged.directory, withIntermediateDirectories: false)
        do {
            var record = Record()
            for (index, file) in change.files.enumerated() {
                guard let data = file.data else {
                    record.removed.append(file.name)
                    continue
                }
                let item = "file-\(index)"
                try data.write(to: staged.directory.appendingPathComponent(item))
                record.files.append(.init(name: file.name, item: item))
            }
            for (index, folder) in change.folders.enumerated() {
                let item = "folder-\(index)"
                let content = staged.directory.appendingPathComponent(item, isDirectory: true)
                try folder.fill(content)
                guard let number = fileNumber(of: content) else { throw CocoaError(.fileWriteUnknown) }
                record.folders.append(.init(path: folder.path, item: item, fileNumber: number))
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
            try FileManager.default.moveItem(at: staged.directory, to: staged.root.appendingPathComponent(name, isDirectory: true))
        }
    }

    /// Repeatable at every point: each step checks whether an earlier run already did it.
    static func finishInterrupted(in root: URL) throws {
        try lock.withLock {
            let fm = FileManager.default
            let decided = root.appendingPathComponent(name, isDirectory: true)
            guard fm.fileExists(atPath: decided.path) else { return }
            guard let data = try? Data(contentsOf: decided.appendingPathComponent(recordName)),
                  let record = try? JSONDecoder().decode(Record.self, from: data) else {
                try quarantine(decided, of: root)
                return
            }
            for folder in record.folders {
                try install(decided.appendingPathComponent(folder.item, isDirectory: true),
                    at: root.appendingPathComponent(folder.path, isDirectory: true), fileNumber: folder.fileNumber)
            }
            for file in record.files {
                let item = decided.appendingPathComponent(file.item)
                guard fm.fileExists(atPath: item.path) else { continue }
                guard rename(item.path, root.appendingPathComponent(file.name).path) == 0 else { throw failure() }
            }
            for name in record.removed {
                let destination = root.appendingPathComponent(name)
                if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            }
            // Renamed first, so a half-deleted change is never read as a decided one.
            let finished = root.appendingPathComponent("\(Self.name)-\(UUID().uuidString)", isDirectory: true)
            try fm.moveItem(at: decided, to: finished)
            try? fm.removeItem(at: finished)
        }
    }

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

    // Without its record nothing of the change was applied. Its files are kept for salvage instead of blocking the project.
    private static func quarantine(_ decided: URL, of root: URL) throws {
        let store = AppPaths.ensure(root.deletingLastPathComponent().appendingPathComponent(".quarantine", isDirectory: true))
        try FileManager.default.moveItem(at: decided,
            to: store.appendingPathComponent("\(root.lastPathComponent)-\(UUID().uuidString)", isDirectory: true))
        Log.project.error("set aside an unreadable working-copy change")
    }

    private static func install(_ item: URL, at destination: URL, fileNumber number: UInt64) throws {
        let fm = FileManager.default
        guard fileNumber(of: destination) != number, fm.fileExists(atPath: item.path) else { return }
        guard fm.fileExists(atPath: destination.path) else {
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard rename(item.path, destination.path) == 0 else { throw failure() }
            return
        }
        guard renameatx_np(AT_FDCWD, destination.path, AT_FDCWD, item.path, UInt32(RENAME_SWAP)) == 0 else { throw failure() }
    }

    private static func fileNumber(of url: URL) -> UInt64? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? NSNumber)?.uint64Value
    }

    private static func failure() -> POSIXError { POSIXError(.init(rawValue: errno) ?? .EIO) }
}
