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
