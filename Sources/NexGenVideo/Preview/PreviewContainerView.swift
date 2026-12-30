import AppKit
import SwiftUI

struct PreviewContainerView: View {
    @Environment(EditorViewModel.self) var editor

    private var isTimeline: Bool { editor.activePreviewTab == .timeline }
    private var referenceImage: ProjectReferenceImage? {
        guard case .referenceImage(let image) = editor.activePreviewTab,
              image.projectHome == editor.workingRoot else { return nil }
        return image
    }
    private var isImage: Bool { editor.activePreviewTab.clipType == .image }
    private var isSubtitle: Bool { editor.activePreviewTab.clipType == .subtitle }

    var body: some View {
        VStack(spacing: AppTheme.Spacing.none) {
            // Theater hides the panel's own chrome — the floating theater transport takes over.
            if !editor.theaterActive {
                previewHeader
                    .padding(.horizontal, AppTheme.Spacing.sm)
                    .panelHeaderBar()
            }

            GeometryReader { geo in
                let aspect = generatingAspect ?? CGFloat(editor.timeline.width) / CGFloat(editor.timeline.height)
                let fitSize = fitSize(in: geo.size, aspect: aspect)
                let contentSize = referenceImage == nil ? fitSize : geo.size
                let scaledWidth = fitSize.width * editor.canvasZoom
                let scaledHeight = fitSize.height * editor.canvasZoom
                ZStack {
                ZStack {
                    PreviewView()
                    if let referenceImage {
                        ProjectReferenceImageView(projectHome: referenceImage.projectHome, path: referenceImage.path,
                            expectedSHA256: referenceImage.expectedSHA256, dataRoot: referenceImage.dataRoot)
                    } else if isImage {
                        imagePreview
                    }
                    if isSubtitle {
                        SubtitlePreviewView(url: activeMediaAsset?.url)
                    }
                    if let asset = activeMediaAsset, asset.type == .document {
                        DocumentSourcePreview(url: asset.url)
                    }
                    if let error = activeFailedError {
                        failedPreview(error: error)
                    }
                    if let asset = activeMediaAsset, asset.isGenerating {
                        generatingPreview(label: asset.generatingLabel)
                    }
                    if let overlay = offlineOverlay {
                        offlinePreview(assetId: overlay.assetId, path: overlay.path, isUnprocessable: overlay.isUnprocessable)
                    }
                    if isTimeline {
                        if editor.cropEditingActive {
                            CropOverlayView()
                        } else {
                            TransformOverlayView()
                        }
                    }
                    if isTimeline, let slipPreview = editor.slipPreview {
                        SlipTwoUpView(state: slipPreview)
                    }
                }
                .frame(width: referenceImage == nil ? scaledWidth : geo.size.width * editor.canvasZoom,
                       height: referenceImage == nil ? scaledHeight : geo.size.height * editor.canvasZoom)
                .overlay(
                    Rectangle()
                        .stroke(
                            AppTheme.Text.primaryColor.opacity(
                                editor.canvasZoom < 1.0
                                    ? AppTheme.Opacity.moderate
                                    : AppTheme.Opacity.transparent
                            ),
                            lineWidth: AppTheme.BorderWidth.thin
                        )
                        .allowsHitTesting(false)
                )
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
                .offset(x: editor.canvasOffset.width, y: editor.canvasOffset.height)
                PreviewCanvasNavigation(editor: editor, contentSize: referenceImage == nil ? fitSize : geo.size,
                    enabled: !isSubtitle && editor.activePreviewTab.clipType != .document && activeFailedError == nil)
                }.frame(width: geo.size.width, height: geo.size.height)
                    .onChange(of: contentSize, initial: true) { _, _ in
                        editor.canvasOffset = PreviewCanvasNavigation.boundedOffset(editor.canvasOffset,
                            zoom: editor.canvasZoom, contentSize: referenceImage == nil ? fitSize : geo.size,
                            viewport: geo.size)
                    }
                    .onChange(of: geo.size) { _, _ in
                        editor.canvasOffset = PreviewCanvasNavigation.boundedOffset(editor.canvasOffset,
                            zoom: editor.canvasZoom, contentSize: referenceImage == nil ? fitSize : geo.size,
                            viewport: geo.size)
                    }
                    .onChange(of: editor.canvasZoom) { _, _ in
                        editor.canvasOffset = PreviewCanvasNavigation.boundedOffset(editor.canvasOffset,
                            zoom: editor.canvasZoom, contentSize: contentSize, viewport: geo.size)
                    }
            }
            .contentShape(Rectangle())
            .clipped()
            .reviewAcceptanceProbe("preview.canvas", text: editor.activePreviewTab.id)
            .help("Scroll to pan a zoomed image. Command-scroll to zoom. Choose Fit to center the image.")
            if !editor.theaterActive {
                if !isImage && !isSubtitle && editor.activePreviewTab.clipType != .document {

                    scrubBar
                    transportBar
                } else {
                    imageSettingsBar
                }
            }
        }
        .background(AppTheme.Background.surfaceColor)
    }

