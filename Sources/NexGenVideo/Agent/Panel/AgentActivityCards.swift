import AppKit
import SwiftUI

struct ActivityCardChrome: ViewModifier {
    let fill: Color
    let border: Color

    func body(content: Content) -> some View {
        content
            .padding(AppTheme.ActivityPanel.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: AppTheme.ActivityPanel.cardRadius, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: AppTheme.ActivityPanel.cardRadius, style: .continuous)
                .strokeBorder(border, lineWidth: AppTheme.BorderWidth.thin)
                .allowsHitTesting(false)
                .accessibilityHidden(true))
    }
}

/// Tabs of the AI activity panel, each an icon above its label.
struct AgentActivityTabBar: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let selection: AgentActivityTab
    let onSelect: (AgentActivityTab) -> Void

    var body: some View {
        HStack(spacing: AppTheme.Spacing.xxs) {
            ForEach(AgentActivityTab.allCases) { tab in
                let selected = tab == selection
                Button { onSelect(tab) } label: {
                    VStack(spacing: AppTheme.Spacing.xxs) {
                        Image(systemName: tab.systemImage)
                            .interfaceFont(size: AppTheme.ActivityPanel.tabSymbolSize)
                            .frame(height: AppTheme.ActivityPanel.tabSymbolHeight * interfaceScale)
                            .accessibilityHidden(true)
                        Text(tab.title)
                            .interfaceFont(size: AppTheme.Typography.metadata)
                            .lineLimit(1)
                            .minimumScaleFactor(AppTheme.ActivityPanel.tabLabelMinimumScale)
                            .reviewAcceptanceProbe("\(tab.probe).label", text: tab.title)
                    }
                    .foregroundStyle(selected ? AppTheme.Text.primaryColor : AppTheme.Text.tertiaryColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, AppTheme.Spacing.sm)
                    .background(RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous)
                        .fill(selected ? AppTheme.Text.primaryColor.opacity(AppTheme.ActivityPanel.tabSelectedFill)
                            : AppTheme.Background.clearColor))
                    .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .background {
                    if WorkspaceUIAcceptance.isRequested || MusicvideoHostFlowAcceptance.isRequested || ChatHangReplay.isRequested {
                        AppRelaunchClickProbe(identifier: tab.probe, acceptanceState: true,
                            acceptanceText: selected ? "selected" : nil)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.smMd)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "AI activity sections"))
    }
}

/// How the live card stops its task: the action's name, whether a stop is already requested, and what it keeps.
struct AgentLiveStop {
    let label: String
    let isStopping: Bool
    let help: String
    let action: () -> Void
}

/// What VoiceOver hears when the live card moves on: a new task with its step, or only the new step of the same task.
struct AgentLiveAnnouncement: Equatable {
    let title: String
    let step: String?

    func text(after old: Self) -> String? {
        let step = step.flatMap { $0.isEmpty ? nil : $0 }
        if title != old.title { return [title, step].compactMap { $0 }.joined(separator: ". ") }
        return step == old.step ? nil : step
    }
}

