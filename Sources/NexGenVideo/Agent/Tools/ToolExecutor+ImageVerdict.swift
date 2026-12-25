import Foundation
import NexGenEngine

/// What a generated image is judged against now.
struct ImageVerdictBasis {
    struct Moment {
        let shotID: String
        let momentID: String
        let intentSHA256: String
    }
    let request: ImageVerdictRequest
    let origin: ImageVerdictRequest.Origin?
    /// Set for a Storyboard sketch.
    let moment: Moment?

    /// Without a stored request, a sketch is judged against its moment and any other image against the purpose it was approved for.
    @MainActor
    static func current(of asset: MediaAsset, editor: EditorViewModel, dataRoot: URL) throws -> Self {
        var purpose = asset.generationInput?.intent ?? asset.name
        var batch: (id: String, itemID: String)?
        for snapshot in editor.generationBatchCoordinator.snapshots {
            guard let execution = snapshot.journal.executions.first(where: { $0.outputAssetIDs.contains(asset.id) }),
                  let item = snapshot.batch.payload.items.first(where: { $0.id == execution.itemID }) else { continue }
            purpose = item.purpose
            batch = (snapshot.batch.id, item.id)
        }
        let origin = asset.generationInput?.generationPackageID.map {
            ImageVerdictRequest.Origin(packageID: $0, batchID: batch?.id, itemID: batch?.itemID)
        }
        var moment: Moment?
        if let compilation = asset.generationInput?.storyboardCompileReceipt {
            let selection = try PipelineStoryboardSketchGeneration.selection(path: compilation, editor: editor)
            let board = try PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false)
            purpose = board.timing.shots.flatMap(\.moments).first { $0.id == selection.momentID }?.intent ?? purpose
            moment = Moment(shotID: selection.shotID, momentID: selection.momentID, intentSHA256: selection.intentSHA256)
        }
        if let origin, let request = try ImageVerdictRequest.stored(origin, dataRoot: dataRoot) {
            return .init(request: request, origin: origin, moment: moment)
        }
        return .init(request: .init(expected: purpose, referenceShotID: moment?.shotID, obligationID: nil), origin: origin, moment: moment)
    }
}

