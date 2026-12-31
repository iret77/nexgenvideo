import SwiftUI
import NexGenEngine

/// The document window's SwiftUI content: the stage chrome (title bar + editor), the export and
/// settings-mismatch sheets, and the orthogonal Theater overlay. Reads `theaterActive` reactively —
/// entering theater drops the title bar so the maximized player fills the window.
struct EditorWindowContentView: View {
    @Environment(EditorViewModel.self) private var editor

    var body: some View {
        let _ = NativeLayoutTrace.note("body", id: "window")
        @Bindable var editor = editor
        VStack(spacing: AppTheme.Spacing.none) {
            if !editor.theaterActive {
                TitleBarView()
                    .disabled(editor.isProjectEditingPaused)
            }
            if let broken = editor.packWiringBroken {
                PackWiringBanner(result: broken)
            }
            if let problem = editor.unresolvedEffectResourceProblems.first {
                HStack(spacing: AppTheme.Spacing.md) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(AppTheme.Status.warningColor)
                    Text("LUT unavailable: \(problem.name). Relink or remove it before saving or exporting.")
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .fixedSize(horizontal: false, vertical: true)
                        .reviewAcceptanceProbe("editor.lut.offline", text: problem.name)
                    Spacer(minLength: AppTheme.Spacing.sm)
                    Button("Review LUT") { editor.inspectEffectResourceProblem(problem) }
                        .buttonStyle(.capsule(.secondary))
                        .reviewAcceptanceProbe("editor.lut.review")
                        .disabled(editor.isProjectEditingPaused)
                }
                .padding(AppTheme.Spacing.md)
                .background(AppTheme.Background.raisedColor)
            }
            if editor.workspaceFocus == .production, let toast = editor.mediaPanelToast {
                ProductionFeedbackBanner(toast: toast)
            }
            if !editor.theaterActive, let report = editor.currentGenerationFailure {
                GenerationFailureBanner(report: report)
                    .task(id: editor.engineStateRevision) { await editor.recheckGenerationFailure() }
            }
            if let notice = editor.sequenceFindingNotice {
                HStack(spacing: AppTheme.Spacing.md) {
                    Text(notice)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: AppTheme.Spacing.sm)
                    Button("Dismiss") { editor.sequenceFindingNotice = nil }
                        .buttonStyle(.capsule(.secondary))
                }
                .padding(AppTheme.Spacing.md)
                .background(AppTheme.Background.raisedColor)
                .reviewAcceptanceProbe("sequence.finding.notice", text: notice)
            }
            if let message = PipelineLedgerWriter.restoreMessage(editor: editor) {
                HStack(spacing: AppTheme.Spacing.md) {
                    ProgressView().controlSize(.small)
                    Text(message)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: AppTheme.Spacing.sm)
                    Button("Show Agent") { editor.agentPanelVisible = true }
                        .buttonStyle(.capsule(.secondary))
                        .reviewAcceptanceProbe("ledger.restore.show-agent")
                }
                .padding(AppTheme.Spacing.md)
                .background(AppTheme.Background.raisedColor)
                .reviewAcceptanceProbe("ledger.restore.pending", text: message)
            }
            GeometryReader { geometry in
                Group {
                    if editor.isProjectEditingPaused {
                        SavedProjectReloadView()
                    } else {
                        EditorView()
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .background {
                if WorkspaceUIAcceptance.isRequested {
                    AppRelaunchClickProbe(identifier: "editor.geometry")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                }
            }
            if !editor.theaterActive { WorkbenchStatusBar().disabled(editor.isProjectEditingPaused) }
        }
        .sheet(isPresented: $editor.showNewProjectFormat) {
            NewProjectFormatSheet()
        }
        .sheet(isPresented: $editor.showExportDialog) {
            ExportView().environment(editor)
        }
        .sheet(item: $editor.pendingSettingsMismatch) { mismatch in
            ProjectSettingsMismatchView(mismatch: mismatch).environment(editor)
        }
        .alert(editor.needsSavedProjectReload ? "Reload saved project?" : "Recover unsaved work?", isPresented: $editor.recoveredUnsavedWork) {
            if editor.needsSavedProjectReload {
                Button("Retry reload") { editor.discardRecoveredWork() }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("Keep") { editor.keepRecoveredWork() }
                Button("Discard", role: .destructive) { editor.discardRecoveredWork() }
            }
        } message: {
            Text(editor.needsSavedProjectReload
                ? "The saved project could not be loaded into the editor. Saving is paused to protect it. Retry reload, or close and reopen the project."
                : "NexGenVideo found unsaved changes from a session that didn't close normally. Keep them, or discard and open the last saved version.")
        }
        .overlay { if !editor.isProjectEditingPaused { TheaterOverlayView() } }
        .overlay { if !editor.isProjectEditingPaused { TourOverlay() } }
        // The whole editor window takes on the ACTIVE PACK's accent (reactive, overriding the static
        // host-controller tint) — so a musicvideo project actually feels like Music Video mode, not a
        // generic window. Falls back to the app accent for generic projects.
        .interfaceStyle(palette: editor.projectPalette)
    }
}

