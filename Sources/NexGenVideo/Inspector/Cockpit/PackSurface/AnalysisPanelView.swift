import AVFoundation
import Foundation
import SwiftUI

struct AnalysisRemeasurementPresentation: Equatable {
    let trackName: String
    let completedUnitCount: Int
    let totalUnitCount: Int

    static func current(
        execution: PipelinePhaseExecutionSnapshot?,
        dataRoot: URL?,
        fallbackTrackName: String
    ) -> Self? {
        guard let execution,
              execution.isRunning,
              execution.phase == "analysis",
              execution.stageID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
              let dataRoot,
              execution.projectRootPath == canonicalPath(dataRoot) else { return nil }
        let total = max(0, execution.totalUnitCount)
        let completed = min(max(0, execution.completedUnitCount), total)
        let source = execution.sourceFilename?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = fallbackTrackName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trackName: String
        if let source, !source.isEmpty {
            trackName = source
        } else {
            trackName = fallback.isEmpty ? "Assigned track" : fallback
        }
        return Self(
            trackName: trackName,
            completedUnitCount: completed,
            totalUnitCount: total
        )
    }

    private static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}

struct DeclarativePackSurfaceView: View {
    @Environment(EditorViewModel.self) private var editor
    @Environment(\.interfaceScale) private var interfaceScale
    let surface: CockpitSurfaceData
    /// Only the Production center copy answers Space; the sidebar can show the same surface at once.
    var ownsSpaceShortcut = false
    let onUnavailable: () -> Void

    private struct LoadedSurface: Sendable, Equatable {
        let document: PackSurfaceDocument
        let analysis: AnalysisSurfaceData?
        let sourceURL: URL?
        let waveform: [Float]?
    }

    private enum LoadState: Equatable {
        case idle
        case loading
        case loaded(LoadedSurface)
        case failed(CockpitError)
    }

    @State private var state: LoadState = .idle
    @State private var loadToken = 0
    @State private var selectedAnalysisSection: AnalysisSurfaceData.Section?
    @State private var analysisZoom = 1
    @State private var transport = AnalysisListeningTransport()

    var body: some View {
        VStack(spacing: AppTheme.Spacing.none) { content }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .task(id: editor.projectURL) {
                transport.reset()
                selectedAnalysisSection = nil
                analysisZoom = 1
                await load()
            }
            .onAppear {
                if ownsSpaceShortcut, hasListeningTransport { editor.analysisListening = transport }
            }
            .onDisappear {
                transport.reset()
                if editor.analysisListening === transport { editor.analysisListening = nil }
            }
            .onChange(of: editor.isPlaying) { _, playing in
                if playing { transport.pause() }
            }
            .onChange(of: selectedAnalysisSection) { _, section in
                transport.restartPosition = section?.start ?? 0
            }
            .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { notification in
                guard let item = notification.object as? AVPlayerItem else { return }
                transport.didPlayToEnd(item)
            }
            .onChange(of: editor.engineStateRevision) { _, _ in
                Task { await load(showProgress: false) }
            }
    }

