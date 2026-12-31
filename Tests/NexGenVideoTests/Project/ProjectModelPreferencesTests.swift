import Foundation
import Testing
@testable import NexGenVideo

@Suite("Project model preferences")
struct ProjectModelPreferencesTests {
    @Test func encodingRoundTripsAndKeepsTasksThisBuildDoesNotKnow() throws {
        let stored = Data(#"{"preferred":{"future_task":"vendor/future","video_from_text":"fal-ai/veo3"},"schema":1}"#.utf8)
        let decoded = ProjectModelPreferences.decode(stored)
        #expect(!decoded.isUnreadable)
        #expect(decoded.modelID(for: .videoFromText) == "fal-ai/veo3")
        #expect(decoded.modelID(for: .imageConcept) == nil)
        #expect(try decoded.encoded() == stored)

        var changed = decoded
        changed.setModelID("fal-ai/kling-video/v2.5-turbo/pro/text-to-video", for: .videoFromText)
        changed.setModelID("fal-ai/flux/dev", for: .imageConcept)
        let encoded = try #require(try changed.encoded())
        let reread = ProjectModelPreferences.decode(encoded)
        #expect(reread == changed)
        #expect(reread.modelID(for: .videoFromText) == "fal-ai/kling-video/v2.5-turbo/pro/text-to-video")
        #expect(reread.modelID(for: .imageConcept) == "fal-ai/flux/dev")
        #expect(String(decoding: encoded, as: UTF8.self).contains(#""future_task":"vendor/future""#))
    }

    @Test func clearingEveryTaskLeavesNothingToStore() throws {
        #expect(try ProjectModelPreferences().encoded() == nil)
        var preferences = ProjectModelPreferences([.speech: "fal-ai/elevenlabs/tts"])
        #expect(try preferences.encoded() != nil)
        preferences.setModelID(nil, for: .speech)
        #expect(try preferences.encoded() == nil)
        preferences.setModelID("", for: .speech)
        #expect(preferences.modelID(for: .speech) == nil)
    }

    @Test(arguments: [#"{"schema":2,"preferred":{"video_from_text":{"id":"fal-ai/veo3"}}}"#, "broken", #"{"schema":1,"preferred":["x"]}"#])
    func unreadableBytesStayUntilTheUserReplacesThem(text: String) throws {
        let bytes = Data(text.utf8)
        var preferences = ProjectModelPreferences.decode(bytes)
        #expect(preferences.isUnreadable)
        #expect(preferences.modelID(for: .videoFromText) == nil)
        #expect(try preferences.encoded() == bytes)
        preferences.setModelID("fal-ai/veo3", for: .videoFromText)
        preferences.setModelID(nil, for: .imageConcept)
        #expect(preferences.isUnreadable, "a single choice doesn't drop them")
        #expect(try preferences.encoded() == bytes)

        var replaced = preferences.replacingUnreadable()
        replaced.setModelID("fal-ai/veo3", for: .videoFromText)
        #expect(!replaced.isUnreadable)
        #expect(replaced == ProjectModelPreferences([.videoFromText: "fal-ai/veo3"]))
        #expect(replaced.replacingUnreadable() == replaced, "readable preferences stay as they are")
    }

    @Test @MainActor func replacingUnreadablePreferencesNeedsTheUsersConsent() throws {
        let newer = Data(#"{"schema":2,"preferred":{"video_from_text":{"id":"fal-ai/veo3"}}}"#.utf8)
        let editor = EditorViewModel()
        let undo = UndoManager(); undo.groupsByEvent = false; editor.undoManager = undo
        editor.projectModelPreferences = ProjectModelPreferences.decode(newer)
        var asked = 0
        editor.confirmReplacingUnreadableModelPreferences = { asked += 1; return false }
        #expect(!editor.setPreferredModel("fal-ai/kling-video/v2.5-turbo/pro/text-to-video", for: .videoFromText))
        #expect(asked == 1)
        #expect(try editor.projectModelPreferences.encoded() == newer, "kept when the user declines")
        #expect(!undo.canUndo)

        editor.confirmReplacingUnreadableModelPreferences = { asked += 1; return true }
        #expect(editor.setPreferredModel("fal-ai/kling-video/v2.5-turbo/pro/text-to-video", for: .videoFromText))
        #expect(asked == 2)
        #expect(editor.projectModelPreferences
            == ProjectModelPreferences([.videoFromText: "fal-ai/kling-video/v2.5-turbo/pro/text-to-video"]))
        undo.undo()
        #expect(try editor.projectModelPreferences.encoded() == newer, "undo restores the unreadable file")

        editor.projectModelPreferences = ProjectModelPreferences()
        editor.confirmReplacingUnreadableModelPreferences = { asked += 1; return false }
        #expect(editor.setPreferredModel("fal-ai/veo3", for: .videoFromText))
        #expect(asked == 2, "readable preferences change without asking")
    }

    @Test @MainActor func changesAreOneUndoableProjectEdit() {
        let editor = EditorViewModel()
        let undo = UndoManager(); undo.groupsByEvent = false; editor.undoManager = undo
        editor.setPreferredModel("fal-ai/veo3", for: .videoFromText)
        #expect(editor.projectModelPreferences.modelID(for: .videoFromText) == "fal-ai/veo3")
        #expect(undo.undoActionName == "Change Preferred Model")
        editor.setPreferredModel("fal-ai/veo3", for: .videoFromText)
        undo.undo()
        #expect(editor.projectModelPreferences == ProjectModelPreferences())
        #expect(!undo.canUndo)
        undo.redo()
        #expect(editor.projectModelPreferences.modelID(for: .videoFromText) == "fal-ai/veo3")
        editor.setPreferredModel(nil, for: .videoFromText)
        #expect(editor.projectModelPreferences == ProjectModelPreferences())
        undo.undo()
        #expect(editor.projectModelPreferences.modelID(for: .videoFromText) == "fal-ai/veo3")
    }

    @Test @MainActor func projectWithoutPreferencesOpensAndSavesWithoutTheFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let package = directory.appendingPathComponent("Old.ngv")
        try Fixtures.prepareProjectPackage(at: package)
        let document = try await VideoProject.load(from: package, agentService: AgentService(refreshBackendStatusOnInit: false))
        document.makeWindowControllers()
        defer { document.close(); try? FileManager.default.removeItem(at: directory) }
        let editor = document.editorViewModel
        #expect(editor.projectModelPreferences == ProjectModelPreferences())
        try document.checkpointForProductionUpgrade()
        let home = try #require(editor.workingRoot)
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(ProjectModelPreferences.filename).path))
        let saved = directory.appendingPathComponent("Saved.ngv")
        try await save(document, to: saved)
        #expect(!FileManager.default.fileExists(atPath: saved.appendingPathComponent(ProjectModelPreferences.filename).path))
        #expect(!FileManager.default.fileExists(atPath: package.appendingPathComponent(ProjectModelPreferences.filename).path))
    }

