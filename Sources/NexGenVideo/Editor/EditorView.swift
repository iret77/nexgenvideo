import AppKit
import SwiftUI

struct EditorView: NSViewControllerRepresentable {
    @Environment(EditorViewModel.self) var editor

    func makeNSViewController(context: Context) -> EditorSplitViewController {
        EditorSplitViewController(editor: editor)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: EditorSplitViewController,
                      context: Context) -> CGSize? {
        let result = Self.containerSize(for: proposal)
        WorkspaceUIAcceptance.recordEditorSizeProbe(proposal: proposal, result: result)
        return result
    }

    // The window allocates the editor; unbounded probes must not preserve a previous window size.
    static func containerSize(for proposal: ProposedViewSize) -> CGSize {
        func dimension(_ value: CGFloat?) -> CGFloat {
            guard let value, value.isFinite else { return AppTheme.Spacing.none }
            return max(0, value)
        }
        return CGSize(width: dimension(proposal.width), height: dimension(proposal.height))
    }

    func updateNSViewController(_ controller: EditorSplitViewController, context: Context) {
        NativeLayoutTrace.note("update", id: "editor")
        let layoutPreset = editor.layoutPreset
        let workspaceFocus = editor.workspaceFocus
        let focusedPanel = editor.focusedPanel
        let mediaPanelVisible = editor.mediaPanelVisible
        let inspectorPanelVisible = editor.presentedInspectorVisible
        let maximizedPanel = editor.presentedMaximizedPanel
        let tourStepIndex = editor.tour.stepIndex
        let tourAnchorRevision = editor.tour.anchorRevision
        let layoutIsCurrent = controller.applyLayoutIfNeeded(
            layoutPreset,
            workspace: workspaceFocus
        )
        controller.applyPanelFocus(focusedPanel)
        guard layoutIsCurrent else { return }
        // Theater collapses everything to the single player, in any stage — reusing the maximize
        // path so the one video engine stays put. Exiting restores the user's real maximize state.
        controller.applyMaximize(maximizedPanel)
        controller.applyMediaVisibility(mediaPanelVisible)
        controller.applyInspectorVisibility(inspectorPanelVisible)
        controller.applyMediaImagePreview(editor.workspaceFocus == .media && editor.activePreviewTab.clipType == .image)
        controller.updateTourFrame(stepIndex: tourStepIndex, anchorRevision: tourAnchorRevision)
    }
}

// MARK: - Split view controller

private final class PanelDividerSplitView: NSSplitView {
    override var dividerThickness: CGFloat { AppTheme.BorderWidth.thin }

    override func drawDivider(in rect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            AppTheme.Border.primary.setFill()
            rect.fill()
        }
    }
}

private extension NSLayoutConstraint.Priority {
    static let editorFixedPanel = Self(rawValue: defaultLow.rawValue + 1)
}

/// Neutral divider with a larger hit area for panel resizing.
class PaddedDividerSplitViewController: NSSplitViewController {
    fileprivate var hadSavedFrames = false
    fileprivate var pendingAutosaveName: String?
    fileprivate var suspendedAutosaveName: String?

    override init(nibName nibNameOrNil: NSNib.Name?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
        splitView = PanelDividerSplitView()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        splitView = PanelDividerSplitView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard splitView !== view, splitView.superview === view else { return }
        splitView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            splitView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            splitView.topAnchor.constraint(equalTo: view.topAnchor),
            splitView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    override func splitView(
        _ splitView: NSSplitView,
        effectiveRect proposedEffectiveRect: NSRect,
        forDrawnRect drawnRect: NSRect,
        ofDividerAt dividerIndex: Int
    ) -> NSRect {
        let pad = AppTheme.Layout.panelGap / 2
        return splitView.isVertical
            ? drawnRect.insetBy(dx: -pad, dy: 0)
            : drawnRect.insetBy(dx: 0, dy: -pad)
    }
}

/// Autosave keys for the editor splits, defined once so call sites can't drift.
private enum SplitAutosave {
    static let defaultH      = "editor.default.h"
    static let mediaTop      = "editor.media.top"
    static let mediaRight    = "editor.media.right"
    static let verticalTop   = "editor.vertical.top"
    static let verticalLeft  = "editor.vertical.left"
    static let productionRoot   = "editor.produce.root.v3"
    static let mediaRoot     = "editor.workspace.media.root.v2"
    static let mediaDetails = "editor.workspace.media.details.v1"
    static let postRoot      = "editor.workspace.postproduction.root.v1"
    static let postCenter    = "editor.workspace.postproduction.center.v1"
    static let exportRoot    = "editor.workspace.export.root.v1"
    static let exportCenter  = "editor.workspace.export.center.v1"
    static func preset(_ p: LayoutPreset) -> String { "editor.\(p.rawValue).preset" }

