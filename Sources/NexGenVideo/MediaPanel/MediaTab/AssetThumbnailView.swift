import SwiftUI

/// The 16:9 grid thumbnail of the media library, shared by library assets and Storyboard sketches.
struct AssetThumbnailFrame<Content: View>: View {
    var fill: Color = AppTheme.Background.overlayColor
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            Rectangle().fill(fill)
            content()
        }
        .aspectRatio(AppTheme.MediaPanel.thumbnailAspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
    }
}

struct AssetThumbnailView: View {
    let asset: MediaAsset
    var onMoveToFolderMenu: AnyView? = nil
    var isListRow = false

    @Environment(EditorViewModel.self) var editor
    @Environment(\.projectPalette) private var palette
    @State private var isRenaming = false
    @FocusState private var isRenameFieldFocused: Bool
    @State private var renameDraft = ""
    @State private var isHovering = false

    var body: some View {
        Group {
            if isListRow { listContent }
            else { gridContent }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(count: 1) {
            handleTap()
        }
        .background {
            ContextClickActivation {
                guard !isSwapDimmed else { return }
                editor.activateMediaContext(asset)
            }
        }
        .contextMenu { contextMenuItems }
        .opacity(isSwapDimmed ? AppTheme.Opacity.muted : AppTheme.Opacity.opaque)
        .allowsHitTesting(!isSwapDimmed)
        .accessibilityElement(children: isRenaming ? .contain : .ignore)
        .accessibilityLabel(asset.libraryDisplayName)
        .accessibilityValue(accessibilityStatus)
        .accessibilityAddTraits(isRenaming ? [] : .isButton)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction {
            guard !isRenaming, !isSwapDimmed else { return }
            handleTap()
        }
        .accessibilityActions {
            if !isRenaming && !isSwapPickMode {
                Button("Rename") { beginRename() }
                if !asset.isGenerating && editor.agentService.canAttachTaskReference {
                    Button("Add to Task") { editor.agentService.attachMention(for: asset) }
                }
            }
        }
        .reviewAcceptanceProbe("media.asset.\(asset.id)", text: asset.libraryDisplayName)
        .disabled(isSwapDimmed)
    }

    private var accessibilityStatus: String {
        var parts = [asset.type.trackLabel]
        if showsDurationBadge { parts.append(formatDuration(asset.duration)) }
        if asset.isGenerating { parts.append(asset.generatingLabel) }
        else if case .failed = asset.generationStatus { parts.append("Failed") }
        else if isMissing { parts.append("Offline") }
        if asset.isGenerated && !asset.isGenerating { parts.append("AI Generated") }
        if isOnTimeline { parts.append("On timeline") }
        return parts.joined(separator: ", ")
    }

    private var gridContent: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            AssetThumbnailFrame { thumbnailContent }
            .overlay(alignment: .topLeading) { thumbnailBadges }
            .overlay(alignment: .topTrailing) { hoverActions }
            .overlay(alignment: .bottomTrailing) { durationOverlay }
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            )
            .onHover { hovering in
                withAnimation(.easeOut(duration: AppTheme.Anim.quick)) { isHovering = hovering }
            }

            if isOnTimeline {
                Capsule()
                    .fill(Color(nsColor: asset.type.themeColor))
                    .frame(height: AppTheme.BorderWidth.thick)
            }