    private var hasListeningTransport: Bool {
        surface.layout.contains { primitive in
            if case .beatTimeline = primitive { return true }
            return false
        }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .idle, .loading:
            centeredProgress()
        case .failed(let error):
            CockpitStateView.error(error, title: "Couldn't load \(surface.title.lowercased())",
                                   subject: "the pack surface",
                                   activePack: InstalledPack.named(editor.activePluginName),
                                   startProduction: { editor.startProduction() },
                                   isStarting: editor.productionStarting, hasProduction: editor.hasProductionPipeline) { Task { await load() } }
        case .loaded(let loaded):
            loadedPanel(loaded)
        }
    }

    private func loadedPanel(_ loaded: LoadedSurface) -> some View {
        VStack(spacing: AppTheme.Spacing.none) {
            loadedBody(loaded)
            if let analysis = loaded.analysis,
               let progress = AnalysisRemeasurementPresentation.current(
                execution: editor.pipelinePhaseExecution.snapshot,
                dataRoot: editor.workingRoot.flatMap { NativeCockpitReader.dataRoot(of: $0) },
                fallbackTrackName: analysis.trackName
            ) {
                remeasurementProgress(progress)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, AppTheme.Spacing.lg)
                    .padding(.vertical, AppTheme.Spacing.sm)
            }
        }
    }

    @ViewBuilder
    private func loadedBody(_ loaded: LoadedSurface) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                ForEach(Array(surface.layout.enumerated()), id: \.offset) { item in
                    primitiveView(item.element, loaded: loaded)
                }
                Text("Measured ground truth — read-only.")
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.mutedColor)
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func primitiveView(
        _ primitive: CockpitSurfacePrimitiveData,
        loaded: LoadedSurface
    ) -> some View {
        switch primitive {
        case .statRow(let items):
            let tiles = items.compactMap { statTile($0, loaded: loaded) }
            if !tiles.isEmpty { StatRow(tiles: tiles) }
        case .beatTimeline(
            let title,
            let durationField,
            let beatsField,
            let downbeatsField,
            let sectionsField,
            let sectionsVisibility
        ):
            let duration = loaded.document.number(at: durationField) ?? 0
            let beats = loaded.document.numbers(at: beatsField) ?? []
            let downbeats = loaded.document.numbers(at: downbeatsField) ?? []
            let sections = PackSurfaceSectionBinding.sections(
                document: loaded.document,
                field: sectionsField,
                visibility: sectionsVisibility,
                analysis: loaded.analysis
            )
            analysisStatus(loaded.analysis)
            if beats.isEmpty { degradedBanner(hasSections: loaded.analysis?.hasCanonicalStructure == true) }
            if duration.isFinite, duration > 0 {
                labelledBlock(title, detail: provenance(loaded.analysis, beats: beats, downbeats: downbeats)) {
                    listeningControls(loaded, duration: duration)
                    GeometryReader { geometry in
                        let scale = AnalysisTimelineScale(duration: duration, viewportWidth: geometry.size.width,
                            zoom: analysisZoom)
                        ScrollView(.horizontal) {
                            analysisLanes(loaded, scale: scale, beats: beats, downbeats: downbeats, sections: sections)
                        }
                    }
                    .frame(height: AppTheme.ComponentSize.analysisTimelineViewportHeight * interfaceScale)
                    if let selected = selectedAnalysisSection, sections.contains(selected) {
                        Text("\(selected.label ?? "Section \(selected.index + 1)") · \(PackSurfaceFormat.measuredTimecode(selected.start)) – \(PackSurfaceFormat.measuredTimecode(selected.end))")
                            .interfaceFont(size: AppTheme.Typography.ui)
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                            .background { acceptanceProbe("analysis.selection", value: selected.start) }
                    }
                }
            }
        case .sectionList(let title, let sectionsField, let visibility):
            let hierarchy = PackSurfaceSectionBinding.hierarchy(
                document: loaded.document,
                field: sectionsField,
                visibility: visibility,
                analysis: loaded.analysis
            )
            if !hierarchy.isEmpty {
                labelledBlock(
                    loaded.analysis?.hasNestedHierarchy == true ? "Structure hierarchy" : title,
                    detail: loaded.analysis.flatMap(structureProvenance)
                ) {
                    StructureHierarchyList(sections: hierarchy,
                        selectedSectionIndex: selectedAnalysisSection?.index,
                        onSelectSection: selectAnalysisSection)
                }
            }
        case .keyValue(let title, let items):
            let rows = items.compactMap { binding -> KeyValueRow? in
                guard let tile = statTile(binding, loaded: loaded), !tile.muted else { return nil }
                return KeyValueRow(label: tile.label, value: tile.value)
            }
            if !rows.isEmpty { PackSurfaceKeyValueList(title: title, rows: rows) }
        }
    }

    /// Transport row: play/pause, position readout, zoom. Seeking happens in the lanes below.
    private func listeningControls(_ loaded: LoadedSurface, duration: Double) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(spacing: AppTheme.Spacing.smMd) {
                Button { transport.toggle(editor: editor) } label: {
                    Image(systemName: transport.isPlaying ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.transport)
                .disabled(loaded.sourceURL == nil || transport.isPreparing)
                .accessibilityLabel(transport.isPlaying ? "Pause" : "Play")
                .help(transport.isPlaying ? "Pause" : "Play")
                .background {
                    acceptanceProbe("analysis.play", state: transport.isPlaying, value: transport.position)
                }
                Text("\(PackSurfaceFormat.mmss(transport.position)) / \(PackSurfaceFormat.mmss(duration))")
                    .monospacedDigit()
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .fixedSize()
                    .accessibilityLabel("\(PackSurfaceFormat.mmss(transport.position)) of \(PackSurfaceFormat.mmss(duration))")
                if transport.isPreparing { ProgressView().controlSize(.small) }
                Spacer(minLength: AppTheme.Spacing.sm)
                Stepper("Zoom: \(analysisZoom)×", value: $analysisZoom, in: 1...8)
                    .fixedSize()
                    .background { acceptanceProbe("analysis.zoom", value: Double(analysisZoom)) }
                ImageViewerButton(control: .fit) { analysisZoom = 1 }
                    .background { acceptanceProbe("analysis.fit") }
            }
            if loaded.sourceURL == nil {
                Text("Verified source unavailable.")
                    .foregroundStyle(AppTheme.Text.mutedColor)
            }
            if let failure = transport.failure {
                Text(failure).foregroundStyle(AppTheme.Status.errorColor)
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .background { acceptanceProbe("analysis.source", state: loaded.sourceURL != nil) }
    }

    /// Ruler, beat grid, waveform and energy on one time scale. A click or drag anywhere in them moves the
    /// playhead; the gesture reports x in the zoomed content, so the scroll offset never shifts the time.
    private func analysisLanes(
        _ loaded: LoadedSurface,
        scale: AnalysisTimelineScale,
        beats: [Double],
        downbeats: [Double],
        sections: [AnalysisSurfaceData.Section]
    ) -> some View {
        let duration = scale.duration
        let rulerHeight: CGFloat = AppTheme.Layout.rulerHeight * interfaceScale
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            AnalysisTimeRuler(scale: scale, height: rulerHeight, position: transport.position) { time in
                transport.seek(to: time)
            }
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                BeatTimeline(duration: duration, beats: beats, downbeats: downbeats,
                    sections: sections, selectedSectionIndex: selectedAnalysisSection?.index)
                    .reviewAcceptanceProbe("analysis.grid", text: "beats=\(beats.count);downbeats=\(downbeats.count);sections=\(sections.count)")
                if loaded.analysis?.durationS == duration, let waveform = loaded.waveform,
                   !waveform.isEmpty, waveform.allSatisfy({ $0.isFinite && (0...1).contains($0) }) {
                    AnalysisWaveformTimeline(samples: waveform)
                        .background { acceptanceProbe("analysis.waveform") }
                } else {
                    Text("Source waveform unavailable.")
                        .interfaceFont(size: AppTheme.Typography.metadata)
                        .foregroundStyle(AppTheme.Text.mutedColor)
                }
                if let analysis = loaded.analysis, analysis.durationS == duration,
                   let energy = analysis.measuredEnergy {
                    AnalysisEnergyTimeline(duration: duration, samples: energy,
                        selectedSection: selectedAnalysisSection)
                        .background { acceptanceProbe("analysis.energy") }
                } else {
                    Text("Measured energy unavailable.")
                        .interfaceFont(size: AppTheme.Typography.metadata)
                        .foregroundStyle(AppTheme.Text.mutedColor)
                }
            }
        }
        .frame(width: scale.contentWidth, alignment: .leading)
        .overlay {
            AnalysisPlayheadOverlay(x: scale.contentX(atTime: transport.position), rulerHeight: rulerHeight)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { movePlayhead(toContentX: $0.location.x, scale: scale, sections: nil) }
                .onEnded { movePlayhead(toContentX: $0.location.x, scale: scale, sections: sections) }
        )
        .help("Click or drag to move the playhead")
    }

    /// A lane click sets the playhead to the clicked time and, when the drag ends, selects the section there.
    private func movePlayhead(toContentX x: CGFloat, scale: AnalysisTimelineScale,
                              sections: [AnalysisSurfaceData.Section]?) {
        guard let time = scale.time(atContentX: x) else { return }
        transport.seek(to: time)
        if let sections {
            selectedAnalysisSection = BeatTimeline.section(atFraction: time / scale.duration,
                duration: scale.duration, sections: sections)
        }
    }

    @ViewBuilder
    private func acceptanceProbe(_ identifier: String, state: Bool? = nil, value: Double? = nil) -> some View {
        if WorkspaceUIAcceptance.isRequested {
            AppRelaunchClickProbe(identifier: identifier, acceptanceState: state, acceptanceValue: value)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
        }
    }

    /// Selecting a section in the structure list jumps the playhead to its start.
    private func selectAnalysisSection(_ section: AnalysisSurfaceData.Section) {
        guard section.start.isFinite, section.start >= 0 else { return }
        selectedAnalysisSection = section
        transport.seek(to: section.start)
    }

    private func statTile(
        _ binding: CockpitValueBindingData,
        loaded: LoadedSurface
    ) -> StatTile? {
        if binding.visibility == .whenCanonicalSections,
           loaded.analysis?.hasCanonicalStructure != true { return nil }

        let value: String?
        switch binding.format {
        case .text:
            value = loaded.document.string(at: binding.field)
        case .fileName:
            value = loaded.document.string(at: binding.field).map { ($0 as NSString).lastPathComponent }
        case .duration:
            value = loaded.document.number(at: binding.field).map(PackSurfaceFormat.mmss)
        case .bpm:
            if loaded.analysis?.hasBeatGrid == false {
                value = nil
            } else {
                value = loaded.document.number(at: binding.field).map { measured in
                    let factor = binding.factorField.flatMap {
                        loaded.document.number(at: $0)
                    } ?? 1
                    return "\(Int((measured * factor).rounded())) BPM"
                }
            }
        case .count:
            value = loaded.document.count(at: binding.field).map(String.init)
        }
        if binding.visibility == .whenPresent,
           value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false { return nil }
        let rendered = value.flatMap { $0.isEmpty ? nil : $0 }
        return StatTile(label: binding.label, value: rendered ?? "—", muted: rendered == nil)
    }

    @ViewBuilder
    private func analysisStatus(_ data: AnalysisSurfaceData?) -> some View {
        if let data {
            if !data.hasCanonicalStructure { structureBanner(data) }
            if data.requiresStructureReview { structureReviewBanner(data) }
            if !data.failedStageDiagnostics.isEmpty { stageDiagnosticsBanner(data) }
        }
    }

    private func structureBanner(_ data: AnalysisSurfaceData) -> some View {
        let detail = data.structureResolution?.detail
            ?? "This analysis predates structural confidence tracking. Re-run analysis before approval."
        return AnalysisProblemRow(
            consequence: AnalysisProblemWording.unresolvedStructure,
            details: [detail, AnalysisProblemWording.runAgain], probe: "analysis.structure.unresolved")
    }

    private func structureReviewBanner(_ data: AnalysisSurfaceData) -> some View {
        let detail = data.structureResolution?.detail ?? "Some boundaries have one acoustic detector source."
        return AnalysisProblemRow(
            consequence: AnalysisProblemWording.uncertainBoundaries,
            details: [detail, AnalysisProblemWording.checkBoundaries], probe: "analysis.structure.review")
    }

    /// Only failed stages. An unavailable analyzer or a partial result is a normal state and stays in Diagnostics.
    private func stageDiagnosticsBanner(_ data: AnalysisSurfaceData) -> some View {
        AnalysisProblemRow(
            consequence: AnalysisProblemWording.reducedEvidence,
            details: data.failedStageDiagnostics.map { "\($0.displayName): \($0.detail)" } + [AnalysisProblemWording.runAgain],
            probe: "analysis.diagnostics")
    }

    private func provenance(
        _ data: AnalysisSurfaceData?,
        beats: [Double],
        downbeats: [Double]
    ) -> String {
        var parts = ["measured"]
        if let source = data?.downbeatSource, !source.isEmpty { parts.append(source) }
        parts.append("\(beats.count) beats / \(downbeats.count) downbeats")
        return parts.joined(separator: " · ")
    }

    private func structureProvenance(_ data: AnalysisSurfaceData) -> String? {
        guard let resolution = data.structureResolution else { return nil }
        let method = resolution.method.replacingOccurrences(of: "_", with: " ")
        let segments = resolution.hierarchy?.segments.count ?? 0
        let phrases = resolution.hierarchy?.phrases.count ?? 0
        var parts = [method]
        if segments > 0 || phrases > 0 {
            parts.append("\(segments) segments")
            parts.append("\(phrases) phrases")
        }
        parts.append("\(resolution.candidateBoundaryCount) measured candidates")
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func labelledBlock<Content: View>(_ title: String, detail: String?,
                                              @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Text(title)
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                Spacer(minLength: 0)
                if let detail {
                    Text(detail)
                        .interfaceFont(size: AppTheme.Typography.metadata)
                        .foregroundStyle(AppTheme.Text.mutedColor)
                        .lineLimit(1)
                }
            }
            content()
        }
    }

    private func degradedBanner(hasSections: Bool) -> some View {
        AnalysisProblemRow(consequence: hasSections ? AnalysisProblemWording.noBeatGrid : AnalysisProblemWording.noBeatGridOrSections,
            details: [String(localized: "The track is rubato or beatless. Its key and duration are still usable.")])
    }

    private func remeasurementProgress(_ progress: AnalysisRemeasurementPresentation) -> some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            Text("Re-measuring \(progress.trackName)")
                .reviewAcceptanceProbe("analysis.remeasure", text: progress.trackName)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .lineLimit(2)
                .truncationMode(.middle)
            Text("The grid shows the previous analysis until this one finishes.")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
            if progress.totalUnitCount > 0 {
                HStack(spacing: AppTheme.Spacing.smMd) {
                    ProgressView(value: Double(progress.completedUnitCount), total: Double(progress.totalUnitCount))
                        .progressViewStyle(.linear)
                        .tint(AppTheme.Accent.timecodeColor)
                    Text(AgentStageProgress(completed: progress.completedUnitCount, total: progress.totalUnitCount)?.label ?? "")
                        .interfaceFont(size: AppTheme.Typography.metadata).monospacedDigit()
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                        .fixedSize()
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .multilineTextAlignment(.center)
        .padding(AppTheme.Spacing.md)
        .frame(maxWidth: AppTheme.ComponentSize.packSurfaceProgressMaxWidth)
        .reviewAcceptanceProbe("analysis.remeasure.progress")
        .background(AppTheme.Background.raisedColor)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
        )
        .allowsHitTesting(false)
    }

    private func centeredProgress() -> some View {
        VStack { Spacer(); ProgressView().controlSize(.small); Spacer() }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load(showProgress: Bool = true) async {
        guard let dir = editor.workingRoot else {
            state = .failed(.noProject)
            return
        }
        loadToken += 1
        let token = loadToken
        if showProgress {
            transport.reset()
            state = .loading
        }
        let surface = surface
        let loaded = await Task.detached { () -> LoadedSurface? in
            guard let root = NativeCockpitReader.dataRoot(of: dir) else { return nil }
            guard let url = PackSurfaceDataResolver.resolve(
                dataRoot: root,
                pattern: surface.dataFile
            ), let bytes = try? Data(contentsOf: url),
               let document = try? PackSurfaceDocument(data: bytes) else { return nil }
            let analysis = try? JSONDecoder().decode(AnalysisSurfaceData.self, from: bytes)
            let sourceURL = analysis?.verifiedSourceURL(dataRoot: root)
            let waveform: [Float]?
            if let sourceURL {
                waveform = await MediaVisualCache.loadOrGenerateWaveform(
                    url: sourceURL, expectedSourceSHA256: analysis?.songSHA256
                )
            } else {
                waveform = nil
            }
            return LoadedSurface(document: document, analysis: analysis, sourceURL: sourceURL, waveform: waveform)
        }.value
        guard token == loadToken else { return }
        guard let loaded else {
            transport.configure(analysis: nil, sourceURL: nil)
            transport.reset()
            state = .idle
            onUnavailable()
            return
        }
        // A different track or source stops listening and rewinds.
        transport.configure(analysis: loaded.analysis, sourceURL: loaded.sourceURL)
        if let selectedAnalysisSection, loaded.analysis?.sections.contains(selectedAnalysisSection) != true {
            self.selectedAnalysisSection = nil
        }
        state = .loaded(loaded)
    }
}