    // MARK: - Transport bar

    private var transportBar: some View {
        let duration = durationFrames
        let fps = editor.timeline.fps
        let durationTimecode = formatTimecode(frame: duration, fps: fps)

        return ViewThatFits(in: .horizontal) {
            transportRow(
                duration: duration,
                fps: fps,
                durationTimecode: durationTimecode,
                compact: false
            )
            .frame(height: AppTheme.ComponentSize.previewToolbarHeight)
            transportRow(
                duration: duration,
                fps: fps,
                durationTimecode: durationTimecode,
                compact: true
            )
            .frame(height: AppTheme.ComponentSize.previewToolbarHeight)
            narrowTransport(
                duration: duration,
                fps: fps,
                durationTimecode: durationTimecode
            )
            .frame(height: AppTheme.ComponentSize.previewCompactToolbarHeight)
        }
    }

    private func transportRow(
        duration: Int,
        fps: Int,
        durationTimecode: String,
        compact: Bool
    ) -> some View {
        HStack(spacing: compact ? AppTheme.Spacing.xs : AppTheme.Spacing.sm) {
            PreviewTimecodeText(
                isTimeline: isTimeline,
                fps: fps,
                durationTimecode: durationTimecode,
                showsDuration: !compact
            )

            Spacer()

            transportControls(duration: duration, compact: compact)

            Spacer()

            if isTimeline || editor.activePreviewTab.clipType == .video {
                captureFrameButton
            }
            settingsMenuButton(label: zoomBadgeLabel, help: "Canvas Zoom") { zoomMenuItems }
        }
        .padding(.horizontal, compact ? AppTheme.Spacing.sm : AppTheme.Spacing.lg)
        .background {
            if WorkspaceUIAcceptance.isRequested {
                AppRelaunchClickProbe(identifier: "preview.transportBar")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
        }
    }

    private func narrowTransport(
        duration: Int,
        fps: Int,
        durationTimecode: String
    ) -> some View {
        VStack(spacing: AppTheme.Spacing.xxs) {
            HStack(spacing: AppTheme.Spacing.xs) {
                PreviewTimecodeText(
                    isTimeline: isTimeline,
                    fps: fps,
                    durationTimecode: durationTimecode,
                    showsDuration: false
                )
                Spacer(minLength: AppTheme.Spacing.xs)
                if isTimeline || editor.activePreviewTab.clipType == .video {
                    captureFrameButton
                }
                settingsMenuButton(label: zoomBadgeLabel, help: "Canvas Zoom") { zoomMenuItems }
            }
            transportControls(duration: duration, compact: false)
        }
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.vertical, AppTheme.Spacing.xxs)
        .background {
            if WorkspaceUIAcceptance.isRequested {
                AppRelaunchClickProbe(identifier: "preview.transportBar")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
        }
    }

    private func transportControls(duration: Int, compact: Bool) -> some View {
        HStack(spacing: compact ? AppTheme.Spacing.sm : AppTheme.Spacing.md) {
            transportButton("backward.end.fill", label: "Go to Start") { seekTo(0) }
            if !compact {
                transportButton("backward.frame.fill", label: "Previous Frame") { seekTo(playheadFrame - 1) }
            }
            transportButton(editor.isPlaying ? "pause.fill" : "play.fill", label: editor.isPlaying ? "Pause" : "Play") {
                if isTimeline {
                    editor.togglePlayback()
                } else {
                    editor.toggleSourcePlayback()
                }
            }
            if !compact {
                transportButton("forward.frame.fill", label: "Next Frame") { seekTo(playheadFrame + 1) }
            }
            transportButton("forward.end.fill", label: "Go to End") { seekTo(duration) }
        }
    }

    // MARK: - Image settings bar

    private var imageSettingsBar: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            if referenceImage != nil {
                Button("Film Preview") { editor.selectPreviewTab(id: PreviewTab.timeline.id) }
                    .buttonStyle(.capsule(.secondary, size: .small))
            }
            Spacer()
            settingsMenuButton(label: zoomBadgeLabel, help: "Canvas Zoom") { zoomMenuItems }
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .frame(height: AppTheme.ComponentSize.previewToolbarHeight)
    }

