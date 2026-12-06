import AppKit
import SwiftUI

// Production start state (#1033). State logic lives in ProductionWorkState.swift.

extension EditorViewModel {
    var productionStartState: ProductionStartState {
        ProductionStartState.resolve(
            starting: productionStarting,
            packUnavailable: packWiringBroken != nil,
            hostDecisionPending: agentService.isComposerBlocked || generationBatchCoordinator.pending != nil,
            workRunning: agentService.isStreaming || agentService.currentSpendRun != nil
                || generationBatchCoordinator.activeBatchID != nil
        )
    }
}

/// The Production center before a workflow exists: what production sets up and its one start action.
struct ProductionStartView: View {
    @Environment(EditorViewModel.self) private var editor

    var body: some View {
        let state = editor.productionStartState
        let pack = InstalledPack.named(editor.activePluginName)
        let starting = state == .starting
        WorkspaceStateView(
            title: starting ? state.title : (pack?.headline ?? state.title),
            message: state.message(workflowName: pack?.displayName),
            systemImage: "wand.and.stars",
            banner: starting ? nil : pack?.headerImage()
        ) {
            VStack(spacing: AppTheme.Spacing.sm) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    if starting { PhaseWorkingIndicator() }
                    Button("Start production") { editor.startProduction() }
                        .buttonStyle(.capsule(.prominent, size: .regular))
                        .disabled(!state.isEnabled)
                        .background {
                            PipelineAcceptanceProbe(id: PipelinePanelView.startProductionProbeID, enabled: state.isEnabled)
                        }
                }
                if let reason = state.reason {
                    Text(reason)
                        .interfaceFont(size: AppTheme.Typography.metadata)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                }
            }
            .padding(.top, AppTheme.Spacing.xs)
        }
    }
}

/// Animated progress glyph for running work; Reduce Motion shows the static running symbol instead.
struct PhaseWorkingIndicator: View {
    var controlSize: ControlSize = .small
    var symbolSize: CGFloat = AppTheme.Typography.ui
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                Image(systemName: PipelinePhasePresentation.running.symbol)
                    .interfaceFont(size: symbolSize)
            } else {
                ProgressView().controlSize(controlSize)
            }
        }
        .accessibilityHidden(true)
    }
}
