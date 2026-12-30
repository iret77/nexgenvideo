import Foundation
import NexGenEngine

/// A timeline range rendered for approval; it enters the media library only once the request is approved.
struct TimelineRangeSource: Sendable {
    let url: URL
    let sha256: String
    let label: String
    let seconds: Double
    let home: URL?

    @MainActor
    static func render(startFrame: Int, endFrame: Int, seconds: Double, editor: EditorViewModel) async throws -> TimelineRangeSource {
        let home = editor.workingRoot
        let url = try await TimelineRenderer.render(
            timeline: editor.timeline, resolver: editor.mediaResolver,
            startFrame: startFrame, frameCount: endFrame - startFrame,
            shortSide: 360, includeAudio: false
        )
        do {
            return .init(url: url, sha256: try await digest(of: url),
                label: "Timeline source · \(startFrame)–\(endFrame)", seconds: seconds, home: home)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    @MainActor
    func importToLibrary(editor: EditorViewModel) async throws -> MediaAsset {
        guard editor.workingRoot == home else { throw Self.changed() }
        let destination = try editor.prepareWorkingMediaDirectory()
            .appendingPathComponent("timeline-source-" + UUID().uuidString + ".mp4")
        try await Self.copy(url, to: destination, sha256: sha256)
        guard editor.workingRoot == home, !Task.isCancelled else {
            try? FileManager.default.removeItem(at: destination)
            try Task.checkCancellation()
            throw Self.changed()
        }
        let asset = MediaAsset(url: destination, type: .video, name: label, duration: seconds,
            originalFilename: label + ".mp4")
        editor.importMediaAsset(asset)
        return asset
    }

    func discard() { try? FileManager.default.removeItem(at: url) }

    @concurrent
    private static func digest(of url: URL) async throws -> String { try FileDigest.sha256(of: url) }

    /// Checks the copy, so a change while copying is caught too.
    @concurrent
    private static func copy(_ source: URL, to destination: URL, sha256: String) async throws {
        guard (try? FileDigest.sha256(of: source)) == sha256 else { throw changed() }
        do {
            try FileManager.default.copyItem(at: source, to: destination)
            guard try FileDigest.sha256(of: destination) == sha256 else { throw changed() }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private static func changed() -> GenerationRequestError {
        .outdated("The rendered timeline range changed after approval. Prepare the request again.")
    }
}
