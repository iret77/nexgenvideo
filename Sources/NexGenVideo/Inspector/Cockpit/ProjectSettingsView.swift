import AppKit
import AVFoundation
import NexGenEngine
import SwiftUI

/// Project Init: the project's track and title, its timeline format and its production format. Each
/// setting opens its picker in place; explanations stay behind help text.
struct ProjectSettingsView: View {
    @Environment(EditorViewModel.self) private var editor
    @Environment(\.interfaceScale) private var scale
    @State private var showsPluginPicker = false
    @State private var track: ProjectTrack?

    /// The project's one song, when it has exactly one.
    struct ProjectTrack: Equatable, Sendable {
        let samples: [Float]?
        let duration: Double?
    }

    /// The track display reloads when the project or the song assigned to it changes.
    struct TrackIdentity: Equatable {
        let workingRoot: URL?
        let songAssetID: String?
        let songURL: URL?
    }

    @MainActor static func trackIdentity(of editor: EditorViewModel) -> TrackIdentity {
        let anchor = editor.mediaManifest.songAnchorAssetId
        return TrackIdentity(workingRoot: editor.workingRoot, songAssetID: anchor,
            songURL: anchor.flatMap { id in editor.mediaAssets.first { $0.id == id }?.url })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                headerCard
                SettingTilesLayout(spacing: AppTheme.Spacing.md) {
                    settingTile("Resolution", label: String(localized: "Resolution"), systemImage: "display",
                                value: "\(editor.timeline.width) × \(editor.timeline.height)") { qualityMenuItems }
                    settingTile("Frame Rate", label: String(localized: "Frame rate"), systemImage: "speedometer",
                                value: "\(editor.timeline.fps) fps") { fpsMenuItems }
                    settingTile("Aspect Ratio", label: String(localized: "Aspect ratio"), systemImage: "aspectratio",
                                value: formatAspectRatio(width: editor.timeline.width, height: editor.timeline.height)) {
                        aspectMenuItems
                    }
                }
                formatSection
                ProjectModelPreferencesSection()
            }
            .padding(.horizontal, AppTheme.Spacing.xl)
            .padding(.vertical, AppTheme.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: Self.trackIdentity(of: editor)) { await loadTrack() }
        .sheet(isPresented: $showsPluginPicker) {
            PluginPickerView(editor: editor)
        }
    }

    // MARK: - Header

    private var projectName: String {
        editor.projectURL?.deletingPathExtension().lastPathComponent ?? String(localized: "Project")
    }

    private var durationText: String {
        formatDuration(track?.duration ?? Double(editor.timeline.totalFrames) / Double(max(1, editor.timeline.fps)))
    }

    private var headerCard: some View {
        SongHeaderCard(title: projectName, samples: track?.samples) {
            WrapLayout(spacing: AppTheme.Spacing.sm) {
                ValueChip(durationText, systemImage: "clock", label: String(localized: "Duration"))
                if let url = editor.projectURL {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                        HStack(spacing: AppTheme.Spacing.xs) {
                            Image(systemName: "folder").accessibilityHidden(true)
                            Text("Show in Finder")
                        }
                    }
                    .buttonStyle(.capsule(.secondary))
                    .help(url.path)
                }
            }
        }
    }

    private func loadTrack() async {
        track = nil
        guard let dir = editor.workingRoot else { return }
        let loaded = await Task.detached(priority: .utility) { () -> ProjectTrack? in
            guard let root = DataRootResolver.dataRoot(of: dir) else { return nil }
            let songs = AudioProjectLayout.songFiles(dataRoot: root)
            guard songs.count == 1, let song = songs.first else { return nil }
            let duration = try? await AVURLAsset(url: song).load(.duration)
            let seconds = (duration?.seconds).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            let samples = await MediaVisualCache.loadOrGenerateWaveform(url: song)
            return ProjectTrack(samples: samples, duration: seconds)
        }.value
        guard !Task.isCancelled, editor.workingRoot == dir else { return }
        track = loaded
    }

    // MARK: - Settings

    // The probe keeps the historical setting name; the tile shows the sentence-case label.
    private func settingTile<MenuContent: View>(
        _ probe: String, label: String, systemImage: String, value: String,
        @ViewBuilder menu: @escaping () -> MenuContent
    ) -> some View {
        Menu {
            menu()
        } label: {
            HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
                Image(systemName: systemImage)
                    .interfaceFont(size: AppTheme.Typography.section)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    Text(value)
                        .interfaceFont(size: AppTheme.FontSize.xlSm, weight: AppTheme.FontWeight.semibold)
                        .foregroundStyle(AppTheme.Text.primaryColor)
                        .lineLimit(1)
                    Text(label)
                        .interfaceFont(size: AppTheme.Typography.metadata)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                        .lineLimit(1)
                }
                Spacer(minLength: AppTheme.Spacing.xs)
                Image(systemName: "chevron.down")
                    .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.mutedColor)
                    .accessibilityHidden(true)
            }
            .padding(AppTheme.Spacing.mdLg)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: AppTheme.Radius.md).fill(AppTheme.Background.raisedColor))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
            )
            .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
            .hoverHighlight(cornerRadius: AppTheme.Radius.md)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .reviewAcceptanceProbe("project.settings." + probe, text: value)
    }

    // MARK: - Format

    private enum FormatAction { case none, openPipeline, starting, startProduction }

    private var formatAction: FormatAction {
        let initialized = editor.projectState != nil
        let inProduction = editor.workspaceFocus == .production
        if initialized { return inProduction ? .none : .openPipeline }
        if editor.productionStarting { return .starting }
        // The pipeline exists but this view's state hasn't loaded: never offer Start again.
        if editor.hasProductionPipeline { return inProduction ? .none : .openPipeline }
        return .startProduction
    }

    /// Exactly one format plugin is active per project; none means the generic workflow.
    @ViewBuilder
    private var formatSection: some View {
        if let active = InstalledPack.named(editor.activePluginName) {
            activeFormatRow(active)
        } else if let missing = editor.activePluginName {
            missingPluginRow(name: missing)
        } else {
            noPluginRow
        }
    }

    private func activeFormatRow(_ plugin: InstalledPack) -> some View {
        let phases = editor.projectState?.phases.count
        let action = formatAction
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(spacing: AppTheme.Spacing.mdLg) {
                Image(systemName: "film")
                    .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(plugin.palette.accent)
                    .frame(width: AppTheme.ComponentSize.formatIconTile.width * scale,
                           height: AppTheme.ComponentSize.formatIconTile.height * scale)
                    .background(RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .fill(plugin.palette.accent.opacity(AppTheme.Opacity.muted)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    Text(plugin.displayName)
                        .interfaceFont(size: AppTheme.Typography.reading, weight: AppTheme.FontWeight.semibold)
                        .foregroundStyle(AppTheme.Text.primaryColor)
                    Text(phases.map { String(localized: "Format · \($0) phases") } ?? String(localized: "Format"))
                        .interfaceFont(size: AppTheme.Typography.metadata)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: AppTheme.Spacing.sm)
                HStack(spacing: AppTheme.Spacing.xs) {
                    Image(systemName: "checkmark").accessibilityHidden(true)
                    Text("Active")
                }
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Status.successColor)
                .fixedSize()
            }
            if action != .none || editor.canChangeFormat {
                WrapLayout(spacing: AppTheme.Spacing.sm) {
                    switch action {
                    case .none:
                        EmptyView()
                    case .openPipeline:
                        // Working the pipeline is Production's job — land there, not in a sidebar tab.
                        Button("Open Pipeline", systemImage: "arrow.right") {
                            editor.cockpitTab = .pipeline
                            editor.cockpitPackSurfaceID = nil
                            editor.setWorkspaceFocus(.production)
                        }
                        .buttonStyle(.capsule(.prominent, size: .regular))
                    case .starting:
                        HStack(spacing: AppTheme.Spacing.xs) {
                            ProgressView().controlSize(.small)
                            Text("Starting…")
                                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                                .foregroundStyle(AppTheme.Text.tertiaryColor)
                        }
                    case .startProduction:
                        Button("Start production") { editor.startProduction() }
                            .buttonStyle(.capsule(.prominent, size: .regular))
                            .help("Start production and the agent guides each phase.")
                            .reviewAcceptanceProbe("project.settings.startProduction")
                    }
                    // Format is locked once production starts — its artifacts are format-specific.
                    if editor.canChangeFormat {
                        Button("Switch…") { showsPluginPicker = true }
                            .buttonStyle(.capsule(.secondary, size: .regular))
                        Button("Remove") { withAnimation { editor.setActivePlugin(nil) } }
                            .buttonStyle(.capsule(.secondary, size: .regular))
                            .help("Back to the generic workflow. Pipeline data stays in the project.")
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.mdLg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: AppTheme.Radius.md).fill(AppTheme.Background.raisedColor))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
        )
    }

    /// The project names a format plugin that isn't installed (or failed the load gate) — don't
    /// pretend it's active; point at the library to install it.
    private func missingPluginRow(name: String) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            Label("The \"\(name)\" plugin isn't installed", systemImage: "exclamationmark.triangle")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Status.warningColor)
                .fixedSize(horizontal: false, vertical: true)
            Text("This project was built with it. Open the plugin library to add it, or remove it to continue generically.")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .fixedSize(horizontal: false, vertical: true)
            WrapLayout(spacing: AppTheme.Spacing.sm) {
                Button("Open Plugins…") { showsPluginPicker = true }
                    .buttonStyle(.capsule(.prominent, size: .regular))
                // Once production has started the format is locked — the recovery path is to install
                // the missing plugin, not to strand the pipeline by dropping to generic.
                if editor.canChangeFormat {
                    Button("Remove") { withAnimation { editor.setActivePlugin(nil) } }
                        .buttonStyle(.capsule(.secondary, size: .regular))
                        .help("Back to the generic workflow. Pipeline data stays in the project.")
                }
            }
        }
    }

    private var noPluginRow: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            Text(editor.canChangeFormat
                 ? "Generic production workflow. Choose a format plugin to specialize this project."
                 : "Generic production workflow. Format is locked now that production has started.")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .fixedSize(horizontal: false, vertical: true)
            if editor.canChangeFormat {
                Button("Choose Plugin…") { showsPluginPicker = true }
                    .buttonStyle(.capsule(.secondary, size: .regular))
            }
        }
    }

    // MARK: - Menu items

    @ViewBuilder private var aspectMenuItems: some View {
        ForEach(AspectPreset.allCases, id: \.self) { preset in
            Button {
                let (w, h) = preset.resolution(currentWidth: editor.timeline.width, currentHeight: editor.timeline.height)
                editor.applyTimelineSettings(fps: editor.timeline.fps, width: w, height: h)
            } label: {
                HStack {
                    Text(preset.label)
                    Spacer()
                    if preset.matches(width: editor.timeline.width, height: editor.timeline.height) {
                        Image(systemName: "checkmark")
                    }
                }
            }
        }
    }

    @ViewBuilder private var fpsMenuItems: some View {
        ForEach([24, 25, 30, 50, 60], id: \.self) { fps in
            Button {
                editor.applyTimelineSettings(fps: fps, width: editor.timeline.width, height: editor.timeline.height)
            } label: {
                HStack {
                    Text("\(fps) fps")
                    Spacer()
                    if editor.timeline.fps == fps { Image(systemName: "checkmark") }
                }
            }
        }
    }

    private var offeredQualities: [QualityPreset] {
        let production = editor.declaredProductionContract != nil || editor.declaredPluginBinding != nil
        return QualityPreset.offered(
            production: production,
            briefApproved: editor.projectState?.phases.first { $0.phase == "brief" }?.approved == true,
            modelResolutions: BriefResolutionBinding.preferredModel(editor: editor, models: VideoModelConfig.allModels)?.resolutions,
            width: editor.timeline.width, height: editor.timeline.height)
    }

    @ViewBuilder private var qualityMenuItems: some View {
        ForEach(offeredQualities, id: \.self) { preset in
            Button {
                let (w, h) = preset.resolution(currentWidth: editor.timeline.width, currentHeight: editor.timeline.height)
                editor.applyTimelineSettings(fps: editor.timeline.fps, width: w, height: h)
            } label: {
                HStack {
                    Text(preset.label)
                    Spacer()
                    if preset.matches(width: editor.timeline.width, height: editor.timeline.height) {
                        Image(systemName: "checkmark")
                    }
                }
            }
        }
    }

    // MARK: - Formatting

    private func formatAspectRatio(width: Int, height: Int) -> String {
        let d = greatestCommonDivisor(width, height)
        guard d > 0 else { return "\(width):\(height)" }
        return "\(width / d):\(height / d)"
    }

    private func greatestCommonDivisor(_ a: Int, _ b: Int) -> Int {
        var x = abs(a), y = abs(b)
        while y != 0 { (x, y) = (y, x % y) }
        return x
    }

    private func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }
}