    /// AppKit persists divider frames under this key; no public API queries it.
    static func hasSavedFrames(_ name: String?) -> Bool {
        guard let name else { return false }
        return UserDefaults.standard.object(forKey: "NSSplitView Subview Frames \(name)") != nil
    }
}

final class EditorSplitViewController: PaddedDividerSplitViewController {
    let editor: EditorViewModel
    private var currentPreset: LayoutPreset?
    private var currentWorkspace: EditorViewModel.WorkspaceFocus?
    private var requestedPreset: LayoutPreset?
    private var requestedWorkspace: EditorViewModel.WorkspaceFocus?
    private var currentMaximized: EditorViewModel.FocusedPanel?
    private var layoutRevision: UInt = 0
    private var pendingPositioning: (() -> Void)?
    private var isPositioning = false
    private weak var mediaSplitItem: NSSplitViewItem?
    private weak var previewSplitItem: NSSplitViewItem?
    private weak var inspectorSplitItem: NSSplitViewItem?
    private weak var timelineSplitItem: NSSplitViewItem?
    private weak var cockpitSplitItem: NSSplitViewItem?
    private weak var exportJobsSplitItem: NSSplitViewItem?
    private var panelHosts: [any PanelFocusUpdating] = []

    private lazy var mediaFoldersHC: NSViewController = makeHosting(MediaFolderTreeView(), panel: .mediaFolders)
    private lazy var mediaWorkspaceHC: NSViewController = makeHosting(
        MediaImageWorkspace(),
        panel: .media
    )
    private lazy var editMediaHC: NSViewController = makeHosting(
        MediaWorkspaceSidebar(workspace: .edit),
        panel: .media
    )
    private lazy var productionSidebarHC: NSViewController = makeHosting(ProductionWorkspaceSidebar(), panel: .agent)
    private lazy var productionInspectorHC: NSViewController = makeHosting(ProductionInspectorView(), panel: .inspector)
    private lazy var previewHC: NSViewController   = makeHosting(PreviewImageWorkspace(), panel: .preview)
    private lazy var inspectorHC: NSViewController = makeHosting(InspectorView(), panel: .inspector)
    private lazy var cockpitHC: NSViewController   = makeHosting(ProjectCockpitView(production: true), panel: .project)
    private lazy var timelineHC: NSViewController  = makeHosting(TimelinePanel(), panel: .timeline)
    private lazy var reviewHC: NSViewController     = makeHosting(FinishReviewPane(), panel: .project)
    private lazy var exportHC: NSViewController     = makeHosting(ExportWorkspaceSidebar(), panel: .project)
    private lazy var exportJobsHC: NSViewController = makeHosting(ExportWorkspaceView(), panel: .exports)

    init(editor: EditorViewModel) {
        self.editor = editor
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        splitView.dividerStyle = .thin
        layoutRevision &+= 1
        buildLayout(editor.layoutPreset, workspace: editor.workspaceFocus)
    }

    // MARK: - Layout switching

    @discardableResult
    func applyLayoutIfNeeded(
        _ preset: LayoutPreset,
        workspace: EditorViewModel.WorkspaceFocus
    ) -> Bool {
        let effectivePreset = workspace == .edit ? preset : currentPreset ?? preset
        let currentMatches = workspace == currentWorkspace
            && (workspace != .edit || preset == currentPreset)
        if currentMatches {
            if workspace != requestedWorkspace || effectivePreset != requestedPreset {
                layoutRevision &+= 1
                requestedWorkspace = workspace
                requestedPreset = effectivePreset
            }
            return true
        }
        guard workspace != requestedWorkspace || effectivePreset != requestedPreset else { return false }
        requestedWorkspace = workspace
        requestedPreset = effectivePreset
        layoutRevision &+= 1
        let revision = layoutRevision
        DispatchQueue.main.async { [weak self] in
            guard let self, revision == self.layoutRevision else { return }
            self.buildLayout(effectivePreset, workspace: workspace)
        }
        return false
    }

    func applyMaximize(_ panel: EditorViewModel.FocusedPanel?) {
        let target = mounted(panel)
        guard target != currentMaximized else { return }
        presentMaximize(target)
    }

    private func mounted(_ panel: EditorViewModel.FocusedPanel?) -> EditorViewModel.FocusedPanel? {
        panel.flatMap { leafItem(for: $0) == nil ? nil : $0 }
    }

