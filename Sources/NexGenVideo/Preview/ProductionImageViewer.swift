import AppKit
import NexGenEngine
import SwiftUI

struct ProductionImage: Identifiable, Equatable, Sendable, Codable {
    let id: String
    let home: URL
    let root: URL
    let path: String
    let title: String
    let group: String
    var sha256: String? = nil
    var object: InspectedObject? = nil

    private enum CodingKeys: String, CodingKey { case id, home, root, path, title, group, sha256 }

    init(id: String, home: URL, root: URL, path: String, title: String, group: String,
         sha256: String? = nil, object: InspectedObject? = nil) {
        self.id = id; self.home = home; self.root = root; self.path = path
        self.title = title; self.group = group; self.sha256 = sha256; self.object = object
    }
}

struct ProductionImagePresentation: Identifiable, Equatable {
    let id = UUID()
    let home: URL
    let generation: UUID?
    let phase: String?
    let backLabel: String
    var images: [ProductionImage]
    var selectedID: String
    var returnFocusID: UUID? = nil

    @MainActor
    func isCurrent(_ editor: EditorViewModel) -> Bool {
        home == editor.workingRoot && generation == editor.openWorkingCopyGeneration
    }

    /// After a reload the open gallery follows its replaced files; it closes when its images no longer exist under the same names.
    /// A gallery of other images stays untouched.
    func following(_ current: [ProductionImage], group: String) -> ProductionImagePresentation? {
        guard images.contains(where: { $0.group == group }), images != current else { return self }
        guard images.map(\.id) == current.map(\.id), images.map(\.title) == current.map(\.title) else { return nil }
        var followed = self
        followed.images = current
        return followed
    }

    /// An item selected beside the open viewer stays inspected when it closes; paging inside the viewer returns to the opening image.
    static func keepsInspection(opening: InspectedObject?, selected: InspectedObject?, inspected: InspectedObject?) -> Bool {
        selected != opening && inspected == selected
    }
}

private struct ProductionImagePresenterKey: EnvironmentKey {
    static let defaultValue: (@MainActor ([ProductionImage], String, String) -> Void)? = nil
}

extension EnvironmentValues {
    var productionImagePresenter: (@MainActor ([ProductionImage], String, String) -> Void)? {
        get { self[ProductionImagePresenterKey.self] }
        set { self[ProductionImagePresenterKey.self] = newValue }
    }
}

extension EditorViewModel {
    func showProductionImages(_ images: [ProductionImage], selectedID: String, backLabel: String) {
        guard let home = workingRoot, images.contains(where: { $0.id == selectedID }),
              images.allSatisfy({ $0.home == home }) else { return }
        maximizedPanel = nil; theaterActive = false
        productionImagePresentation = .init(home: home, generation: openWorkingCopyGeneration,
            phase: productionSelectedPhase, backLabel: backLabel, images: images, selectedID: selectedID,
            returnFocusID: focusedImageThumbnail)
        followProductionImage(images.first { $0.id == selectedID })
    }

    func followProductionImage(_ image: ProductionImage?) {
        guard let image, image.home == workingRoot, let object = image.object else { return }
        inspectedObject = object
        productionInspectorSheetPath = image.path
        revealInspector()
    }
}

struct ProductionImageViewerHost: ViewModifier {
    @Environment(EditorViewModel.self) private var editor
    @Binding var presentation: ProductionImagePresentation?
    @State private var hiddenContentHeight: CGFloat?
    @State private var openingSelection: InspectedObject?