/// The song header (docs/UI_UX_CONCEPT.md §10.7): the waveform as the song's thumbnail, its title and the chips.
/// Project Init shows the waveform beside the title; Brief lays it across the card with its time ruler.
struct SongHeaderCard<Chips: View, Footer: View>: View {
    enum Layout { case besideTitle, fullWidth(duration: Double?) }

    let title: String
    var subtitle: String? = nil
    let samples: [Float]?
    var layout: Layout = .besideTitle
    @ViewBuilder let chips: () -> Chips
    @ViewBuilder let footer: () -> Footer
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        Group {
            switch layout {
            case .besideTitle:
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: AppTheme.Spacing.lg) { thumbnail; info }
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.md) { thumbnail; info }
                }
            case .fullWidth(let duration):
                VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
                    if let samples, !samples.isEmpty { lane(samples, duration: duration) }
                    info
                }
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: AppTheme.Radius.mdLg).fill(AppTheme.Background.raisedColor))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.mdLg)
                .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
        )
    }

    @ViewBuilder private var thumbnail: some View {
        if let samples, !samples.isEmpty {
            SongWaveform(samples: samples)
                .frame(width: AppTheme.ComponentSize.projectWaveform.width * scale,
                       height: AppTheme.ComponentSize.projectWaveform.height * scale)
                .background(AppTheme.Background.surfaceColor)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                .accessibilityLabel("Song waveform")
        }
    }

    private func lane(_ samples: [Float], duration: Double?) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            if let duration, duration.isFinite, duration > 0 {
                GeometryReader { proxy in
                    AnalysisTimeRuler(scale: AnalysisTimelineScale(duration: duration, viewportWidth: proxy.size.width, zoom: 1),
                                      height: AppTheme.Layout.rulerHeight * scale, position: 0) { _ in }
                }
                .frame(height: AppTheme.Layout.rulerHeight * scale)
                .accessibilityHidden(true)
            }
            SongWaveform(samples: samples)
                .frame(maxWidth: .infinity)
                .frame(height: AppTheme.ComponentSize.projectWaveform.height * scale)
                .background(AppTheme.Background.surfaceColor)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                .accessibilityLabel("Song waveform")
        }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            titleRow
            chips()
            footer()
        }
    }

    @ViewBuilder private var titleRow: some View {
        switch layout {
        case .besideTitle:
            Text(title)
                .interfaceFont(size: AppTheme.FontSize.title1, weight: AppTheme.FontWeight.bold)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        case .fullWidth:
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                Text(title)
                    .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                        .lineLimit(1)
                }
            }
        }
    }
}

