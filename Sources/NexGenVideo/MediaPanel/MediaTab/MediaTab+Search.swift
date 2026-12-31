import AVFoundation
import SwiftUI

extension MediaTab {
    var trimmedSearchQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var searchResults: some View {
        let nameMatches = sortAndFilter(editor.mediaAssets)
        let eligible = MediaLibraryQuery(types: filterTypes, generatedOnly: filterAI).apply(to: editor.mediaAssets)
        let eligibleIDs = Set(eligible.map(\.id))
        let hasVisualCandidates = eligible.contains { $0.type == .video || $0.type == .image }
        let visualHits = self.visualHits.filter { eligibleIDs.contains($0.assetID) }
        let spokenHits = self.spokenHits.filter { eligibleIDs.contains($0.assetID) }
        let documentHits = documentSearch.hits.filter { eligibleIDs.contains($0.id) }
        let unavailableDocuments = documentSearch.unavailableIDs.intersection(eligibleIDs).count
        var seen: Set<String> = []
        let visibleVisualIDs = collapsedSearchSections.contains("Moments") ? [] : visualHits.map(\.assetID)
        let visibleSpokenIDs = collapsedSearchSections.contains("Spoken") ? [] : spokenHits.map(\.assetID)
        let visibleIDs = (visibleVisualIDs + visibleSpokenIDs + documentHits.map(\.id) + nameMatches.map(\.id))
            .filter { seen.insert($0).inserted }
        // The grid's height follows its width, so a scroller that takes width can keep the layout from settling.
        return ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
                if isSearchingContents {
                    Text("Searching contents…")
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .padding(AppTheme.Spacing.md)
                }
                if hasVisualCandidates,
                   let status = visualSearchResult?.status, status != .ready {
                    visualSearchNotice(status)
                }
                if !visualHits.isEmpty {
                    momentHeader("Moments", icon: "sparkle.magnifyingglass", count: visualHits.count, collapsible: true)
                    if !collapsedSearchSections.contains("Moments") {
                        resultsGrid { ForEach(visualHits.indices, id: \.self) { momentCard(visualHits[$0]) } }
                    }
                }
                if !spokenHits.isEmpty {
                    momentHeader("Spoken", icon: "waveform", count: spokenHits.count, collapsible: true)
                    if !collapsedSearchSections.contains("Spoken") {
                        VStack(spacing: AppTheme.Spacing.sm) {
                            ForEach(spokenHits.indices, id: \.self) { spokenRow(spokenHits[$0]) }
                        }
                        .padding(.bottom, AppTheme.Spacing.sm)
                    }
                }
                if !unavailableSpokenIDs.intersection(eligibleIDs).isEmpty {
                    Text("Some media has no searchable transcript. Spoken results include indexed speech only.")
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .padding(AppTheme.Spacing.md)
                        .reviewAcceptanceProbe("media.search.spoken-status", text: "incomplete")
                }
                if !documentHits.isEmpty {
                    momentHeader("Document Contents", icon: "doc.text.magnifyingglass", count: documentHits.count)
                    ForEach(documentHits) { hit in
                        if let asset = editor.mediaAssets.first(where: { $0.id == hit.id }) {
                            Button { editor.selectMediaAsset(asset) } label: {
                                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                                    Text(asset.libraryDisplayName)
                                        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                                    Text(hit.excerpt)
                                        .interfaceFont(size: AppTheme.Typography.ui)
                                        .foregroundStyle(AppTheme.Text.secondaryColor)
                                        .lineLimit(3)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(AppTheme.Spacing.md)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if unavailableDocuments > 0 {
                    Text("\(unavailableDocuments) documents could not be searched. Check file availability; content search supports documents up to 16 MB.")
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .padding(AppTheme.Spacing.md)
                }
                if !nameMatches.isEmpty {
                    momentHeader("Files", icon: "doc", count: nameMatches.count)
                    resultsGrid { ForEach(nameMatches) { fileCard($0) } }
                }
                if !isSearchingContents, visualHits.isEmpty, spokenHits.isEmpty, documentHits.isEmpty, nameMatches.isEmpty {
                    Text((!hasVisualCandidates || visualSearchResult?.status == .ready) && unavailableSpokenIDs.isEmpty && unavailableDocuments == 0
                         ? "No matches for “\(trimmedSearchQuery)”" : "No matches in the available search results.")
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                        .frame(maxWidth: .infinity)
                        .padding(.top, AppTheme.Spacing.xl)
                }
            }
            .padding(.top, AppTheme.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { publishOrderedIds(visibleIDs) }
        .onChange(of: visibleIDs) { _, ids in publishOrderedIds(ids) }
        .reviewAcceptanceProbe("media.search.results", text: isSearchingContents ? "searching" : "settled")
    }

    private func visualSearchNotice(_ status: SearchIndexCoordinator.QueryStatus) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text(VisualSearchPresentation.message(for: status))
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
            if VisualSearchPresentation.canRepeat(status) {
                Button("Retry Search", action: scheduleMomentSearch)
                    .buttonStyle(.capsule(.secondary))
                    .reviewAcceptanceProbe("media.search.retry-query")
            }
        }
        .padding(AppTheme.Spacing.md)
        .reviewAcceptanceProbe("media.search.visual-status", text: VisualSearchPresentation.code(for: status))
    }

    private func resultsGrid<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: CGFloat(thumbnailSize) * 1.4), spacing: AppTheme.Spacing.sm)],
            alignment: .leading,
            spacing: AppTheme.Spacing.md,
            content: content
        )
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.bottom, AppTheme.Spacing.md)
    }

    private func momentHeader(_ title: String, icon: String, count: Int, collapsible: Bool = false) -> some View {
        let isCollapsed = collapsedSearchSections.contains(title)
        return Button {
            guard collapsible else { return }
            withAnimation(.easeInOut(duration: AppTheme.Anim.transition)) {
                if isCollapsed { collapsedSearchSections.remove(title) }
                else { collapsedSearchSections.insert(title) }
            }
        } label: {
            HStack(spacing: AppTheme.Spacing.xs) {
                if collapsible {
                    Image(systemName: "chevron.down")
                        .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                        .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                }
                Image(systemName: icon)
                    .interfaceFont(size: AppTheme.Typography.ui)
                Text(title)
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                Text("\(count)")
                    .interfaceFont(size: AppTheme.Typography.ui).monospacedDigit()
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                Spacer()
            }
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .padding(.horizontal, AppTheme.Spacing.mdLg)
            .padding(.vertical, AppTheme.Spacing.sm)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!collapsible)
    }

    // MARK: - Rows

    private func momentCard(_ hit: VisualSearch.Hit) -> some View {
        let asset = editor.mediaAssets.first { $0.id == hit.assetID }
        let isImage = asset?.type == .image
        let range = hit.shotStart...max(hit.shotEnd, hit.shotStart + 0.1)
        // Stills drag as plain assets; a source segment is meaningless for them.
        let payload = isImage
            ? MediaTab.assetDragString(forAssetId: hit.assetID)
            : MediaTab.assetDragString(forAssetId: hit.assetID, segment: range)
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            momentThumb(asset, time: hit.time)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            Text(asset?.libraryDisplayName ?? "")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .lineLimit(1)
            if !isImage {
                Text("\(timecode(range.lowerBound))–\(timecode(range.upperBound))")
                    .interfaceFont(size: AppTheme.Typography.metadata).monospacedDigit()
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
            }
        }
        .draggable(payload) {
            momentThumb(asset, time: hit.time)
                .frame(width: AppTheme.ComponentSize.searchThumbnailWidth, height: AppTheme.ComponentSize.searchThumbnailHeight)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        }
        .onTapGesture { previewMoment(assetID: hit.assetID, atSeconds: range.lowerBound) }
        .reviewAcceptanceProbe("media.moment." + hit.assetID + "." + String(hit.shotStart),
            text: "\(hit.shotStart)...\(hit.shotEnd)")
    }

    @ViewBuilder
    private func momentThumb(_ asset: MediaAsset?, time: Double) -> some View {
        if asset?.type == .image {
            ZStack {
                Rectangle().fill(AppTheme.Background.overlayColor)
                if let thumb = asset?.thumbnail {
                    Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                }
            }
        } else {
            MomentThumbnail(url: asset?.url, time: time)
        }
    }

    private func spokenRow(_ hit: TranscriptSearch.Hit) -> some View {
        let asset = editor.mediaAssets.first { $0.id == hit.assetID }
        let range = hit.start...max(hit.end, hit.start + 0.1)
        let thumbW = CGFloat(thumbnailSize) * 1.4
        return HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
            MomentThumbnail(url: asset?.url, time: hit.start)
                .frame(width: thumbW, height: thumbW * 9 / 16)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                Text(hit.text)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .lineLimit(3)
                Text("\(asset?.libraryDisplayName ?? "") · \(timecode(hit.start))")
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .contentShape(Rectangle())
        .draggable(MediaTab.assetDragString(forAssetId: hit.assetID, segment: range)) {
            MomentThumbnail(url: asset?.url, time: hit.start)
                .frame(width: AppTheme.ComponentSize.searchThumbnailWidth, height: AppTheme.ComponentSize.searchThumbnailHeight)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        }
        .onTapGesture { previewMoment(assetID: hit.assetID, atSeconds: range.lowerBound) }
        .reviewAcceptanceProbe("media.spoken." + hit.assetID + "." + String(hit.start), text: hit.text)
    }

    private func fileCard(_ asset: MediaAsset) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            ZStack {
                Rectangle().fill(AppTheme.Background.overlayColor)
                if let thumb = asset.thumbnail {
                    Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: asset.type.sfSymbolName)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                }
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            Text(asset.libraryDisplayName)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .lineLimit(1)
        }
        .draggable(dragPayload(for: asset)) { dragPreview(for: asset) }
        .onTapGesture { editor.selectMediaPanelItem(asset.id, modifiers: NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags) }
        .background {
            if WorkspaceUIAcceptance.isRequested {
                AppRelaunchClickProbe(identifier: "media.search-result.\(asset.id)")
                    .allowsHitTesting(false)
            }
        }
    }

    private func previewMoment(assetID: String, atSeconds seconds: Double) {
        guard let asset = editor.mediaAssets.first(where: { $0.id == assetID }) else { return }
        editor.selectMediaAsset(asset, atSourceFrame: secondsToFrame(seconds: seconds, fps: editor.timeline.fps))
    }

    private func timecode(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: - Query execution

    func scheduleMomentSearch() {
        momentSearchTask?.cancel()
        let query = trimmedSearchQuery
        visualHits = []
        visualSearchResult = nil
        spokenHits = []
        unavailableSpokenIDs = []
        documentSearch = DocumentContentSearch.Result()
        isSearchingContents = !query.isEmpty
        guard !query.isEmpty else { return }
        let eligible = MediaLibraryQuery(types: filterTypes, generatedOnly: filterAI).apply(to: editor.mediaAssets)
        let eligibleIDs = Set(eligible.map(\.id))
        let assets = eligible
            .filter { SearchIndexCoordinator.wantsTranscript($0) }
            .map { (id: $0.id, url: $0.url) }
        let documents = eligible.filter { $0.type == .document }
            .map { DocumentContentSearch.Source(id: $0.id, url: $0.url) }
        let coordinator = editor.searchIndex
        let projectRoot = editor.workingRoot
        let projectGeneration = editor.openWorkingCopyGeneration
        let taskID = UUID()
        coordinator.momentQueryTaskObserver?(taskID, query, projectRoot, projectGeneration, false)
        momentSearchTask = Task {
            defer { coordinator.momentQueryTaskObserver?(taskID, query, projectRoot, projectGeneration, true) }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            async let documentMatches = DocumentContentSearch.search(query: query, sources: documents)
            async let spokenMatches = TranscriptSearch.resultAsync(query: query, assets: assets)
            let visual = await coordinator.searchResult(query: query, within: eligibleIDs)
            let spoken = await spokenMatches
            let foundDocuments = await documentMatches
            await coordinator.momentQueryPublicationBarrier?(taskID, query, projectRoot, projectGeneration, visual)
            guard !Task.isCancelled, editor.workingRoot == projectRoot,
                  editor.openWorkingCopyGeneration == projectGeneration else { return }
            visualHits = visual.hits
            visualSearchResult = visual
            spokenHits = spoken.hits
            unavailableSpokenIDs = spoken.unavailableAssetIDs
            documentSearch = foundDocuments
            isSearchingContents = false
        }
    }
}

/// Async frame thumbnail for a search hit.
private struct MomentThumbnail: View {
    let url: URL?
    let time: Double
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Rectangle().fill(AppTheme.Background.overlayColor)
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            }
        }
        .task(id: "\(url?.path ?? "")@\(time)") {
            guard let url else { return }
            image = await Self.thumbnail(url: url, time: time)
        }
    }

    private static func thumbnail(url: URL, time: Double) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        guard (try? await asset.loadTracks(withMediaType: .video).first) != nil else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        let tolerance = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let cmTime = CMTime(seconds: time, preferredTimescale: 600)
        return try? await generator.image(at: cmTime).image
    }
}