/// The one framed card of AI activity: the running task, its newest images, its progress and the way to stop it.
struct AgentLiveTaskCard<Progress: View>: View {
    let title: String
    let detail: String?
    let thumbnails: [AgentLiveThumbnail]
    let stop: AgentLiveStop?
    let hint: String?
    let accent: Color
    let onOpenProduction: (() -> Void)?
    @ViewBuilder let progress: () -> Progress

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.ActivityPanel.cardSpacing) {
            header
            if let onOpenProduction {
                Button(String(localized: "Open Production"), systemImage: "arrow.right", action: onOpenProduction)
                    .buttonStyle(.capsule(.secondary, size: .small))
                    .reviewAcceptanceProbe("agent.open-production")
            }
            if !thumbnails.isEmpty {
                AgentLiveThumbnailStrip(thumbnails: thumbnails)
            }
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(detail)
                        .reviewAcceptanceProbe("agent.live.detail", text: detail)
                }
                progress()
            }
            if let hint {
                AgentActivityHint(systemImage: "lock", text: hint)
            }
        }
        .modifier(ActivityCardChrome(fill: AppTheme.Background.raisedColor,
            border: accent.opacity(AppTheme.ActivityPanel.liveBorderOpacity)))
        .reviewAcceptanceProbe("agent.card.live")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Running now"))
        .onChange(of: AgentLiveAnnouncement(title: title, step: detail)) { old, new in
            guard let text = new.text(after: old) else { return }
            AccessibilityNotification.Announcement(text).post()
        }
    }

    // Stop sits beside the title while both fit on one line; otherwise below it.
    private var header: some View {
        WrapLayout(spacing: AppTheme.Spacing.md, trailingLastItem: true) {
            HStack(spacing: AppTheme.Spacing.sm) {
                PhaseStatusGlyph(state: .running)
                Text(title)
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(title)
                    .reviewAcceptanceProbe("agent.live.title", text: title)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let stop {
                stopButton(stop)
            }
        }
    }

    private func stopButton(_ stop: AgentLiveStop) -> some View {
        let label = stop.isStopping ? String(localized: "Stopping…") : stop.label
        return Button(action: stop.action) {
            Label(label, systemImage: "stop.fill")
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.capsule(.secondary, size: .small))
        .disabled(stop.isStopping)
        .accessibilityLabel(stop.isStopping ? String(localized: "Cancellation requested") : stop.label)
        .accessibilityIdentifier("agent.stop")
        .background {
            if WorkspaceUIAcceptance.isRequested {
                AppRelaunchClickProbe(identifier: "agent.stop", acceptanceState: !stop.isStopping, acceptanceText: stop.label)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
        }
        .help(stop.help)
    }
}

/// One tile of the live card's strip: a finished image, or the one still being made.
enum AgentLiveThumbnail: Identifiable, Equatable {
    case image(ProductionImage)
    case loading(String)

    var id: String {
        switch self {
        case .image(let image): "image-\(image.id)"
        case .loading(let id): "loading-\(id)"
        }
    }

    /// The newest finished images of a batch in request order, with one loading tile while a request still runs.
    static func newest(_ images: [ProductionImage], running: String?) -> [Self] {
        let limit = AppTheme.ActivityPanel.liveThumbnailColumns
        let loading = running.map { [Self.loading($0)] } ?? []
        return Array(images.map(Self.image).suffix(limit - loading.count)) + loading
    }
}

/// The newest images of the running task on fixed columns, so a tile keeps its size while the strip fills.
struct AgentLiveThumbnailStrip: View {
    let thumbnails: [AgentLiveThumbnail]

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: AppTheme.ActivityPanel.liveThumbnailSpacing),
            count: AppTheme.ActivityPanel.liveThumbnailColumns)
        let gallery = thumbnails.compactMap { thumbnail -> ProductionImage? in
            if case .image(let image) = thumbnail { return image }
            return nil
        }
        LazyVGrid(columns: columns, alignment: .leading, spacing: AppTheme.ActivityPanel.liveThumbnailSpacing) {
            ForEach(thumbnails) { thumbnail in
                switch thumbnail {
                case .image(let image):
                    ProductionImageThumbnail(image: image, images: gallery, backLabel: String(localized: "AI activity"),
                        probe: "agent.live.thumbnail.\(image.id)", fitsColumn: true, showsLabel: false)
                case .loading:
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous)
                        .fill(AppTheme.Background.raisedColor)
                        .aspectRatio(AppTheme.ActivityPanel.liveThumbnailAspect, contentMode: .fit)
                        .overlay { PhaseWorkingIndicator() }
                        .accessibilityElement()
                        .accessibilityLabel(String(localized: "Image in progress"))
                }
            }
        }
        .reviewAcceptanceProbe("agent.live.thumbnails", text: String(thumbnails.count))
    }
}

/// One line under a section label of the activity: state glyph and title, with the content behind the disclosure.
struct AgentActivityRow<Content: View>: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let probe: String
    let titleProbe: String
    let title: String
    /// nil while the work it names is running.
    let glyph: AgentResultGlyph?
    let accessibilityTitle: String
    @Binding var isExpanded: Bool
    @ViewBuilder let content: Content

    var body: some View {
        DisclosureSection(probe: probe, isExpanded: $isExpanded, accessibilityTitle: Text(accessibilityTitle)) {
            content
        } label: {
            HStack(spacing: AppTheme.Spacing.sm) {
                Group {
                    if let glyph {
                        Image(systemName: glyph.symbol)
                            .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                            .foregroundStyle(glyph.color)
                            .accessibilityLabel(glyph.label)
                    } else {
                        PhaseWorkingIndicator()
                    }
                }
                .frame(width: AppTheme.ActivityPanel.factStateWidth * interfaceScale)
                Text(title)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(title)
                    .reviewAcceptanceProbe(titleProbe, text: title)
            }
        }
    }
}

