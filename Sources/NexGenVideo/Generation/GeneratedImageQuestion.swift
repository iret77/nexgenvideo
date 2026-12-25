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
    /// What the recorded look found; nil for an image without a verdict that is not a requested sheet.
    enum Verdict: Codable, Equatable, Sendable {
        case missing, match
        /// `answered` is true once the user has decided with this line shown.
        case mismatch(line: String, answered: Bool)
    }
    struct Output: Codable, Equatable, Sendable, Identifiable {
        let image: ProductionImage
        let subject: GenerationSheetSubject?
        var verdict: Verdict? = nil
        var id: String { image.id }

        func keptAsMismatch(_ selected: Set<String>) -> Bool {
            guard case .mismatch = verdict else { return false }
            return !selected.contains(id)
        }
    }
    let batchID: String
    let projectKey: String
    let phase: String?
    let outputs: [Output]
    static let selectionKey = "host-generated-image-selection"

    /// Mismatching images start selected for Regenerate, once: after an answer the user's own choice stands.
    var preselected: Set<String> {
        Set(outputs.filter {
            guard case .mismatch(line: _, answered: false) = $0.verdict else { return false }
            return true
        }.map(\.id))
    }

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
        if let root = DataRootResolver.dataRoot(of: home) {
            let review = try ImageVerdictReview.load(dataRoot: root)
            for index in outputs.indices {
                let id = outputs[index].id, sha256 = outputs[index].image.sha256
                // Two outputs can have the same bytes and serve different views; the media ID tells them apart.
                let own = review.document.verdicts.filter { $0.mediaID == id && $0.sha256 == sha256 }
                let asked = own.filter { verdict in
                    guard let subject = outputs[index].subject else { return false }
                    return verdict.subject.kind.rawValue == subject.kind.rawValue
                        && verdict.subject.name.localizedCaseInsensitiveCompare(subject.name) == .orderedSame
                }
                if let verdict = try review.deciding(asked.isEmpty ? own : asked) {
                    outputs[index].verdict = verdict.matches ? .match
                        : .mismatch(line: verdict.mismatch ?? "The check is incomplete.", answered: verdict.answered == true)
                } else if phase == "bible", outputs[index].subject != nil { outputs[index].verdict = .missing }
            }
        }
        return .init(batchID: snapshot.batch.id, projectKey: key, phase: phase, outputs: outputs)
    }

    func rebased(to home: URL) -> Self {
        .init(batchID: batchID, projectKey: projectKey, phase: phase, outputs: outputs.map { output in
            .init(image: .init(id: output.id, home: home, root: home, path: output.image.path,
                title: output.image.title, group: output.image.group, sha256: output.image.sha256,
                object: .mediaAsset(output.id)), subject: output.subject, verdict: output.verdict)
        })
    }

    /// Remembers that the user decided with the mismatches shown, so a later look cannot turn them into matches.
    func recordAnswered(dataRoot: URL) throws {
        let shown = outputs.compactMap { output -> (id: String, sha256: String?, line: String)? in
            guard case .mismatch(let line, _) = output.verdict else { return nil }
            return (output.id, output.image.sha256, line)
        }
        guard !shown.isEmpty else { return }
        var document = try ImageVerdictDocument.load(dataRoot: dataRoot)
        for index in document.verdicts.indices where !document.verdicts[index].matches {
            let verdict = document.verdicts[index]
            if shown.contains(where: { $0.id == verdict.mediaID && $0.sha256 == verdict.sha256 && $0.line == verdict.mismatch }) { document.verdicts[index].answered = true }
        }
        try document.save(dataRoot: dataRoot)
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
                + (output.keptAsMismatch(selected) ? ", stays in the library, does not become a reference" : "")
        }.joined(separator: "\n")
        return "Host image decision for batch \(batchID): \(action). No generation was submitted by this answer; further paid work uses the normal approval.\n" + images
            + (selected.isEmpty ? "" : "\n" + GenerationRetake.instruction)
    }
}

struct GeneratedImageDecision: Codable, Equatable, Sendable {
    let batchID: String
    let kept: [String]
    let regenerate: [String]
}
