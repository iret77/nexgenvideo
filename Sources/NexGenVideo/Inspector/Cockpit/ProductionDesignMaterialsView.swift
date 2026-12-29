import ImageIO
import NexGenEngine
import SwiftUI

struct ProductionDesignMaterialsView: View {
    @Environment(EditorViewModel.self) private var editor
    @State private var snapshot: Snapshot?
    @State private var failure: String?
    @State private var loading = false
    @State private var generation = 0
    @State private var snapshotHome: URL?
    @State private var fullDesignExpanded = false

    private struct Snapshot: Sendable {
        let summary: ProductionDesignSummary
        let analysis: AnalysisSurfaceData?
        let source: URL?
        var waveform: [Float]?
        let images: [ProductionImage]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                if loading { ProgressView().controlSize(.small) }
                if let failure {
                    Text(failure).foregroundStyle(AppTheme.Status.errorColor)
                    Button("Reload Production Design") { Task { await load() } }.buttonStyle(InlineActionButtonStyle())
                } else if let snapshot {
                    ProductionDesignSummaryView(summary: snapshot.summary, analysis: snapshot.analysis,
                                                waveform: snapshot.waveform, images: snapshot.images,
                                                expanded: $fullDesignExpanded)
                    ProductionStyleReviewView()
                } else if let work = editor.phaseWork(for: "production_design") {
                    PhaseWorkingView(work: work)
                } else if !loading {
                    CockpitStateView.empty(icon: "paintpalette", title: "No Production Design yet",
                        message: "Review the visual references, lighting and color script here when Production Design is prepared.")
                }
            }.padding(AppTheme.Spacing.lg).frame(maxWidth: .infinity, alignment: .leading)
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .task(id: "\(editor.workingRoot?.path ?? ""):\(editor.engineStateRevision)") { await load() }
    }

    private func load() async {
        generation += 1
        let token = generation, home = editor.workingRoot
        loading = true; failure = nil
        if snapshotHome != home { snapshot = nil; fullDesignExpanded = false }
        defer { if token == generation { loading = false } }
        guard let home, let root = DataRootResolver.dataRoot(of: home) else {
            snapshot = nil
            failure = home == nil ? nil : "The project data is unavailable. Reopen the project before reviewing its design."
            return
        }
        do {
            _ = try ProjectPackGate.requireLiveMutation(projectURL: home, declaredPack: editor.declaredPluginName,
                declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
            var value = try await Task.detached(priority: .userInitiated) {
                guard FileManager.default.fileExists(atPath: root.appendingPathComponent(PipelineLayout.productionDesignFile).path) else { return Snapshot?.none }
                let designURL = try ProjectLocalFile.resolve(PipelineLayout.productionDesignFile, dataRoot: root)
                let design = try YAMLCoding.decode(ProductionDesign.self, from: designURL)
                let files = design.refs.enumerated().map { ("Reference \($0.offset + 1)", $0.element.path) }
                    + (design.lightingAnchor.isEmpty ? [] : [("Lighting anchor", design.lightingAnchor)])
                let images = try files.enumerated().map { index, file -> ProductionImage in
                    let bytes = try Data(contentsOf: ProjectLocalFile.resolve(file.1, dataRoot: root))
                    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                          CGImageSourceCreateThumbnailAtIndex(source, 0, [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceThumbnailMaxPixelSize: 256,
                          ] as CFDictionary) != nil else { throw ToolError("A Production Design image cannot be decoded. Replace it before visual review.") }
                    return ProductionImage(id: "production-design.\(index)", home: home, root: root, path: file.1,
                                           title: file.0, group: "production_design", sha256: FileDigest.sha256(of: bytes))
                }
                let verified = TreatmentDocumentReader.verifiedAnalysis(dataRoot: root)
                return Snapshot(summary: ProductionDesignSummary.make(design: design, sections: verified?.analysis.sections ?? []),
                                analysis: verified?.analysis, source: verified?.source, waveform: nil, images: images)
            }.value
            if let analysis = value?.analysis, let source = value?.source {
                value?.waveform = await MediaVisualCache.loadOrGenerateWaveform(url: source, expectedSourceSHA256: analysis.songSHA256)
            }
            guard token == generation, editor.workingRoot == home, !Task.isCancelled else { return }
            snapshot = value
            snapshotHome = home
        } catch {
            guard token == generation, editor.workingRoot == home, !Task.isCancelled else { return }
            snapshot = nil; failure = error.localizedDescription
        }
    }
}

