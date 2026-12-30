import Foundation
import NexGenEngine

/// What a decision card shows again on every render. It is read anew only when its files or the project state changed;
/// the actions behind the card still check the files themselves.
@MainActor
final class DecisionDisplayCache {
    private struct Key: Equatable {
        let revision: Int
        let files: [String]
    }

    private struct Entry {
        let key: Key
        let value: Any
    }

    private static let limit = 64
    private var entries: [String: Entry] = [:]

    func value<Value>(_ name: String, revision: Int, files: [URL], read: () -> Value) -> Value {
        let key = Key(revision: revision, files: files.map(Self.stamp))
        if let entry = entries[name], entry.key == key, let value = entry.value as? Value { return value }
        let value = read()
        if entries.count >= Self.limit { entries.removeAll() }
        entries[name] = Entry(key: key, value: value)
        return value
    }

    private static func stamp(_ url: URL) -> String {
        guard let values = try? FileManager.default.attributesOfItem(atPath: url.path) else { return url.path }
        let modified = (values[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        let size = (values[.size] as? NSNumber)?.int64Value ?? 0
        let file = (values[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return "\(url.path):\(file):\(size):\(modified)"
    }
}

extension AgentService {
    /// The open project's data folder for display; its marker is parsed again only when it changed.
    func shownDataRoot() -> URL? {
        guard let editor, let home = editor.workingRoot else { return nil }
        let markers = [home.appendingPathComponent(DataRootResolver.pipelineDirname), home]
            .map { $0.appendingPathComponent(DataRootResolver.projectMarker) }
        return decisionDisplay.value("root", revision: editor.engineStateRevision, files: markers) {
            DataRootResolver.dataRoot(of: home)
        }
    }

    /// `currentArtifactURL` for display; the folders it searches are read again only when they changed.
    private func shownArtifactURL(phase: String, dataRoot: URL) -> URL? {
        let folder = PipelineLayout.url(ProductionPlanProjectionV1.versionPath(1), in: dataRoot).deletingLastPathComponent()
        return decisionDisplay.value("artifact:\(phase):\(editor?.declaredPluginName ?? "")", revision: editor?.engineStateRevision ?? 0,
            files: [folder, dataRoot.appendingPathComponent("audio"), PipelineLayout.url(PipelineLayout.projectFile, in: dataRoot)]) {
            currentArtifactURL(phase: phase, dataRoot: dataRoot)
        }
    }

    /// `gateBindingIsCurrent` for display: an action calls that check itself.
    func gateRequestLooksCurrent(_ approval: GateApproval) -> Bool {
        guard let root = approval.dataRoot, let editor else { return gateBindingIsCurrent(approval) }
        // The declarations decide without a file, so they are never cached.
        guard shownDataRoot() == root,
              editor.declaredPluginName == approval.declaredPack,
              editor.declaredPluginBinding == approval.declaredBinding,
              editor.declaredProductionContract == approval.declaredProductionContract else { return false }
        guard approval.isRewind || approval.artifactFingerprint != nil else {
            guard let artifact = shownArtifactURL(phase: approval.phase, dataRoot: root) else { return true }
            return !FileManager.default.fileExists(atPath: artifact.path)
        }
        let files = [approval.artifactFingerprint?.path, PipelineLayout.lineageFile, PipelineLayout.gatesFile]
            .compactMap { $0 }.map { PipelineLayout.url($0, in: root) }
        return decisionDisplay.value("binding:\(approval.id):\(approval.artifactFingerprint?.sha256 ?? "")", revision: editor.engineStateRevision, files: files) {
            gateBindingIsCurrent(approval)
        }
    }

    func decisionBase(phase: String, dataRoot: URL) -> String {
        guard let url = shownArtifactURL(phase: phase, dataRoot: dataRoot) else { return "" }
        return decisionDisplay.value("base:" + phase, revision: editor?.engineStateRevision ?? 0, files: [url]) {
            (try? FileDigest.sha256(of: url)) ?? ""
        }
    }

    func shownArtifactVersion(phase: String, dataRoot: URL) -> Int? {
        let files = shownArtifactURL(phase: phase, dataRoot: dataRoot).map { [$0] } ?? []
        return decisionDisplay.value("version:" + phase, revision: editor?.engineStateRevision ?? 0, files: files) {
            (try? PhaseArtifactVersion.current(phase: phase, dataRoot: dataRoot)) ?? nil
        }
    }
}