    // MARK: - Capture frame

    private var captureFrameButton: some View {
        Button(action: editor.captureCurrentFrameToMedia) {
            Image(systemName: "camera")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .frame(width: AppTheme.IconSize.mdLg, height: AppTheme.IconSize.mdLg)
                .hoverHighlight()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Capture Frame to Media")
        .help("Capture Frame to Media")
        .tourAnchor(.screenshotButton)
        .reviewAcceptanceProbe("preview.capture-frame")
    }

    // MARK: - Project settings

    @ViewBuilder
    private var zoomMenuItems: some View {
        ForEach(ZoomPreset.allCases, id: \.self) { preset in
            Button {
                editor.canvasOffset = .zero
                editor.canvasZoom = preset.value
            } label: {
                HStack {
                    Text(preset.label)
                    Spacer()
                    if isZoomPresetActive(preset) {
                        Image(systemName: "checkmark")
                    }
                }
            }
        }
    }

    private var zoomBadgeLabel: String {
        if isZoomPresetActive(.fit) {
            return "Fit"
        }
        let percent = Int(editor.canvasZoom * 100)
        return "\(percent)%"
    }

    private func isZoomPresetActive(_ preset: ZoomPreset) -> Bool {
        abs(editor.canvasZoom - preset.value) < 0.01
    }

    private func settingsMenuButton<MenuContent: View>(
        label: String,
        help: String,
        @ViewBuilder menu: @escaping () -> MenuContent
    ) -> some View {
        Menu {
            menu()
        } label: {
            badgeLabel(label)
        }
        // SwiftUI draws the badge so it keeps its themed padding and height; the AppKit pop-up ignores both.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .tint(AppTheme.Text.secondaryColor)
        .menuIndicator(.hidden)
        .fixedSize()
        .reviewAcceptanceProbe("preview.zoom")
        .help(help)
    }

    private func badgeLabel(_ text: String) -> some View {
        Text(text)
            .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.bold, design: .rounded)
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .padding(.horizontal, AppTheme.Spacing.sm)
            .frame(height: AppTheme.IconSize.mdLg)
            .hoverHighlight()
    }

    // MARK: - Image preview

    private var imagePreview: some View {
        Group {
            if let asset = activeMediaAsset, let image = asset.thumbnail ?? NSImage(contentsOf: asset.url) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.Background.previewCanvasColor)
        .allowsHitTesting(false)
    }

    private func fitSize(in container: CGSize, aspect: CGFloat) -> CGSize {
        let widthFromHeight = container.height * aspect
        if widthFromHeight <= container.width {
            return CGSize(width: widthFromHeight, height: container.height)
        }
        return CGSize(width: container.width, height: container.width / aspect)
    }

