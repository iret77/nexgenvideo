import Foundation
import NexGenEngine

/// A delivered result that is not saved in the project yet. Its address may carry access data: it stays on this Mac and is never shown or logged.
struct GenerationPendingDownload: Codable, Sendable {
    /// Names the order (`spendTransactionId`), the package and the destination.
    let asset: MediaManifestEntry
    let url: URL

    @MainActor
    static func keep(_ asset: MediaAsset, at url: URL, editor: EditorViewModel) {
        guard let home = editor.workingRoot, let folder = directory(editor) else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = location(asset.id, in: folder)
            let pending = Self(asset: asset.toManifestEntry(projectURL: home), url: url)
            try RoomyStack.run { try JSONEncoder().encode(pending) }.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            Log.generation.error("could not keep the address of a delivered result: \(error.localizedDescription)")
        }
    }

    @MainActor
    static func remove(_ assetIDs: Set<String>, editor: EditorViewModel) {
        guard let folder = directory(editor) else { return }
        for id in assetIDs {
            let file = location(id, in: folder)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            do { try FileManager.default.removeItem(at: file) }
            catch { Log.generation.error("could not remove the address of a saved result: \(error.localizedDescription)") }
        }
    }

    /// Brings back every delivered result of this project that still has to be downloaded.
    @MainActor
    static func restore(_ snapshots: [GenerationBatchStore.Snapshot], editor: EditorViewModel) {
        guard let home = editor.workingRoot, let folder = directory(editor),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        let executions = snapshots.flatMap(\.journal.executions)
        let batched = Set(executions.flatMap { $0.placeholders.map(\.id) })
        let delivered = Set(executions.flatMap(\.outputAssetIDs) + snapshots.flatMap { $0.recoveredOutputs.map(\.asset.id) })
        let transactions = Set(editor.generationLog.spendEvents.map(\.transactionId))
        for file in files where file.pathExtension == "json" {
            guard let bytes = try? Data(contentsOf: file), let pending = try? RoomyStack.decode(Self.self, from: bytes),
                  case .project(let path) = pending.asset.source,
                  !editor.generationService.downloadingAssetIDs.contains(pending.asset.id) else { continue }
            if let transaction = pending.asset.generationInput?.spendTransactionId, !transactions.contains(transaction) { continue }
            let known = editor.mediaAssets.first { $0.id == pending.asset.id }
            let saved = batched.contains(pending.asset.id) ? delivered.contains(pending.asset.id)
                : known.map { isSaved($0, home: home) } == true
            if saved {
                remove([pending.asset.id], editor: editor)
                continue
            }
            guard known == nil || known?.generationStatus == MediaAsset.GenerationStatus.none else { continue }
            let asset = known ?? MediaAsset(entry: pending.asset, resolvedURL: home.appendingPathComponent(path))
            asset.pendingDownloadURL = pending.url
            asset.generationStatus = .failed("The download did not finish.")
            if known == nil { editor.mediaAssets.append(asset) }
        }
    }

    @MainActor
    private static func isSaved(_ asset: MediaAsset, home: URL) -> Bool {
        guard asset.generationStatus == .none, FileManager.default.fileExists(atPath: asset.url.path) else { return false }
        return asset.generationInput?.generationPackageID == nil
            || FileManager.default.fileExists(atPath: home.appendingPathComponent(GenerationOutputReceipt.path(assetID: asset.id)).path)
    }

    @MainActor
    private static func directory(_ editor: EditorViewModel) -> URL? {
        editor.projectId.map { AppPaths.pendingGenerationDownloads.appendingPathComponent($0, isDirectory: true) }
    }

    private static func location(_ assetID: String, in folder: URL) -> URL {
        folder.appendingPathComponent(FileDigest.sha256(of: Data(assetID.utf8)) + ".json")
    }
}