    func body(content: Content) -> some View {
        let current = presentation.flatMap { $0.isCurrent(editor) ? $0 : nil }
        ZStack {
            // A dock that yields height to the viewer must not clamp the hidden grid's scroll position.
            content.frame(height: current == nil ? nil : hiddenContentHeight)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if current == nil { hiddenContentHeight = $0 } }
                .frame(minHeight: current == nil ? nil : AppTheme.Spacing.none,
                       maxHeight: current == nil ? nil : .infinity, alignment: .top)
                .opacity(current == nil ? AppTheme.Opacity.opaque : AppTheme.Opacity.transparent)
                .allowsHitTesting(current == nil).accessibilityHidden(current != nil)
            if let current {
                ProductionImageViewer(presentation: current) {
                    if !ProductionImagePresentation.keepsInspection(opening: openingSelection,
                        selected: editor.selectionInspectedObject, inspected: editor.inspectedObject) {
                        editor.followProductionImage(current.images.first { $0.id == current.selectedID })
                    }
                    editor.requestedImageThumbnailFocus = current.returnFocusID
                    presentation = nil
                }
                    .id(current.id)
            }
        }
        .environment(\.productionImagePresenter, { images, id, label in
            guard let home = editor.workingRoot, images.allSatisfy({ $0.home == home }),
                  images.contains(where: { $0.id == id }) else { return }
            presentation = .init(home: home, generation: editor.openWorkingCopyGeneration,
                phase: editor.productionSelectedPhase, backLabel: label, images: images, selectedID: id,
                returnFocusID: editor.focusedImageThumbnail)
            editor.followProductionImage(images.first { $0.id == id })
        })
        .onChange(of: editor.workingRoot) { _, _ in presentation = nil }
        .onChange(of: editor.openWorkingCopyGeneration) { _, _ in presentation = nil }
        .onChange(of: editor.productionSelectedPhase) { _, _ in presentation = nil }
        .onChange(of: editor.cockpitTab) { _, _ in presentation = nil }
        .onChange(of: editor.cockpitPackSurfaceID) { _, _ in presentation = nil }
        .onChange(of: editor.workspaceFocus) { _, _ in presentation = nil }
        .onChange(of: presentation?.id, initial: true) { _, _ in openingSelection = editor.selectionInspectedObject }
    }
}

/// Tab order of a picture grid. The window moves on from the tiles in view past those below, so the grid names the next one itself.
struct PictureTabOrder {
    let id: String
    let request: Binding<String?>
    /// Moves on by the given number of tiles; false leaves the key to the window.
    let step: (Int) -> Bool

    static func neighbor(of id: String, by delta: Int, in order: [String]) -> String? {
        guard let index = order.firstIndex(of: id), order.indices.contains(index + delta) else { return nil }
        return order[index + delta]
    }

    /// Shift-Tab arrives as back-tab. Tab with another modifier belongs to the window.
    static func delta(key: KeyEquivalent, modifiers: EventModifiers) -> Int? {
        guard key == .tab || key == KeyEquivalent("\u{19}"), modifiers.isDisjoint(with: [.command, .control, .option]) else { return nil }
        return key != .tab || modifiers.contains(.shift) ? -1 : 1
    }
}

struct PictureTabStop: ViewModifier {
    let order: PictureTabOrder?
    let focused: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
        content
            .onKeyPress(phases: [.down, .repeat]) { press in
                guard let order, let delta = PictureTabOrder.delta(key: press.key, modifiers: press.modifiers) else { return .ignored }
                return order.step(delta) ? .handled : .ignored
            }
            .onChange(of: order?.request.wrappedValue, initial: true) { _, requested in
                guard let order, requested == order.id else { return }
                focused.wrappedValue = true
                order.request.wrappedValue = nil
            }
    }
}

struct ProductionImageThumbnail: View {
    /// What a tile says instead of the image's own title; such a tile also opens with Return.
    struct Tile: Equatable {
        let caption: String
        let help: String
        let accessibilityLabel: String
    }
    let image: ProductionImage
    var images: [ProductionImage] = []
    var backLabel = "References"
    var tileHeight = AppTheme.ComponentSize.sheetTileHeight
    var probe: String? = nil
    var fitsColumn = false
    var showsLabel = true
    /// Adds the viewer's Enlarge control inside the picture, with this probe.
    var enlargeProbe: String? = nil
    var tile: Tile? = nil
    var tabOrder: PictureTabOrder? = nil
    var loadsInView = false
    @Environment(EditorViewModel.self) private var editor
    @Environment(\.productionImagePresenter) private var present
    @FocusState private var focused: Bool
    @FocusState private var enlargeFocused: Bool
    @State private var focusIdentity = UUID()
    @State private var enlargeIdentity = UUID()