    /// Assigns the collapse state of every item, so a rebuilt or restored layout keeps no stale collapse.
    private func presentMaximize(_ panel: EditorViewModel.FocusedPanel?) {
        currentMaximized = panel
        if let panel, let leaf = leafItem(for: panel) {
            // Maximize is presentation only; the autosaved frames keep the user's layout.
            setAutosaveSuspended(true)
            // Assign final collapse state in one pass so panel-to-panel maximize never restores siblings.
            let toCollapse = Set(ancestorChainSiblings(of: leaf).map { ObjectIdentifier($0) })
            walkSplitItems(self) { item in
                applyCollapsed(item: item, collapsed: toCollapse.contains(ObjectIdentifier(item)))
            }
        } else {
            let restore = {
                self.walkSplitItems(self) { item in
                    self.applyCollapsed(item: item, collapsed: self.restoredCollapseState(for: item))
                }
            }
            // Expand before autosave returns so restored frames never meet maximize-collapsed siblings.
            restore()
            setAutosaveSuspended(false)
            restore()
        }
    }

    private func setAutosaveSuspended(_ suspended: Bool) {
        walkSplitControllers(self) { controller in
            guard let controller = controller as? PaddedDividerSplitViewController else { return }
            if suspended, let name = controller.splitView.autosaveName, !name.isEmpty {
                controller.suspendedAutosaveName = name
                controller.splitView.autosaveName = nil
            } else if !suspended, let name = controller.suspendedAutosaveName {
                controller.suspendedAutosaveName = nil
                controller.splitView.autosaveName = name
            }
        }
    }

    private func walkSplitControllers(_ controller: NSSplitViewController, _ visit: (NSSplitViewController) -> Void) {
        visit(controller)
        for item in controller.splitViewItems {
            if let child = item.viewController as? NSSplitViewController {
                walkSplitControllers(child, visit)
            }
        }
    }

    func leafItem(for panel: EditorViewModel.FocusedPanel) -> NSSplitViewItem? {
        switch panel {
        case .agent:     return mediaSplitItem
        case .media:     return mediaLibrarySplitItem ?? mediaSplitItem
        case .mediaFolders: return mediaSplitItem
        case .preview:   return previewSplitItem
        case .inspector: return inspectorSplitItem
        case .timeline:  return timelineSplitItem
        case .project:   return cockpitSplitItem
        case .exports:   return exportJobsSplitItem
        }
    }

    /// Walk up from a leaf split item, collecting siblings at every level up to the root.
    /// Those siblings are the items that must collapse for the leaf to fill the entire split.
    private func ancestorChainSiblings(of leaf: NSSplitViewItem) -> [NSSplitViewItem] {
        var result: [NSSplitViewItem] = []
        var current = leaf
        while let parent = current.viewController.parent as? NSSplitViewController {
            result.append(contentsOf: parent.splitViewItems.filter { $0 !== current })
            guard
                let grandparent = parent.parent as? NSSplitViewController,
                let wrapper = grandparent.splitViewItems.first(where: { $0.viewController === parent })
            else { break }
            current = wrapper
        }
        return result
    }

    private func walkSplitItems(_ controller: NSSplitViewController, _ visit: (NSSplitViewItem) -> Void) {
        for item in controller.splitViewItems {
            visit(item)
            if let child = item.viewController as? NSSplitViewController {
                walkSplitItems(child, visit)
            }
        }
    }

    /// On unmaximize, leaves restore their visibility-flag state
    private func restoredCollapseState(for item: NSSplitViewItem) -> Bool {
        if item === mediaSplitItem     { return !editor.mediaPanelVisible }
        if item === inspectorSplitItem { return !editor.presentedInspectorVisible }
        if item === previewSplitItem, editor.workspaceFocus == .media, editor.activePreviewTab.clipType == .image { return true }
        return false
    }

    func applyMediaVisibility(_ visible: Bool) {
        guard currentMaximized == nil else { return }
        applyCollapsed(item: mediaSplitItem, collapsed: !visible)
    }

    func applyInspectorVisibility(_ visible: Bool) {
        guard currentMaximized == nil else { return }
        applyCollapsed(item: inspectorSplitItem, collapsed: !visible)
    }

    func applyMediaImagePreview(_ imageSelected: Bool) {
        guard editor.workspaceFocus == .media, currentMaximized == nil else { return }
        applyCollapsed(item: previewSplitItem, collapsed: imageSelected)
    }

    private func applyCollapsed(item: NSSplitViewItem?, collapsed: Bool) {
        guard let item else { return }
        if item.isCollapsed != collapsed { item.isCollapsed = collapsed }
        // A restored autosave can leave an item's view hidden state out of step with the item.
        if item.viewController.isViewLoaded, item.viewController.view.isHidden != collapsed {
            item.viewController.view.isHidden = collapsed
        }
    }

