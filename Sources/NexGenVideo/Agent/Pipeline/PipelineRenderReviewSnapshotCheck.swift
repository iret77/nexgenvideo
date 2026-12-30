import Darwin
import Foundation
import NexGenEngine

struct PipelineRenderReviewSnapshotCheck: Sendable {
    private struct File: Sendable {
        let reference: CanonicalArtifactReferenceV1
        let url: URL
        let stamp: [Int64]
    }

    /// Holds the progress of every review run; no snapshot input lives below it.
    static let runProgressPath = "render-review/runs"

    /// The folders one run writes: its pages and the journal of its manifest.
    struct OwnRun: Sendable {
        let runID: UUID
        let manifestID: String

        fileprivate func directories(in root: URL) -> [URL] {
            [runID.uuidString.lowercased(), manifestID].map {
                root.standardizedFileURL.appendingPathComponent(PipelineRenderReviewSnapshotCheck.runProgressPath)
                    .appendingPathComponent($0)
            }
        }
    }

    private let root: URL
    private let snapshot: PipelineRenderReviewWriter.Snapshot
    private let projectKey: String
    private let fence: PipelineSpatialSceneAuthority.SourceFence
    private let files: [File]

    static func capture(_ snapshot: PipelineRenderReviewWriter.Snapshot, root: URL) throws -> Self {
        let fence = try PipelineSpatialSceneAuthority.SourceFence.capture(dataRoot: root, additionalCanonicalPaths: snapshot.absentPaths)
        let files = try snapshot.references.map { reference in
            let url = try ProjectLocalFile.resolve(reference.path, dataRoot: root)
            return File(reference: reference, url: url, stamp: try stamp(url))
        }
        try PipelineRenderReviewWriter.requireSnapshot(snapshot, root: root)
        let result = Self(root: root, snapshot: snapshot, projectKey: snapshot.projectKey, fence: fence, files: files)
        try result.requireCurrent()
        return result
    }

    /// True when a full capture of `snapshot` now would read the same bytes as this one: the same snapshot, project and
    /// references, and every fenced path except the progress of `ownRun` with its exact stamp. A change of content changes
    /// a file's ctime, and a change of directory entries its directory's stamp, so this is the proof the capture itself uses
    /// for its hashing window. Anything else, including cancellation, leaves the decision to a full capture.
    func stillHolds(_ snapshot: PipelineRenderReviewWriter.Snapshot, root: URL, ownRun: OwnRun) -> Bool {
        let progress = Self.runProgressPath + "/"
        guard snapshot == self.snapshot, root.standardizedFileURL == self.root.standardizedFileURL,
              !snapshot.references.contains(where: { $0.path.hasPrefix(progress) }),
              !snapshot.absentPaths.contains(where: { $0 == Self.runProgressPath || $0.hasPrefix(progress) }) else { return false }
        return (try? requireCurrent(ownRun: ownRun)) != nil
    }

    func requireCurrent(ownRun: OwnRun? = nil) throws {
        try Task.checkCancellation()
        guard ProjectIdentity.recognizesEvidence(of: projectKey, in: FrameInventory.projectHome(of: root)) else { throw Self.changed() }
        try fence.requireUnchanged(exceptOwned: ownRun?.directories(in: root) ?? [])
        for file in files {
            try Task.checkCancellation()
            guard try ProjectLocalFile.resolve(file.reference.path, dataRoot: root) == file.url,
                  try Self.stamp(file.url) == file.stamp else { throw Self.changed() }
        }
    }

    private static func stamp(_ url: URL) throws -> [Int64] {
        var value = stat()
        guard lstat(url.path, &value) == 0, value.st_mode & S_IFMT == S_IFREG else { throw changed() }
        return [Int64(value.st_dev), Int64(bitPattern: value.st_ino), value.st_size,
            Int64(value.st_mode), Int64(value.st_nlink), Int64(value.st_uid),
            Int64(value.st_mtimespec.tv_sec), Int64(value.st_mtimespec.tv_nsec),
            Int64(value.st_ctimespec.tv_sec), Int64(value.st_ctimespec.tv_nsec)]
    }

    private static func changed() -> GateBlocked { GateBlocked("The review inputs changed. Prepare the current inputs again.") }
}