    var body: some View {
        Button(action: open) {
            SheetThumbnailView(label: tile?.caption ?? image.title, path: image.path, projectDir: image.home,
                tileHeight: tileHeight, dataRoot: image.root, expectedSHA256: image.sha256, fitsColumn: fitsColumn, showsLabel: showsLabel,
                helpText: tile?.help, loadsInView: loadsInView)
        }
        .buttonStyle(.plain)
        // One Tab stop: with keyboard navigation the button would be a second one.
        .focusable(false)
        .focusable().focused($focused)
        .onKeyPress(.space) { open(); return .handled }
        .onKeyPress(.return) {
            guard tile != nil else { return .ignored }
            open()
            return .handled
        }
        .modifier(PictureTabStop(order: tabOrder, focused: $focused))
        .onChange(of: focused) { _, value in
            if value { editor.focusedImageThumbnail = focusIdentity }
            else if editor.focusedImageThumbnail == focusIdentity { editor.focusedImageThumbnail = nil }
        }
        .onDisappear { if editor.focusedImageThumbnail == focusIdentity { editor.focusedImageThumbnail = nil } }
        .onChange(of: editor.requestedImageThumbnailFocus) { _, value in
            if value == focusIdentity { focused = true; editor.requestedImageThumbnailFocus = nil }
        }
        .pointerStyle(.link)
        .accessibilityLabel(tile?.accessibilityLabel ?? String(localized: "Show \(image.title) large"))
        .accessibilityHint(tile == nil ? "" : String(localized: "Opens the image viewer"))
        .help(tile?.help ?? String(localized: "Show \(image.title) large"))
        .reviewAcceptanceProbe(probe ?? "production.image.open.\(image.id)", text: image.path)
        .overlay(alignment: .topTrailing) {
            if let enlargeProbe {
                ImageViewerButton(control: .enlarge, action: enlarge)
                    .focused($enlargeFocused)
                    .modifier(ImageViewerFocusReturn(focused: enlargeFocused, identity: enlargeIdentity) { enlargeFocused = true })
                    .background(RoundedRectangle(cornerRadius: AppTheme.Radius.sm).fill(AppTheme.Background.raisedColor))
                    .reviewAcceptanceProbe(enlargeProbe)
                    .padding(AppTheme.Spacing.sm)
            }
        }
    }

    /// A media item, a project reference or a recorded input opens the shared viewer in every workspace.
    private var opensViewer: Bool {
        switch image.object {
        case .mediaAsset?, .projectReference?, nil: true
        default: editor.workspaceFocus == .production || editor.workspaceFocus == .media
        }
    }

    private func open() {
        focused = true; editor.focusedImageThumbnail = focusIdentity
        showLarge()
    }

    /// The keyboard focus returns to the control that opened the viewer.
    private func enlarge() {
        guard enlargeFocused else { return open() }
        editor.focusedImageThumbnail = enlargeIdentity
        showLarge()
    }

    private func showLarge() {
        let gallery = images.isEmpty ? [image] : images
        if let present { present(gallery, image.id, backLabel) }
        else if opensViewer {
            editor.showProductionImages(gallery, selectedID: image.id, backLabel: backLabel)
        } else {
            editor.openReferencePreview(ProjectReferenceImage(image))
        }
    }
}

/// The image viewer's standard toolbar actions: a glyph with help text and an accessibility label.
enum ImageViewerControl: CaseIterable {
    case enlarge, previous, next, fit, actualSize

    var systemImage: String {
        switch self {
        case .enlarge: "arrow.up.left.and.arrow.down.right"
        case .previous: "chevron.left"
        case .next: "chevron.right"
        case .fit: "arrow.up.left.and.down.right.magnifyingglass"
        case .actualSize: "1.magnifyingglass"
        }
    }

