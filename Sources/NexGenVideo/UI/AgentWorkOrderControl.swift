import SwiftUI

private struct AgentWorkOrderControl: ViewModifier {
    @Environment(EditorViewModel.self) private var editor

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            content.disabled(editor.agentService.newWorkBlockReason != nil)
            if let reason = editor.agentService.newWorkBlockReason ?? editor.agentService.workOrderRefusal {
                Text(reason)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .fixedSize(horizontal: false, vertical: true)
                if editor.agentService.isComposerBlocked {
                    Button("Go to decision") {
                        if let phase = editor.agentService.pendingGateApproval?.phase ?? editor.projectState?.nextPhaseName {
                            editor.revealReviewSurface(for: phase)
                        } else { editor.setWorkspaceFocus(.production) }
                    }.buttonStyle(.inlineAction())
                }
            }
        }
    }
}

extension View {
    func agentWorkOrderControl() -> some View { modifier(AgentWorkOrderControl()) }
}
