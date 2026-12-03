import Foundation
import Testing
@testable import NexGenVideo

@Suite("ProjectRegistry")
@MainActor
struct ProjectRegistryTests {

    /// Fresh registry backed by a unique temp file per test — never touches the singleton's
    /// production storage.
    private func makeRegistry() -> ProjectRegistry {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("registry-\(UUID().uuidString).json")
        return ProjectRegistry(fileURL: url)
    }

    private func makeProjectURL(_ name: String = "Test") -> URL {
        URL(fileURLWithPath: "/tmp/\(name)-\(UUID().uuidString).ngv")
    }

    // MARK: - register

    @Test func registerAddsNewProject() {
        let reg = makeRegistry()
        let url = makeProjectURL()
        reg.register(url)
        #expect(reg.entries.count == 1)
        #expect(reg.entries[0].url.standardizedFileURL == url.standardizedFileURL)
    }

    @Test func registerDeduplicatesByStandardizedURL() {
        // Same project URL registered twice → one entry, lastOpenedDate updated.
        let reg = makeRegistry()
        let url = makeProjectURL()
        reg.register(url)
        let firstOpened = reg.entries[0].lastOpenedDate

        // Sleep briefly to ensure the timestamps differ.
        Thread.sleep(forTimeInterval: 0.01)
        reg.register(url)
        #expect(reg.entries.count == 1)
        #expect(reg.entries[0].lastOpenedDate > firstOpened)
    }

    @Test func registerTreatsPathsWithExtraSlashesAsTheSameProject() {
        // standardizedFileURL collapses redundant slashes, so /tmp/foo and /tmp//foo dedupe.
        let reg = makeRegistry()
        let url1 = URL(fileURLWithPath: "/tmp/dedupe-\(UUID().uuidString).ngv")
        let url2 = URL(string: "file://\(url1.path)")! // same path, different URL form
        reg.register(url1)
        reg.register(url2)
        #expect(reg.entries.count == 1)
    }

    @Test func registerTreatsDirectoryFormAndFileFormAsTheSameProject() {
        // A .ngv package is a directory: NSDocument-style URLs carry the trailing-slash directory
        // form while save panels return the plain file form. Registering both must yield ONE entry
        // (this exact mismatch put the same project on the Home screen twice).
        let reg = makeRegistry()
        let path = "/tmp/pkg-\(UUID().uuidString).ngv"
        reg.register(URL(fileURLWithPath: path, isDirectory: false))
        reg.register(URL(fileURLWithPath: path, isDirectory: true))
        #expect(reg.entries.count == 1)
    }