    var title: String {
        switch self {
        case .enlarge: String(localized: "Enlarge")
        case .previous: String(localized: "Previous Image")
        case .next: String(localized: "Next Image")
        case .fit: String(localized: "Fit")
        case .actualSize: String(localized: "Actual Size (100%)")
        }
    }
}

/// A glyph shows and speaks one name; both come from here, so neither can be lost alone.
private struct GlyphName: ViewModifier {
    let name: String

    func body(content: Content) -> some View { content.help(name).accessibilityLabel(name) }
}

struct ImageViewerButton: View {
    let control: ImageViewerControl
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: control.systemImage).interfaceFont(size: AppTheme.Typography.ui)
        }
        .buttonStyle(ToolbarIconButtonStyle())
        .modifier(GlyphName(name: control.title))
    }
}

struct ProductionImageViewer: View {
    let presentation: ProductionImagePresentation
    let close: () -> Void
    @Environment(EditorViewModel.self) private var editor
    @State private var selectedID: String
    @State private var zoom: CGFloat = 1
    @State private var offset = CGSize.zero
    @State private var dragOrigin = CGSize.zero
    @State private var dragging = false
    @State private var pixels = CGSize.zero
    @State private var backingScale: CGFloat = 1
    @State private var comparing = false
    @State private var comparisonAspects: [String: CGFloat] = [:]
    @GestureState private var magnification: CGFloat = 1
    @FocusState private var focused: Bool

    init(presentation: ProductionImagePresentation, close: @escaping () -> Void) {
        self.presentation = presentation
        self.close = close
        _selectedID = State(initialValue: presentation.selectedID)
    }

    private var index: Int { presentation.images.firstIndex { $0.id == selectedID } ?? 0 }
    private var image: ProductionImage { presentation.images[index] }
    private var comparison: [ProductionImage] { presentation.images.filter { $0.group == image.group } }