    private var activeMediaAsset: MediaAsset? {
        guard case .mediaAsset(let id, _, _) = editor.activePreviewTab else { return nil }
        return editor.mediaAssets.first { $0.id == id }
    }

    private var generatingAspect: CGFloat? {
        guard let asset = activeMediaAsset, asset.isGenerating else { return nil }
        let parts = (asset.generationInput?.aspectRatio ?? "").split(separator: ":").compactMap { Double($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return nil }
        return CGFloat(parts[0] / parts[1])
    }

    private var activeFailedError: String? {
        guard let asset = activeMediaAsset,
              case .failed(let error) = asset.generationStatus else { return nil }
        return error
    }

    private var activeMediaMissing: Bool {
        guard let asset = activeMediaAsset, case .none = asset.generationStatus else { return false }
        return editor.isMediaOffline(asset.id)
    }

    /// The offline clip blacking out the current timeline frame, or nil when an online clip covers it.
    private var timelineOfflineClip: Clip? {
        guard isTimeline else { return nil }
        guard !editor.offlineMediaRefs.isEmpty || !editor.unprocessableMediaRefs.isEmpty else { return nil }
        let frame = editor.playheadState.timelineFrame
        var offline: Clip?
        for track in editor.timeline.tracks where track.type != .audio && !track.hidden {
            for clip in track.clips where clip.mediaType != .text {
                guard clip.contains(timelineFrame: frame) else { continue }
                if editor.isMediaOffline(clip.mediaRef) {
                    offline = offline ?? clip
                } else {
                    return nil
                }
            }
        }
        return offline
    }

    private struct OfflineOverlay { let assetId: String?; let path: String?; let isUnprocessable: Bool }

    /// Resolved once per render so the timeline scan runs at most once.
    private var offlineOverlay: OfflineOverlay? {
        if activeMediaMissing, let id = activeMediaAsset?.id {
            return OfflineOverlay(assetId: id, path: activeMediaAsset?.url.path, isUnprocessable: editor.isMediaUnprocessable(id))
        }
        if let clip = timelineOfflineClip {
            return OfflineOverlay(
                assetId: clip.mediaRef,
                path: editor.mediaResolver.expectedURL(for: clip.mediaRef)?.path,
                isUnprocessable: editor.isMediaUnprocessable(clip.mediaRef)
            )
        }
        return nil
    }

    private func relinkFile(assetId: String) {
        guard let asset = editor.mediaAssets.first(where: { $0.id == assetId }) else { return }
        editor.presentRelinkPanel(for: asset)
    }

    private func relinkFolder() {
        let destination = MediaLibraryDestination(editor, folderID: nil)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose the folder that holds your media"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                guard (try? destination.validate(editor)) != nil else {
                    editor.mediaPanelToast = "The project changed. Relink the media again."
                    return
                }
                let result = await editor.relinkOfflineAssets(fromFolder: url)
                guard (try? destination.validate(editor)) != nil else { return }
                if let failure = result.failure {
                    editor.mediaPanelToast = MediaPanelToast(message: failure)
                } else {
                    editor.mediaPanelToast = "Relinked \(result.relinked) of \(result.total) offline clips."
                }
            }
        }
    }

    private func generatingPreview(label: String) -> some View {
        ZStack {
            if let image = activeGeneratingReferenceImage {
                AppTheme.Background.clearColor
                    .overlay { Image(nsImage: image).resizable().scaledToFill().blur(radius: 24) }
                    .clipped()
            }
            AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.strong)
            GeneratingOverlay(label: label, size: .preview)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .allowsHitTesting(false)
    }

    private var activeGeneratingReferenceImage: NSImage? {
        guard let input = activeMediaAsset?.generationInput else { return nil }
        let refIds = (input.imageURLAssetIds ?? []) + (input.referenceImageAssetIds ?? [])
        for id in refIds {
            guard let ref = editor.mediaAssets.first(where: { $0.id == id }), ref.type == .image else { continue }
            if let image = ref.thumbnail ?? NSImage(contentsOf: ref.url) {
                return image
            }
        }
        return nil
    }

    private static func unprocessablePrefill(path: String?) -> String {
        let file = path.map { ($0 as NSString).lastPathComponent } ?? "(unknown)"
        return """
        A clip's media couldn't be prepared for playback.

        File: \(file)

        What were you doing when this happened?
        """
    }

    private func offlinePreview(assetId: String?, path: String?, isUnprocessable: Bool) -> some View {
        ZStack {
            AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.strong)
            VStack(spacing: AppTheme.Spacing.md) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .interfaceFont(size: AppTheme.Typography.hero)
                    .foregroundStyle(AppTheme.Status.errorColor)
                Text(isUnprocessable ? "Couldn't Prepare Media" : "Media Offline")
                    .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                Text(isUnprocessable
                    ? "NexGenVideo loaded this clip's source file but couldn't prepare it for playback. The file may be corrupt or in an unsupported format."
                    : "NexGenVideo couldn't load this clip's source file. It may be missing, on an ejected drive, or unreadable.")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, AppTheme.Spacing.lg)
                if let path {
                    Text(path)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .padding(.horizontal, AppTheme.Spacing.lg)
                }
                if isUnprocessable {
                    Button("Report a Problem") {
                        FeedbackWindowController.shared.show(prefill: Self.unprocessablePrefill(path: path))
                    }
                    .buttonStyle(.capsule(.prominent, size: .regular))
                    .padding(.top, AppTheme.Spacing.xs)
                } else {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        if let assetId {
                            Button("Relink…", systemImage: "link") { relinkFile(assetId: assetId) }
                                .reviewAcceptanceProbe("preview.relink.file." + assetId)
                                .buttonStyle(.capsule(.prominent, size: .regular))
                        }
                        Button("Relink Folder…") { relinkFolder() }
                            .reviewAcceptanceProbe("preview.relink.folder")
                            .buttonStyle(.capsule(.secondary, size: .regular))
                    }
                    .padding(.top, AppTheme.Spacing.xs)
                }
            }
            .padding(AppTheme.Spacing.xl)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func failedPreview(error: String) -> some View {
        ZStack {
            AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.strong)
            VStack(spacing: AppTheme.Spacing.md) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .interfaceFont(size: AppTheme.Typography.hero)
                    .foregroundStyle(AppTheme.Status.errorColor.opacity(AppTheme.Opacity.prominent))
                Text("Generation Failed")
                    .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                ScrollView {
                    Text(error)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, AppTheme.Spacing.lg)
                }
                .frame(maxWidth: AppTheme.ComponentSize.previewErrorMaxWidth, maxHeight: AppTheme.ComponentSize.previewErrorMaxHeight)
                .fixedSize(horizontal: false, vertical: true)
                if let asset = activeMediaAsset, asset.pendingDownloadURL != nil {
                    Button("Retry Download", systemImage: "arrow.clockwise") {
                        editor.generationService.retryDownloads([asset], editor: editor)
                    }
                    .buttonStyle(.capsule(.secondary, size: .regular))
                }
            }
            .padding(AppTheme.Spacing.xl)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var previewHeader: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text(referenceImage != nil ? "Reference Preview" : isTimeline ? "Film Preview" : "Media Preview")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
                .background {
                    if WorkspaceUIAcceptance.isRequested {
                        AppRelaunchClickProbe(identifier: "preview.header.title")
                            .allowsHitTesting(false)
                    }
                }
            if let referenceImage {
                Text(referenceImage.name)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .lineLimit(1)
                    .help(referenceImage.name)
            }
            if let asset = activeMediaAsset {
                Text(asset.userFacingFilename)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .lineLimit(1)
                    .help(asset.userFacingFilename)
            }
            if isTimeline, editor.selectedClipIds.count == 1,
               let id = editor.selectedClipIds.first, let clip = editor.clipFor(id: id) {
                Text(editor.clipDisplayLabel(for: clip))
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .lineLimit(1)
            }
            Spacer(minLength: AppTheme.Spacing.sm)
            Text(referenceImage?.kindLabel ?? (isTimeline ? "Timeline Clip" : activeMediaAsset.map { $0.type == .image ? ($0.isGenerated ? "Generated image" : "Imported image") : $0.type == .video ? "Clip" : $0.type.trackLabel } ?? "Media"))
                .interfaceFont(size: AppTheme.Typography.metadata)
                .foregroundStyle(AppTheme.Text.mutedColor)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
        .reviewAcceptanceProbe("preview.history")
        .contextMenu {
            Button("Previous Preview") { editor.goBackPreviewTab() }
                .disabled(!editor.canGoBackPreviewTab)
            Button("Next Preview") { editor.goForwardPreviewTab() }
                .disabled(!editor.canGoForwardPreviewTab)
            Divider() // app-theme: native-menu-divider
            ForEach(editor.previewTabs.filter(\.isCloseable)) { tab in
                Button(sourceHistoryName(tab)) { editor.selectPreviewTab(id: tab.id) }
            }
            if !isTimeline {
                Divider() // app-theme: native-menu-divider
                Button("Close Source") { editor.closePreviewTab(id: editor.activePreviewTabId) }
            }
            if editor.previewTabs.contains(where: \.isCloseable) {
                Button("Clear Source History") { editor.closeAllPreviewTabs() }
            }
        }
    }

    private func sourceHistoryName(_ tab: PreviewTab) -> String {
        if case .mediaAsset(let id, _, _) = tab,
           let asset = editor.mediaAssets.first(where: { $0.id == id }) {
            return asset.userFacingFilename
        }
        return tab.displayName
    }

    // MARK: - Scrub bar

    @State private var isScrubbing = false
    @State private var isScrubHovered = false
    @State private var scrubWasPlaying = false

    private var scrubBar: some View {
        let duration = durationFrames

        return GeometryReader { geo in
            let active = isScrubbing || isScrubHovered
            let thumbSize: CGFloat = active ? 10 : 6
            let barHeight: CGFloat = active ? 4 : 3
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.soft))
                    .frame(height: barHeight)
                PreviewScrubProgress(
                    isTimeline: isTimeline,
                    durationFrames: duration,
                    geometry: .init(
                        size: geo.size,
                        barHeight: barHeight,
                        thumbSize: thumbSize
                    )
                )
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering in
                isScrubHovered = hovering
                if hovering {
                    NSCursor.pointingHand.push()
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        beginScrubIfNeeded()
                        seekTo(
                            scrubFrame(
                                locationX: value.location.x,
                                width: geo.size.width,
                                durationFrames: duration
                            ),
                            mode: .interactiveScrub
                        )
                    }
                    .onEnded { value in
                        finishScrub(
                            at: scrubFrame(
                                locationX: value.location.x,
                                width: geo.size.width,
                                durationFrames: duration
                            )
                        )
                    }
            )
        }
        .frame(height: AppTheme.ComponentSize.previewScrubberHeight)
        .reviewAcceptanceProbe("preview.scrubber")
        .animation(.easeOut(duration: AppTheme.Anim.hover), value: isScrubbing)
        .animation(.easeOut(duration: AppTheme.Anim.hover), value: isScrubHovered)
        .onDisappear {
            if isScrubHovered {
                NSCursor.pop()
                isScrubHovered = false
            }
            if isScrubbing {
                finishScrub(at: playheadFrame)
            }
        }
    }

    // MARK: - Transport helpers

    private var playheadFrame: Int {
        isTimeline ? editor.playheadState.timelineFrame : editor.playheadState.sourceFrame
    }

    private var durationFrames: Int {
        editor.activePreviewDurationFrames
    }

    private func beginScrubIfNeeded() {
        guard !isScrubbing else { return }
        scrubWasPlaying = editor.isPlaying
        if scrubWasPlaying { editor.pause() }
        editor.isScrubbing = true
        isScrubbing = true
    }

    private func finishScrub(at frame: Int) {
        let shouldResume = scrubWasPlaying
        scrubWasPlaying = false
        isScrubbing = false
        editor.isScrubbing = false
        seekTo(frame, mode: .exact)
        if shouldResume { editor.resumePlayback() }
    }

    private func scrubFrame(locationX: CGFloat, width: CGFloat, durationFrames: Int) -> Int {
        guard width > 0 else { return 0 }
        let fraction = max(0, min(1, locationX / width))
        return Int(fraction * CGFloat(max(0, durationFrames)))
    }

    private func seekTo(_ frame: Int, mode: PreviewSeekMode = .exact) {
        if isTimeline {
            editor.seekToFrame(frame, mode: mode)
        } else {
            editor.seekSourceToFrame(frame, mode: mode)
        }
    }

    private func transportButton(_ systemName: String, label: LocalizedStringResource, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .frame(width: AppTheme.ComponentSize.previewControlWidth, height: AppTheme.ComponentSize.previewControlHeight)
                .hoverHighlight()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
        .reviewAcceptanceProbe("preview.transport." + systemName)
    }
}