    @Test func loadHealsExistingSameFileDuplicates() throws {
        // Registries written before the canonical-path dedupe may already carry both spellings.
        let file = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("heal-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }

        let path = "/tmp/dup-\(UUID().uuidString).ngv"
        let older = Date(timeIntervalSinceNow: -3600)
        let newer = Date()
        let duplicated = [
            ProjectEntry(id: UUID(), url: URL(fileURLWithPath: path, isDirectory: false),
                         createdDate: older, lastOpenedDate: older),
            ProjectEntry(id: UUID(), url: URL(fileURLWithPath: path, isDirectory: true),
                         createdDate: newer, lastOpenedDate: newer),
        ]
        try JSONEncoder().encode(duplicated).write(to: file)

        let reg = ProjectRegistry(fileURL: file)
        #expect(reg.entries.count == 1)
        #expect(reg.entries[0].lastOpenedDate == newer, "keeps the most recent open")
        #expect(reg.entries[0].createdDate == older, "keeps the original creation date")
    }

    // MARK: - remove

    @Test func removeDropsMatchingEntry() {
        let reg = makeRegistry()
        let a = makeProjectURL("A")
        let b = makeProjectURL("B")
        reg.register(a)
        reg.register(b)
        reg.remove(a)
        #expect(reg.entries.count == 1)
        #expect(reg.entries[0].url.standardizedFileURL == b.standardizedFileURL)
    }

    @Test func removeIsNoOpForUnknownURL() {
        let reg = makeRegistry()
        let a = makeProjectURL("A")
        reg.register(a)
        reg.remove(makeProjectURL("Ghost"))
        #expect(reg.entries.count == 1)
    }

    // MARK: - updateURL (rename / move)

    @Test func updateURLChangesURLAndBumpsLastOpenedDate() {
        let reg = makeRegistry()
        let oldURL = makeProjectURL("OldName")
        reg.register(oldURL)
        let oldDate = reg.entries[0].lastOpenedDate

        let newURL = makeProjectURL("NewName")
        Thread.sleep(forTimeInterval: 0.01)
        reg.updateURL(from: oldURL, to: newURL)

        #expect(reg.entries.count == 1)
        #expect(reg.entries[0].url.standardizedFileURL == newURL.standardizedFileURL)
        #expect(reg.entries[0].lastOpenedDate > oldDate)
    }

    @Test func updateURLIsNoOpWhenSourceUnknown() {
        let reg = makeRegistry()
        let a = makeProjectURL("A")
        reg.register(a)
        reg.updateURL(from: makeProjectURL("Ghost"), to: makeProjectURL("Phantom"))
        #expect(reg.entries.count == 1)
        #expect(reg.entries[0].url.standardizedFileURL == a.standardizedFileURL)
    }

    // MARK: - sortedEntries

    @Test func sortedEntriesAreNewestFirst() {
        let reg = makeRegistry()
        let oldURL = makeProjectURL("Old")
        let newURL = makeProjectURL("New")
        reg.register(oldURL)
        Thread.sleep(forTimeInterval: 0.01)
        reg.register(newURL)
        let sorted = reg.sortedEntries
        #expect(sorted[0].url.standardizedFileURL == newURL.standardizedFileURL)
        #expect(sorted[1].url.standardizedFileURL == oldURL.standardizedFileURL)
    }

    // MARK: - Persistence

    @Test func registryPersistsAcrossLoadCycles() {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("persist-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        do {
            let first = ProjectRegistry(fileURL: url)
            first.register(makeProjectURL("Persisted"))
            #expect(first.entries.count == 1)
        }
        let second = ProjectRegistry(fileURL: url)
        #expect(second.entries.count == 1, "registry should reload from disk")
    }

    // MARK: - ProjectEntry

    @Test func projectEntryDerivesNameFromURL() {
        let entry = ProjectEntry(
            id: UUID(),
            url: URL(fileURLWithPath: "/tmp/MyProject.ngv"),
            createdDate: Date(),
            lastOpenedDate: Date()
        )
        #expect(entry.name == "MyProject")
    }

    private struct TrashRefused: Error {}

    @Test func deleteReportsAFailedTrashMoveAndKeepsTheProject() async throws {
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("registry-\(UUID().uuidString).json")
        let project = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("delete-\(UUID().uuidString).ngv")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: project) }
        let reg = ProjectRegistry(fileURL: file, trash: { _ in throw TrashRefused() })
        reg.register(project)
        do {
            try await reg.delete(project)
            Issue.record("A refused Trash move was reported as deleted.")
        } catch is TrashRefused {}
        #expect(reg.entries.count == 1)
        #expect(FileManager.default.fileExists(atPath: project.path))
    }

    @Test func deleteRemovesTheEntryAfterTheTrashMove() async throws {
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("registry-\(UUID().uuidString).json")
        let project = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("delete-\(UUID().uuidString).ngv")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: project) }
        let reg = ProjectRegistry(fileURL: file, trash: { try FileManager.default.removeItem(at: $0) })
        reg.register(project)
        try await reg.delete(project)
        #expect(reg.entries.isEmpty)
    }

    @Test func projectEntryIsAccessibleReflectsFileExistence() throws {
        let real = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("entry-\(UUID().uuidString).ngv")
        FileManager.default.createFile(atPath: real.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: real) }

        let present = ProjectEntry(id: UUID(), url: real, createdDate: Date(), lastOpenedDate: Date())
        let absent = ProjectEntry(
            id: UUID(),
            url: URL(fileURLWithPath: "/tmp/does-not-exist-\(UUID().uuidString).ngv"),
            createdDate: Date(),
            lastOpenedDate: Date()
        )
        #expect(present.isAccessible)
        #expect(!absent.isAccessible)
    }
}