/// What an analysis problem means for the video, in one plain sentence; the recorded detail stays behind Details.
enum AnalysisProblemWording {
    static let unresolvedStructure = String(localized: "The song's sections are not settled yet, so the video cannot follow them.")
    static let uncertainBoundaries = String(localized: "Some section boundaries are uncertain, so cuts may miss where the song changes.")
    static let reducedEvidence = String(localized: "Part of the analysis could not run, so cuts rely on fewer measurements.")
    static let runAgain = String(localized: "Run the analysis again.")
    static let checkBoundaries = String(localized: "Check the uncertain boundaries before approval.")
    static let noBeatGrid = String(localized: "No steady beat was found, so the video cuts on sections, not on beats.")
    static let noBeatGridOrSections = String(localized: "No steady beat was found and the sections are not settled, so cuts cannot follow the song yet.")
}

/// The one analysis problem the song header names: a red glyph on a neutral chip and its consequence for the video.
/// A clean analysis has none, so normal states never show a warning (#1344).
enum AnalysisHeaderProblem: Equatable, Sendable {
    case noBeatGridOrSections, noBeatGrid, unresolvedStructure, uncertainBoundaries, reducedEvidence

    static func resolve(hasBeatGrid: Bool, canonicalStructure: Bool, needsReview: Bool, reducedEvidence: Bool) -> Self? {
        if !hasBeatGrid { return canonicalStructure ? .noBeatGrid : .noBeatGridOrSections }
        if !canonicalStructure { return .unresolvedStructure }
        if needsReview { return .uncertainBoundaries }
        return reducedEvidence ? .reducedEvidence : nil
    }

