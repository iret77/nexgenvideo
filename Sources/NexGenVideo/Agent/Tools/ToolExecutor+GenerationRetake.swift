import Foundation
import NexGenEngine

extension ToolExecutor {
    /// The check a request states about the previous result, and whether the request repeats one.
    struct RetakeRequest {
        let retake: GenerationRetake?
        let isRepeat: Bool
        /// The previous result this request may send to correct it.
        var edit: GenerationEdit?

        /// `routeChosenByUser` is true when the approval runs another model or route than the agent asked for.
        func recorded(routeChosenByUser: Bool) -> GenerationRetake? {
            var value = retake
            value?.routeChosenByUser = routeChosenByUser
            return value
        }
    }

    /// Reads the check from the tool arguments and proves its facts. Whether it is enough is decided in one place,
    /// `TakeRepairPlan.requireForGeneration`.
    func retakeRequest(_ args: [String: Any], type: ClipType, shotID: String?, frameRole: String? = nil, sketchPath: String? = nil,
                       story: StoryImageRequestV1? = nil,
                       editor: EditorViewModel) async throws -> RetakeRequest {
        let history = await GenerationRunHistory.load(editor: editor)
        let request = story ?? GenerationBatchPreparation.current?.story
        let target = history.flatMap { history -> GenerationRetakeTarget? in
            var probe = GenerationInput(prompt: "", model: "", duration: 0, aspectRatio: "")
            probe.promptShotId = shotID
            probe.storyboardCompileReceipt = sketchPath
            return GenerationRetakeTarget(type: type, input: probe, frameRole: frameRole, story: request, dataRoot: history.dataRoot)
        }
        var isRepeat = false
        if let history, let target {
            let checked = (args["retake"] as? [String: Any])?["media"] as? String
            isRepeat = await Task.detached(priority: .utility) { history.newestResults(for: target, checked: checked) != nil }.value
        }
        guard let raw = args["retake"] else { return .init(retake: nil, isRepeat: isRepeat) }
        guard let history, let target else {
            throw ToolError("retake belongs to a repeated sketch, frame, look, reference sheet or shot video. Leave it out for free library media; for a reference name its obligation.")
        }
        guard let fields = raw as? [String: Any] else { throw ToolError("retake is an object with media, cause, finding and change.") }
        try validateUnknownKeys(fields, allowed: ["media", "cause", "finding", "change", "observationReceipt"], path: "retake")
        func line(_ key: String, limit: Int) throws -> String {
            let value = try fields.requireString(key).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.count <= limit, !value.contains(where: \.isNewline) else {
                throw ToolError("retake.\(key) is one line of 1 to \(limit) characters.")
            }
            return value
        }
        guard let cause = GenerationRetake.Cause(rawValue: try fields.requireString("cause")) else {
            throw ToolError("retake.cause is one of " + GenerationRetake.Cause.allCases.map(\.rawValue).joined(separator: ", ") + ".")
        }
        guard (cause == .chance) == (fields["change"] == nil) else {
            throw ToolError("retake.change says in one short line what changes in this run. Leave it out exactly when the cause is chance.")
        }
        let previous = try asset(try fields.requireString("media"), editor: editor, label: "Previous result")
        let url = previous.url
        guard let sha256 = try? await Task.detached(priority: .utility, operation: { try FileDigest.sha256(of: url) }).value else {
            throw ToolError("The previous result \(previous.id) is not readable.")
        }
        let receiptID = try fields["observationReceipt"] == nil ? nil : fields.requireString("observationReceipt")
        if let receiptID { _ = try imageObservations.require(receiptID, project: history.home, sourceSHA256: sha256) }
        let retake = GenerationRetake(previousAssetID: previous.id, previousSHA256: sha256, cause: cause,
            finding: try line("finding", limit: GenerationRetake.maximumFindingLength),
            change: try cause == .chance ? nil : line("change", limit: GenerationRetake.maximumChangeLength),
            observationReceiptID: receiptID)
        return .init(retake: retake, isRepeat: isRepeat, edit: .requested(retake, target: target, history: history))
    }
}
