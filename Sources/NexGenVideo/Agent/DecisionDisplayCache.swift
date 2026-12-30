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
    /// `gateBindingIsCurrent` for display: an action calls that check itself.
    func gateRequestLooksCurrent(_ approval: GateApproval) -> Bool {
        guard let root = approval.dataRoot, let editor else { return gateBindingIsCurrent(approval) }
        // The declarations decide without a file, so they are never cached.
        guard editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) == root,
              editor.declaredPluginName == approval.declaredPack,
              editor.declaredPluginBinding == approval.declaredBinding,
              editor.declaredProductionContract == approval.declaredProductionContract else { return false }
        guard approval.isRewind || approval.artifactFingerprint != nil else { return gateBindingIsCurrent(approval) }
        let files = [approval.artifactFingerprint?.path, PipelineLayout.lineageFile, PipelineLayout.gatesFile]
            .compactMap { $0 }.map { PipelineLayout.url($0, in: root) }
        return decisionDisplay.value("binding:\(approval.id):\(approval.artifactFingerprint?.sha256 ?? "")", revision: editor.engineStateRevision, files: files) {
            gateBindingIsCurrent(approval)
        }
    }

    func decisionBase(phase: String, dataRoot: URL) -> String {
        guard let url = currentArtifactURL(phase: phase, dataRoot: dataRoot) else { return "" }
        return decisionDisplay.value("base:" + phase, revision: editor?.engineStateRevision ?? 0, files: [url]) {
            (try? FileDigest.sha256(of: url)) ?? ""
        }
    }

    func shownArtifactVersion(phase: String, dataRoot: URL) -> Int? {
        let files = currentArtifactURL(phase: phase, dataRoot: dataRoot).map { [$0] } ?? []
        return decisionDisplay.value("version:" + phase, revision: editor?.engineStateRevision ?? 0, files: files) {
            (try? PhaseArtifactVersion.current(phase: phase, dataRoot: dataRoot)) ?? nil
        }
    }
}
