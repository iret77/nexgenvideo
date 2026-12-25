import NexGenEngine
import SwiftUI

// Read-only Sanity cockpit panel: a count-by-level badge and one row per rule with its shots; the full
// check texts sit behind Details. CockpitDataService.sanity maps "no shotlist" to a gentle placeholder.

struct SanityPanelView: View {
    @Environment(\.projectPalette) private var palette
    @Environment(EditorViewModel.self) private var editor

    private enum LoadState: Equatable {
        case idle
        case loading
        case loaded(SanityData?)
        case failed(CockpitError)
    }

    @State private var state: LoadState = .idle
    @State private var loadToken = 0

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
            CockpitStateView.error(error, title: "Couldn't run sanity",
                                   subject: "the sanity report",
                                   activePack: InstalledPack.named(editor.activePluginName),
                                   startProduction: { editor.startProduction() },
                                   isStarting: editor.productionStarting, hasProduction: editor.hasProductionPipeline) { Task { await load() } }
        case .loaded(nil):
            CockpitStateView.empty(icon: "checklist.unchecked", title: "Nothing to check",
                                   message: "Sanity runs once this project has a shotlist.")
        case .loaded(.some(let data)):
            loadedBody(data)
        }
    }

    @ViewBuilder
    private func loadedBody(_ data: SanityData) -> some View {
        let rules = data.rules
        if rules.isEmpty {
            CockpitStateView.empty(icon: "checkmark.seal", title: "All clear",
                                   message: "No consistency issues found.")
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
                    summaryBadge(data)
                    ForEach(rules) { ruleRow($0) }
                }
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.vertical, AppTheme.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func summaryBadge(_ data: SanityData) -> some View {
        let level = data.worstLevel ?? .info
        let accent = level == .info ? AppTheme.Status.successColor : color(for: level)
        return HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: icon(for: level))
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(accent)
            Text(data.summary)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.primaryColor)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, AppTheme.Spacing.mdLg)
        .padding(.vertical, AppTheme.Spacing.smMd)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .fill(accent.opacity(AppTheme.Opacity.faint))
        )
    }

    private func ruleRow(_ rule: SanityRule) -> some View {
        let isInspected = rule.shotID.map { editor.inspectedObject == .shot($0) } ?? false
        return HStack(alignment: .top, spacing: AppTheme.Spacing.smMd) {
            Image(systemName: icon(for: rule.code.level))
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(color(for: rule.code.level))
                .frame(width: AppTheme.IconSize.xs)
                .padding(.top, AppTheme.Spacing.xxs)
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
                    Text(rule.line)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.primaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if rule.shotID != nil {
                        Image(systemName: "chevron.right")
                            .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                            .foregroundStyle(AppTheme.Text.mutedColor)
                    }
                }
                .contentShape(Rectangle())
                .reviewAcceptanceProbe("sanity.finding." + rule.code.rawValue + "." + (rule.shotID ?? "project"),
                                       text: rule.code.level.rawValue + ": " + rule.line)
                .onTapGesture {
                    // A finding points at a shot — clicking it inspects that shot (docs/UI_UX_CONCEPT.md §4).
                    if let shot = rule.shotID {
                        editor.inspectedObject = .shot(shot)
                        editor.revealInspector()
                    }
                }
                DisclosureSection("Details") {
                    ForEach(Array(rule.messages.enumerated()), id: \.offset) { _, message in
                        Text(message)
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .interfaceFont(size: AppTheme.Typography.metadata)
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
                    isInspected ? palette.accent.opacity(AppTheme.Opacity.medium) : AppTheme.Border.subtleColor,
                    lineWidth: isInspected ? AppTheme.BorderWidth.medium : AppTheme.BorderWidth.hairline
                )
        )
    }

    private func icon(for level: Level) -> String {
        switch level {
        case .error: return "exclamationmark.octagon.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private func color(for level: Level) -> Color {
        switch level {
        case .error: return AppTheme.Status.errorColor
        case .warn: return AppTheme.Accent.timecodeColor
        case .info: return AppTheme.Text.mutedColor
        }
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
        let result = await CockpitDataService.sanity(projectDir: dir)
        guard token == loadToken else { return }
        switch result {
        case .success(let data): state = .loaded(data)
        case .failure(let error): state = .failed(error)
        }
    }
}
