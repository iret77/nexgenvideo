import Foundation
import Testing

@testable import NexGenVideo

@Suite("A new project in place of an existing one")
struct ReplacedProjectTests {
    private struct Folder {
        let root: URL
        let project: URL
        let trash: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("replaced-\(UUID().uuidString)", isDirectory: true)
            project = root.appendingPathComponent("Film.ngv", isDirectory: true)
            trash = root.appendingPathComponent("Trash", isDirectory: true)
            for directory in [project, trash] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            try Data("old".utf8).write(to: project.appendingPathComponent("project.json"))
        }

        func discard(_ url: URL) throws -> URL? {
            let destination = trash.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }

        func contents(of url: URL) -> String? {
            try? String(contentsOf: url.appendingPathComponent("project.json"), encoding: .utf8)
        }
    }

    @Test("the existing project is in the Trash before the new one is written")
    func movesToTrash() throws {
        let folder = try Folder()
        defer { try? FileManager.default.removeItem(at: folder.root) }
        let replaced = try ReplacedProject.moveToTrash(folder.project, isOpen: false, trash: folder.discard)
        #expect(replaced != nil)
        #expect(!FileManager.default.fileExists(atPath: folder.project.path))
        let kept = try FileManager.default.contentsOfDirectory(at: folder.trash, includingPropertiesForKeys: nil)
        #expect(kept.map { folder.contents(of: $0) } == ["old"])
    }

    @Test("a failed creation puts the project back and keeps what it left")
    func restores() throws {
        let folder = try Folder()
        defer { try? FileManager.default.removeItem(at: folder.root) }
        let replaced = try #require(try ReplacedProject.moveToTrash(folder.project, isOpen: false, trash: folder.discard))
        try FileManager.default.createDirectory(at: folder.project, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: folder.project.appendingPathComponent("project.json"))
        try replaced.restore()
        #expect(folder.contents(of: folder.project) == "old")
        let kept = try FileManager.default.contentsOfDirectory(at: folder.trash, includingPropertiesForKeys: nil)
        #expect(kept.map { folder.contents(of: $0) } == ["new"])
    }

    @Test("an open project or a volume without a Trash refuses the replacement")
    func refuses() throws {
        let folder = try Folder()
        defer { try? FileManager.default.removeItem(at: folder.root) }
        #expect(throws: ReplacedProject.ReplaceError.self) {
            try ReplacedProject.moveToTrash(folder.project, isOpen: true, trash: folder.discard)
        }
        #expect(throws: ReplacedProject.ReplaceError.self) {
            try ReplacedProject.moveToTrash(folder.project, isOpen: false) { _ in throw CocoaError(.featureUnsupported) }
        }
        #expect(folder.contents(of: folder.project) == "old")
    }

    @Test("a free place needs nothing")
    func nothingToReplace() throws {
        let free = FileManager.default.temporaryDirectory.appendingPathComponent("free-\(UUID().uuidString).ngv")
        let replaced = try ReplacedProject.moveToTrash(free, isOpen: false) { _ in Issue.record("nothing to trash"); return nil }
        #expect(replaced == nil)
    }

    @MainActor
    @Test("the version check at open stays off the main thread")
    func versionCheckRunsInBackground() async throws {
        let project = FileManager.default.temporaryDirectory
        try await AppState.checkProjectVersion(project) { url in
            #expect(!Thread.isMainThread)
            #expect(url == project)
        }
        await #expect(throws: CocoaError.self) {
            try await AppState.checkProjectVersion(project) { _ in throw CocoaError(.fileReadCorruptFile) }
        }
    }
}