    private func buildLayout(
        _ preset: LayoutPreset,
        workspace: EditorViewModel.WorkspaceFocus
    ) {
        pendingPositioning = nil
        disableAutosave(in: self)
        detachPanelHosts()

        while !splitViewItems.isEmpty {
            removeSplitViewItem(splitViewItems.last!)
        }
        // Collapse hides an item's view; reused panel hosts must enter the next layout expanded.
        for case let host as NSViewController in panelHosts where host.isViewLoaded {
            host.view.isHidden = false
        }
        mediaSplitItem = nil
        mediaLibrarySplitItem = nil
        previewSplitItem = nil
        inspectorSplitItem = nil
        timelineSplitItem = nil
        cockpitSplitItem = nil
        exportJobsSplitItem = nil

        currentPreset = preset
        currentWorkspace = workspace
        requestedPreset = preset
        requestedWorkspace = workspace
        currentMaximized = nil
        splitView.isVertical = true

        let autosave: String
        switch workspace {
        case .media:          autosave = SplitAutosave.mediaRoot
        case .production:     autosave = SplitAutosave.productionRoot
        case .edit:           autosave = SplitAutosave.preset(preset)
        case .postproduction: autosave = SplitAutosave.postRoot
        case .export:         autosave = SplitAutosave.exportRoot
        }
        let rootIsVertical = workspace != .edit || preset != .default
        let presetRoot = makeChildSplit(isVertical: rootIsVertical, autosave: autosave)
        switch workspace {
        case .media:
            buildMediaWorkspace(into: presetRoot)
        case .production:
            buildProductionLayout(into: presetRoot)
        case .edit:
            switch preset {
            case .default:  buildDefaultLayout(into: presetRoot)
            case .media:    buildMediaLayout(into: presetRoot)
            case .vertical: buildVerticalLayout(into: presetRoot)
            }
        case .postproduction:
            buildPostproductionLayout(into: presetRoot)
        case .export:
            buildExportLayout(into: presetRoot)
        }

        let presetItem = NSSplitViewItem(viewController: presetRoot)
        presetItem.minimumThickness = AppTheme.Layout.previewMinWidth
        addSplitViewItem(presetItem)
        applyCurrentPresentationState()
        view.needsLayout = true
        schedulePendingPositioning(revision: layoutRevision)
    }

    private func disableAutosave(in controller: NSSplitViewController) {
        controller.splitView.autosaveName = nil
        for item in controller.splitViewItems {
            if let child = item.viewController as? NSSplitViewController {
                disableAutosave(in: child)
            }
        }
    }

    private func detachPanelHosts() {
        let hosts = panelHosts
        for panelHost in hosts {
            guard let controller = panelHost as? NSViewController,
                  let parent = controller.parent as? NSSplitViewController,
                  let item = parent.splitViewItems.first(where: {
                      $0.viewController === controller
                  }) else { continue }
            parent.removeSplitViewItem(item)
        }
    }

    // MARK: - Media workspace

    private func buildMediaWorkspace(into target: NSSplitViewController) {
        target.splitView.isVertical = true
        target.addSplitViewItem(makeSidebarItem(host: mediaFoldersHC, minimumThickness: AppTheme.Layout.mediaFolderTreeMin))
        let library = NSSplitViewItem(viewController: mediaWorkspaceHC)
        library.minimumThickness = AppTheme.Layout.previewMinWidth
        mediaLibrarySplitItem = library
        target.addSplitViewItem(library)
        let details = makeChildSplit(isVertical: false, autosave: SplitAutosave.mediaDetails)
        let preview = makePreviewItem()
        preview.minimumThickness = AppTheme.Layout.producePreviewMinHeight
        preview.canCollapse = true
        details.addSplitViewItem(preview)
        let inspector = makeInspectorItem()
        inspector.minimumThickness = AppTheme.Layout.inspectorMinHeight
        details.addSplitViewItem(inspector)
        let right = NSSplitViewItem(viewController: details)
        right.minimumThickness = AppTheme.Layout.produceRightColumnMinWidth
        right.holdingPriority = .editorFixedPanel
        target.addSplitViewItem(right)
        applyAfterLayout { [weak self, weak target, weak details] in
            guard let self, let target, let details else { return }
            let width = target.view.bounds.width
            self.positionIfUnsaved(target) {
                $0.setPosition(AppTheme.Layout.mediaFolderTreeDefault, ofDividerAt: 0)
                $0.setPosition(width - AppTheme.Layout.producePreviewDefaultWidth, ofDividerAt: 1)
            }
            target.view.layoutSubtreeIfNeeded()
            self.positionIfUnsaved(details) {
                $0.setPosition(AppTheme.Layout.producePreviewMinHeight, ofDividerAt: 0)
            }
        }
    }

    // MARK: - Production layout