    var body: some View {
        VStack(spacing: AppTheme.Spacing.none) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    back; identity
                    WrapLayout(spacing: AppTheme.Spacing.sm) { navigation }
                }
                // Back shares the control rows so a narrow pane above the dock keeps height for the image.
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    WrapLayout(spacing: AppTheme.Spacing.sm) { back; navigation }
                    // VoiceOver names the picture before its controls, as in the wide header.
                    identity.accessibilitySortPriority(1)
                }
            }
            .buttonStyle(.capsule(.secondary))
            .padding(AppTheme.Spacing.md)
            AppDivider()
            GeometryReader { geometry in
                if comparing {
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                            ForEach(comparison) { item in
                                SheetThumbnailView(label: item.title, path: item.path, projectDir: item.home,
                                    tileHeight: comparisonHeight(geometry.size),
                                    dataRoot: item.root, expectedSHA256: item.sha256, fitsHeight: true,
                                    imageSizeChanged: { size in
                                        if size.height > 0 { comparisonAspects[item.id] = size.width / size.height }
                                    })
                                    .reviewAcceptanceProbe("production.image.comparison.\(item.id)")
                            }
                        }
                    }
                } else {
                    canvas(geometry.size)
                }
            }
            .reviewAcceptanceProbe("production.image.viewport")
            .padding(AppTheme.Spacing.sm)
        }
        .background(AppTheme.Background.previewCanvasColor)
        .background(ImageViewerDisplayScale(changed: { backingScale = $0 }, fit: fit))
        .focusable().focused($focused)
        .onKeyPress(.escape) { close(); return .handled }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onAppear { focused = true }
        .onChange(of: selectedID) { _, _ in
            zoom = 1; offset = .zero; pixels = .zero; comparing = false
            editor.followProductionImage(image)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Image viewer, \(image.title)")
    }

    private func comparisonHeight(_ viewport: CGSize) -> CGFloat {
        let gaps = AppTheme.Spacing.md * CGFloat(max(0, comparison.count - 1))
        let aspectSum = comparison.reduce(CGFloat.zero) { $0 + (comparisonAspects[$1.id] ?? 1) }
        return max(AppTheme.Spacing.none, min(viewport.height - AppTheme.ComponentSize.previewToolbarHeight,
            (viewport.width - gaps) / max(aspectSum, 0.01)))
    }

    private var back: some View {
        Button("Back to \(presentation.backLabel)", systemImage: "arrow.left", action: close)
            .keyboardShortcut(.cancelAction)
            .reviewAcceptanceProbe("production.image.back")
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text(image.title).interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(index + 1) of \(presentation.images.count)")
                .interfaceFont(size: AppTheme.Typography.metadata).foregroundStyle(AppTheme.Text.secondaryColor)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fit() {
        zoom = 1
        offset = .zero
        comparing = false
    }

    @ViewBuilder private var navigation: some View {
        ImageViewerButton(control: .previous) { step(-1) }.disabled(index == 0)
            .reviewAcceptanceProbe("production.image.previous", state: index > 0)
        ImageViewerButton(control: .next) { step(1) }.disabled(index + 1 == presentation.images.count)
            .reviewAcceptanceProbe("production.image.next", state: index + 1 < presentation.images.count)
        ImageViewerButton(control: .fit, action: fit)
            .keyboardShortcut("0", modifiers: .command).reviewAcceptanceProbe("production.image.fit")
        ImageViewerButton(control: .actualSize) { comparing = false; zoom = oneToOne; offset = .zero }
            .keyboardShortcut("1", modifiers: .command).disabled(pixels.width <= 0)
            .reviewAcceptanceProbe("production.image.actual", state: pixels.width > 0)
        if comparison.count > 1 {
            Button(comparing ? "Single image" : "Compare views",
                   systemImage: comparing ? "photo" : "rectangle.split.2x1") { comparing.toggle() }
                .reviewAcceptanceProbe("production.image.compare")
        }
    }

    @State private var viewport = CGSize.zero
    private var fitted: CGSize {
        guard pixels.width > 0, pixels.height > 0 else { return viewport }
        let factor = min(viewport.width / pixels.width, viewport.height / pixels.height)
        return CGSize(width: pixels.width * factor, height: pixels.height * factor)
    }
    private var oneToOne: CGFloat {
        guard fitted.width > 0, backingScale > 0 else { return 1 }
        return pixels.width / fitted.width / backingScale
    }
    private var zoomRange: ClosedRange<CGFloat> { PreviewCanvasNavigation.imageZoomRange(actualSize: oneToOne) }

    private func canvas(_ size: CGSize) -> some View {
        let scale = PreviewCanvasNavigation.boundedZoom(zoom * magnification, in: zoomRange)
        let shown = PreviewCanvasNavigation.boundedOffset(offset, zoom: scale, contentSize: fitted, viewport: size)
        return ZStack {
            ProjectReferenceImageView(projectHome: image.home, path: image.path, expectedSHA256: image.sha256,
                dataRoot: image.root, onImageLoaded: { pixels = $0 })
                .frame(width: fitted.width * scale, height: fitted.height * scale)
                .id(image.id)
                .reviewAcceptanceProbe("production.image.rendered", state: pixels.width > 0,
                    text: "\(image.id)|\(Int(pixels.width))x\(Int(pixels.height))")
                .position(x: size.width / 2 + shown.width, y: size.height / 2 + shown.height)
            PreviewCanvasNavigation(editor: editor, contentSize: fitted, enabled: true, zoom: $zoom, offset: $offset, zoomRange: zoomRange)
        }
        .contentShape(Rectangle()).clipped()
        .gesture(DragGesture().onChanged { value in
            if !dragging { dragOrigin = offset; dragging = true }
            offset = PreviewCanvasNavigation.boundedOffset(CGSize(width: dragOrigin.width + value.translation.width,
                height: dragOrigin.height + value.translation.height), zoom: scale, contentSize: fitted, viewport: size)
        }.onEnded { _ in dragging = false; dragOrigin = offset })
        .simultaneousGesture(MagnifyGesture().updating($magnification) { value, state, _ in state = value.magnification }
            .onEnded { value in
                let ended = PreviewCanvasNavigation.boundedZoom(zoom * value.magnification, in: zoomRange)
                zoom = ended
                offset = PreviewCanvasNavigation.boundedOffset(offset, zoom: ended, contentSize: fitted, viewport: size)
            })
        .onChange(of: size, initial: true) { _, value in viewport = value }
    }

    private func step(_ delta: Int) {
        let next = index + delta
        guard presentation.images.indices.contains(next) else { return }
        selectedID = presentation.images[next].id
    }
}

