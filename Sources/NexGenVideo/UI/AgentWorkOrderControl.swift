import SwiftUI

/// Disables a control that sends a work order while none can start, and says why beside it.
private struct AgentWorkOrderControl: ViewModifier {
    @Environment(EditorViewModel.self) private var editor
    /// Why this control's own last order was refused. Another control's refusal is not shown here.
    let refusal: String?
    let showsReason: Bool

    func body(content: Content) -> some View {
        let block = editor.agentService.newWorkBlockReason
        if showsReason {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                content.disabled(block != nil)
                AgentWorkBlockNotice(refusal: refusal)
            }
        } else {
            content.disabled(block != nil)
        }
    }
}

/// Why no work order can start now, with the way to the decision that holds it. A list shows it once above its rows.
struct AgentWorkBlockNotice: View {
    @Environment(EditorViewModel.self) private var editor
    var refusal: String?

    var body: some View {
        if let reason = editor.agentService.newWorkBlockReason ?? refusal {
            Text(reason)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
            if editor.agentService.isComposerBlocked {
                Button("Go to decision", systemImage: "arrow.right") {
                    if let phase = editor.agentService.pendingGateApproval?.phase ?? editor.projectState?.nextPhaseName {
                        editor.revealReviewSurface(for: phase)
                    } else { editor.setWorkspaceFocus(.production) }
                }.buttonStyle(.inlineAction())
            }
        }
    }
}

extension View {
    func agentWorkOrderControl(refusal: String? = nil, showsReason: Bool = true) -> some View {
        modifier(AgentWorkOrderControl(refusal: refusal, showsReason: showsReason))
    }
}
