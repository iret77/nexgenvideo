import Foundation
import NexGenEngine

struct GenerationSheetSubject: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case character, ensemble, prop, location }
    let kind: Kind
    let name: String
    let view: String

    static func parse(_ raw: Any?) throws -> Self? {
        guard let raw else { return nil }
        guard let fields = raw as? [String: Any], Set(fields.keys) == ["kind", "name", "view"],
              let kind = (fields["kind"] as? String).flatMap(Kind.init(rawValue:)),
              let name = fields["name"] as? String, let view = fields["view"] as? String,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !view.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.count <= 160, view.count <= 80 else {
            throw ToolError("A sheet subject needs its kind, readable name and view.")
        }
        return .init(kind: kind, name: name, view: view)
    }
}

extension GenerationSheetSubject {
    /// The subject a References request names; a look has none.
    init?(_ request: StoryImageRequestV1) {
        guard let kind = request.kind.flatMap(Kind.init(rawValue:)), let name = request.name, let view = request.view else { return nil }
        self.init(kind: kind, name: name, view: view)
    }
}

struct GeneratedImageQuestion: Codable, Equatable, Sendable {
    struct Output: Codable, Equatable, Sendable, Identifiable {
        let image: ProductionImage
        let subject: GenerationSheetSubject?
        var id: String { image.id }
    }
    let batchID: String
    let projectKey: String
    let phase: String?
    let outputs: [Output]
    static let selectionKey = "host-generated-image-selection"

    @MainActor
    static func latest(editor: EditorViewModel, batchID: String? = nil) throws -> Self? {
        guard let home = editor.workingRoot, let key = editor.projectId else { return nil }
        let phase = editor.projectState?.nextPhaseName
        let reviewed = Set(editor.agentService.messages.compactMap { $0.userPresentation?.choiceRecord?.generatedImageDecision?.batchID })
        let candidates = editor.generationBatchCoordinator.snapshots.filter {
            $0.batch.payload.projectKey == key && $0.batch.payload.phase == phase
                && (batchID == nil || $0.batch.id == batchID)
                && (batchID != nil || !reviewed.contains($0.batch.id))
                && $0.journal.executions.contains { $0.state == .complete }
                && $0.journal.executions.allSatisfy { ![.queued, .submitting, .running].contains($0.state) }
        }
        guard let snapshot = candidates.max(by: { $0.journal.approvedAt < $1.journal.approvedAt }) else { return nil }
        var outputs: [Output] = []
        for item in snapshot.batch.payload.items where item.package.payload.modality == "image" {
            guard let execution = snapshot.journal.executions.first(where: { $0.itemID == item.id }), execution.state == .complete else { continue }
            for id in execution.outputAssetIDs {
                guard let receipt = try GenerationBatchOutput.load(authorization: .init(batchID: snapshot.batch.id, itemID: item.id),
                    assetID: id, home: home), case .project(let path) = receipt.asset.source else {
                    throw ToolError("The completed image has no verified project-local output receipt.")
                }
                let title = item.sheetSubject.map { $0.name + " · " + $0.view } ?? receipt.asset.name
                outputs.append(.init(image: .init(id: id, home: home, root: home, path: path,
                    title: title, group: item.sheetSubject?.name ?? item.purpose, sha256: receipt.sha256, object: .mediaAsset(id)),
                    subject: item.sheetSubject))
            }
        }
        guard !outputs.isEmpty else { return nil }
        return .init(batchID: snapshot.batch.id, projectKey: key, phase: phase, outputs: outputs)
    }

    func rebased(to home: URL) -> Self {
        .init(batchID: batchID, projectKey: projectKey, phase: phase, outputs: outputs.map { output in
            .init(image: .init(id: output.id, home: home, root: home, path: output.image.path,
                title: output.image.title, group: output.image.group, sha256: output.image.sha256,
                object: .mediaAsset(output.id)), subject: output.subject)
        })
    }

    @MainActor
    func validate(editor: EditorViewModel, selected: Set<String>) throws {
        guard let home = editor.workingRoot, editor.projectId == projectKey,
              editor.projectState?.nextPhaseName == phase,
              selected.isSubset(of: Set(outputs.map(\.id))), outputs.allSatisfy({ $0.image.home == home }) else {
            throw ToolError("The image question belongs to an earlier project or phase. Reopen its current images.")
        }
        let snapshot = try GenerationBatchStore.load(id: batchID, home: home)
        for output in outputs {
            guard let execution = snapshot.journal.executions.first(where: { $0.state == .complete && $0.outputAssetIDs.contains(output.id) }),
                  let receipt = try GenerationBatchOutput.load(authorization: .init(batchID: batchID, itemID: execution.itemID), assetID: output.id, home: home),
                  receipt.sha256 == output.image.sha256, case .project(let path) = receipt.asset.source,
                  path == output.image.path else { throw ToolError("The images changed since this question was shown. Review the current batch.") }
        }
    }

    func answerContext(selected: Set<String>) -> String {
        let action = selected.isEmpty ? "Keep all these exact images" : "Regenerate only the selected images; keep every unselected image"
        let images = outputs.map { output in
            "\(output.image.title): asset=\(output.id), sha256=\(output.image.sha256 ?? ""), action=\(selected.contains(output.id) ? "regenerate" : "keep")"
        }.joined(separator: "\n")
        return "Host image decision for batch \(batchID): \(action). No generation was submitted by this answer; further paid work uses the normal approval.\n" + images
    }
}

struct GeneratedImageDecision: Codable, Equatable, Sendable {
    let batchID: String
    let kept: [String]
    let regenerate: [String]
}
