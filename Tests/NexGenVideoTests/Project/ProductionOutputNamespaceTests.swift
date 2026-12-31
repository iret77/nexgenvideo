import Foundation
import Testing
import NexGenEngine
@testable import NexGenVideo

@Suite("Production output namespace")
struct ProductionOutputNamespaceTests {
    @Test func newOutputGetsItsOwnFolderAndNeverReplacesAFile() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let dataRoot = root.appendingPathComponent("pipeline")
        try ProductionOutputNamespace.initialize(dataRoot: dataRoot, workflow: .core(.current))
        let id = try record(dataRoot).id
        let output = try ProductionOutputNamespace.outputPath(area: "production_design/lighting", leaf: "new.png", dataRoot: dataRoot)
        #expect(output == "production_design/lighting/\(id)/new.png")
        #expect(throws: ProductionOutputNamespace.NamespaceError.self) {
            try ProductionOutputNamespace.requireNewOutput("frames/existing.png", dataRoot: dataRoot)
        }
        let destination = dataRoot.appendingPathComponent(output)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("first result".utf8).write(to: destination)
        #expect(throws: ProductionOutputNamespace.NamespaceError.self) {
            try ProductionOutputNamespace.requireNewOutput(output, dataRoot: dataRoot)
        }
        #expect(throws: ProductionOutputNamespace.NamespaceError.self) {
            try ProductionOutputNamespace.outputPath(area: "renders", leaf: "../../existing.png", dataRoot: dataRoot)
        }
    }

    @Test func aDamagedRecordIsNotReportedAsATakenPath() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let dataRoot = root.appendingPathComponent("pipeline")
        try ProductionOutputNamespace.initialize(dataRoot: dataRoot, workflow: .core(.current))
        let valid = try record(dataRoot)
        let foreign = ProductionOutputNamespace.Record(schema: "production-output-namespace/v0", id: valid.id, protectedPaths: [])
        for damaged in [try JSONEncoder().encode(foreign), Data("{".utf8)] {
            try damaged.write(to: dataRoot.appendingPathComponent(ProductionOutputNamespace.relativePath))
            let error = #expect(throws: ProductionOutputNamespace.NamespaceError.self) {
                try ProductionOutputNamespace.namespacedNewOutput("bible/new.png", dataRoot: dataRoot)
            }
            guard case .damagedRecord = error else { Issue.record("Unexpected error \(String(describing: error))"); return }
        }
    }

    @Test(arguments: [nil, "paid video", "paid vi"] as [String?])
    func aCopyLeftByAnInterruptedRecordingIsTakenOver(leftover: String?) throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let dataRoot = root.appendingPathComponent("pipeline")
        try ProductionOutputNamespace.initialize(dataRoot: dataRoot, workflow: .core(.current))
        let source = root.appendingPathComponent("source.mov"), bytes = Data("paid video".utf8)
        try bytes.write(to: source)
        let expected = "renders/\(try record(dataRoot).id)/take.mov"
        let destination = dataRoot.appendingPathComponent(expected)
        if let leftover {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(leftover.utf8).write(to: destination)
        }
        let path = try ProductionOutputNamespace.publishCopy(of: source, sha256: FileDigest.sha256(of: bytes),
            area: "renders", leaf: "take.mov", dataRoot: dataRoot)
        #expect(path == expected)
        #expect(try Data(contentsOf: destination) == bytes)
        #expect(try Data(contentsOf: source) == bytes)
        let folder = destination.deletingLastPathComponent()
        let beside = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != "take.mov" }.map { try Data(contentsOf: $0) }
        #expect(beside == (leftover == "paid vi" ? [Data("paid vi".utf8)] : []))
    }

    @Test func aChangedSourceLeavesNoOutput() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let dataRoot = root.appendingPathComponent("pipeline")
        try ProductionOutputNamespace.initialize(dataRoot: dataRoot, workflow: .core(.current))
        let source = root.appendingPathComponent("source.mov")
        try Data("other bytes".utf8).write(to: source)
        #expect(throws: ProductionOutputNamespace.NamespaceError.self) {
            try ProductionOutputNamespace.publishCopy(of: source, sha256: FileDigest.sha256(of: Data("paid video".utf8)),
                area: "renders", leaf: "take.mov", dataRoot: dataRoot)
        }
        let id = try record(dataRoot).id
        #expect(!FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent("renders/\(id)/take.mov").path))
    }

    @Test func existingProjectFilesAreRecordedWithoutBeingRead() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let media = root.appendingPathComponent("media/locked.mov")
        try FileManager.default.createDirectory(at: media.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("media that is not read".utf8).write(to: media)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: media.path)
        #expect(throws: (any Error).self) { try FileHandle(forReadingFrom: media) }
        let dataRoot = root.appendingPathComponent("pipeline")
        try ProductionOutputNamespace.initialize(dataRoot: dataRoot, workflow: .core(.current))
        let paths = try record(dataRoot).protectedPaths
        #expect(paths.contains("media/locked.mov"))
        #expect(paths.contains("pipeline/frames/existing.png"))
        #expect(paths == paths.sorted())
    }

    @Test(arguments: [false, true], [false, true])
    func aProjectWithSymbolicLinksGetsNoNamespace(directory: Bool, outsideProject: Bool) throws {
        let root = try fixture(), other = try fixture()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: other) }
        let target = (outsideProject ? other : root)
            .appendingPathComponent(directory ? "pipeline/frames" : Project.timelineFilename)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked-source"), withDestinationURL: target)
        let dataRoot = root.appendingPathComponent("pipeline")
        #expect(throws: ProductionOutputNamespace.NamespaceError.self) {
            try ProductionOutputNamespace.initialize(dataRoot: dataRoot, workflow: .core(.current))
        }
        #expect(throws: (any Error).self) { try ProductionOutputNamespace.require(dataRoot: dataRoot) }
    }

    private func record(_ dataRoot: URL) throws -> ProductionOutputNamespace.Record {
        try JSONArtifactStore(dataRoot: dataRoot).load(ProductionOutputNamespace.Record.self,
                                                       at: ProductionOutputNamespace.relativePath)
    }

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString + ".ngv")
        let dataRoot = try ProjectScaffold.initProject(home: root, name: "Fixture", mode: .generic)
        try Data("edited timeline".utf8).write(to: root.appendingPathComponent(Project.timelineFilename))
        try Data("paid image bytes".utf8).write(to: dataRoot.appendingPathComponent("frames/existing.png"))
        try ProjectPluginSettings.setProductionContract(.current, projectURL: root)
        return root
    }
}
