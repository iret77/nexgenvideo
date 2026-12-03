import SwiftUI

/// Compact persistent sign above the live status that every paid agent run of one phase is approved, with its withdraw action.
struct PhaseSpendApprovalIndicator: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let editor: EditorViewModel

    private var iconColumnWidth: CGFloat { AppTheme.IconSize.sm * interfaceScale }

    var body: some View {
        if let approval = editor.phaseSpendApproval.current {
            let phase = PhaseDisplay.label(approval.phase)
            InlineActionRowLayout(spacing: AppTheme.Spacing.smMd, rowSpacing: AppTheme.Spacing.sm,
                                  stackedIndent: iconColumnWidth + AppTheme.Spacing.smMd) {
                HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.smMd) {
                    Image(systemName: "checkmark.seal")
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Accent.primary)
                        .frame(width: iconColumnWidth)
                        .accessibilityHidden(true)
                    Text("Paid runs approved · \(phase)")
                        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                        .foregroundStyle(AppTheme.Text.primaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("All paid runs in \(phase) approved")
                .help("All paid runs in \(phase) are approved. The approval ends when the phase is approved or rewound, when you withdraw it, or when NexGenVideo quits.")
                .reviewAcceptanceProbe("phase-approval.sign", text: phase)
                Button("Withdraw") { editor.phaseSpendApproval.withdraw(editor: editor) }
                    .buttonStyle(.capsule(.secondary, size: .small))
                    .help("Ends the approval of all paid runs in \(phase).")
                    .accessibilityIdentifier("phase-approval.withdraw")
                    .reviewAcceptanceProbe("phase-approval.withdraw")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("phase-approval.indicator")
            .padding(.horizontal, AppTheme.Spacing.mdLg)
            .padding(.top, AppTheme.Spacing.sm)
            .frame(maxWidth: AppTheme.Layout.chatColumnMax, alignment: .leading)
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .background(AppTheme.Background.surfaceColor)
        }
    }
}

// The action sits trailing beside its label when both fit, otherwise below it at the text indent.
private struct InlineActionRowLayout: SwiftUI.Layout {
    let spacing: CGFloat
    let rowSpacing: CGFloat
    let stackedIndent: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) {
        let result = arrangement(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, result.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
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

    private func arrangement(width proposed: CGFloat?, subviews: LayoutSubviews) -> (frames: [CGRect], size: CGSize) {
        let width: CGFloat? = proposed.flatMap {
            $0.isFinite ? min(max($0, AppTheme.Spacing.none), AppTheme.Layout.safeDimensionCeiling) : nil
        }
        let ideals = subviews.map { Self.finite($0.sizeThatFits(.unspecified)) }
        let rowWidth = ideals.reduce(AppTheme.Spacing.none) { $0 + $1.width }
            + spacing * CGFloat(max(ideals.count - 1, 0))
        if let width, rowWidth > width {
            var frames: [CGRect] = []
            var y = AppTheme.Spacing.none
            for (index, subview) in subviews.enumerated() {
                let indent = index == 0 ? AppTheme.Spacing.none
                    : min(stackedIndent, max(width - ideals[index].width, AppTheme.Spacing.none))
                let size = Self.finite(subview.sizeThatFits(ProposedViewSize(width: width - indent, height: nil)))
                if index > 0 { y += rowSpacing }
                frames.append(CGRect(x: indent, y: y, width: size.width, height: size.height))
                y += size.height
            }
            return (frames, CGSize(width: width, height: y))
        }
        let total = max(width ?? rowWidth, rowWidth)
        let height = ideals.map(\.height).max() ?? AppTheme.Spacing.none
        var frames: [CGRect] = []
        var x = AppTheme.Spacing.none
        for (index, size) in ideals.enumerated() {
            let originX = index > 0 && index == ideals.count - 1 ? total - size.width : x
            frames.append(CGRect(x: originX, y: (height - size.height) / 2, width: size.width, height: size.height))
            x += size.width + spacing
        }
        return (frames, CGSize(width: total, height: height))
    }

    private static func finite(_ size: CGSize) -> CGSize {
        func clamp(_ value: CGFloat) -> CGFloat {
            value.isFinite ? min(max(value, AppTheme.Spacing.none), AppTheme.Layout.safeDimensionCeiling) : AppTheme.Spacing.none
        }
        return CGSize(width: clamp(size.width), height: clamp(size.height))
    }
}

/// The phase approval's term and its runs; unbounded, so it lives inside the status scroll.
struct PhaseSpendApprovalRunsView: View {
    let editor: EditorViewModel

    var body: some View {
        if let approval = editor.phaseSpendApproval.current {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text("Paid-run approval for \(PhaseDisplay.label(approval.phase)) ends when the phase is approved or rewound, when you withdraw it, or when NexGenVideo quits.")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .fixedSize(horizontal: false, vertical: true)
                if approval.runs.isEmpty {
                    Text("No runs yet")
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                } else {
                    DisclosureSection(approval.runs.count == 1
                        ? String(localized: "1 run")
                        : String(localized: "\(approval.runs.count) runs")) {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                            ForEach(approval.runs) { run in
                                Text("\(run.label) · \(run.detail)")
                                    .interfaceFont(size: AppTheme.Typography.ui)
                                    .foregroundStyle(AppTheme.Text.secondaryColor)
                                    .lineLimit(2)
                                    .help(run.at.formatted(date: .abbreviated, time: .shortened))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .interfaceFont(size: AppTheme.Typography.ui)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AppTheme.Spacing.mdLg)
            .padding(.bottom, AppTheme.Spacing.sm)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("phase-approval.runs")
        }
    }
}

/// Shown in place of a card while a run starts under the phase approval.
struct PhaseSpendApprovalStartNotice: View {
    let phase: String

    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            ProgressView().controlSize(.small)
            Text("Starting under the \(PhaseDisplay.label(phase)) approval")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
        }
        .padding(.horizontal, AppTheme.Spacing.mdLg)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
