import AppKit
import SwiftUI

struct TourOverlay: View {
    @Environment(EditorViewModel.self) private var editor

    private var tour: TourController { editor.tour }
    private let margin: CGFloat = AppTheme.Spacing.xlXxl

    private static let docsURL = URL(string: "https://github.com/iret77/nexgenvideo")!

    var body: some View {
        if let step = tour.currentStep {
            GeometryReader { geo in
                let frame = tour.targetFrame
                let isSpotlight = isSpotlightStep(step)
                ZStack(alignment: .topLeading) {
                    scrim(cutout: isSpotlight ? frame : nil)
                        .contentShape(Rectangle())
                        .onTapGesture { if isSpotlight { tour.end() } }

                    switch step.kind {
                    case .intro:
                        introCard(step)
                            .frame(width: AppTheme.ComponentSize.tourBookendWidth)
                            .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    case .outro:
                        outroCard(step)
                            .frame(width: AppTheme.ComponentSize.tourBookendWidth)
                            .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    case .spotlight:
                        if let frame {
                            RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous)
                                .strokeBorder(AppTheme.Accent.spotlightGradient, lineWidth: AppTheme.BorderWidth.thick)
                                .frame(width: frame.width, height: frame.height)
                                .reviewAcceptanceProbe("tour.highlight")
                                .offset(x: frame.minX, y: frame.minY)
                                .shadow(AppTheme.Shadow.spotlight)
                                .allowsHitTesting(false)
                        }
                        callout(step)
                            .frame(width: AppTheme.ComponentSize.tourCalloutWidth)
                            .position(calloutPosition(for: frame, in: geo.size))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                .background(TourOverlayCoordinateRegistrar().allowsHitTesting(false))
            }
            .transition(.opacity)
        }
    }

    private func isSpotlightStep(_ step: TourStep) -> Bool {
        if case .spotlight = step.kind { return true }
        return false
    }

    private func scrim(cutout: CGRect?) -> some View {
        AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.strong)
            .reverseMask {
                if let cutout {
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous)
                        .frame(width: cutout.width, height: cutout.height)
                        .offset(x: cutout.minX, y: cutout.minY)
                }
            }
    }

    // MARK: - Spotlight callout

    private func callout(_ step: TourStep) -> some View {
        let index = tour.stepIndex ?? 0
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text("Step \(index) of \(tour.spotlightCount)")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .reviewAcceptanceProbe("tour.progress", text: "Step \(index) of \(tour.spotlightCount)")
            Text(step.title)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .reviewAcceptanceProbe("tour.title", text: step.title)
            Text(step.instruction)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: AppTheme.Spacing.sm) {
                Button("Skip") { tour.end() }
                    .buttonStyle(.capsule)
                    .keyboardShortcut(.cancelAction)
                    .reviewAcceptanceProbe("tour.skip")
                Spacer()
                Button("Back") { tour.back() }
                    .buttonStyle(.capsule)
                    .reviewAcceptanceProbe("tour.back")
                Button("Next") { tour.advance() }
                    .buttonStyle(.capsule(.prominent))
                    .keyboardShortcut(.defaultAction)
                    .reviewAcceptanceProbe("tour.next")
            }
            .padding(.top, AppTheme.Spacing.xs)
        }
        .padding(AppTheme.Spacing.lg)
        .tourCardBackground()
    }

    // MARK: - Intro / outro cards

    private func introCard(_ step: TourStep) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text(step.title)
                    .interfaceFont(size: AppTheme.Typography.display, weight: AppTheme.FontWeight.light)
                    .tracking(AppTheme.Tracking.tight)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .reviewAcceptanceProbe("tour.title", text: step.title)
                Text(step.instruction)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            heroImage
            HStack {
                Button("Skip") { tour.end() }
                    .buttonStyle(.capsule(.secondary, size: .regular))
                    .keyboardShortcut(.cancelAction)
                    .reviewAcceptanceProbe("tour.skip")
                Spacer()
                Button("Next") { tour.advance() }
                    .buttonStyle(.capsule(.prominent, size: .regular))
                    .keyboardShortcut(.defaultAction)
                    .reviewAcceptanceProbe("tour.next")
            }
            .padding(.top, AppTheme.Spacing.lg)
        }
        .padding(AppTheme.Spacing.xxl)
        .tourGlassBackground()
    }

    @ViewBuilder
    private var heroImage: some View {
        Group {
            if let hero = TourAssets.hero {
                Image(nsImage: hero).resizable().aspectRatio(contentMode: .fill)
            } else {
                AppTheme.aiGradient
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: AppTheme.ComponentSize.tourStageHeight)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous))
    }

    private func outroCard(_ step: TourStep) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text(step.title)
                    .interfaceFont(size: AppTheme.Typography.title, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .reviewAcceptanceProbe("tour.title", text: step.title)
                Text(step.instruction)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: AppTheme.Spacing.none) {
                linkRow("MCP Setup", "puzzlepiece.extension.fill") { HelpWindowController.shared.show(tab: .mcp) }
                linkRow("Keyboard Shortcuts", "keyboard") { HelpWindowController.shared.show(tab: .shortcuts) }
                linkRow("Documentation", "book.fill") { NSWorkspace.shared.open(Self.docsURL, configuration: .init(), completionHandler: nil) }
                linkRow("Settings", "gearshape.fill") { SettingsWindowController.shared.show() }
            }
            HStack {
                Spacer()
                Button("Start creating") { tour.end() }
                    .buttonStyle(.capsule(.prominent, size: .regular))
                    .keyboardShortcut(.defaultAction)
                    .reviewAcceptanceProbe("tour.finish")
            }
        }
        .padding(AppTheme.Spacing.xxl)
        .tourGlassBackground()
    }

    private func linkRow(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: AppTheme.Spacing.md) {
                Image(systemName: icon)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Accent.primary)
                    .frame(width: AppTheme.IconSize.sm)
                Text(title)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.mutedColor)
            }
            .padding(.vertical, AppTheme.Spacing.smMd)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .reviewAcceptanceProbe("tour.link." + title)
    }

    /// Place the spotlight card adjacent to the highlighted region
    private func calloutPosition(for frame: CGRect?, in size: CGSize) -> CGPoint {
        guard let frame else { return CGPoint(x: size.width / 2, y: size.height / 2) }
        let neededX = AppTheme.ComponentSize.tourCalloutWidth + margin * 2
        let cardHalf = estimatedCardHeight / 2

        if size.width - frame.maxX > neededX {            // room to the right
            return CGPoint(
                x: frame.maxX + margin + AppTheme.ComponentSize.tourCalloutWidth / 2,
                y: clampY(frame.midY, in: size)
            )
        }
        if frame.minX > neededX {                         // room to the left
            return CGPoint(
                x: frame.minX - margin - AppTheme.ComponentSize.tourCalloutWidth / 2,
                y: clampY(frame.midY, in: size)
            )
        }
        let x = clampX(frame.midX, in: size)
        if frame.minY > estimatedCardHeight + margin * 2 { // room above (sit just above the frame)
            return CGPoint(x: x, y: clampY(frame.minY - margin - cardHalf, in: size))
        }
        return CGPoint(x: x, y: clampY(frame.maxY + margin + cardHalf, in: size)) // else below
    }

    /// Generous height estimate so the card's full extent stays on-screen after clamping.
    private var estimatedCardHeight: CGFloat { AppTheme.ComponentSize.tourCalloutEstimatedHeight }

    private func clampX(_ x: CGFloat, in size: CGSize) -> CGFloat {
        let halfWidth = AppTheme.ComponentSize.tourCalloutWidth / 2
        return min(max(x, halfWidth + margin), size.width - halfWidth - margin)
    }

    private func clampY(_ y: CGFloat, in size: CGSize) -> CGFloat {
        let half = estimatedCardHeight / 2
        return min(max(y, half + margin), size.height - half - margin)
    }
}

