import Foundation
import NexGenEngine

/// Matching verdicts for fixture images, so a flow can bind them as Bible references.
enum ImageVerdictFixture {
    /// Looks at each image and records its verdict through the tools the agent uses.
    @MainActor
    static func recordMatches(_ images: [(media: String, subject: ImageVerdictV1.Subject)],
                              in context: ProductionPlanningAcceptanceFixture.Context) async throws {
        let review = try ImageVerdictReview.load(dataRoot: context.dataRoot)
        var receipts: [String: String] = [:]
        var verdicts: [[String: Any]] = []
        for (media, subject) in images {
            if receipts[media] == nil {
                let text = try await ProductionPlanningAcceptanceFixture.run("inspect_media", args: ["mediaRef": media], in: context)
                let result = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
                receipts[media] = result?["observationReceipt"] as? String
            }
            guard let receipt = receipts[media] else { throw GateBlocked("Looking at \(media) returned no receipt.") }
            verdicts.append(arguments(media: media, receipt: receipt, subject: subject, serving: review.obligations(for: subject).first))
        }
        let text = try await ProductionPlanningAcceptanceFixture.run("record_image_verdict", args: ["verdicts": verdicts], in: context)
        guard let result = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              (result["recorded"] as? [Any])?.count == images.count else { throw GateBlocked("Not every fixture verdict was recorded: " + text) }
    }

    static func arguments(media: String, receipt: String, subject: ImageVerdictV1.Subject,
                          serving: (shotID: String, obligation: ShotPlanningDraftV1.Obligation)? = nil,
                          mismatch: String? = nil) -> [String: Any] {
        var result: [String: Any] = ["media": media, "observationReceipt": receipt, "kind": subject.kind.rawValue,
            "checks": checks(mismatch: mismatch != nil, state: serving?.obligation.kind == .stateVariant).mapValues(\.rawValue), "observation": "One plain shape on a pale plane."]
        if subject.kind != .sketch, subject.kind != .image {
            result["entityID"] = subject.entityID
            result["name"] = subject.name
        }
        if let view = subject.view { result["view"] = view }
        if let serving {
            result["referenceShotID"] = serving.shotID
            result["obligationID"] = serving.obligation.id
        }
        if let mismatch { result["mismatch"] = mismatch }
        return result
    }

    /// For images that never entered a media library, or stand in for an entity they were not requested for.
    static func saveMatches(path: String, subjects: [ImageVerdictV1.Subject], dataRoot: URL) throws {
        var document = try ImageVerdictDocument.load(dataRoot: dataRoot)
        let hash = try FileDigest.sha256(of: ProjectLocalFile.resolve(path, dataRoot: dataRoot))
        let review = try ImageVerdictReview.load(dataRoot: dataRoot)
        for subject in subjects {
            try document.record(verdict(sha256: hash, subject: subject, serving: review.obligations(for: subject).first))
        }
        try document.save(dataRoot: dataRoot)
    }

    static func verdict(media: String = "fixture-media", sha256: String, subject: ImageVerdictV1.Subject, serving: (shotID: String, obligation: ShotPlanningDraftV1.Obligation)? = nil,
                        moment: (shotID: String, intentSHA256: String)? = nil, origin: ImageVerdictV1.Origin? = nil,
                        mismatch: String? = nil) throws -> ImageVerdictV1 {
        let approved = try moment?.intentSHA256 ?? serving.map { try StoryImageRequestCheck.digest($0.obligation) }
        return .init(mediaID: media, sha256: sha256, subject: subject, origin: origin, expected: "A plain shape.",
            referenceShotID: moment?.shotID ?? serving?.shotID, obligationID: serving?.obligation.id,
            approvedSHA256: approved,
            checks: checks(mismatch: mismatch != nil, state: serving?.obligation.kind == .stateVariant), observation: "One plain shape on a pale plane.", mismatch: mismatch,
            receiptID: "fixture-receipt", transmittedSHA256: sha256, recordedAt: currentTimestamp())
    }

    private static func checks(mismatch: Bool, state: Bool = false) -> [String: ImageVerdictV1.Outcome] {
        var result = Dictionary(uniqueKeysWithValues: ImageVerdictV1.Check.allCases.map {
            ($0.rawValue, $0.mustApply(to: .sketch) || $0 == .depictedContent || $0 == .background ? ImageVerdictV1.Outcome.match : .notApplicable)
        })
        if state { result[ImageVerdictV1.Check.state.rawValue] = .match }
        if mismatch { result[ImageVerdictV1.Check.oneSidedDetails.rawValue] = .mismatch }
        return result
    }
}
