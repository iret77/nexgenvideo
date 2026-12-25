import SwiftUI

struct ReviewAcceptanceProbe: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.pipelineAcceptanceProbes) private var forced
    let identifier: String
    let state: Bool?
    let text: String?

    var body: some View {
        if forced ?? (WorkspaceUIAcceptance.isRequested || MusicvideoHostFlowAcceptance.isRequested
            || ProcessInfo.processInfo.environment["NGV_SELFTEST_BPY"] != nil) {
            AppRelaunchClickProbe(identifier: identifier, acceptanceState: state ?? isEnabled, acceptanceText: text)
                .allowsHitTesting(false)
        }
    }
}

extension View {
    func reviewAcceptanceProbe(_ identifier: String, state: Bool? = nil, text: String? = nil) -> some View {
        background { ReviewAcceptanceProbe(identifier: identifier, state: state, text: text) }
    }
}
