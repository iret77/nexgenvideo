import Foundation

/// The stage log of the render-review test diagnostic; the native gate writer reports its refusals here.
@MainActor
enum ProductionPlanningDiagnosticAcceptance {
    private static var testName: String?

    static func begin(_ test: String) {
        guard ProcessInfo.processInfo.environment["NGV_RENDER_REVIEW_TEST_DIAGNOSTIC"] == "1" else { return }
        testName = test
        stage("method.enter")
    }

    static func end() {
        stage("method.exit")
        testName = nil
    }

    static func stage(_ stage: String, error: (any Swift.Error)? = nil) {
        guard let test = testName else { return }
        var fields: [String: Any] = ["test": test, "stage": stage,
            "pid": ProcessInfo.processInfo.processIdentifier, "uptime": ProcessInfo.processInfo.systemUptime]
        if let error {
            let native = error as NSError
            fields["errorType"] = String(reflecting: type(of: error))
            fields["errorDomain"] = native.domain
            fields["errorCode"] = native.code
        }
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return }
        FileHandle.standardError.write(Data(("[render-review-test-stage] " + text + "\n").utf8))
    }
}