            assetName
        }
    }

    private var assetName: some View {
        ZStack(alignment: .leading) {
            if isRenaming {
                TextField("Name", text: $renameDraft)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .textFieldStyle(.plain)
                    .lineLimit(1)
                    .focused($isRenameFieldFocused)
                    .onSubmit { commitRename() }
                    .onChange(of: isRenameFieldFocused) { _, focused in
                        if !focused { commitRename() }
                    }
                    .onExitCommand { isRenaming = false }
            } else {
                Text(asset.libraryDisplayName)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(isSelected ? AppTheme.Text.primaryColor : AppTheme.Text.secondaryColor)
                    .onTapGesture(count: 2) { beginRename() }
            }
        }
        .padding(.horizontal, AppTheme.Spacing.xs)
        .padding(.vertical, AppTheme.Spacing.xxs)
        .reviewAcceptanceProbe("media.rename." + asset.id, text: isRenaming ? renameDraft : asset.libraryDisplayName)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .fill(isRenaming ? AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.faint) : AppTheme.Background.clearColor)
        )
    }

    private var listContent: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            thumbnailContent
                .frame(width: AppTheme.IconSize.xl, height: AppTheme.IconSize.xl)
                .clipped()
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                assetName
                if asset.libraryDisplayName != asset.userFacingFilename {
                    Text(asset.userFacingFilename)
                        .interfaceFont(size: AppTheme.Typography.metadata)
                        .foregroundStyle(AppTheme.Text.mutedColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isMissing {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(AppTheme.Status.errorColor)
                    .accessibilityLabel("Offline")
            }
            if asset.isGenerated {
                Image(systemName: "sparkles")
                    .foregroundStyle(AppTheme.Text.mutedColor)
                    .accessibilityLabel("AI Generated")
            }
            Text(asset.type.trackLabel)
                .interfaceFont(size: AppTheme.Typography.metadata)
                .foregroundStyle(AppTheme.Text.mutedColor)
        }
        .padding(AppTheme.Spacing.sm)
        .background(isSelected ? borderColor.opacity(AppTheme.Opacity.faint) : AppTheme.Background.clearColor)
        .overlay(alignment: .leading) {
            if isSelected {
                Rectangle().fill(borderColor).frame(width: AppTheme.BorderWidth.thick)
            }
        }
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        let ids = contextTargetIds
        if let onMoveToFolderMenu {
            onMoveToFolderMenu
            Divider() // app-theme: native-menu-divider
        }
        if ids.count == 1, ids.first == asset.id {
            if isMissing {
                Button("Relink…") { editor.presentRelinkPanel(for: asset) }
                Divider() // app-theme: native-menu-divider
            }
            Button("Rename") { beginRename() }
            AIEditMenu(asset: asset)
            if asset.type == .video, asset.hasAudio {
                Button("Extract Audio…") {
                    editor.beginAudioExtraction(from: asset.id)
                }
                .disabled(!editor.canExtractAudio(from: asset))
            }
            Divider() // app-theme: native-menu-divider
        }
        Button(ids.count > 1 ? "Add Selected Media to Task" : "Add to Task") {
            for target in editor.mediaAssets where ids.contains(target.id) {
                editor.agentService.attachMention(for: target)
            }
        }
        .disabled(!editor.agentService.canAttachTaskReference
            || editor.mediaAssets.contains { ids.contains($0.id) && $0.isGenerating })
        Button("Reveal in Finder") { revealInFinder(ids: ids) }
        Button("Copy Path") { copyPaths(ids: ids) }
        Divider() // app-theme: native-menu-divider
        Button(editor.selectedFolderIds.count + ids.count > 1 ? "Delete Selected Items" : "Delete", role: .destructive) { deleteAssets(ids: ids) }
    }

    private var contextTargetIds: [String] {
        if editor.selectedMediaAssetIds.contains(asset.id) {
            return editor.mediaAssets
                .filter { editor.selectedMediaAssetIds.contains($0.id) }
                .map(\.id)
        }
        return [asset.id]
    }

    private func revealInFinder(ids: [String]) {
        let urls = editor.mediaAssets
            .filter { ids.contains($0.id) }
            .map(\.url)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func copyPaths(ids: [String]) {
        let paths = editor.mediaAssets
            .filter { ids.contains($0.id) }
            .map(\.url.path)
        guard !paths.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(paths.joined(separator: "\n"), forType: .string)
    }

    private func deleteAssets(ids: [String]) {
        editor.selectedMediaAssetIds = Set(ids)
        editor.deleteMediaSelection()
    }

    private var thumbnailContent: some View {
        Group {
            if asset.isGenerating {
                ZStack {
                    if let image = generatingReferenceImage {
                        AppTheme.Background.clearColor
                            .overlay { Image(nsImage: image).resizable().scaledToFill().blur(radius: 12) }
                            .clipped()
                        AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.strong)
                    }
                    GeneratingOverlay(label: asset.generatingLabel)
                }
                .clipped()
            } else if case .failed(let error) = asset.generationStatus {
                failedThumbnail(error: error)
            } else if isMissing {
                missingThumbnail
            } else if let thumbnail = asset.thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: asset.type.sfSymbolName)
                    .interfaceFont(size: AppTheme.Typography.title)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
            }
        }
    }

    private var generatingReferenceImage: NSImage? {
        guard let input = asset.generationInput else { return nil }
        let refIds = (input.imageURLAssetIds ?? []) + (input.referenceImageAssetIds ?? [])
        for id in refIds {
            guard let ref = editor.mediaAssets.first(where: { $0.id == id }), ref.type == .image else { continue }
            if let image = ref.thumbnail ?? NSImage(contentsOf: ref.url) {
                return image
            }
        }
        return nil
    }

    @ViewBuilder
    private var thumbnailBadges: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            if asset.isGenerated && !asset.isGenerating {
                sourceBadge
            }
        }
        .padding(AppTheme.Spacing.xs)
    }

    @ViewBuilder
    private var durationOverlay: some View {
        if showsDurationBadge {
            durationBadge.padding(AppTheme.Spacing.xs)
        }
    }

    @ViewBuilder
    private var hoverActions: some View {
        if isHovering && !asset.isGenerating && !isSwapPickMode {
            Button { editor.agentService.attachMention(for: asset) } label: {
                Image(systemName: "bubble.left")
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .frame(width: AppTheme.IconSize.smMd, height: AppTheme.IconSize.smMd)
            }
            .buttonStyle(.plain)
            .background(AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.strong), in: .circle)
            .overlay(Circle().strokeBorder(AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.muted), lineWidth: AppTheme.BorderWidth.hairline))
            .padding(AppTheme.Spacing.xs)
            .transition(.opacity)
            .help("Add to task")
            .accessibilityLabel("Add \(asset.libraryDisplayName) to task")
            .disabled(!editor.agentService.canAttachTaskReference)
        }
    }

    private var sourceBadge: some View {
        Text("AI")
            .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
            .foregroundStyle(AppTheme.aiGradient)
            .padding(.horizontal, AppTheme.Spacing.sm)
            .padding(.vertical, AppTheme.Spacing.xxs)
            .background(AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.prominent), in: .capsule)
    }

    private var durationBadge: some View {
        Text(formatDuration(asset.duration))
            .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.medium)
            .foregroundStyle(AppTheme.Text.primaryColor)
            .monospacedDigit()
            .padding(.horizontal, AppTheme.Spacing.sm)
            .padding(.vertical, AppTheme.Spacing.xxs)
            .background(.ultraThinMaterial, in: .capsule)
    }

    private func failedThumbnail(error: String) -> some View {
        VStack(spacing: AppTheme.Spacing.xxs) {
            Image(systemName: "exclamationmark.triangle.fill")
                .interfaceFont(size: AppTheme.Typography.reading)
                .foregroundStyle(AppTheme.Status.errorColor.opacity(AppTheme.Opacity.prominent))
            Text("Failed")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.secondaryColor)
            Text(error)
                .interfaceFont(size: AppTheme.Typography.metadata)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .truncationMode(.tail)
                .padding(.horizontal, AppTheme.Spacing.xs)
        }
        .help(error)
    }

    private var missingThumbnail: some View {
        VStack(spacing: AppTheme.Spacing.xxs) {
            Image(systemName: "exclamationmark.triangle.fill")
                .interfaceFont(size: AppTheme.Typography.reading)
                .foregroundStyle(AppTheme.Status.errorColor)
            Text("Media Offline")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.secondaryColor)
        }
        .help("NexGenVideo couldn't load this source file. It may be missing, on an ejected drive, or unreadable.")
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds)
        let m = total / 60
        let s = total % 60
        return String(format: "%02d:%02d", m, s)
    }

    private var isSelected: Bool {
        editor.selectedMediaAssetIds.contains(asset.id)
    }

    private var isSwapPickMode: Bool {
        editor.pendingSwapClipId != nil
    }

    private var isSwapCompatible: Bool {
        editor.isAssetCompatibleWithPendingSwap(asset)
    }

    private var isSwapDimmed: Bool {
        isSwapPickMode && !isSwapCompatible
    }

    private var isSwapPickHighlighted: Bool {
        isSwapPickMode && isSwapCompatible && isHovering
    }

    private var isMissing: Bool {
        // Generating/downloading/failed assets have their own states — not "offline".
        guard case .none = asset.generationStatus else { return false }
        return editor.isMediaOffline(asset.id)
    }

    private var borderColor: Color {
        if isMissing { return AppTheme.Status.errorColor }
        if isSwapPickMode { return isSwapPickHighlighted ? AppTheme.Accent.primary : AppTheme.Background.clearColor }
        guard isSelected else { return AppTheme.Background.clearColor }
        return editor.activePreviewTab == .timeline ? AppTheme.Text.mutedColor : palette.accent
    }

    private var borderWidth: CGFloat {
        if isSwapPickMode { return isSwapPickHighlighted ? AppTheme.BorderWidth.thick : 0 }
        return (isMissing || isSelected) ? AppTheme.BorderWidth.thick : 0
    }

    private var showsDurationBadge: Bool {
        (asset.type == .video || asset.type == .audio) && asset.duration > 0
    }

    private var isOnTimeline: Bool {
        editor.timeline.tracks.contains { track in
            track.clips.contains { $0.mediaRef == asset.id }
        }
    }

    private func beginRename() {
        renameDraft = asset.libraryDisplayName
        isRenaming = true
        isRenameFieldFocused = true
    }

    private func commitRename() {
        guard isRenaming else { return }
        let trimmed = renameDraft.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty && trimmed != asset.libraryDisplayName {
            editor.renameMediaAsset(id: asset.id, name: trimmed)
        }
        isRenaming = false
    }

    private func handleTap() {
        if isSwapPickMode {
            editor.completeMediaSwap(with: asset)
            return
        }

        editor.selectMediaPanelItem(asset.id, modifiers: NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags)
    }
}