extension SongHeaderCard where Footer == EmptyView {
    init(title: String, subtitle: String? = nil, samples: [Float]?, layout: Layout = .besideTitle,
         @ViewBuilder chips: @escaping () -> Chips) {
        self.init(title: title, subtitle: subtitle, samples: samples, layout: layout, chips: chips, footer: { EmptyView() })
    }
}

/// The song's amplitude envelope in a neutral colour; the accent stays for selection, progress and the primary action.
private struct SongWaveform: View {
    let samples: [Float]

    var body: some View {
        Canvas { context, size in
            guard !samples.isEmpty else { return }
            var path = Path()
            let columns = max(1, Int((size.width / AppTheme.ComponentSize.projectWaveformBarPitch).rounded(.down)))
            for column in 0..<columns {
                let first = column * samples.count / columns
                let end = min(samples.count, max(first + 1, (column + 1) * samples.count / columns))
                guard first < end else { continue }
                let amplitude = max(AppTheme.BorderWidth.hairline,
                                    CGFloat(1 - (samples[first..<end].min() ?? 1)) * size.height / 2)
                let x = (CGFloat(column) + 0.5) * size.width / CGFloat(columns)
                path.move(to: CGPoint(x: x, y: size.height / 2 - amplitude))
                path.addLine(to: CGPoint(x: x, y: size.height / 2 + amplitude))
            }
            context.stroke(path, with: .color(AppTheme.Text.secondaryColor), lineWidth: AppTheme.BorderWidth.medium)
        }
    }
}