private struct ImageViewerDisplayScale: NSViewRepresentable {
    let changed: (CGFloat) -> Void
    let fit: () -> Void
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        view.changed = changed
        view.fit = fit
    }
    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.stopMonitoring() }

    final class Surface: NSView {
        var changed: ((CGFloat) -> Void)?
        var fit: (() -> Void)?
        private var monitor: Any?

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            report()
            // Handle Fit before the application menu can route the same shortcut to Sidebar.
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, window.isKeyWindow,
                      window.attachedSheet == nil, !self.isHiddenOrHasHiddenAncestor, !self.visibleRect.isEmpty,
                      event.charactersIgnoringModifiers == "0",
                      event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
                      let fit = self.fit else { return event }
                fit()
                return nil
            }
        }
        override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); report() }
        private func report() {
            let scale = window?.backingScaleFactor ?? 1
            DispatchQueue.main.async { [weak self] in self?.changed?(scale) }
        }
    }
}

struct MediaImageWorkspace: View {
    @Environment(EditorViewModel.self) private var editor
    var body: some View {
        @Bindable var editor = editor
        MediaWorkspaceSidebar(workspace: .media)
            .modifier(ProductionImageViewerHost(presentation: $editor.productionImagePresentation))
    }
}

/// The preview pane of the editing workspaces; Media and Production host the viewer in their own center.
struct PreviewImageWorkspace: View {
    @Environment(EditorViewModel.self) private var editor

    var body: some View {
        @Bindable var editor = editor
        let hosts = [.edit, .postproduction, .export].contains(editor.workspaceFocus)
        PreviewContainerView()
            .modifier(ProductionImageViewerHost(presentation: hosts ? $editor.productionImagePresentation : .constant(nil)))
            .onChange(of: editor.activePreviewTabId) { _, _ in if hosts { closeForSelection() } }
            .onChange(of: editor.selectedMediaAssetIds) { _, _ in if hosts { closeForSelection() } }
            .onChange(of: editor.selectedClipIds) { _, _ in if hosts { closeForSelection() } }
    }

    private func closeForSelection() {
        guard let current = editor.productionImagePresentation else { return }
        let shown = current.images.first { $0.id == current.selectedID }?.object
        if shown == nil || shown != editor.selectionInspectedObject { editor.productionImagePresentation = nil }
    }
}

extension ProductionImage {
    static func bibleSheet(_ sheet: BibleSheet, entity: any BiblePanelEntity, reference: BibleEntityRef,
                           home: URL, root: URL) -> Self {
        .init(id: reference.compositeID + "/" + sheet.key, home: home, root: root, path: sheet.path,
            title: "\(entity.name.isEmpty ? entity.id : entity.name) · \(sheet.key)", group: reference.compositeID,
            object: .entity(reference))
    }

    static func bibleSheets(_ bible: BibleData, home: URL, root: URL) -> [Self] {
        bible.entityGroups.flatMap { kind, entities in
            entities.flatMap { entity in
                entity.sheets.map { bibleSheet($0, entity: entity, reference: .init(kind: kind, id: entity.id), home: home, root: root) }
            }
        }
    }
}

extension ProductionImage {
    static func takeReferences(_ snapshot: TakeReview.Snapshot) -> [Self] {
        let root = DataRootResolver.dataRoot(of: snapshot.home) ?? snapshot.home
        return snapshot.referenceImages.enumerated().map { index, reference in
            .init(id: snapshot.take.id + "/\(index)", home: snapshot.home, root: root,
                path: reference.path, title: "Reference \(index + 1)", group: snapshot.take.id,
                sha256: reference.sha256, object: .shot(snapshot.take.shotID))
        }
    }
}
