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
        SteadyWidthScrollView {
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
                                           title: file.0, group: Self.imageGroup, sha256: FileDigest.sha256(of: bytes))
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
            followOpenGallery(value?.images ?? [])
        } catch {
            guard token == generation, editor.workingRoot == home, !Task.isCancelled else { return }
            snapshot = nil; failure = error.localizedDescription
            followOpenGallery([])
        }
    }

    private func followOpenGallery(_ images: [ProductionImage]) {
        guard let open = editor.productionImagePresentation, open.home == editor.workingRoot else { return }
        let followed = open.following(images, group: Self.imageGroup)
        if followed != open { editor.productionImagePresentation = followed }
    }

    nonisolated private static let imageGroup = "production_design"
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
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(look)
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
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help("No reference images in the design yet.")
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
        if !summary.document.isEmpty || summary.lead != nil {
            DisclosureSection("Full design", probe: "production-design.full", isExpanded: $expanded) {
                MarkdownDocumentView(text: summary.document, lead: summary.lead, sections: analysis?.sections ?? [],
                                     factSections: summary.colorSections, factSectionsBlock: summary.colorBlock,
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
    /// The opening sentence of the style description; `document` continues after it.
    let lead: String?
    /// Style description, the whole color script in song order, reference notes and notes, markers removed.
    let document: String
    /// The color-script labels in `document` that name exactly one song section.
    var colorSections: [String: AnalysisSurfaceData.Section] = [:]
    /// The block of `document` that holds the color script as facts.
    var colorBlock: Int? = nil

    static func make(design: ProductionDesign, sections: [AnalysisSurfaceData.Section]) -> Self {
        let song = sections
            .filter { $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start }
            .sorted { ($0.start, $0.index) < ($1.start, $1.index) }
        let keys = colorScriptKeys(Array(design.colorScript.keys), sections: song)
        let rows = song.map { section in
            Row(section: section, line: keys[section.index].flatMap { design.colorScript[$0] }
                .flatMap { entry in
                    let line = TreatmentDisplayText.plain(TreatmentDisplayText.design(entry))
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
        let style = TreatmentDisplayText.opening(cleaned(design.visualMediumNotes))
        if !style.rest.isEmpty { parts.append("## Style\n\n" + style.rest) }
        var colorSections: [String: AnalysisSurfaceData.Section] = [:]
        var colorBlock: Int?
        let colors = ordered.map { (label: label($0), value: cleaned(design.colorScript[$0] ?? "")) }.filter { !$0.value.isEmpty }
        for key in ordered where !cleaned(design.colorScript[key] ?? "").isEmpty {
            let matched = song.filter { keys[$0.index] == key }
            if matched.count == 1 { colorSections[label(key)] = matched[0] }
        }
        for name in Set(colors.map(\.label)) where colors.filter({ $0.label == name }).count > 1 { colorSections[name] = nil }
        if !colors.isEmpty {
            if !isMultiline(colors) { colorBlock = ArtifactDocumentBlock.parse(parts.joined(separator: "\n\n")).count + 1 }
            parts.append("## Color script\n\n" + entries(colors))
        }
        let notes = design.refs.enumerated().map { (label: "Reference \($0.offset + 1)", value: cleaned($0.element.note)) }
            .filter { !$0.value.isEmpty }
        if !notes.isEmpty { parts.append("## References\n\n" + entries(notes)) }
        let general = cleaned(design.notes ?? "")
        if !general.isEmpty { parts.append("## Notes\n\n" + general) }

        return Self(medium: design.visualMedium.rawValue.replacingOccurrences(of: "_", with: " ").capitalized,
                    look: TreatmentDisplayText.firstSentence(TreatmentDisplayText.design(design.visualMediumNotes)),
                    rows: rows, lead: style.sentence, document: parts.joined(separator: "\n\n"), colorSections: colorSections,
                    colorBlock: colorBlock)
    }

    private static func isMultiline(_ values: [(label: String, value: String)]) -> Bool {
        values.contains { $0.value.contains(where: \.isNewline) }
    }

    /// One fact row per entry; once an entry has several lines, each entry becomes its own block under its label.
    private static func entries(_ values: [(label: String, value: String)]) -> String {
        guard isMultiline(values) else { return values.map { "**\($0.label):** \($0.value)" }.joined(separator: "\n") }
        return values.map { "### \($0.label)\n\n\($0.value)" }.joined(separator: "\n\n")
    }

    /// The color-script key for each song section index: the section's label, with its occurrence number when the
    /// label repeats ("chorus_2"), an exact key first, else the only key that matches case-, space- and underscore-insensitively.
    static func colorScriptKeys(_ keys: [String], sections: [AnalysisSurfaceData.Section]) -> [Int: String] {
        let exact = Set(keys)
        let byName = Dictionary(grouping: exact, by: normalized)
        let names = sections.map { $0.label.map(normalized) ?? "" }
        let spellings = Dictionary(grouping: sections.compactMap(\.label), by: normalized)
            .mapValues { Set($0.map { $0.lowercased() }).count }
        var seen: [String: Int] = [:]
        var result: [Int: String] = [:]
        for (section, name) in zip(sections, names) where !name.isEmpty {
            let occurrence = (seen[name] ?? 0) + 1
            seen[name] = occurrence
            let suffixes = names.filter { $0 == name }.count > 1 ? [" \(occurrence)", ""] : ["", " \(occurrence)"]
            result[section.index] = suffixes.lazy.compactMap { suffix -> String? in
                // A numbered key belongs to the section that carries that name itself.
                guard suffix.isEmpty || !names.contains(name + suffix) else { return nil }
                if let label = section.label, exact.contains(label + suffix) { return label + suffix }
                guard spellings[name] == 1, let found = byName[name + suffix], found.count == 1 else { return nil }
                return found.first
            }.first
        }
        return result
    }

    private static func normalized(_ value: String) -> String {
        let words = value.lowercased().replacingOccurrences(of: #"[_\-]+"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.replacingOccurrences(of: #"([^\d\s])(\d+)$"#, with: "$1 $2", options: .regularExpression)
    }

    private static func cleaned(_ text: String) -> String {
        TreatmentDisplayText.design(text).trimmingCharacters(in: .whitespacesAndNewlines)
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