/// A finished result under Earlier: one collapsed row with its state glyph; facts and message behind the disclosure.
struct AgentEarlierResultRow: View {
    let result: AgentLastResult
    let glyph: AgentResultGlyph
    let toolResults: [String: ToolRunResult]
    @State private var expanded = false
    @State private var width: CGFloat?

    var body: some View {
        AgentActivityRow(probe: "agent.earlier.\(result.message.id.uuidString)", titleProbe: "agent.earlier.title",
            title: result.headline, glyph: glyph, accessibilityTitle: result.headline, isExpanded: $expanded) {
            if let summary = result.summary {
                AgentResultFactList(facts: summary.facts, width: width, probePrefix: "agent.earlier.fact")
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                if let prose = result.prose {
                    DisclosureSection("Full message") { AgentMessageView(message: prose, toolResults: toolResults) }
                }
            } else if let prose = result.prose {
                AgentMessageView(message: prose, toolResults: toolResults)
            }
        }
        .modifier(GenerationBatchRuntimeProbe(identifier: "agent.result.\(result.message.id.uuidString)",
            enabled: WorkspaceUIAcceptance.isRequested))
    }
}

/// A small secondary line that explains one condition, never appended to another text.
struct AgentActivityHint: View {
    let systemImage: String
    let text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage).accessibilityHidden(true)
        }
        .interfaceFont(size: AppTheme.Typography.metadata)
        .foregroundStyle(AppTheme.Text.tertiaryColor)
    }
}

/// An open decision as a neutral row that links to it; the signal itself stays at the point of work.
struct AgentDecisionCard: View {
    let prompt: AgentDecisionPrompt
    /// The row is the panel's live status when nothing else runs.
    let isLiveStatus: Bool
    let onGoToDecision: () -> Void
    @Environment(\.interfaceScale) private var interfaceScale
    @State var expanded = false
    @State private var width: CGFloat?

    private static let detailLines = 2

    // Measured at the card's own width, which neither More nor the open text changes.
    private var detailIsLong: Bool { width.map { Self.isLong(prompt.detail, width: $0, scale: interfaceScale) } ?? false }