    private func buildProductionLayout(into target: NSSplitViewController) {
        target.splitView.isVertical = true
        target.addSplitViewItem(makeSidebarItem(host: productionSidebarHC,
            minimumThickness: AppTheme.Layout.workflowSidebarMin))
        let artifact = NSSplitViewItem(viewController: cockpitHC)
        artifact.minimumThickness = AppTheme.Layout.previewMinWidth
        cockpitSplitItem = artifact
        target.addSplitViewItem(artifact)
        let inspector = NSSplitViewItem(viewController: productionInspectorHC)
        inspector.minimumThickness = AppTheme.Layout.productionInspectorMin
        inspector.canCollapse = true
        inspector.holdingPriority = .editorFixedPanel
        inspectorSplitItem = inspector
        target.addSplitViewItem(inspector)
        applyAfterLayout { [weak self, weak target] in
            guard let self, let target else { return }
            let width = target.view.bounds.width
            self.positionIfUnsaved(target) {
                $0.setPosition(AppTheme.Layout.workflowSidebarDefault, ofDividerAt: 0)
                $0.setPosition(width - AppTheme.Layout.productionInspectorDefault, ofDividerAt: 1)
            }
        }
    }

    // MARK: - Postproduction workspace

    private func buildPostproductionLayout(into target: NSSplitViewController) {
        target.splitView.isVertical = true

        let centerSplit = makeChildSplit(isVertical: false, autosave: SplitAutosave.postCenter)
        let previewItem = makePreviewItem()
        previewItem.minimumThickness = AppTheme.Layout.finishPreviewMinHeight
        centerSplit.addSplitViewItem(previewItem)
        centerSplit.addSplitViewItem(makeTimelineItem())

        target.addSplitViewItem(makeSidebarItem(
            host: reviewHC,
            minimumThickness: AppTheme.Layout.mediaPanelMin,
            projectSurface: true
        ))
        let centerItem = NSSplitViewItem(viewController: centerSplit)
        centerItem.minimumThickness = AppTheme.Layout.previewMinWidth
        target.addSplitViewItem(centerItem)
        target.addSplitViewItem(makeInspectorItem())

        applyAfterLayout { [weak self, weak target, weak centerSplit] in
            guard let self, let target, let centerSplit else { return }
            let width = target.view.bounds.width
            self.positionIfUnsaved(target) {
                $0.setPosition(AppTheme.Layout.mediaPanelDefault, ofDividerAt: 0)
                $0.setPosition(width - AppTheme.Layout.inspectorDefault, ofDividerAt: 1)
            }
            target.view.layoutSubtreeIfNeeded()
            let height = centerSplit.view.bounds.height
            self.positionIfUnsaved(centerSplit) {
                $0.setPosition(round(height * AppTheme.Layout.finishPreviewFraction), ofDividerAt: 0)
            }
        }
    }

    // MARK: - Export workspace

    private func buildExportLayout(into target: NSSplitViewController) {
        target.splitView.isVertical = true
        target.addSplitViewItem(makeSidebarItem(
            host: exportHC,
            minimumThickness: AppTheme.Layout.mediaPanelMin,
            projectSurface: true
        ))
        let centerSplit = makeChildSplit(isVertical: false, autosave: SplitAutosave.exportCenter)
        let preview = makePreviewItem()
        preview.minimumThickness = AppTheme.Layout.finishPreviewMinHeight
        centerSplit.addSplitViewItem(preview)
        let jobs = NSSplitViewItem(viewController: exportJobsHC)
        jobs.minimumThickness = AppTheme.Layout.inspectorMinHeight
        exportJobsSplitItem = jobs
        centerSplit.addSplitViewItem(jobs)
        let center = NSSplitViewItem(viewController: centerSplit)
        center.minimumThickness = AppTheme.Layout.previewMinWidth
        target.addSplitViewItem(center)
        target.addSplitViewItem(makeInspectorItem())

        applyAfterLayout { [weak self, weak target, weak centerSplit] in
            guard let self, let target, let centerSplit else { return }
            let width = target.view.bounds.width
            self.positionIfUnsaved(target) {
                $0.setPosition(AppTheme.Layout.mediaPanelDefault, ofDividerAt: 0)
                $0.setPosition(width - AppTheme.Layout.inspectorDefault, ofDividerAt: 1)
            }
            target.view.layoutSubtreeIfNeeded()
            self.positionIfUnsaved(centerSplit) {
                $0.setPosition(round(centerSplit.view.bounds.height * AppTheme.Layout.finishPreviewFraction), ofDividerAt: 0)
            }
        }
    }

    // MARK: - Default layout