    @Test @MainActor func preferenceReachesThePackageOnlyOnSaveAndReopens() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let package = directory.appendingPathComponent("Original.ngv")
        try Fixtures.prepareProjectPackage(at: package)
        let document = try await VideoProject.load(from: package, agentService: AgentService(refreshBackendStatusOnInit: false))
        document.makeWindowControllers()
        defer { document.close(); try? FileManager.default.removeItem(at: directory) }
        let editor = document.editorViewModel
        editor.setPreferredModel("fal-ai/veo3", for: .videoFromText)
        try document.checkpointForProductionUpgrade()
        let home = try #require(editor.workingRoot)
        #expect(try ProjectModelPreferences.read(in: home) == editor.projectModelPreferences)
        #expect(try ProjectModelPreferences.read(in: package) == ProjectModelPreferences())

        let saved = directory.appendingPathComponent("Copy.ngv")
        try await save(document, to: saved)
        let copy = try await VideoProject.load(from: saved, agentService: AgentService(refreshBackendStatusOnInit: false))
        copy.makeWindowControllers(); defer { copy.close() }
        #expect(copy.editorViewModel.projectModelPreferences.modelID(for: .videoFromText) == "fal-ai/veo3")

        editor.setPreferredModel(nil, for: .videoFromText)
        try document.checkpointForProductionUpgrade()
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(ProjectModelPreferences.filename).path))
    }

    @Test @MainActor func unreadablePreferencesDoNotBlockOpeningAndAreKept() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let package = directory.appendingPathComponent("Newer.ngv")
        try Fixtures.prepareProjectPackage(at: package)
        let newer = Data(#"{"schema":2,"preferred":{"video_from_text":{"id":"fal-ai/veo3"}}}"#.utf8)
        try newer.write(to: package.appendingPathComponent(ProjectModelPreferences.filename))
        let document = try await VideoProject.load(from: package, agentService: AgentService(refreshBackendStatusOnInit: false))
        document.makeWindowControllers()
        defer { document.close(); try? FileManager.default.removeItem(at: directory) }
        let editor = document.editorViewModel
        #expect(editor.projectModelPreferences.isUnreadable)
        try document.checkpointForProductionUpgrade()
        let home = try #require(editor.workingRoot)
        #expect(try Data(contentsOf: home.appendingPathComponent(ProjectModelPreferences.filename)) == newer)
    }

    @Test @MainActor func preferencesANewerAppWritesIntoTheOpenCopyStayUntilTheUserReplacesThem() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let package = directory.appendingPathComponent("Open.ngv")
        try Fixtures.prepareProjectPackage(at: package)
        let document = try await VideoProject.load(from: package, agentService: AgentService(refreshBackendStatusOnInit: false))
        document.makeWindowControllers()
        defer { document.close(); try? FileManager.default.removeItem(at: directory) }
        let editor = document.editorViewModel
        let file = try #require(editor.workingRoot).appendingPathComponent(ProjectModelPreferences.filename)
        let newer = Data(#"{"schema":2,"preferred":{"video_from_text":{"id":"fal-ai/veo3"}}}"#.utf8)
        try newer.write(to: file)
        try document.checkpointForProductionUpgrade()
        #expect(try Data(contentsOf: file) == newer)
        #expect(editor.projectModelPreferences.isUnreadable)
        let saved = directory.appendingPathComponent("Saved.ngv")
        try await save(document, to: saved)
        #expect(try Data(contentsOf: saved.appendingPathComponent(ProjectModelPreferences.filename)) == newer)

        editor.confirmReplacingUnreadableModelPreferences = { true }
        #expect(editor.setPreferredModel("fal-ai/veo3", for: .videoFromText))
        try document.checkpointForProductionUpgrade()
        #expect(try ProjectModelPreferences.decode(Data(contentsOf: file)) == ProjectModelPreferences([.videoFromText: "fal-ai/veo3"]))
    }

    @Test func preferencesDoNotReadASymlinkTarget() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let package = directory.appendingPathComponent("Project.ngv")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let external = directory.appendingPathComponent("external.json")
        try Data(#"{"schema":1,"preferred":{"video_from_text":"fal-ai/veo3"}}"#.utf8).write(to: external)
        try FileManager.default.createSymbolicLink(
            at: package.appendingPathComponent(ProjectModelPreferences.filename), withDestinationURL: external)
        #expect(try ProjectModelPreferences.read(in: package) == ProjectModelPreferences())
    }

    @MainActor
    private func save(_ document: VideoProject, to url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            document.save(to: url, ofType: VideoProject.typeIdentifier, for: .saveToOperation) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
}