/// Equal columns while every tile fits its column; otherwise one tile per row at full width.
struct SettingTilesLayout: SwiftUI.Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) {
        let result = arrangement(width: bounds.width, subviews: subviews)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                  proposal: ProposedViewSize(frame.size))
        }
    }

    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: LayoutSubviews, cache: inout ()) -> CGFloat? {
        nil
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: LayoutSubviews, cache: inout ()) -> CGFloat? {
        nil
    }

    private func arrangement(width: CGFloat?, subviews: LayoutSubviews) -> (frames: [CGRect], size: CGSize) {
        guard !subviews.isEmpty else { return ([], .zero) }
        let count = CGFloat(subviews.count)
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? AppTheme.Spacing.none
        let gaps = spacing * (count - 1)
        let available = width.flatMap { $0.isFinite ? min($0, AppTheme.Layout.safeDimensionCeiling) : nil }
            ?? widest * count + gaps
        let column = max(AppTheme.Spacing.none, (available - gaps) / count)
        if widest <= column {
            let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height }.max()
                ?? AppTheme.Spacing.none
            let frames = subviews.indices.map { index in
                CGRect(x: CGFloat(index) * (column + spacing), y: AppTheme.Spacing.none, width: column, height: height)
            }
            return (frames, CGSize(width: available, height: height))
        }
        var frames: [CGRect] = []
        var y = AppTheme.Spacing.none
        for subview in subviews {
            let height = subview.sizeThatFits(ProposedViewSize(width: available, height: nil)).height
            frames.append(CGRect(x: AppTheme.Spacing.none, y: y, width: available, height: height))
            y += height + spacing
        }
        return (frames, CGSize(width: available, height: max(AppTheme.Spacing.none, y - spacing)))
    }
}
