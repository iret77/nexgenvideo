import Foundation
import NexGenEngine

struct GenerationSheetSubject: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case character, ensemble, prop, location }
    let kind: Kind
    let name: String
    let view: String
}

extension GenerationSheetSubject {
    /// The subject a References request names; a look has none.
    init?(_ request: StoryImageRequestV1) {
        guard let kind = request.kind.flatMap(Kind.init(rawValue:)), let name = request.name, let view = request.view else { return nil }
        self.init(kind: kind, name: name, view: view)
    }
}

struct GeneratedImageQuestion: Codable, Equatable, Sendable {
    /// What the recorded look found; nil for an image without a verdict in a phase that needs none before the question.
    enum Verdict: Codable, Equatable, Sendable {
        case missing, match
        /// `answered` is true once the user has decided with this line shown.
        case mismatch(line: String, answered: Bool)
    }
    struct Output: Codable, Equatable, Sendable, Identifiable {
        let image: ProductionImage
        let subject: GenerationSheetSubject?
        var verdict: Verdict? = nil
        var title: String? = nil
        /// The planned element the recorded look was made for.
        var entityID: String? = nil
        /// Why the agent advises making a matching image again.
        var recommendation: ImageVerdictV1.Recommendation? = nil
        var id: String { image.id }

        var isMismatch: Bool { if case .mismatch? = verdict { true } else { false } }
        /// The line at the image that says why it is worth making again.
        var mark: String? {
            if case .mismatch(let line, _) = verdict { return line }
            return recommendation.map { String(localized: "Suggested: \($0.reason)") }
        }

        /// The planned element, the look's name or the image's short title, never the description it was requested with.
        var elementName: String { subject?.name ?? title ?? String(localized: "Look") }

        func keptAsMismatch(_ selected: Set<String>) -> Bool {
            guard case .mismatch = verdict else { return false }
            return !selected.contains(id)
        }

        /// Reads what the recorded looks say about this image as the view it was requested for.
        mutating func judge(by review: ImageVerdictReview, phase: String?) throws {
            // Two outputs can have the same bytes and serve different views; the media ID tells them apart.
            let own = review.document.verdicts.filter { $0.mediaID == id && $0.sha256 == image.sha256 }
            let asked = own.filter { verdict in
                guard let subject else { return false }
                return verdict.subject.kind.rawValue == subject.kind.rawValue
                    && verdict.subject.name.localizedCaseInsensitiveCompare(subject.name) == .orderedSame
            }
            let judged = asked.isEmpty ? own : asked, view = asked.isEmpty ? nil : subject?.view
            guard let found = try review.deciding(judged, view: view) else {
                if ImageVerdictV1.Kind.precedesQuestion(in: phase) { verdict = .missing }
                return
            }
            verdict = found.matches ? .match : .mismatch(line: found.mismatch ?? "The check is incomplete.", answered: found.answered)
            if !asked.isEmpty { entityID = found.subject.entityID }
            guard found.matches else { return }
            let recommended = try judged.filter { try (view == nil || $0.subject.view == view) && $0.matches && review.isCurrent($0) }
                .compactMap(\.recommendation)
            recommendation = recommended.first { !$0.answered } ?? recommended.first
        }
    }
    let batchID: String
    let projectKey: String
    let phase: String?
    let outputs: [Output]
    /// The images the user sent back for another attempt; nil until the question is answered.
    var regenerating: Set<String>? = nil
    static let selectionKey = "host-generated-image-selection"

    /// The images made for References; an image of another step never belongs there.
    var referenceOutputs: [Output] { phase == "bible" ? outputs : [] }

    /// A sheet the References hold: the element and view it stands for, and its bytes.
    struct AssignedSheet: Sendable {
        let kind: BibleEntityKind
        let entityID: String
        let name: String
        let view: String
        let sha256: String

        static func all(in bible: BibleData, sha256: (String) -> String?) -> [Self] {
            var sheets: [Self] = []
            for (kind, entities) in bible.entityGroups {
                for entity in entities {
                    for sheet in entity.sheets {
                        guard let digest = sha256(sheet.path) else { continue }
                        sheets.append(.init(kind: kind, entityID: entity.id, name: entity.name, view: sheet.key, sha256: digest))
                    }
                }
            }
            return sheets
        }