// MARK: - Anchor tagging

extension View {
    /// Registers this view's backing `NSView` as a tour anchor, so the split
    /// controller can highlight it. Pair with a `TourStep` targeting `.element(id)`.
    func tourAnchor(_ id: TourAnchorID) -> some View {
        background(TourAnchorRegistrar(id: id))
    }
}

private struct TourOverlayCoordinateRegistrar: NSViewRepresentable {
    @Environment(EditorViewModel.self) private var editor

    func makeNSView(context: Context) -> TourAnchorNSView {
        let view = TourAnchorNSView()
        view.onLayout = { [weak editor] in
            DispatchQueue.main.async { editor?.tour.anchorDidLayout() }
        }
        editor.tour.overlayCoordinateView = view
        return view
    }

    func updateNSView(_ nsView: TourAnchorNSView, context: Context) {
        editor.tour.overlayCoordinateView = nsView
    }
}

private struct TourAnchorRegistrar: NSViewRepresentable {
    let id: TourAnchorID
    @Environment(EditorViewModel.self) private var editor

    func makeNSView(context: Context) -> TourAnchorNSView {
        let view = TourAnchorNSView()
        // Recompute the highlight when this control appears/animates inside a panel.
        view.onLayout = { [weak editor] in
            guard let editor else { return }
            DispatchQueue.main.async { editor.tour.anchorDidLayout() }
        }
        // Several workspaces host the same control; only the copy in a window owns the anchor.
        view.onWindowChange = { [weak editor, weak view, id] in
            guard let editor, let view, view.window != nil else { return }
            editor.tour.anchorViews[id] = WeakView(view)
            DispatchQueue.main.async { editor.tour.anchorDidLayout() }
        }
        return view
    }

