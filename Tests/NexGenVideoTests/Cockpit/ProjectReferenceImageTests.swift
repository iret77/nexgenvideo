import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import NexGenVideo

@Suite("Project reference images")
struct ProjectReferenceImageTests {
    @Test("Bible data-root paths and home-relative frame paths load the same image", arguments: ["pipeline", ""])
    @MainActor func pathRoots(_ directory: String) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = directory.isEmpty ? home : home.appendingPathComponent(directory, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bible"), withIntermediateDirectories: true)
        try Data("project: fixture\nmode: musicvideo\n".utf8).write(to: root.appendingPathComponent("project.yaml"))
        let bytes = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
        let path = "bible/front.png"
        try bytes.write(to: root.appendingPathComponent(path))
        #expect(try ProjectReferenceImageLoader.bytes(projectHome: home, path: path) == bytes)
        #expect(try ProjectReferenceImageLoader.bytes(projectHome: root, path: path) == bytes)
        if directory == "pipeline" {
            #expect(try ProjectReferenceImageLoader.bytes(projectHome: home, path: "pipeline/" + path) == bytes)
        }
        let loaded = try ProjectReferenceImageLoader.bytes(projectHome: home, path: path)
        #expect(NSImage(data: loaded) != nil)
        let replacement = Data("changed bytes".utf8)
        try replacement.write(to: root.appendingPathComponent(path))
        #expect(try ProjectReferenceImageLoader.bytes(projectHome: home, path: path) == replacement)
        #expect(NSImage(data: replacement) == nil)
        try FileManager.default.removeItem(at: root.appendingPathComponent(path))
        #expect(throws: (any Error).self) { try ProjectReferenceImageLoader.bytes(projectHome: home, path: path) }
    }

    @Test("The viewer shows the picture upright in its full size")
    func decodedPicture() throws {
        let context = try #require(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let picture = try #require(context.makeImage())
        func bytes(orientation: Int) throws -> Data {
            let data = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, picture, [kCGImagePropertyOrientation: orientation] as CFDictionary)
            #expect(CGImageDestinationFinalize(destination))
            return data as Data
        }
        let level = try #require(ProjectReferenceImageLoader.decode(bytes(orientation: 1))).image
        #expect(level.width == 40 && level.height == 20)
        let turned = try #require(ProjectReferenceImageLoader.decode(bytes(orientation: 6))).image
        #expect(turned.width == 20 && turned.height == 40)
        #expect(ProjectReferenceImageLoader.decode(Data("changed bytes".utf8)) == nil)
    }

    @Test("References cannot escape the project through paths or links")
    func containedFilesOnly() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = home.appendingPathComponent("pipeline", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("project: fixture\nmode: musicvideo\n".utf8).write(to: root.appendingPathComponent("project.yaml"))
        try Data("outside data root".utf8).write(to: home.appendingPathComponent("outside.png"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked.png"), withDestinationURL: home.appendingPathComponent("outside.png"))
        for path in ["../outside.png", home.appendingPathComponent("outside.png").path, "linked.png", "missing.png"] {
            #expect(throws: (any Error).self) { try ProjectReferenceImageLoader.bytes(projectHome: home, path: path) }
        }
    }

    @Test("An image opened from review keeps its folder, its recorded bytes and its object")
    func imageIdentity() {
        let home = URL(fileURLWithPath: "/fixture/project"), root = home.appendingPathComponent("pipeline")
        let entity = BibleEntityRef(kind: .character, id: "mouse")
        let recorded = ProjectReferenceImage(.init(id: "a", home: home, root: home, path: "media/a.png", title: "A", group: "G",
            sha256: "recorded", object: .mediaAsset("a")))
        #expect(recorded.dataRoot == home)
        #expect(recorded.expectedSHA256 == "recorded")
        #expect(recorded.inspectedObject == .mediaAsset("a"))
        let plain = ProjectReferenceImage(.init(id: "b", home: home, root: root, path: "frames/b.png", title: "B", group: "G", object: .entity(entity)))
        #expect(plain.dataRoot == root)
        #expect(plain.expectedSHA256 == nil)
        #expect(plain.inspectedObject == .entity(entity))
    }

    @Test("Reference preview preserves the film and uses the entity Inspector")
    @MainActor func selectionAndHistory() throws {
        let editor = EditorViewModel(agentService: AgentService(refreshBackendStatusOnInit: false))
        let package = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ngv", isDirectory: true)
        defer {
            editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: package)
        }
        try Fixtures.prepareProjectPackage(at: package)
        editor.projectURL = package
        let home = try #require(editor.workingRoot)
        editor.currentFrame = 48
        editor.selectedClipIds = ["remembered"]
        let timeline = editor.timeline
        let entity = BibleEntityRef(kind: .character, id: "mouse")
        let front = ProjectReferenceImage(projectHome: home, path: "bible/front.png", name: "Mouse — front", entity: entity)
        let side = ProjectReferenceImage(projectHome: home, path: "bible/side.png", name: "Mouse — side", entity: entity)
        let assets = editor.mediaAssets.map(\.id)
        editor.openReferencePreview(front)
        #expect(editor.activePreviewTab == .referenceImage(front))
        #expect(editor.inspectedObject == .entity(entity))
        #expect(editor.activePreviewDurationFrames == 0)
        editor.openReferencePreview(side)
        editor.goBackPreviewTab()
        #expect(editor.activePreviewTab == .referenceImage(front))
        #expect(editor.inspectedObject == .entity(entity))
        editor.selectPreviewTab(id: PreviewTab.timeline.id)
        #expect(editor.currentFrame == 48)
        #expect(editor.timeline == timeline)
        #expect(editor.selectedClipIds == ["remembered"])
        #expect(editor.mediaAssets.map(\.id) == assets)
        editor.openReferencePreview(front)
        editor.closePreviewTab(id: front.id)
        #expect(!editor.previewTabs.contains { $0.id == front.id })
        let current = editor.activePreviewTab
        editor.openReferencePreview(.init(projectHome: package, path: front.path, name: front.name, entity: entity))
        #expect(editor.activePreviewTab == current)
        editor.openReferencePreview(side)
        editor.projectURL = nil
        #expect(!editor.previewTabs.contains { if case .referenceImage = $0 { true } else { false } })
        #expect(editor.activePreviewTab == .timeline)
    }
}
