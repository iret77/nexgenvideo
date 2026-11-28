import NexGenEngine
import SwiftUI

struct ExportCoverUtilityView: View {
    @Environment(EditorViewModel.self) private var editor
    @State private var coverStarter: Bool?

    private var pipelineApproved: Bool {
        guard let state = editor.projectState, !state.phases.isEmpty else { return false }
        return state.phases.allSatisfy { $0.approved && $0.approvalCurrent } && state.phases.contains { $0.phase == "render" }
    }

    private var coverStarterAvailable: Bool { coverStarter == true }

    private var coverStarterKey: String {
        let state = editor.projectState, binding = editor.declaredPluginBinding
        return [binding?.id ?? "", binding?.version ?? "", editor.activePluginName ?? "", state?.nextPhaseName ?? "",
                String(state?.isComplete == true), String(state?.phases.filter(\.approved).count ?? 0),
                String(editor.engineStateRevision)].joined(separator: "/")
    }

    var body: some View {
        if editor.activePluginName == "musicvideo" {
            DisclosureSection("Album cover", probe: "export.cover.open") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    Text("Create square, landscape or portrait artwork. Keep the clean image and optionally create a separate artist/title variant.")
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Create cover artwork…") {
                        editor.runActivePackStarter()
                        editor.setWorkspaceFocus(.production)
                    }
                    .buttonStyle(.capsule(.secondary, size: .regular))
                    .disabled(!pipelineApproved || !coverStarterAvailable
                        || editor.agentService.isComposerBlocked || editor.agentService.isStreaming)
                    .reviewAcceptanceProbe("export.cover.start")
                    if !pipelineApproved {
                        Text("Approve Render and the earlier production phases to create cover artwork.")
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                    } else if coverStarter == false {
                        Text("Reopen the project to load its Music Video cover instructions.")
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                    }
                    Text("Format, references, model, cost approval and Keep/Revise/Skip decisions continue in Production. Artist and title are requested explicitly.")
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                    LibraryAssetPickerButton(purpose: .workspace(.export), acceptedTypes: [.image], title: "Browse project images") {
                        editor.selectMediaAsset($0)
                    }
                }
                .padding(.top, AppTheme.Spacing.sm)
            }
            .task(id: coverStarterKey) { coverStarter = await editor.completedWorkflowStarterID() == "cover" }
        }
    }
}