extension ToolExecutor {
    /// Records the agent's look at generated images. Valid verdicts are kept even when others in the same call are refused.
    func recordImageVerdictTool(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        try validateUnknownKeys(args, allowed: ["project_dir", "verdicts"], path: "record_image_verdict")
        guard let entries = args["verdicts"] as? [[String: Any]], (1...50).contains(entries.count) else {
            throw ToolError("Pass 1 to 50 verdicts.")
        }
        let root = try resolveDataRoot(args, editor: editor)
        guard let home = editor.workingRoot else { throw ToolError("Open the project before judging its images.") }

        var hashes: [String: String] = [:]
        for id in Set(entries.compactMap { $0.string("media") }) {
            guard let url = editor.mediaAssets.first(where: { $0.id == id && $0.type == .image })?.url else { continue }
            hashes[id] = try? await Task.detached(priority: .utility) { try FileDigest.sha256(of: url) }.value
        }
        guard editor.workingRoot == home else { throw ToolError("The project changed while its images were read. Judge the open project's images.") }
        // Read after the last suspension, so the open phase is still open when the verdicts are saved.
        try requirePhaseIdle(editor, dataRoot: root)
        let prepared = try PipelinePhaseAccess.prepare(dataRoot: root, declaredPack: editor.declaredPluginName,
            declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
        let openPhase = try ProjectStateBuilder.buildSnapshot(dataRoot: root, order: prepared.order).nextPhase
        let kinds = ImageVerdictV1.Kind.judged(in: openPhase)
        guard let phase = openPhase, !kinds.isEmpty else {
            throw ToolError("Generated images are judged in Production Design, Bible and Shot List. A generated frame is judged with save_frame_audit.")
        }
        try PipelinePhaseAccess.requireCurrentPhaseAndIntake(phase, dataRoot: root, prepared: prepared)
        let review = try ImageVerdictReview.load(dataRoot: root)
        var document = review.document
        var recorded: [[String: Any]] = []
        var refused: [[String: Any]] = []
        for entry in entries {
            let media = entry.string("media") ?? ""
            do {
                let verdict = try imageVerdict(entry, media: media, sha256: hashes[media], kinds: kinds, review: review, home: home, dataRoot: root, editor: editor)
                try document.record(verdict)
                var line: [String: Any] = ["media": media, "kind": verdict.subject.kind.rawValue, "entityID": verdict.subject.entityID,
                    "result": verdict.matches ? "match" : "mismatch", "expected": verdict.expected]
                if let view = verdict.subject.view { line["view"] = view }
                if let mismatch = verdict.mismatch { line["mismatch"] = mismatch }
                recorded.append(line)
            } catch {
                refused.append(["media": media, "reason": error.localizedDescription])
            }
        }
        guard !recorded.isEmpty else {
            throw ToolError("No verdict was recorded. " + refused.compactMap { entry in
                (entry["reason"] as? String).map { "\(entry["media"] ?? ""): " + $0 }
            }.joined(separator: " "))
        }
        try document.save(dataRoot: root)
        return try jsonResult(["recorded": recorded, "refused": refused])
    }

    private func imageVerdict(_ args: [String: Any], media: String, sha256: String?, kinds: [ImageVerdictV1.Kind], review: ImageVerdictReview,
                              home: URL, dataRoot: URL, editor: EditorViewModel) throws -> ImageVerdictV1 {
        try validateUnknownKeys(args, allowed: ["media", "observationReceipt", "kind", "entityID", "name", "view",
            "referenceShotID", "obligationID", "checks", "observation", "mismatch"], path: "verdict")
        guard let sha256 else { throw ToolError("This is not a readable image of the open project.") }
        let image = try asset(media, editor: editor)
        let receipt = try imageObservations.require(try args.requireString("observationReceipt"), project: home, sourceSHA256: sha256).receipt
        func text(_ key: String, limit: Int) throws -> String {
            let value = try args.requireString(key).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.count <= limit else { throw ToolError("\(key) needs 1 to \(limit) characters.") }
            return value
        }
        guard let kind = ImageVerdictV1.Kind(rawValue: try args.requireString("kind")), kinds.contains(kind) else {
            throw ToolError("In this phase kind is " + kinds.map(\.rawValue).joined(separator: ", ") + ".")
        }
        let basis = try ImageVerdictBasis.current(of: image, editor: editor, dataRoot: dataRoot)
        let subject: ImageVerdictV1.Subject
        switch kind {
        case .sketch:
            guard let moment = basis.moment, ["entityID", "name", "view", "obligationID"].allSatisfy({ args[$0] == nil }) else {
                throw ToolError("A sketch verdict is for a generated Storyboard sketch and names no entity; the host reads its shot and moment from the request.")
            }
            subject = .init(kind: .sketch, entityID: moment.momentID, name: moment.momentID)
        case .look:
            let name = try text("name", limit: 160)
            subject = .init(kind: .look, entityID: name, name: name)
        case .character, .ensemble, .prop, .location:
            subject = .init(kind: kind, entityID: try text("entityID", limit: 160), name: try text("name", limit: 160), view: try text("view", limit: 80))
        }

        guard let raw = args["checks"] as? [String: Any],
              Set(raw.keys) == Set(ImageVerdictV1.Check.allCases.map(\.rawValue)) else {
            throw ToolError("Give a result for every check: " + ImageVerdictV1.Check.allCases.map(\.rawValue).joined(separator: ", ") + ".")
        }
        var checks: [String: ImageVerdictV1.Outcome] = [:]
        for check in ImageVerdictV1.Check.allCases {
            guard let outcome = (raw[check.rawValue] as? String).flatMap(ImageVerdictV1.Outcome.init(rawValue:)),
                  !(check.mustApply(to: kind) && outcome == .notApplicable) else {
                throw ToolError("\(check.rawValue) is match or mismatch" + (check.mustApply(to: kind) ? "." : ", or not_applicable."))
            }
            checks[check.rawValue] = outcome
        }
        let mismatch = try args["mismatch"] == nil ? nil : text("mismatch", limit: ImageVerdictV1.maximumMismatchLength)
        guard checks.values.contains(.mismatch) == (mismatch != nil), mismatch?.contains(where: \.isNewline) != true else {
            throw ToolError("Give one short mismatch line exactly when a check is a mismatch.")
        }

        let request = basis.request
        let shotID = basis.moment?.shotID ?? request.referenceShotID ?? args.string("referenceShotID")
        let obligationID = request.obligationID ?? args.string("obligationID")
        for (given, stored) in [(args.string("referenceShotID"), shotID), (args.string("obligationID"), obligationID)] where given != nil && given != stored {
            throw ToolError("This image was requested for shot \(shotID ?? "") and obligation \(obligationID ?? ""); judge it against those.")
        }
        let serving = review.obligations(for: subject)
        let digest: String?
        if let moment = basis.moment, kind == .sketch {
            digest = moment.intentSHA256
        } else if let shotID, let obligationID {
            guard let obligation = serving.first(where: { $0.shotID == shotID && $0.obligation.id == obligationID })?.obligation else {
                throw ToolError("Shot \(shotID) has no approved obligation \(obligationID) for \(subject.name)." + Self.choices(serving))
            }
            guard obligation.kind != .stateVariant || checks[ImageVerdictV1.Check.state.rawValue] != .notApplicable else {
                throw ToolError("Obligation \(obligationID) asks for a state; judge it.")
            }
            digest = try ImageVerdictReview.digest(obligation)
        } else {
            guard shotID == nil, obligationID == nil, serving.isEmpty || kind == .look else {
                throw ToolError("Name the approved obligation this image serves with referenceShotID and obligationID." + Self.choices(serving))
            }
            digest = nil
        }
        return .init(mediaID: image.id, sha256: sha256, subject: subject, origin: basis.origin, expected: request.expected,
            referenceShotID: shotID, obligationID: obligationID, approvedSHA256: digest, checks: checks,
            observation: try text("observation", limit: 1_000), mismatch: mismatch, receiptID: receipt.id,
            transmittedSHA256: receipt.transmittedImageSHA256, recordedAt: currentTimestamp())
    }

    private static func choices(_ serving: [(shotID: String, obligation: ShotPlanningDraftV1.Obligation)]) -> String {
        guard !serving.isEmpty else { return "" }
        return " Approved: " + serving.prefix(8).map { "\($0.shotID)/\($0.obligation.id) (\($0.obligation.requirement))" }.joined(separator: "; ") + "."
    }
}