// MARK: - Settings Presets

private enum ZoomPreset: CaseIterable {
    case twentyFivePercent, fiftyPercent, seventyFivePercent, fit, oneTwentyFivePercent, oneFiftyPercent, twoHundredPercent

    var label: String {
        switch self {
        case .twentyFivePercent: "25%"
        case .fiftyPercent: "50%"
        case .seventyFivePercent: "75%"
        case .fit: "Fit"
        case .oneTwentyFivePercent: "125%"
        case .oneFiftyPercent: "150%"
        case .twoHundredPercent: "200%"
        }
    }

    var value: CGFloat {
        switch self {
        case .twentyFivePercent: 0.25
        case .fiftyPercent: 0.50
        case .seventyFivePercent: 0.75
        case .fit: 1.0
        case .oneTwentyFivePercent: 1.25
        case .oneFiftyPercent: 1.50
        case .twoHundredPercent: 2.0
        }
    }
}

// MARK: - Hot-path subviews

private struct PreviewTimecodeText: View {
    @Environment(EditorViewModel.self) var editor
    let isTimeline: Bool
    let fps: Int
    let durationTimecode: String
    let showsDuration: Bool

    var body: some View {
        let frame = isTimeline ? editor.playheadState.timelineFrame : editor.playheadState.sourceFrame
        HStack(spacing: AppTheme.Spacing.none) {
            Text(formatTimecode(frame: frame, fps: fps))
                .foregroundStyle(AppTheme.Accent.timecodeColor)
            if showsDuration {
                Text(" / ")
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                Text(durationTimecode)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
        }
        .monospacedDigit()
        .interfaceFont(size: AppTheme.Typography.ui, design: .monospaced)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .background {
            if WorkspaceUIAcceptance.isRequested || MusicvideoHostFlowAcceptance.isRequested {
                AppRelaunchClickProbe(identifier: "preview.timecode", acceptanceText: String(frame))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct PreviewScrubProgress: View {
    struct Geometry {
        let size: CGSize
        let barHeight: CGFloat
        let thumbSize: CGFloat
    }

    @Environment(EditorViewModel.self) var editor
    let isTimeline: Bool
    let durationFrames: Int
    let geometry: Geometry

    var body: some View {
        let frame = isTimeline ? editor.playheadState.timelineFrame : editor.playheadState.sourceFrame
        let duration = durationFrames
        let progress = duration > 0 ? CGFloat(frame) / CGFloat(duration) : 0
        let g = geometry
        ZStack(alignment: .leading) {
            Capsule()
                .fill(AppTheme.Accent.primary)
                .frame(width: max(0, g.size.width * progress), height: g.barHeight)
            Circle()
                .fill(AppTheme.Text.primaryColor)
                .frame(width: g.thumbSize, height: g.thumbSize)
                .shadow(AppTheme.Shadow.handle)
                .position(x: g.size.width * progress, y: g.size.height / 2)
        }
    }
}