        /// Two images can have the same bytes and serve different elements or views.
        func holds(_ output: Output) -> Bool {
            guard let subject = output.subject, sha256 == output.image.sha256,
                  kind.rawValue == subject.kind.rawValue, view == subject.view else { return false }
            if let confirmed = output.entityID { return entityID == confirmed }
            let element = GenerationBatchFacts.words(subject.name)
            return GenerationBatchFacts.words(name) == element || GenerationBatchFacts.words(entityID) == element
        }
    }

    /// The images for References that are not in their place yet.
    func pendingReferenceOutputs(assigned: [AssignedSheet]) -> [Output] {
        referenceOutputs.filter { output in !assigned.contains { $0.holds(output) } }
    }

    /// What the given images wait for, in the order it is shown; an image sent back is never assigned.
    func pendingStates(_ outputs: [Output]) -> [(state: String, outputs: [Output])] {
        guard let regenerating else { return [(String(localized: "Waiting for your decision"), outputs)] }
        let groups = [(state: String(localized: "Waiting for reference assignment"), outputs: outputs.filter { !regenerating.contains($0.id) }),
                      (state: String(localized: "Waiting to be regenerated"), outputs: outputs.filter { regenerating.contains($0.id) })]
        return groups.filter { !$0.outputs.isEmpty }
    }

    /// Mismatching and recommended images start selected for Regenerate, once: after an answer the user's own choice stands.
    var preselected: Set<String> {
        Set(outputs.filter {
            if case .mismatch(line: _, answered: false) = $0.verdict { return true }
            return $0.recommendation?.answered == false
        }.map(\.id))
    }

    /// Marked images first, each group in its own order.
    var reviewOrder: [Output] { outputs.filter { $0.mark != nil } + outputs.filter { $0.mark == nil } }

    var reviewSummary: String {
        let mismatches = outputs.filter(\.isMismatch).count
        let suggested = outputs.filter { $0.recommendation != nil }.count
        var parts = [outputs.count == 1 ? String(localized: "1 image") : String(localized: "\(outputs.count) images")]
        if suggested > 0 { parts.append(String(localized: "\(suggested) suggested to regenerate")) }
        if mismatches > 0 {
            parts.append(mismatches == 1 ? String(localized: "1 does not match") : String(localized: "\(mismatches) do not match"))
        }
        return parts.joined(separator: " · ")
    }

    /// Names that fit the fixed part of the card; more would take the images' room.
    static let maximumSummaryNames = 4, maximumSummaryLength = 160

    /// Which images the confirm button regenerates, in a bounded line; nil when none is selected.
    func selectionSummary(_ selected: Set<String>) -> String? {
        let picked = reviewOrder.filter { selected.contains($0.id) }, kept = reviewOrder.filter { !selected.contains($0.id) }
        guard !picked.isEmpty else { return nil }
        guard !kept.isEmpty || picked.count == 1 else { return String(localized: "Regenerate: all \(picked.count) images") }
        let shown = Self.fittingNames(picked)
        if shown.count == picked.count { return String(localized: "Regenerate: \(shown.joined(separator: ", "))") }
        guard !kept.isEmpty else { return String(localized: "Regenerate: 1 image") }
        let left = Self.fittingNames(kept)
        if left.count == kept.count { return String(localized: "Regenerate: all except \(left.joined(separator: ", "))") }
        guard !shown.isEmpty else { return String(localized: "Regenerate: \(picked.count) images") }
        return String(localized: "Regenerate: \(shown.joined(separator: ", ")) and \(picked.count - shown.count) more")
    }

    /// Every selected name, for the scrolling part, when the bounded line leaves some out.
    func fullSelection(_ selected: Set<String>) -> String? {
        let picked = reviewOrder.filter { selected.contains($0.id) }, kept = reviewOrder.filter { !selected.contains($0.id) }
        guard !kept.isEmpty || picked.count == 1, Self.fittingNames(picked).count < picked.count,
              kept.isEmpty || Self.fittingNames(kept).count < kept.count else { return nil }
        return String(localized: "Selected: \(picked.map(\.image.title).joined(separator: ", "))")
    }