    private func buildDefaultLayout(into target: NSSplitViewController) {
        target.splitView.isVertical = false

        let hSplit = makeChildSplit(isVertical: true, autosave: SplitAutosave.defaultH)
        hSplit.addSplitViewItem(makeSidebarItem(host: editMediaHC, minimumThickness: AppTheme.Layout.mediaPanelMin))
        hSplit.addSplitViewItem(makePreviewItem())
        hSplit.addSplitViewItem(makeInspectorItem())

        let upper = NSSplitViewItem(viewController: hSplit)
        upper.minimumThickness = AppTheme.Layout.previewMinHeight
        target.addSplitViewItem(upper)
        target.addSplitViewItem(makeTimelineItem())

        // Positions are set against each inner split's own bounds — not
        // self.view.bounds, which includes the agent column's width.
        applyAfterLayout { [weak self, weak target, weak hSplit] in
            guard let self, let target, let hSplit else { return }
            let targetH = target.view.bounds.height
            self.positionIfUnsaved(target) { $0.setPosition(round(targetH * 0.7), ofDividerAt: 0) }
            target.view.layoutSubtreeIfNeeded()
            let hW = hSplit.view.bounds.width
            self.positionIfUnsaved(hSplit) {
                $0.setPosition(AppTheme.Layout.mediaPanelDefault, ofDividerAt: 0)
                $0.setPosition(hW - AppTheme.Layout.inspectorDefault, ofDividerAt: 1)
            }
        }
    }

    // MARK: - Media layout
    // [Media] | [Preview | Inspector] / [Toolbar + Timeline]

    private func buildMediaLayout(into target: NSSplitViewController) {
        target.splitView.isVertical = true

        let topSplit = makeChildSplit(isVertical: true, autosave: SplitAutosave.mediaTop)
        topSplit.addSplitViewItem(makePreviewItem())
        topSplit.addSplitViewItem(makeInspectorItem())

        let rightSplit = makeChildSplit(isVertical: false, autosave: SplitAutosave.mediaRight)
        let topItem = NSSplitViewItem(viewController: topSplit)
        topItem.minimumThickness = AppTheme.Layout.previewMinHeight
        rightSplit.addSplitViewItem(topItem)
        rightSplit.addSplitViewItem(makeTimelineItem())

        target.addSplitViewItem(makeSidebarItem(host: editMediaHC, minimumThickness: AppTheme.Layout.mediaPanelMin))
        target.addSplitViewItem(NSSplitViewItem(viewController: rightSplit))

        applyAfterLayout { [weak self, weak target, weak rightSplit, weak topSplit] in
            guard let self, let target, let rightSplit, let topSplit else { return }
            let targetW = target.view.bounds.width
            self.positionIfUnsaved(target) { $0.setPosition(round(targetW * 0.3), ofDividerAt: 0) }
            target.view.layoutSubtreeIfNeeded()
            let rightH = rightSplit.view.bounds.height
            self.positionIfUnsaved(rightSplit) { $0.setPosition(round(rightH * 0.55), ofDividerAt: 0) }
            rightSplit.view.layoutSubtreeIfNeeded()
            let topW = topSplit.view.bounds.width
            self.positionIfUnsaved(topSplit) { $0.setPosition(topW - AppTheme.Layout.inspectorDefault, ofDividerAt: 0) }
        }
    }

    // MARK: - Vertical layout
    // [Media | Inspector] / [Toolbar + Timeline] | [Preview]

    private func buildVerticalLayout(into target: NSSplitViewController) {
        target.splitView.isVertical = true

        let topSplit = makeChildSplit(isVertical: true, autosave: SplitAutosave.verticalTop)
        topSplit.addSplitViewItem(makeSidebarItem(host: editMediaHC, minimumThickness: AppTheme.Layout.mediaPanelMin))
        topSplit.addSplitViewItem(makeInspectorItem())

        let leftSplit = makeChildSplit(isVertical: false, autosave: SplitAutosave.verticalLeft)
        leftSplit.addSplitViewItem(NSSplitViewItem(viewController: topSplit))
        leftSplit.addSplitViewItem(makeTimelineItem())

        target.addSplitViewItem(NSSplitViewItem(viewController: leftSplit))
        target.addSplitViewItem(makePreviewItem())

        applyAfterLayout { [weak self, weak target, weak leftSplit, weak topSplit] in
            guard let self, let target, let leftSplit, let topSplit else { return }
            let targetW = target.view.bounds.width
            self.positionIfUnsaved(target) { $0.setPosition(round(targetW * 0.5), ofDividerAt: 0) }
            target.view.layoutSubtreeIfNeeded()
            let leftH = leftSplit.view.bounds.height
            self.positionIfUnsaved(leftSplit) { $0.setPosition(round(leftH * 0.55), ofDividerAt: 0) }
            leftSplit.view.layoutSubtreeIfNeeded()
            self.positionIfUnsaved(topSplit) { $0.setPosition(AppTheme.Layout.mediaPanelDefault, ofDividerAt: 0) }
        }
    }