/// The Production Design "Design" view: medium and look, song spine with one color line per section,
/// the reference images beside it and, below both, the full texts behind "Full design".
struct ProductionDesignSummaryView: View {
    let summary: ProductionDesignSummary
    let analysis: AnalysisSurfaceData?
    let waveform: [Float]?
    let images: [ProductionImage]
    @Binding var expanded: Bool
    @State private var width: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text(summary.medium)
                    .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                    .reviewAcceptanceProbe("production-design.medium", text: summary.medium)
                if let look = summary.look {
                    Text(look)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.primaryColor)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: AppTheme.ComponentSize.treatmentReadingMaxWidth, alignment: .leading)
                        .reviewAcceptanceProbe("production-design.look", text: look)
                }
            }
            columns
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    @ViewBuilder
    private var columns: some View {
        let side = AppTheme.ComponentSize.treatmentMediaColumnWidth
        let isWide = width >= side + AppTheme.Spacing.xl + AppTheme.ComponentSize.treatmentStoryColumnMinWidth
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
            if isWide {
                HStack(alignment: .top, spacing: AppTheme.Spacing.xl) {
                    if showsSpine || showsColors {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) { songAndColor }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    references(columns: min(3, max(2, images.count))).frame(width: side, alignment: .leading)
                }
            } else {
                songAndColor
                references(columns: 3)
            }
            fullDesign(fillsWidth: isWide)
        }
    }

    private var showsSpine: Bool { analysis.map { SongSpineView.shows($0) } ?? false }
    private var showsColors: Bool { summary.rows.contains { $0.line != nil } }

    @ViewBuilder
    private var songAndColor: some View {
        if let analysis, showsSpine {
            SongSpineView(analysis: analysis, waveform: waveform, probe: "production-design.spine")
        }
        if showsColors {
            InspectorSection("Color script") {
                StructureHierarchyList(
                    sections: summary.rows.map {
                        AnalysisSurfaceData.HierarchySection(id: $0.section.index, section: $0.section, segments: [])
                    },
                    beatLines: Dictionary(summary.rows.map { ($0.section.index, $0.line ?? "") }, uniquingKeysWith: { first, _ in first }),
                    probePrefix: "production-design.color")
            }
        }
    }

    private func references(columns: Int) -> some View {
        InspectorSection("References") {
            if images.isEmpty {
                Text("No reference images in the design yet.")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .reviewAcceptanceProbe("production-design.references.empty")
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: AppTheme.Spacing.md, alignment: .top), count: columns),
                          alignment: .leading, spacing: AppTheme.Spacing.md) {
                    ForEach(images) { image in
                        ProductionImageThumbnail(image: image, images: images, backLabel: "Production Design",
                                                 probe: "production-design.image." + image.id, fitsColumn: true, showsLabel: false)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func fullDesign(fillsWidth: Bool) -> some View {
        if !summary.document.isEmpty {
            DisclosureSection("Full design", probe: "production-design.full", isExpanded: $expanded) {
                MarkdownDocumentView(text: summary.document, sections: analysis?.sections ?? [],
                                     factSections: summary.colorSections, factSectionsHeading: "Color script",
                                     probePrefix: "production-design.document",
                                     stripsInternalMarkers: true, fillsWidth: fillsWidth)
            }
        }
    }
}

/// The scannable front of the Production Design: medium, one sentence of look and each song section's whole
/// color-script entry as one line (entries open with a short time-of-day sentence).
struct ProductionDesignSummary: Equatable, Sendable {
    struct Row: Equatable, Sendable, Identifiable {
        let section: AnalysisSurfaceData.Section
        let line: String?
        var id: Int { section.index }
    }

    let medium: String
    let look: String?
    let rows: [Row]
    /// Style description, the whole color script in song order, reference notes and notes, markers removed.
    let document: String
    /// The color-script labels in `document` that name exactly one song section.
    var colorSections: [String: AnalysisSurfaceData.Section] = [:]

    static func make(design: ProductionDesign, sections: [AnalysisSurfaceData.Section]) -> Self {
        let song = sections
            .filter { $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start }
            .sorted { ($0.start, $0.index) < ($1.start, $1.index) }
        let keys = colorScriptKeys(Array(design.colorScript.keys), sections: song)
        let rows = song.map { section in
            Row(section: section, line: keys[section.index].flatMap { design.colorScript[$0] }
                .flatMap { entry in
                    let line = TreatmentDisplayText.plain(TreatmentDisplayText.withoutRoleLabels(entry))
                    return line.isEmpty ? nil : line
                })
        }
        var ordered: [String] = []
        for section in song { if let key = keys[section.index], !ordered.contains(key) { ordered.append(key) } }
        ordered += design.colorScript.keys.filter { !ordered.contains($0) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        func label(_ key: String) -> String {
            let matched = song.filter { keys[$0.index] == key }
            let unique = matched.count == 1 && song.filter { $0.label == matched[0].label }.count == 1
            let text = unique ? (matched[0].label ?? key) : key.replacingOccurrences(of: "_", with: " ")
            let plain = text.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespaces)
            return plain.prefix(1).uppercased() + plain.dropFirst()
        }
        var parts: [String] = []
        let style = cleaned(design.visualMediumNotes)
        if !style.isEmpty { parts.append("## Style\n\n" + style) }
        var colorSections: [String: AnalysisSurfaceData.Section] = [:]
        let colors = ordered.compactMap { key -> String? in
            let value = oneLine(design.colorScript[key] ?? "")
            guard !value.isEmpty else { return nil }
            let matched = song.filter { keys[$0.index] == key }
            if matched.count == 1 { colorSections[label(key)] = matched[0] }
            return "**\(label(key)):** \(value)"
        }
        let labels = ordered.filter { !oneLine(design.colorScript[$0] ?? "").isEmpty }.map(label)
        for name in Set(labels) where labels.filter({ $0 == name }).count > 1 { colorSections[name] = nil }
        if !colors.isEmpty { parts.append("## Color script\n\n" + colors.joined(separator: "\n")) }
        let notes = design.refs.enumerated().compactMap { index, reference -> String? in
            let value = oneLine(reference.note)
            return value.isEmpty ? nil : "**Reference \(index + 1):** \(value)"
        }
        if !notes.isEmpty { parts.append("## References\n\n" + notes.joined(separator: "\n")) }
        let general = cleaned(design.notes ?? "")
        if !general.isEmpty { parts.append("## Notes\n\n" + general) }

        return Self(medium: design.visualMedium.rawValue.replacingOccurrences(of: "_", with: " ").capitalized,
                    look: TreatmentDisplayText.firstSentence(TreatmentDisplayText.withoutRoleLabels(design.visualMediumNotes)),
                    rows: rows, document: parts.joined(separator: "\n\n"), colorSections: colorSections)
    }

    /// The color-script key for each song section index: the section's label, with its occurrence number when the
    /// label repeats ("chorus_2"), matched case-, space- and underscore-insensitively.
    static func colorScriptKeys(_ keys: [String], sections: [AnalysisSurfaceData.Section]) -> [Int: String] {
        var byName: [String: String] = [:]
        for key in keys.sorted() {
            let name = normalized(key)
            if !name.isEmpty, byName[name] == nil { byName[name] = key }
        }
        let names = sections.map { $0.label.map(normalized) ?? "" }
        var seen: [String: Int] = [:]
        var result: [Int: String] = [:]
        for (section, name) in zip(sections, names) where !name.isEmpty {
            let occurrence = (seen[name] ?? 0) + 1
            seen[name] = occurrence
            let numbered = "\(name) \(occurrence)"
            let candidates = names.filter { $0 == name }.count > 1 ? [numbered, name] : [name, numbered]
            if let key = candidates.lazy.compactMap({ byName[$0] }).first { result[section.index] = key }
        }
        return result
    }

    private static func normalized(_ value: String) -> String {
        let words = value.lowercased().replacingOccurrences(of: #"[_\-]+"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.replacingOccurrences(of: #"([^\d\s])(\d+)$"#, with: "$1 $2", options: .regularExpression)
    }

    private static func cleaned(_ text: String) -> String {
        TreatmentDisplayText.clean(TreatmentDisplayText.withoutRoleLabels(text)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func oneLine(_ text: String) -> String {
        cleaned(text).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}

struct ProductionImageInspectionView: View {
    let url: URL?
    let sha256: String
    let title: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @State private var image: CGImage?
    @State private var failure: String?
    @State private var actualPixels = false

    init(url: URL, sha256: String, title: String) {
        self.url = url; self.sha256 = sha256; self.title = title
    }

    init(image: CGImage, title: String) {
        url = nil; sha256 = ""; self.title = title
        _image = State(initialValue: image)
    }

    var body: some View {
        VStack(spacing: AppTheme.Spacing.md) {
            HStack {
                Text(title).fontWeight(AppTheme.FontWeight.semibold).lineLimit(2).help(title)
                Spacer(minLength: AppTheme.Spacing.md)
                Toggle("Actual pixels", isOn: $actualPixels).toggleStyle(.button).disabled(image == nil)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    .reviewAcceptanceProbe("production.image-inspection.close")
            }
            if let image {
                if actualPixels {
                    ScrollView([.horizontal, .vertical]) {
                        Image(image, scale: displayScale, label: Text(title)).fixedSize()
                            .reviewAcceptanceProbe("production.image-inspection.image")
                    }
                } else {
                    Image(image, scale: 1, label: Text(title)).resizable().aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, minHeight: AppTheme.Spacing.none, maxHeight: .infinity)
                        .reviewAcceptanceProbe("production.image-inspection.image")
                }
            } else if let failure { Text(failure).foregroundStyle(AppTheme.Status.errorColor) }
            else { ProgressView("Loading image…") }
        }
        .padding(AppTheme.Spacing.lg)
        .interfaceFont(size: AppTheme.Typography.ui)
        .frame(width: AppTheme.Layout.productionDecisionReviewWidth, height: AppTheme.Layout.productionDecisionReviewHeight)
        .task(id: sha256) {
            guard let url else { return }
            image = nil; failure = nil
            do {
                let value = try await Task.detached(priority: .userInitiated) {
                    let bytes = try Data(contentsOf: url)
                    guard FileDigest.sha256(of: bytes) == sha256,
                          let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                          let width = properties[kCGImagePropertyPixelWidth] as? Int,
                          let height = properties[kCGImagePropertyPixelHeight] as? Int,
                          let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
                            kCGImageSourceShouldCacheImmediately: true,
                          ] as CFDictionary) else {
                        throw ToolError("The image changed or could not be decoded. Reload its source before inspecting it.")
                    }
                    return decoded
                }.value
                guard !Task.isCancelled else { return }
                image = value
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
}
