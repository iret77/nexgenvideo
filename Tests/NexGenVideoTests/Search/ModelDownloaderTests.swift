import CryptoKit
import Foundation
import Testing
@testable import NexGenVideo

@Suite("ModelDownloader — checksum")
struct ModelDownloaderTests {
    @Test func verifyAcceptsMatchAndRejectsMismatch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("blob.zip")
        let data = Data("the artifact bytes".utf8)
        try data.write(to: file)
        let realHash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()

        try ModelDownloader.verify(file, sha256: realHash)  // correct hash → no throw

        #expect(throws: ModelDownloader.DownloadError.self) {
            try ModelDownloader.verify(file, sha256: String(repeating: "0", count: 64))
        }
    }

    @Test func removingEverySearchModelRemovesTheEmptyStore() throws {
        let fm = FileManager.default
        let store = fm.temporaryDirectory.appendingPathComponent("search-model-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: store) }
        let model = SearchIndexConfig.manifest.model
        for version in 1...2 {
            let install = store.appendingPathComponent("\(model)-v\(version)", isDirectory: true)
            try fm.createDirectory(at: install, withIntermediateDirectories: true)
            try Data("spec".utf8).write(to: install.appendingPathComponent("spec.json"))
        }

        try ModelDownloader.removeInstalls(model: model, store: store)
        #expect(!fm.fileExists(atPath: store.path))
    }

    @Test func aHiddenFileKeepsTheStoreFolder() throws {
        let fm = FileManager.default
        let store = fm.temporaryDirectory.appendingPathComponent("search-model-hidden-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: store) }
        let model = SearchIndexConfig.manifest.model
        let install = store.appendingPathComponent("\(model)-v1", isDirectory: true)
        try fm.createDirectory(at: install, withIntermediateDirectories: true)
        let hidden = store.appendingPathComponent(".notes")
        try Data("notes".utf8).write(to: hidden)

        try ModelDownloader.removeInstalls(model: model, store: store)
        #expect(!fm.fileExists(atPath: install.path))
        #expect(try Data(contentsOf: hidden) == Data("notes".utf8))
    }

    @Test func installNamesAreTheModelAndANumericVersion() {
        let model = SearchIndexConfig.manifest.model
        #expect(ModelDownloader.isInstallName("\(model)-v1", model: model))
        #expect(ModelDownloader.isInstallName("\(model)-v12", model: model))
        for name in ["\(model)-v1-backup", "\(model)-v1.bak", "\(model)-v", "\(model)-vnext"] {
            #expect(!ModelDownloader.isInstallName(name, model: model), "\(name)")
        }
    }

    @Test func backupsAndFilesBesideTheInstallAreNotRemoved() throws {
        let fm = FileManager.default
        let store = fm.temporaryDirectory.appendingPathComponent("search-model-names-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: store) }
        let model = SearchIndexConfig.manifest.model
        let install = store.appendingPathComponent("\(model)-v2", isDirectory: true)
        let backup = store.appendingPathComponent("\(model)-v2-backup", isDirectory: true)
        for folder in [install, backup] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("spec".utf8).write(to: folder.appendingPathComponent("spec.json"))
        }
        let file = store.appendingPathComponent("\(model)-v3")
        try Data("notes".utf8).write(to: file)

        try ModelDownloader.removeInstalls(model: model, store: store)
        #expect(!fm.fileExists(atPath: install.path))
        #expect(fm.fileExists(atPath: backup.appendingPathComponent("spec.json").path))
        #expect(try Data(contentsOf: file) == Data("notes".utf8))
    }
}