private struct SavedProjectReloadView: View {
    @Environment(EditorViewModel.self) private var editor

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            let title = editor.recoveryDiscardInProgress ? "Reloading saved project…" : "Saved project could not be loaded"
            let message = editor.recoveryDiscardInProgress
                ? "Editing and saving will resume when the saved project finishes loading."
                : "Editing and saving are paused to protect your saved project. Retry reload, or close and reopen this project."
            Text(title)
                .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                .reviewAcceptanceProbe("reload.title", text: title)
            Text(message)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
                .reviewAcceptanceProbe("reload.message", text: message)
            if editor.recoveryDiscardInProgress { ProgressView() }
            Button("Retry reload") { editor.discardRecoveredWork() }
                .buttonStyle(.capsule(.prominent, size: .regular))
                .disabled(editor.recoveryDiscardInProgress)
                .reviewAcceptanceProbe("reload.retry", state: !editor.recoveryDiscardInProgress)
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .padding(AppTheme.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background(AppTheme.Background.baseColor)
    }
}

/// Loud, non-dismissable strip shown when the project's pack failed to wire into the session — its
/// gates/analysis are silently off, so the app must SAY so instead of masquerading as a generic project.
private struct PackWiringBanner: View {
    let result: PackWiring.Result

    private var packName: String {
        switch result {
        case .unresolved(let expected, _): return expected
        case .runtimeAbsent(let pack): return pack
        default: return "format"
        }
    }

    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text("The “\(packName)” workflow isn’t active in this session — its analysis and gates are off. This is a bug; please report it.")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(AppTheme.Text.primaryColor)
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.Status.errorColor.opacity(AppTheme.Opacity.prominent))
    }
}

/// Floating theater chrome, drawn only while theater is active. The player (a maximized preview) sits
/// beneath; this layer stays transparent except for the exit control and the transport cluster, so
/// clicks fall through to the player. Esc also exits (EditorWindowController).
struct TheaterOverlayView: View {
    @Environment(EditorViewModel.self) private var editor

    var body: some View {
        if editor.theaterActive {
            ZStack {
                AppTheme.Background.clearColor.allowsHitTesting(false)
                exitButton
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(AppTheme.Spacing.lg)
                transportCluster
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, AppTheme.Spacing.xl)
            }
        }
    }

    private var exitButton: some View {
        Button { editor.theaterActive = false } label: {
            Image(systemName: "xmark")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .frame(width: AppTheme.IconSize.lg, height: AppTheme.IconSize.lg)
                .background(Circle().fill(AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.strong)))
        }
        .buttonStyle(.plain)
        .help("Exit theater (Esc)")
        .accessibilityLabel("Exit Theater")
    }

    private var transportCluster: some View {
        let fps = editor.timeline.fps
        let duration = max(0, editor.timeline.totalFrames)
        return VStack(spacing: AppTheme.Spacing.sm) {
            scrubBar(duration: duration)
                .frame(width: AppTheme.ComponentSize.theaterTransportWidth, height: AppTheme.Spacing.mdLg)
            HStack(spacing: AppTheme.Spacing.lg) {
                timecode(editor.playheadState.timelineFrame, fps: fps, color: AppTheme.Accent.timecodeColor)
                controlButton("backward.end.fill", label: "Go to Start") { editor.seekToFrame(0) }
                controlButton("backward.frame.fill", label: "Previous Frame") { editor.stepBackward() }
                controlButton(editor.isPlaying ? "pause.fill" : "play.fill", label: editor.isPlaying ? "Pause" : "Play") { editor.togglePlayback() }
                controlButton("forward.frame.fill", label: "Next Frame") { editor.stepForward() }
                controlButton("forward.end.fill", label: "Go to End") { editor.seekToFrame(duration) }
                timecode(duration, fps: fps, color: AppTheme.Text.secondaryColor)
            }
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.vertical, AppTheme.Spacing.md)
        .background(Capsule().fill(AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.strong)))
    }

    private func timecode(_ frame: Int, fps: Int, color: Color) -> some View {
        Text(formatTimecode(frame: frame, fps: fps))
            .interfaceFont(size: AppTheme.Typography.ui, design: .monospaced)
            .foregroundStyle(color)
            .monospacedDigit()
    }

    private func controlButton(_ systemName: String, label: LocalizedStringResource, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .frame(width: AppTheme.IconSize.md, height: AppTheme.IconSize.md)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    private func scrubBar(duration: Int) -> some View {
        GeometryReader { geo in
            let progress = duration > 0 ? min(1, CGFloat(editor.playheadState.timelineFrame) / CGFloat(duration)) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.moderate))
                    .frame(height: AppTheme.Slider.trackHeight)
                Capsule().fill(AppTheme.Accent.primary)
                    .frame(width: max(0, geo.size.width * progress), height: AppTheme.Slider.trackHeight)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { seek($0.location.x, width: geo.size.width, duration: duration, mode: .interactiveScrub) }
                    .onEnded { seek($0.location.x, width: geo.size.width, duration: duration, mode: .exact) }
            )
        }
    }

    private func seek(_ x: CGFloat, width: CGFloat, duration: Int, mode: PreviewSeekMode) {
        guard width > 0 else { return }
        let fraction = max(0, min(1, x / width))
        editor.seekToFrame(Int(fraction * CGFloat(duration)), mode: mode)
    }
}