    var chipText: String {
        switch self {
        case .noBeatGridOrSections: String(localized: "No beat or sections")
        case .noBeatGrid: String(localized: "No steady beat")
        case .unresolvedStructure: String(localized: "Sections unresolved")
        case .uncertainBoundaries: String(localized: "Section boundaries uncertain")
        case .reducedEvidence: String(localized: "Analysis incomplete")
        }
    }

    var consequence: String {
        switch self {
        case .noBeatGridOrSections: String(localized: "Cuts cannot follow the song's beat or sections yet.")
        case .noBeatGrid: String(localized: "The video cuts on sections, not on beats.")
        case .unresolvedStructure: String(localized: "The video cannot follow the song's sections yet.")
        case .uncertainBoundaries: String(localized: "Some cuts may miss where the song changes.")
        case .reducedEvidence: String(localized: "Cuts rely on fewer measurements.")
        }
    }
}

/// A problem that degrades the video: a red glyph, the consequence for the video, and the recorded detail behind Details.
private struct AnalysisProblemRow: View {
    let consequence: String
    let details: [String]
    /// Reports the consequence; the toggle and the opened details have probes of their own.
    var probe: String?

    var body: some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Status.errorColor)
                .accessibilityLabel(String(localized: "Problem"))
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                consequenceText
                if !details.isEmpty {
                    DisclosureSection(String(localized: "Details"), probe: probe.map { $0 + ".details" }) {
                        ForEach(Array(details.enumerated()), id: \.offset) { item in
                            Text(item.element)
                                .interfaceFont(size: AppTheme.Typography.ui)
                                .foregroundStyle(AppTheme.Text.tertiaryColor)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                                .background {
                                    if let probe {
                                        ReviewAcceptanceProbe(identifier: "\(probe).detail.\(item.offset)", state: nil, text: item.element)
                                    }
                                }
                        }
                    }
                    .interfaceFont(size: AppTheme.Typography.ui)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(AppTheme.Spacing.md)
        .background(AppTheme.Background.raisedColor)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
        )
    }

    @ViewBuilder private var consequenceText: some View {
        let text = Text(consequence)
            .interfaceFont(size: AppTheme.Typography.ui)
            .foregroundStyle(AppTheme.Text.primaryColor)
            .fixedSize(horizontal: false, vertical: true)
        if let probe { text.reviewAcceptanceProbe(probe, text: consequence) } else { text }
    }
}
