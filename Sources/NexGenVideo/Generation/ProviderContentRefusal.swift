import Foundation

/// A provider declined one request through its content moderation. It never states a cause.
struct ProviderContentRefusal: Sendable, Equatable {
    enum Stage: String, Codable, Sendable { case request, output }

    let provider: GenerationProvider
    /// Nil when the adapter only knew the job.
    let endpoint: String?
    /// Nil when the provider names no stage.
    let stage: Stage?
    /// The documented machine value that identifies the refusal.
    let code: String
    var categories: [String] = []
    /// The provider's own words, unchanged.
    let message: String?

    /// Any other 422 is an input error: https://fal.ai/docs/documentation/model-apis/errors#content_policy_violation
    static func fal(_ json: [String: Any]?, endpoint: String) -> Self? {
        let code = "content_policy_violation"
        guard let errors = json?["detail"] as? [[String: Any]],
              let error = errors.first(where: { ($0["type"] as? String) == code }) else { return nil }
        return Self(provider: .fal, endpoint: endpoint, stage: nil, code: code,
                    categories: error["categories"] as? [String] ?? [], message: error["msg"] as? String)
    }

    /// Failure codes: https://docs.dev.runwayml.com/errors/task-failures/
    static func runway(task: [String: Any]?) -> Self? {
        guard let code = task?["failureCode"] as? String else { return nil }
        let stage: Stage?
        if code.hasPrefix("SAFETY.INPUT.") || code == "INPUT_PREPROCESSING.SAFETY.TEXT" {
            stage = .request
        } else if code.hasPrefix("SAFETY.OUTPUT.") {
            stage = .output
        } else if code.hasPrefix("SAFETY.") {
            stage = nil
        } else {
            return nil
        }
        return Self(provider: .runway, endpoint: nil, stage: stage, code: code, message: task?["failure"] as? String)
    }
}