    // MARK: - Shared item builders

    private func makeChildSplit(isVertical: Bool, autosave: String? = nil) -> NSSplitViewController {
        let vc = PaddedDividerSplitViewController()
        vc.splitView.isVertical = isVertical
        vc.splitView.dividerStyle = .thin
        vc.hadSavedFrames = SplitAutosave.hasSavedFrames(autosave)
        vc.pendingAutosaveName = autosave
        return vc
    }

    /// Default positions apply per split: each is skipped independently once it has autosaved frames.
    private func positionIfUnsaved(_ controller: NSSplitViewController, _ apply: (NSSplitView) -> Void) {
        guard let controller = controller as? PaddedDividerSplitViewController else { return }
        if let name = controller.pendingAutosaveName {
            // Restoring before the items have their mounted bounds can persist a minimum-height layout.
            controller.splitView.autosaveName = name
            controller.pendingAutosaveName = nil
        }
        guard !controller.hadSavedFrames else { return }
        apply(controller.splitView)
    }

    private func makeSidebarItem(
        host: NSViewController,
        minimumThickness: CGFloat,
        projectSurface: Bool = false
    ) -> NSSplitViewItem {
        let item = NSSplitViewItem(viewController: host)
        item.minimumThickness = minimumThickness
        item.holdingPriority = .editorFixedPanel
        item.canCollapse = false
        item.isCollapsed = !editor.mediaPanelVisible
        mediaSplitItem = item
        if projectSurface { cockpitSplitItem = item }
        return item
    }

    private func makePreviewItem() -> NSSplitViewItem {
        let item = NSSplitViewItem(viewController: previewHC)
        item.minimumThickness = AppTheme.Layout.previewMinWidth
        previewSplitItem = item
        return item
    }

    private func makeInspectorItem() -> NSSplitViewItem {
        let item = NSSplitViewItem(viewController: inspectorHC)
        item.minimumThickness = AppTheme.Layout.inspectorMin
        item.holdingPriority = .editorFixedPanel
        item.canCollapse = false
        item.isCollapsed = !editor.inspectorPanelVisible
        inspectorSplitItem = item
        return item
    }

    private func makeTimelineItem() -> NSSplitViewItem {
        let item = NSSplitViewItem(viewController: timelineHC)
        item.minimumThickness = AppTheme.Layout.timelineMinHeight
        item.holdingPriority = .editorFixedPanel
        timelineSplitItem = item
        return item
    }

    func applyPanelFocus(_ focusedPanel: EditorViewModel.FocusedPanel?) {
        for host in panelHosts {
            host.applyPanelFocus(focusedPanel)
        }
    }

    private func makeHosting<V: View>(_ content: V, panel: EditorViewModel.FocusedPanel) -> NSViewController {
        let hc = PanelHostingController(
            rootView: ProjectInterface { content }
                .environment(editor)
                .frame(minWidth: AppTheme.Spacing.none, maxWidth: .infinity, minHeight: AppTheme.Spacing.none, maxHeight: .infinity),
            panel: panel
        )
        panelHosts.append(hc)
        hc.applyPanelFocus(editor.focusedPanel)
        hc.view.setAccessibilityIdentifier(panel.accessibilityID)
        return hc
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if pendingPositioning != nil {
            schedulePendingPositioning(revision: layoutRevision)
        }
        updateTourFrame()   // see EditorSplitViewController+Tour.swift
    }

    private func applyAfterLayout(_ apply: @escaping () -> Void) {
        pendingPositioning = { [weak self] in
            guard let self else { return }
            // Restore and position against the user's layout, never against a maximized presentation.
            self.presentMaximize(nil)
            self.view.layoutSubtreeIfNeeded()
            apply()
            self.applyCurrentPresentationState()
        }
        view.needsLayout = true
    }

    private func schedulePendingPositioning(revision: UInt) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.layoutRevision == revision else { return }
            self.view.layoutSubtreeIfNeeded()
            self.runPendingPositioning()
            self.view.layoutSubtreeIfNeeded()
            // Positioning moves panels inside nested splits without laying out this root view.
            self.updateTourFrame()
        }
    }

    private func runPendingPositioning() {
        guard !isPositioning, view.bounds.width > 0, let work = pendingPositioning else { return }
        pendingPositioning = nil
        isPositioning = true
        work()
        isPositioning = false
    }

    private func applyCurrentPresentationState() {
        presentMaximize(mounted(editor.presentedMaximizedPanel))
    }

    private weak var mediaLibrarySplitItem: NSSplitViewItem?
}

struct MediaWorkspaceSidebar: View {
    @Environment(EditorViewModel.self) private var editor
    let workspace: EditorViewModel.WorkspaceFocus

