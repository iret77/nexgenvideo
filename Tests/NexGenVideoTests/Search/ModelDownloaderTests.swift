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

    @Test func removingTheSearchModelKeepsTheAnalysisModels() throws {
        let fm = FileManager.default
        let appSupport = fm.temporaryDirectory.appendingPathComponent("search-model-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: appSupport) }
        let model = SearchIndexConfig.manifest.model
        let analysisModel = appSupport.appendingPathComponent("models/demucs/htdemucs.onnx")
        try fm.createDirectory(at: analysisModel.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("analysis".utf8).write(to: analysisModel)
        let legacy = ModelDownloader.legacyStore(in: appSupport)
        let legacyInstall = legacy.appendingPathComponent("\(model)-v1", isDirectory: true)
        try fm.createDirectory(at: legacyInstall, withIntermediateDirectories: true)
        try Data("spec".utf8).write(to: legacyInstall.appendingPathComponent("spec.json"))
        let store = ModelDownloader.searchStore(in: appSupport)

        ModelDownloader.migrateLegacyInstalls(model: model, from: legacy, to: store)
        #expect(try Data(contentsOf: store.appendingPathComponent("\(model)-v1/spec.json")) == Data("spec".utf8))
        #expect(!fm.fileExists(atPath: legacyInstall.path))
        #expect(try Data(contentsOf: analysisModel) == Data("analysis".utf8))

        try fm.createDirectory(at: legacyInstall, withIntermediateDirectories: true)
        ModelDownloader.migrateLegacyInstalls(model: model, from: legacy, to: store)
        #expect(fm.fileExists(atPath: legacyInstall.path))
        try ModelDownloader.removeInstalls(model: model, store: store, legacy: legacy)
        #expect(!fm.fileExists(atPath: store.path))
        #expect(!fm.fileExists(atPath: legacyInstall.path))
        #expect(try Data(contentsOf: analysisModel) == Data("analysis".utf8))
    }

    @Test func installNamesAreTheModelAndANumericVersion() {
        let model = SearchIndexConfig.manifest.model
        #expect(ModelDownloader.isInstallName("\(model)-v1", model: model))
        #expect(ModelDownloader.isInstallName("\(model)-v12", model: model))
        for name in ["\(model)-v1-backup", "\(model)-v1.bak", "\(model)-v", "\(model)-vnext"] {
            #expect(!ModelDownloader.isInstallName(name, model: model), "\(name)")
        }
    }

    @Test func backupsAndFilesBesideTheInstallAreNeitherMigratedNorRemoved() throws {
        let fm = FileManager.default
        let appSupport = fm.temporaryDirectory.appendingPathComponent("search-model-names-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: appSupport) }
        let model = SearchIndexConfig.manifest.model
        let legacy = ModelDownloader.legacyStore(in: appSupport)
        let store = ModelDownloader.searchStore(in: appSupport)
        let install = legacy.appendingPathComponent("\(model)-v2", isDirectory: true)
        let backup = legacy.appendingPathComponent("\(model)-v2-backup", isDirectory: true)
        let movedBackup = store.appendingPathComponent("\(model)-v1-backup", isDirectory: true)
        for folder in [install, backup, movedBackup] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("spec".utf8).write(to: folder.appendingPathComponent("spec.json"))
        }
        let file = legacy.appendingPathComponent("\(model)-v3")
        try Data("notes".utf8).write(to: file)

        ModelDownloader.migrateLegacyInstalls(model: model, from: legacy, to: store)
        #expect(fm.fileExists(atPath: store.appendingPathComponent("\(model)-v2/spec.json").path))
        #expect(fm.fileExists(atPath: backup.appendingPathComponent("spec.json").path))
        #expect(!fm.fileExists(atPath: store.appendingPathComponent("\(model)-v2-backup").path))
        #expect(!fm.fileExists(atPath: store.appendingPathComponent("\(model)-v3").path))

        try ModelDownloader.removeInstalls(model: model, store: store, legacy: legacy)
        #expect(!fm.fileExists(atPath: store.appendingPathComponent("\(model)-v2").path))
        #expect(fm.fileExists(atPath: backup.appendingPathComponent("spec.json").path))
        #expect(fm.fileExists(atPath: movedBackup.appendingPathComponent("spec.json").path),
            "a backup an earlier migration moved into the store stays")
        #expect(try Data(contentsOf: file) == Data("notes".utf8))
    }
}