    func updateNSView(_ nsView: TourAnchorNSView, context: Context) {
        if nsView.window != nil, editor.tour.anchorViews[id]?.value !== nsView {
            editor.tour.anchorViews[id] = WeakView(nsView)
        }
    }
}

/// Invisible background view that reports when it lays out, so anchors that appear
/// or resize inside a panel trigger a fresh highlight-frame computation.
private final class TourAnchorNSView: NSView {
    var onLayout: (() -> Void)?
    var onWindowChange: (() -> Void)?
    override func layout() {
        super.layout()
        onLayout?()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?()
    }
}

/// Loads bundled tour images from the main bundle
private enum TourAssets {
    static let hero: NSImage? = load("tour-hero", ext: "jpg")

    private static func load(_ name: String, ext: String) -> NSImage? {
        guard let root = Bundle.main.resourceURL else { return nil }
        let candidates = [
            root.appendingPathComponent("Images/\(name).\(ext)"),
            root.appendingPathComponent("NexGenVideo_NexGenVideo.bundle/Images/\(name).\(ext)"),
        ]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            return NSImage(contentsOf: url)
        }
        return nil
    }
}

private extension View {
    func tourCardBackground() -> some View {
        background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.mdLg, style: .continuous)
                .fill(AppTheme.Background.surfaceColor)
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.mdLg, style: .continuous)
                        .strokeBorder(AppTheme.Border.primaryColor, lineWidth: AppTheme.BorderWidth.hairline)
                )
        )
        .shadow(AppTheme.Shadow.lg)
    }

    /// Glassy translucent panel
    func tourGlassBackground() -> some View {
        background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.mdLg, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.mdLg, style: .continuous)
                        .strokeBorder(AppTheme.Border.primaryColor, lineWidth: AppTheme.BorderWidth.hairline)
                )
        )
        .shadow(AppTheme.Shadow.lg)
    }

    /// Punches the masked shapes out of `self` (inverse of `.mask`).
    func reverseMask<Mask: View>(@ViewBuilder _ mask: () -> Mask) -> some View {
        self.mask {
            Rectangle()
                .overlay(alignment: .topLeading) { mask().blendMode(.destinationOut) }
        }
        .compositingGroup()
    }
}