    var body: some View {
        VStack(spacing: AppTheme.Spacing.none) {
            if let progress = editor.mediaImportProgress {
                MediaImportProgressBanner(progress: progress)
            }
            if let progress = editor.audioExtractionProgress {
                AudioExtractionProgressBanner(progress: progress)
            }
            MediaPanelView(workspace: workspace)
        }
    }
}

// MARK: - Timeline panel (focus-aware)

/// The one canonical timeline; edit mutations remain gated by `allowsTimelineEditChrome`.
private struct TimelinePanel: View {
    @Environment(EditorViewModel.self) private var editor

    var body: some View {
        VStack(spacing: AppTheme.Spacing.none) {
            ToolbarView().fixedSize(horizontal: false, vertical: true)
            TimelineContainerView()
                .tourAnchor(.timelineRuler)
        }
    }
}

// MARK: - Panel focus ring

@MainActor
private protocol PanelFocusUpdating: AnyObject {
    func applyPanelFocus(_ focusedPanel: EditorViewModel.FocusedPanel?)
}

// The panel frame's pixel alignment depends on the backing scale.
private final class PanelContainerView: NSView {
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }
}

private final class PanelHostingController<Content: View>: NSViewController, PanelFocusUpdating {
    private let hostingController: NSHostingController<Content>
    private let panel: EditorViewModel.FocusedPanel
    private let focusRing = CAShapeLayer()
    private var focusedPanel: EditorViewModel.FocusedPanel?

    init(rootView: Content, panel: EditorViewModel.FocusedPanel) {
        hostingController = NSHostingController(rootView: rootView)
        self.panel = panel
        super.init(nibName: nil, bundle: nil)
        // The split view owns panel geometry; content must not feed sizes back into Auto Layout.
        hostingController.sizingOptions = []
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let container = PanelContainerView()
        container.wantsLayer = true
        container.layer?.backgroundColor = AppTheme.Background.base.cgColor
        view = container

        addChild(hostingController)
        let hostedView = hostingController.view
        hostedView.wantsLayer = true
        hostedView.layer?.backgroundColor = AppTheme.Background.surface.cgColor
        hostedView.layer?.cornerRadius = AppTheme.Radius.sm
        hostedView.layer?.masksToBounds = true
        container.addSubview(hostedView)

        focusRing.fillColor = nil
        focusRing.strokeColor = AppTheme.Border.divider.cgColor
        focusRing.lineWidth = AppTheme.BorderWidth.thin
        focusRing.opacity = focusRingOpacity
        focusRing.zPosition = 1
        focusRing.actions = [
            "opacity": NSNull(),
            "path": NSNull(),
            "bounds": NSNull(),
            "position": NSNull(),
        ]
        container.layer?.addSublayer(focusRing)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let inset = AppTheme.Layout.panelGap / 2
        let bounds = view.bounds
        let horizontalInset = bounds.width > 2 * inset ? inset : AppTheme.Spacing.none
        let verticalInset = bounds.height > 2 * inset ? inset : AppTheme.Spacing.none
        // At 1x half the gap is half a pixel, which every hosted scroll view would carry as a clip offset.
        let panelFrame = view.backingAlignedRect(NSRect(x: bounds.minX + horizontalInset, y: bounds.minY + verticalInset,
            width: bounds.width - 2 * horizontalInset, height: bounds.height - 2 * verticalInset), options: .alignAllEdgesNearest)
        if hostingController.view.frame != panelFrame {
            hostingController.view.frame = panelFrame
        }
        // At 1x a stroke centred on the aligned panel edge would smear over two half-covered pixels.
        let ringOutset = focusRing.lineWidth / 2
        let ringFrame = view.backingAlignedRect(panelFrame.insetBy(dx: -ringOutset, dy: -ringOutset), options: .alignAllEdgesOutward)
            .insetBy(dx: ringOutset, dy: ringOutset)
        focusRing.frame = bounds
        focusRing.path = CGPath(
            roundedRect: ringFrame,
            cornerWidth: min(AppTheme.Radius.sm, ringFrame.width / 2),
            cornerHeight: min(AppTheme.Radius.sm, ringFrame.height / 2),
            transform: nil
        )
        if let scale = view.window?.backingScaleFactor {
            focusRing.contentsScale = scale
        }
    }

    func applyPanelFocus(_ focusedPanel: EditorViewModel.FocusedPanel?) {
        self.focusedPanel = focusedPanel
        guard isViewLoaded else { return }
        focusRing.opacity = focusRingOpacity
    }

    private var focusRingOpacity: Float {
        Float(focusedPanel == panel ? AppTheme.Opacity.opaque : AppTheme.Opacity.transparent)
    }
}