    private static func fittingNames(_ outputs: [Output]) -> [String] {
        var names: [String] = [], length = 0
        for name in outputs.prefix(maximumSummaryNames).map(\.image.title) {
            length += name.count
            guard length <= maximumSummaryLength else { break }
            names.append(name)
        }
        return names
    }

    /// A subject or named look the intro names although none of its images carries a mark.
    func unmarkedName(in intro: String) -> String? {
        let words = " " + GenerationBatchFacts.words(intro).joined(separator: " ") + " "
        let names = Dictionary(grouping: outputs.filter { $0.subject != nil || $0.title != nil }, by: \.elementName)
        return names.filter { $0.value.allSatisfy { $0.mark == nil } }.keys.sorted().first { name in
            let phrase = GenerationBatchFacts.words(name).joined(separator: " ")
            return !phrase.isEmpty && words.contains(" " + phrase + " ")
        }
    }

    /// The finished batches of the open project and phase.
    @MainActor
    private static func finished(editor: EditorViewModel) -> [GenerationBatchStore.Snapshot] {
        guard editor.workingRoot != nil, let key = editor.projectId else { return [] }
        let phase = editor.projectState?.nextPhaseName
        return editor.generationBatchCoordinator.snapshots.filter {
            $0.batch.payload.projectKey == key && $0.batch.payload.phase == phase
                && $0.journal.executions.contains { $0.state == .complete }
                && $0.journal.executions.allSatisfy { ![.queued, .submitting, .running].contains($0.state) }
        }
    }

    /// The newest finished batch, when the user has not decided about its images yet.
    @MainActor
    static func undecidedBatchID(editor: EditorViewModel) -> String? {
        // A decision counts in whichever of the project's chats it was made.
        let service = editor.agentService
        let decided = Set((service.sessions.flatMap(\.messages) + service.messages)
            .compactMap { $0.userPresentation?.choiceRecord?.generatedImageDecision?.batchID })
        let newest = finished(editor: editor).filter { !decided.contains($0.batch.id) }.max { $0.journal.approvedAt < $1.journal.approvedAt }
        guard let newest, newest.batch.payload.items.contains(where: { item in
            item.package.payload.modality == "image"
                && newest.journal.executions.contains { $0.itemID == item.id && $0.state == .complete && !$0.outputAssetIDs.isEmpty }
        }) else { return nil }
        return newest.batch.id
    }

    /// The generated images a choice would show in this phase although no recorded look clears or marks them.
    @MainActor
    static func unchecked(_ assets: [MediaAsset], editor: EditorViewModel) async throws -> [MediaAsset] {
        let phase = editor.projectState?.nextPhaseName
        guard ImageVerdictV1.Kind.precedesQuestion(in: phase), let home = editor.workingRoot,
              let dataRoot = DataRootResolver.dataRoot(of: home) else { return [] }
        let key = editor.projectId
        let shown = assets.filter { $0.generationInput != nil }.map { (id: $0.id, url: $0.url) }
        let missing = try await uncheckedIDs(shown, dataRoot: dataRoot)
        guard editor.workingRoot == home, editor.projectId == key, editor.projectState?.nextPhaseName == phase else {
            throw ToolError("The project changed while its images were read. Read get_project_state and ask again.")
        }
        return assets.filter { missing.contains($0.id) }
    }

    @concurrent
    static func uncheckedIDs(_ images: [(id: String, url: URL)], dataRoot: URL) async throws -> Set<String> {
        guard !images.isEmpty else { return [] }
        let review = try ImageVerdictReview.load(dataRoot: dataRoot)
        return Set(try images.filter { image in
            let sha256 = try FileDigest.sha256(of: image.url)
            return try review.deciding(review.document.verdicts.filter { $0.mediaID == image.id && $0.sha256 == sha256 }) == nil
        }.map { $0.id })
    }

    /// The refusal for images that reach the user only after their recorded look.
    static func requireLooks(_ missing: [(title: String, id: String)]) throws {
        guard missing.isEmpty else {
            throw ToolError("Look at these images with inspect_media and record all results in one record_image_verdict call "
                + "before asking the user; use the view named with an image exactly: " + missing.map { $0.title + " (media \($0.id))" }.joined(separator: "; ") + ".")
        }
    }

