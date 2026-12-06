import SwiftUI

// Read-only Shotlist cockpit panel: the latest shotlist as a summary list — one card per shot with its
// id, a short description, and type/framing/duration chips. Loaded via CockpitDataService.shotlist.
// Explicit loading / empty / error / engine-not-ready states. No mutations.

struct ShotlistPanelView: View {
    @Environment(\.projectPalette) private var palette
    @Environment(EditorViewModel.self) private var editor

    private enum LoadState: Equatable {
        case idle
        case loading
        case loaded(ShotlistData?)
        case failed(CockpitError)
    }

    @State private var state: LoadState = .idle
    @State private var loadToken = 0
    /// nil = All; else filter shot cards to one source mode.
    @State private var modeFilter: SourceModeTag?

    var body: some View {
        VStack(spacing: AppTheme.Spacing.none) {
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: editor.projectURL) { await load() }
        .onChange(of: editor.engineStateRevision) { _, _ in Task { await load() } }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .idle, .loading:
            centeredProgress()
        case .failed(let error):
            CockpitStateView.error(error, title: "Couldn't load the Shot List",
                                   subject: "the Shot List",
                                   activePack: InstalledPack.named(editor.activePluginName),
                                   startProduction: { editor.startProduction() },
                                   isStarting: editor.productionStarting, hasProduction: editor.hasProductionPipeline) { Task { await load() } }
        case .loaded(nil):
            if let work = editor.phaseWork(for: "shotlist") {
                PhaseWorkingView(work: work)
            } else {
                CockpitStateView.empty(icon: "film.stack", title: "No Shot List yet",
                                       message: "This project doesn't have a Shot List.")
            }
        case .loaded(.some(let data)):
            loadedBody(data)
        }
    }

    @ViewBuilder
    private func loadedBody(_ data: ShotlistData) -> some View {
        if data.shots.isEmpty {
            CockpitStateView.empty(icon: "film.stack", title: "No shots",
                                   message: "This Shot List has no shots yet.")
        } else {
            let hybrid = isHybrid(data)
            let shots = filtered(data.shots)
            VStack(spacing: AppTheme.Spacing.none) {
                if hybrid {
                    SegmentedTabBar(titles: filterTitles, selected: currentFilterTitle) { title in
                        modeFilter = filterTag(for: title)
                    }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
                        Text("\(shots.count) \(shots.count == 1 ? "shot" : "shots")")
                            .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                            .tracking(AppTheme.Tracking.wide)
                            .foregroundStyle(AppTheme.Text.mutedColor)
                        ForEach(shots) { shot in
                            shotCard(shot, showBadge: hybrid)
                        }
                    }
                    .padding(.horizontal, AppTheme.Spacing.lg)
                    .padding(.vertical, AppTheme.Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: - Source-mode filter

    /// The shotlist is hybrid when at least one shot is live/enhanced — only then is the filter shown.
    private func isHybrid(_ data: ShotlistData) -> Bool {
        data.shots.contains { $0.sourceModeTag != .generated }
    }

    private func filtered(_ shots: [ShotSummary]) -> [ShotSummary] {
        guard let modeFilter else { return shots }
        return shots.filter { $0.sourceModeTag == modeFilter }
    }

    private let filterTitles = ["All"] + SourceModeTag.allCases.map(\.label)

    private var currentFilterTitle: String { modeFilter?.label ?? "All" }

    private func filterTag(for title: String) -> SourceModeTag? {
        SourceModeTag.allCases.first { $0.label == title }
    }

    private func shotCard(_ shot: ShotSummary, showBadge: Bool) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                Text(shot.id)
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold, design: .monospaced)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                if let section = shot.section?.trimmingCharacters(in: .whitespaces), !section.isEmpty {
                    Text(section)
                        .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.medium)
                        .foregroundStyle(AppTheme.Text.mutedColor)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if showBadge { sourceModeBadge(shot.sourceModeTag) }
            }

            let summary = shot.summaryText
            if !summary.isEmpty {
                Text(summary)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !shot.chips.isEmpty {
                HStack(spacing: AppTheme.Spacing.xs) {
                    ForEach(shot.chips, id: \.self) { chip in
                        Text(chip)
                            .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.medium)
                            .foregroundStyle(AppTheme.Text.tertiaryColor)
                            .padding(.horizontal, AppTheme.Spacing.sm)
                            .padding(.vertical, AppTheme.Spacing.xxs)
                            .background(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                                    .fill(AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.subtle))
                            )
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.mdLg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .fill(AppTheme.Background.raisedColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .strokeBorder(
                    editor.inspectedObject == .shot(shot.id)
                        ? palette.accent.opacity(AppTheme.Opacity.medium)
                        : AppTheme.Border.subtleColor,
                    lineWidth: editor.inspectedObject == .shot(shot.id)
                        ? AppTheme.BorderWidth.medium : AppTheme.BorderWidth.hairline
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
        .onTapGesture {
            editor.inspectedObject = .shot(shot.id)
            editor.revealInspector()
        }
    }

    /// Compact per-row source-mode tag: SF Symbol + short label, AppTheme-styled.
    private func sourceModeBadge(_ tag: SourceModeTag) -> some View {
        HStack(spacing: AppTheme.Spacing.xxs) {
            Image(systemName: tag.symbol)
                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.medium)
            Text(tag.label)
                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.medium)
        }
        .foregroundStyle(AppTheme.Text.tertiaryColor)
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.vertical, AppTheme.Spacing.xxs)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                .fill(AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.subtle))
        )
    }

    private func centeredProgress() -> some View {
        VStack { Spacer(); ProgressView().controlSize(.small); Spacer() }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load() async {
        guard let dir = editor.workingRoot else {
            state = .failed(.noProject)
            return
        }
        loadToken += 1
        let token = loadToken
        state = .loading
        let result = await CockpitDataService.shotlist(projectDir: dir)
        guard token == loadToken else { return }
        switch result {
        case .success(let data): state = .loaded(data)
        case .failure(let error): state = .failed(error)
        }
    }
}