    static func isLong(_ detail: String, width: CGFloat, scale: CGFloat) -> Bool {
        guard width > 0 else { return false }
        let font = NSFont.systemFont(ofSize: AppTheme.Typography.ui * scale)
        let height = (detail as NSString).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).height
        let line = AppTheme.Typography.lineHeight(AppTheme.Typography.ui, scale: scale)
        return Int((height / line).rounded()) > detailLines
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                Text(prompt.title)
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .reviewAcceptanceProbe(isLiveStatus ? "agent.live.title" : "agent.decision.title", text: prompt.title)
                HStack(alignment: .bottom, spacing: AppTheme.Spacing.sm) {
                    if expanded {
                        // The panel sets the height: a text longer than its share scrolls, so the button below stays in view.
                        ViewThatFits(in: .vertical) {
                            detailText(lines: nil)
                            ScrollView { detailText(lines: nil) }
                        }
                    } else {
                        detailText(lines: Self.detailLines)
                    }
                    if detailIsLong {
                        DisclosureSection(probe: "agent.decision.more", isExpanded: $expanded,
                            accessibilityTitle: Text("More about this decision")) { EmptyView() } label: { Text("More") }
                            .interfaceFont(size: AppTheme.Typography.ui)
                            .fixedSize()
                    }
                }
            }
            Button(action: onGoToDecision) {
                Label(String(localized: "Go to decision"), systemImage: "arrow.right")
            }
            .buttonStyle(.capsule(.prominent, size: .small))
            .reviewAcceptanceProbe("agent.go-to-decision")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: prompt) { _, _ in expanded = false }
        .reviewAcceptanceProbe("agent.card.decision")
        .accessibilityElement(children: .contain)
    }

    private func detailText(lines: Int?) -> some View {
        Text(prompt.detail)
            .interfaceFont(size: AppTheme.Typography.ui)
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
            .help(prompt.detail)
            .reviewAcceptanceProbe("agent.decision.detail", text: prompt.detail)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The newest finished result: its state, checked facts, the next phase, and the prose behind Full message.
struct AgentLastResultCard: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let result: AgentLastResult
    /// The outcome only while it still needs the user; otherwise the done state.
    let glyph: AgentResultGlyph
    let next: AgentNextPhase?
    let accent: Color
    let toolResults: [String: ToolRunResult]
    @State private var width: CGFloat?

    private var stacked: Bool {
        width.map { $0 < AppTheme.ActivityPanel.compactContentWidth * interfaceScale + 3 * AppTheme.Spacing.smMd } ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.mdLg) {
            if stacked {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    eyebrow
                    HStack(spacing: AppTheme.Spacing.smMd) {
                        badge
                        title
                    }
                }
            } else {
                HStack(spacing: AppTheme.Spacing.smMd) {
                    badge
                    title
                    eyebrow
                }
            }
            if let summary = result.summary {
                AgentResultFactList(facts: summary.facts, width: width, probePrefix: "agent.result.fact")
            }
            if let next {
                nextRow(next)
            }
            if let prose = result.prose {
                if result.summary == nil {
                    AgentMessageView(message: prose, toolResults: toolResults)
                } else {
                    DisclosureSection("Full message", probe: "agent.result.full") {
                        AgentMessageView(message: prose, toolResults: toolResults)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .modifier(ActivityCardChrome(fill: AppTheme.Background.surfaceColor, border: AppTheme.Border.subtleColor))
        .reviewAcceptanceProbe("agent.card.result")
        .modifier(GenerationBatchRuntimeProbe(identifier: "agent.result.\(result.message.id.uuidString)",
            enabled: WorkspaceUIAcceptance.isRequested))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Last result"))
    }

    private var badge: some View {
        AgentResultOutcomeBadge(glyph: glyph)
    }

    private var title: some View {
        Text(result.title)
            .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
            .foregroundStyle(AppTheme.Text.primaryColor)
            .fixedSize(horizontal: false, vertical: true)
            .reviewAcceptanceProbe("agent.result.title", text: result.title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    private var eyebrow: some View {
        Text("Last result")
            .interfaceFont(size: AppTheme.Typography.metadata)
            .foregroundStyle(AppTheme.Text.mutedColor)
            .lineLimit(1)
            .fixedSize()
            .reviewAcceptanceProbe("agent.result.eyebrow", text: String(localized: "Last result"))
    }

    private func nextRow(_ next: AgentNextPhase) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AgentCardHairline()
            Group {
                if stacked {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                        nextPhase(next)
                        nextState(next)
                    }
                } else {
                    HStack(spacing: AppTheme.Spacing.smMd) {
                        nextPhase(next)
                        Spacer(minLength: AppTheme.Spacing.sm)
                        nextState(next)
                    }
                }
            }
            .interfaceFont(size: AppTheme.FontSize.sm)
            .accessibilityElement(children: .combine)
            .reviewAcceptanceProbe("agent.result.next", text: [PhaseDisplay.label(next.phase), next.state?.label]
                .compactMap { $0 }.joined(separator: " · "))
        }
    }

    private func nextPhase(_ next: AgentNextPhase) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.smMd) {
            Image(systemName: "arrow.right")
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            Text("Next")
                .foregroundStyle(AppTheme.Text.tertiaryColor)
            Text(PhaseDisplay.label(next.phase))
                .fontWeight(AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .lineLimit(stacked ? 2 : 1)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func nextState(_ next: AgentNextPhase) -> some View {
        if let state = next.state {
            Text(state.label)
                .interfaceFont(size: AppTheme.Typography.metadata)
                .foregroundStyle(color(for: state))
                .lineLimit(1)
        }
    }

    private func color(for state: AgentNextPhase.State) -> Color {
        switch state {
        case .running, .inProgress: accent
        // The signal for the user's turn stays at the point of work; the result card only names the state.
        case .needsYou, .needsRevision: AppTheme.Text.secondaryColor
        case .failed: AppTheme.Status.errorColor
        }
    }
}