    @concurrent
    private static func verified(batchID: String, home: URL) async throws -> [String: GenerationBatchOutput] {
        try GenerationBatchOutput.images(of: GenerationBatchStore.load(id: batchID, home: home), home: home)
    }

    /// The finished images that are missing or no longer match their record.
    @concurrent
    private static func damagedOutputs(of snapshot: GenerationBatchStore.Snapshot, home: URL) async -> Set<String> {
        let recorded = try? GenerationBatchStore.load(id: snapshot.batch.id, home: home)
        let items = Set(snapshot.batch.payload.items.filter { $0.package.payload.modality == "image" }.map(\.id))
        var damaged: Set<String> = []
        for execution in snapshot.journal.executions where execution.state == .complete && items.contains(execution.itemID) {
            for id in execution.outputAssetIDs {
                let receipt = recorded.flatMap { recorded in
                    try? GenerationBatchOutput.load(authorization: .init(batchID: snapshot.batch.id, itemID: execution.itemID), assetID: id,
                        home: home, snapshot: recorded)
                }
                if receipt == nil { damaged.insert(id) }
            }
        }
        return damaged
    }

    /// What the user is told about a finished batch that cannot be reviewed because images are damaged; nil while all are intact.
    @MainActor
    static func damage(editor: EditorViewModel, batchID: String) async -> String? {
        guard let home = editor.workingRoot, let snapshot = finished(editor: editor).first(where: { $0.batch.id == batchID }) else { return nil }
        let damaged = await damagedOutputs(of: snapshot, home: home)
        let names = snapshot.batch.payload.items.filter { item in
            snapshot.journal.executions.contains { $0.itemID == item.id && !damaged.isDisjoint(with: $0.outputAssetIDs) }
        }.map { item in item.sheetSubject.map { $0.name + " · " + $0.view } ?? item.title ?? String(localized: "Untitled image") }
        guard !names.isEmpty else { return nil }
        return names.count > maximumSummaryNames
            ? String(localized: "\(names.count) images are missing or changed. Restore the original files or make them again.")
            : String(localized: "Missing or changed: \(names.joined(separator: ", ")). Restore the original file or make the image again.")
    }

    @MainActor
    private static func unreviewable(editor: EditorViewModel, batchID: String, otherwise failure: any Error) async -> any Error {
        guard let damage = await Self.damage(editor: editor, batchID: batchID) else { return failure }
        return ToolError(damage + " This batch cannot be reviewed while an image is damaged, and nothing in it is approved. "
            + "Ask the user how to continue with show_dialog without imageBatchID.")
    }

    /// The name the look's image was requested under.
    static func lookTitle(_ batch: GenerationBatchAuthorization, packageID: String, dataRoot: URL?) -> String? {
        guard let dataRoot, let request = try? StoryEvidenceStore.imageRequest(packageID: packageID, batch: batch, dataRoot: dataRoot)
        else { return nil }
        return request.name ?? request.look
    }

    @MainActor
    static func load(editor: EditorViewModel, batchID: String) async throws -> Self? {
        guard let home = editor.workingRoot, let key = editor.projectId,
              let snapshot = finished(editor: editor).first(where: { $0.batch.id == batchID }) else { return nil }
        let phase = editor.projectState?.nextPhaseName
        let receipts: [String: GenerationBatchOutput]
        do { receipts = try await verified(batchID: batchID, home: home) }
        catch { throw await unreviewable(editor: editor, batchID: batchID, otherwise: error) }
        guard editor.workingRoot == home, editor.projectId == key, editor.projectState?.nextPhaseName == phase,
              finished(editor: editor).contains(where: { $0.batch.id == batchID && $0.journal == snapshot.journal }) else {
            throw ToolError("The project or its images changed while they were read. Read get_generation_batches and ask again.")
        }
        let dataRoot = DataRootResolver.dataRoot(of: home)
        var outputs: [Output] = []
        for item in snapshot.batch.payload.items where item.package.payload.modality == "image" {
            guard let execution = snapshot.journal.executions.first(where: { $0.itemID == item.id }), execution.state == .complete else { continue }
            let shortTitle = item.sheetSubject != nil ? item.title : lookTitle(.init(batchID: batchID, itemID: item.id),
                packageID: item.package.id, dataRoot: dataRoot) ?? item.title
            for id in execution.outputAssetIDs {
                guard let receipt = receipts[id], case .project(let path) = receipt.asset.source else {
                    throw await unreviewable(editor: editor, batchID: batchID,
                        otherwise: ToolError("The completed image has no verified project-local output receipt."))
                }
                let title = item.sheetSubject.map { $0.name + " · " + $0.view } ?? receipt.asset.name
                outputs.append(.init(image: .init(id: id, home: home, root: home, path: path,
                    title: title, group: item.sheetSubject?.name ?? item.purpose, sha256: receipt.sha256, object: .mediaAsset(id)),
                    subject: item.sheetSubject, title: shortTitle))
            }
        }
        guard !outputs.isEmpty else { return nil }
        if let dataRoot {
            let review = try ImageVerdictReview.load(dataRoot: dataRoot)
            for index in outputs.indices {
                try outputs[index].judge(by: review, phase: phase)
            }
        }
        return .init(batchID: snapshot.batch.id, projectKey: key, phase: phase, outputs: outputs)
    }

    func rebased(to home: URL) -> Self {
        .init(batchID: batchID, projectKey: projectKey, phase: phase, outputs: outputs.map { output in
            .init(image: .init(id: output.id, home: home, root: home, path: output.image.path,
                title: output.image.title, group: output.image.group, sha256: output.image.sha256,
                object: .mediaAsset(output.id)), subject: output.subject, verdict: output.verdict, title: output.title,
                entityID: output.entityID, recommendation: output.recommendation)
        }, regenerating: regenerating)
    }

    /// Remembers that the user decided with these marks shown: a later look cannot turn a mismatch into a match, and a declined
    /// recommendation is not preselected again.
    func recordAnswered(dataRoot: URL) throws {
        let shown = outputs.compactMap { output -> (id: String, sha256: String?, line: String)? in
            guard case .mismatch(let line, _) = output.verdict else { return nil }
            return (output.id, output.image.sha256, line)
        }
        let suggested = outputs.filter { $0.recommendation != nil }
        guard !shown.isEmpty || !suggested.isEmpty else { return }
        var document = try ImageVerdictDocument.load(dataRoot: dataRoot)
        for index in document.verdicts.indices {
            let verdict = document.verdicts[index]
            guard !verdict.matches else {
                if suggested.contains(where: { $0.id == verdict.mediaID && $0.image.sha256 == verdict.sha256 }) {
                    document.verdicts[index].recommendation?.answered = true
                }
                continue
            }
            if shown.contains(where: { $0.id == verdict.mediaID && $0.sha256 == verdict.sha256 && $0.line == verdict.mismatch }) { document.verdicts[index].answered = true }
        }
        try document.save(dataRoot: dataRoot)
    }

    @MainActor
    func validate(editor: EditorViewModel, selected: Set<String>) async throws {
        func requireOpen() throws -> URL {
            guard let home = editor.workingRoot, editor.projectId == projectKey,
                  editor.projectState?.nextPhaseName == phase,
                  selected.isSubset(of: Set(outputs.map(\.id))), outputs.allSatisfy({ $0.image.home == home }) else {
                throw ToolError("The image question belongs to an earlier project or phase. Reopen its current images.")
            }
            return home
        }
        let receipts = try await Self.verified(batchID: batchID, home: requireOpen())
        _ = try requireOpen()
        for output in outputs {
            guard let receipt = receipts[output.id], receipt.sha256 == output.image.sha256,
                  case .project(let path) = receipt.asset.source, path == output.image.path else {
                throw ToolError("The images changed since this question was shown. Review the current batch.")
            }
        }
    }

    func answerContext(selected: Set<String>) -> String {
        let action = selected.isEmpty ? "Keep all these exact images" : "Regenerate only the selected images; keep every unselected image"
        let images = outputs.map { output -> String in
            let chosen = selected.contains(output.id)
            var note = output.keptAsMismatch(selected) ? ", stays in the library, does not become a reference" : ""
            if let reason = output.recommendation?.reason {
                note += chosen ? ", your recommendation: \(reason)" : ", your recommendation was declined, stays usable as a reference"
            }
            return "\(output.image.title): asset=\(output.id), sha256=\(output.image.sha256 ?? ""), action=\(chosen ? "regenerate" : "keep")" + note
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
