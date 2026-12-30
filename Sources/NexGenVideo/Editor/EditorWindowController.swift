import AppKit

// AppKit answered the document's manager during a restore despite the delegate; the window asks its controller itself.
final class EditorWindow: NSWindow {
    override var undoManager: UndoManager? {
        (windowController as? EditorWindowController)?.windowWillReturnUndoManager(self) ?? super.undoManager
    }

    // AppKit's own Undo/Redo action and validation bypass the override above.
    private var responderUndoManager: UndoManager? { firstResponder?.undoManager ?? undoManager }

    @objc func undo(_ sender: Any?) {
        guard let manager = responderUndoManager, manager.canUndo else { return }
        manager.undo()
    }

    @objc func redo(_ sender: Any?) {
        guard let manager = responderUndoManager, manager.canRedo else { return }
        manager.redo()
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case Selector(("undo:")):
            let manager = responderUndoManager
            menuItem.title = manager?.undoMenuItemTitle ?? menuItem.title
            return manager?.canUndo == true
        case Selector(("redo:")):
            let manager = responderUndoManager
            menuItem.title = manager?.redoMenuItemTitle ?? menuItem.title
            return manager?.canRedo == true
        default:
            return super.validateMenuItem(menuItem)
        }
    }
}

/// Window controller that handles keyboard shortcuts via the responder chain.
/// Forwards actions to the EditorViewModel owned by VideoProject.
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    let editorViewModel: EditorViewModel
    // A nil answer does not disable Edit › Undo; an empty manager that records nothing does.
    private let blockedUndoManager = UndoManager()
    private nonisolated(unsafe) var keyMonitor: Any?
    private nonisolated(unsafe) var mouseMonitor: Any?
    var onBecameKey: ((NSWindow) -> Void)?

    init(editorViewModel: EditorViewModel, window: NSWindow) {
        self.editorViewModel = editorViewModel
        super.init(window: window)
        blockedUndoManager.disableUndoRegistration()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        guard !editorViewModel.isProjectEditingPaused,
              !PipelineLedgerWriter.isRestoring(editor: editorViewModel) else { return blockedUndoManager }
        guard window === self.window else { return editorViewModel.undoManager }
        if editorViewModel.workspaceFocus == .production, editorViewModel.productionSelectedPhase == "storyboard",
           editorViewModel.focusedPanel == .project {
            return PipelineStoryboardEditor.undoManager(editor: editorViewModel)
        }
        return editorViewModel.undoManager
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === self.window else { return }
        onBecameKey?(window)
    }

    /// The visible titlebar is hidden (custom chrome), but the OS window title still feeds the window
    /// switcher, Mission Control, and screenshots — brand it. AppKit refreshes this whenever the
    /// document name changes. The em dash is fine in the OS title string (not visible-row copy).
    override func windowTitle(forDocumentDisplayName displayName: String) -> String {
        "NexGenVideo — \(displayName)"
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
    }

    func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.window?.isKeyWindow == true else { return event }
            return self.handleKeyDown(event) ? nil : event
        }

        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, self.window?.isKeyWindow == true else { return event }
            let hitView = self.window?.contentView?.hitTest(event.locationInWindow)
            self.resignStaleFocus(hitView: hitView)
            self.handlePanelClick(hitView: hitView)
            return event
        }
    }

    /// Space and Return belong to a focused thumbnail; every other shortcut stays with the editor.
    static func opensFocusedThumbnail(_ keyCode: UInt16) -> Bool { keyCode == 49 || keyCode == 36 }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        if editorViewModel.productionImagePresentation?.isCurrent(editorViewModel) == true
            || (editorViewModel.focusedImageThumbnail != nil && Self.opensFocusedThumbnail(event.keyCode)) { return false }
        if event.keyCode == 6, event.modifierFlags.contains(.command), !isTextInputFocused,
           (editorViewModel.isProjectEditingPaused || PipelineLedgerWriter.isRestoring(editor: editorViewModel)) { return true }
        if !canRouteEditorCommands || isTextInputFocused || window?.firstResponder is NSControl {
            return false
        }

        if editorViewModel.focusedPanel == .mediaFolders { return false }

        let mods = event.modifierFlags
        let shift = mods.contains(.shift)
        let cmd = mods.contains(.command)
        let rangeMarkShortcut = mods.intersection([.command, .option, .control]).isEmpty

        if canHandleMediaShortcut(), !shift,
           let direction = mediaArrowDirection(for: event.keyCode) {
            editorViewModel.moveMediaSelection(direction: direction)
            return true
        }

        switch event.keyCode {
        case 49: // Space
            if editorViewModel.workspaceFocus == .media,
               editorViewModel.focusedPanel == .media,
               editorViewModel.selectedMediaAssetIds.count == 1,
               let id = editorViewModel.selectedMediaAssetIds.first,
               let asset = editorViewModel.mediaAssets.first(where: { $0.id == id && $0.type == .image && !$0.isGenerating }) {
                editorViewModel.openMediaImageViewer(asset)
                return true
            }
            if editorViewModel.toggleProductionArtifactPlayback() { return true }
            editorViewModel.togglePlayback()
            return true

        case 123: // Left arrow
            editorViewModel.stepActivePreview(by: shift ? -5 : -1)
            return true

        case 124: // Right arrow
            editorViewModel.stepActivePreview(by: shift ? 5 : 1)
            return true

        case 51: // Delete/Backspace
            return performContextualDelete(ripple: shift)


        case 8: // C key
            if !cmd, canHandleTimelineEditShortcut() {
                editorViewModel.toolMode = .razor
                return true
            }
            return false

        case 9: // V key
            if !cmd, canHandleTimelineEditShortcut() {
                editorViewModel.toolMode = .pointer
                return true
            }
            return false

        case 17: // T key
            if !cmd, editorViewModel.allowsTimelineEditChrome {
                editorViewModel.toolMode = .slip
                return true
            }
            return false

        case 34: // I key
            if rangeMarkShortcut, let asset = activeRangeSource {
                editorViewModel.markSourceIn(asset)
                return true
            }
            if rangeMarkShortcut, canHandleTimelineEditShortcut() {
                editorViewModel.markTimelineRangeStart()
                return true
            }
            return false

        case 31: // O key
            if rangeMarkShortcut, let asset = activeRangeSource {
                editorViewModel.markSourceOut(asset)
                return true
            }
            if rangeMarkShortcut, canHandleTimelineEditShortcut() {
                editorViewModel.markTimelineRangeEnd()
                return true
            }
            return false

        case 46: // M key
            guard !cmd else { return false }
            if shift {
                guard editorViewModel.canPresentMarkerPanel else { return false }
                editorViewModel.markerPanelPresented = true
            } else if editorViewModel.allowsTimelineEditChrome {
                editorViewModel.addTimelineMarkerAtSelection()
            } else {
                return false
            }
            return true

        case 33: // [ key
            guard canHandleTimelineEditShortcut() else { return false }
            editorViewModel.trimStartToPlayhead()
            return true

        case 30: // ] key
            guard canHandleTimelineEditShortcut() else { return false }
            editorViewModel.trimEndToPlayhead()
            return true

        case 50: // ` backtick — maximize focused panel; ⇧` — toggle theater (full-window player)
            if mods.intersection([.command, .option, .control, .shift]).isEmpty {
                toggleMaximizePanelAction()
                return true
            }
            if shift, mods.intersection([.command, .option, .control]).isEmpty {
                editorViewModel.toggleTheater()
                return true
            }
            return false

        case 36: // Return / Enter
            if canHandleMediaShortcut(),
               editorViewModel.selectedFolderIds.count == 1,
               let folderId = editorViewModel.selectedFolderIds.first {
                editorViewModel.mediaPanelOpenFolderId = folderId
                return true
            }
            if editorViewModel.cropEditingActive {
                editorViewModel.cropEditingActive = false
                return true
            }
            return false

        case 53: // Escape
            if editorViewModel.theaterActive {
                editorViewModel.theaterActive = false
                return true
            }
            if editorViewModel.pendingSwapClipId != nil {
                editorViewModel.cancelMediaSwap()
                return true
            }
            if editorViewModel.cropEditingActive {
                editorViewModel.cropEditingActive = false
                return true
            }
            if editorViewModel.maximizedPanel != nil {
                editorViewModel.maximizedPanel = nil
                return true
            }
            if canHandleTimelineEditShortcut() {
                NotificationCenter.default.post(
                    name: .cancelTimelineInteraction,
                    object: editorViewModel
                )
                editorViewModel.selectedClipIds.removeAll()
                editorViewModel.selectedTimelineMarkerIds.removeAll()
                editorViewModel.timelineMarkerPreview = nil
                editorViewModel.clearTimelineRange()
                editorViewModel.toolMode = .pointer
                return true
            }
            return false


        default:
            return false
        }
    }

    private var activeRangeSource: MediaAsset? {
        guard editorViewModel.workspaceFocus == .edit,
              case .mediaAsset(let id, _, _) = editorViewModel.activePreviewTab,
              let asset = editorViewModel.mediaAssets.first(where: { $0.id == id }),
              editorViewModel.sourceFrameRange(for: asset) != nil else { return nil }
        return asset
    }

    private func mediaArrowDirection(for keyCode: UInt16) -> EditorViewModel.MediaSelectionDirection? {
        switch keyCode {
        case 123: .left
        case 124: .right
        case 125: .down
        case 126: .up
        default: nil
        }
    }

    private var canRouteEditorCommands: Bool {
        guard let window else { return false }
        return !editorViewModel.isProjectEditingPaused && window.isKeyWindow && window.attachedSheet == nil && NSApp.modalWindow == nil
    }

    private var isTextInputFocused: Bool {
        guard let responder = window?.firstResponder else { return false }
        if let textView = responder as? NSTextView { return textView.isEditable || textView.isSelectable }
        if let textField = responder as? NSTextField { return textField.isEditable }
        return false
    }

    private func handlePanelClick(hitView: NSView?) {
        var view = hitView
        while let v = view {
            if let panel = EditorViewModel.FocusedPanel(accessibilityID: v.accessibilityIdentifier()) {
                editorViewModel.focusedPanel = panel
                return
            }
            view = v.superview
        }
    }

    /// Clear stale first-responder focus before the click is dispatched.
    private func resignStaleFocus(hitView: NSView?) {
        // Don't disturb a deliberate click into a text input.
        if hitView is NSTextView || hitView is NSTextField { return }
        guard let responder = window?.firstResponder,
              let view = responder as? NSView, view !== window?.contentView else { return }
        window?.makeFirstResponder(nil)
    }
}

// MARK: - EditorActions (responder chain)

extension EditorWindowController: EditorActions {
    @objc func splitAtPlayhead(_ sender: Any?) {
        guard canHandleTimelineEditShortcut() else { return }
        editorViewModel.splitAtPlayhead()
    }
    @objc func trimStartToPlayhead(_ sender: Any?) {
        guard canHandleTimelineEditShortcut() else { return }
        editorViewModel.trimStartToPlayhead()
    }
    @objc func trimEndToPlayhead(_ sender: Any?) {
        guard canHandleTimelineEditShortcut() else { return }
        editorViewModel.trimEndToPlayhead()
    }
    @objc func deleteSelectedClips(_ sender: Any?) {
        _ = performContextualDelete(ripple: false)
    }
    @objc func playPause(_ sender: Any?) {
        guard canRouteEditorCommands, !isTextInputFocused else { return }
        editorViewModel.togglePlayback()
    }
    @objc func stepFrameForward(_ sender: Any?) {
        guard canRouteEditorCommands, !isTextInputFocused else { return }
        editorViewModel.stepActivePreview(by: 1)
    }
    @objc func stepFrameBackward(_ sender: Any?) {
        guard canRouteEditorCommands, !isTextInputFocused else { return }
        editorViewModel.stepActivePreview(by: -1)
    }
    @objc func skipFramesForward(_ sender: Any?) {
        guard canRouteEditorCommands, !isTextInputFocused else { return }
        editorViewModel.stepActivePreview(by: 5)
    }
    @objc func skipFramesBackward(_ sender: Any?) {
        guard canRouteEditorCommands, !isTextInputFocused else { return }
        editorViewModel.stepActivePreview(by: -5)
    }
    @objc func addTimelineMarker(_ sender: Any?) {
        guard canHandleTimelineEditShortcut() else { return }
        editorViewModel.addTimelineMarkerAtSelection()
    }
    @objc func showTimelineMarkers(_ sender: Any?) {
        guard canRouteEditorCommands, editorViewModel.canPresentMarkerPanel else { return }
        editorViewModel.markerPanelPresented = true
    }


    @objc func importMedia(_ sender: Any?) {
        guard canRouteEditorCommands else { return }
        MediaImportFlow.present(
            editor: editorViewModel,
            destinationFolderId: editorViewModel.mediaPanelCurrentFolderId
        )
    }

    @objc func importFilmFlow(_ sender: Any?) {
        guard canRouteEditorCommands, let window,
              FilmFlowImportPresenter.canPresent(editor: editorViewModel) else { return }
        FilmFlowImportPresenter.present(editor: editorViewModel, in: window)
    }

    @objc func showExport(_ sender: Any?) {
        guard canRouteEditorCommands else { return }
        editorViewModel.showExportDialog = true
    }

    @objc override func selectAll(_ sender: Any?) {
        if canHandleMediaShortcut() {
            editorViewModel.selectAllMediaPanelItems()
        } else if canHandleTimelineEditShortcut() {
            editorViewModel.selectedClipIds = Set(editorViewModel.timeline.tracks.flatMap(\.clips).map(\.id))
            editorViewModel.inspectedObject = editorViewModel.selectionInspectedObject
        }
    }

    @objc func copy(_ sender: Any?) {
        guard canHandleClipboardShortcut(),
              !editorViewModel.selectedClipIds.isEmpty else { return }
        editorViewModel.copySelectedClipsToClipboard()
    }

    @objc func cut(_ sender: Any?) {
        guard canHandleClipboardShortcut(),
              !editorViewModel.selectedClipIds.isEmpty else { return }
        editorViewModel.cutSelectedClipsToClipboard()
    }

    @objc func paste(_ sender: Any?) {
        if canHandleMediaShortcut() {
            editorViewModel.mediaPanelPasteRequestTick &+= 1
            return
        }
        guard canHandleClipboardShortcut(),
              editorViewModel.canPasteClips else { return }
        editorViewModel.pasteClipsAtPlayhead()
    }

    private func canHandleClipboardShortcut() -> Bool {
        canHandleTimelineEditShortcut()
    }

    private func canHandleTimelineEditShortcut() -> Bool {
        canRouteEditorCommands && !isTextInputFocused
            && editorViewModel.workspaceFocus == .edit
            && editorViewModel.focusedPanel == .timeline
            && editorViewModel.activePreviewTab == .timeline
            && !editorViewModel.theaterActive
            && (editorViewModel.maximizedPanel == nil || editorViewModel.maximizedPanel == .timeline)
    }

    private func canHandleMediaShortcut() -> Bool {
        canRouteEditorCommands && !isTextInputFocused
            && (editorViewModel.workspaceFocus == .media || editorViewModel.workspaceFocus == .edit)
            && editorViewModel.focusedPanel == .media
            && (editorViewModel.workspaceFocus == .media || editorViewModel.isSidebarPresented)
    }

    @discardableResult
    private func performContextualDelete(ripple: Bool) -> Bool {
        if canHandleMediaShortcut() {
            return editorViewModel.deleteMediaSelection()
        }
        guard canHandleTimelineEditShortcut() else { return false }
        if !editorViewModel.selectedTimelineMarkerIds.isEmpty {
            try? editorViewModel.deleteTimelineMarkers(ids: editorViewModel.selectedTimelineMarkerIds)
        } else if ripple, editorViewModel.selectedGap != nil {
            editorViewModel.rippleDeleteSelectedGap()
        } else if ripple {
            editorViewModel.rippleDeleteSelectedClips()
        } else {
            editorViewModel.deleteSelectedClips()
        }
        return true
    }

    @objc func toggleMediaPanel(_ sender: Any?) { editorViewModel.toggleSidebarPresentation() }
    @objc func toggleInspectorPanel(_ sender: Any?) { editorViewModel.toggleInspectorPresentation() }

    @objc func toggleAgentPanel(_ sender: Any?) { editorViewModel.agentPanelVisible.toggle() }
    @objc func newAgentConversation(_ sender: Any?) {
        guard !editorViewModel.agentService.isComposerBlocked,
              !editorViewModel.agentService.isStreaming else { return }
        editorViewModel.agentPanelVisible = true
        editorViewModel.agentService.startNewConversation()
    }
    @objc func showAgentConversationHistory(_ sender: Any?) {
        editorViewModel.agentPanelVisible = true
        editorViewModel.agentConversationHistoryPresented = true
    }
    @objc func selectPreviousAgentConversation(_ sender: Any?) {
        editorViewModel.agentPanelVisible = true
        editorViewModel.agentService.selectAdjacentOpenSession(offset: -1)
    }
    @objc func selectNextAgentConversation(_ sender: Any?) {
        editorViewModel.agentPanelVisible = true
        editorViewModel.agentService.selectAdjacentOpenSession(offset: 1)
    }
    @objc func closeAgentConversation(_ sender: Any?) {
        guard !editorViewModel.agentService.isComposerBlocked,
              !editorViewModel.agentService.isStreaming,
              let id = editorViewModel.agentService.currentSessionId else { return }
        editorViewModel.agentService.closeTab(id)
    }
    @objc func toggleMaximizePanel(_ sender: Any?) { toggleMaximizePanelAction() }
    @objc func setLayoutDefault(_ sender: Any?) { editorViewModel.layoutPreset = .default }
    @objc func setLayoutMedia(_ sender: Any?) { editorViewModel.layoutPreset = .media }
    @objc func setLayoutVertical(_ sender: Any?) { editorViewModel.layoutPreset = .vertical }
    @objc func setWorkspaceMedia(_ sender: Any?) { editorViewModel.setWorkspaceFocus(.media) }
    @objc func setWorkspaceProduction(_ sender: Any?) { editorViewModel.setWorkspaceFocus(.production) }
    @objc func setWorkspaceEdit(_ sender: Any?) { editorViewModel.setWorkspaceFocus(.edit) }
    @objc func setWorkspacePostproduction(_ sender: Any?) { editorViewModel.setWorkspaceFocus(.postproduction) }
    @objc func setWorkspaceExport(_ sender: Any?) { editorViewModel.setWorkspaceFocus(.export) }
    @objc func toggleTheater(_ sender: Any?) { editorViewModel.toggleTheater() }

    private func toggleMaximizePanelAction() {
        if editorViewModel.maximizedPanel != nil {
            editorViewModel.maximizedPanel = nil
        } else if let panel = editorViewModel.focusedPanel {
            editorViewModel.maximizedPanel = panel
        }
    }

    @objc func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard canRouteEditorCommands else { return false }
        switch menuItem.action {
        case #selector(importFilmFlow(_:)):
            return FilmFlowImportPresenter.canPresent(editor: editorViewModel)
        case #selector(toggleMediaPanel(_:)):
            menuItem.state = editorViewModel.isSidebarPresented ? .on : .off
            return true
        case #selector(toggleInspectorPanel(_:)):
            menuItem.state = editorViewModel.isInspectorPresented ? .on : .off
            return true
        case #selector(toggleAgentPanel(_:)):
            menuItem.state = editorViewModel.agentPanelVisible ? .on : .off
            return true
        case #selector(newAgentConversation(_:)):
            return editorViewModel.agentService.canStartNewConversation
        case #selector(closeAgentConversation(_:)):
            return !editorViewModel.agentService.isComposerBlocked
                && !editorViewModel.agentService.isStreaming
        case #selector(selectPreviousAgentConversation(_:)),
             #selector(selectNextAgentConversation(_:)):
            return !editorViewModel.agentService.isComposerBlocked
                && !editorViewModel.agentService.isStreaming
                && editorViewModel.agentService.openSessions.count > 1
        case #selector(toggleMaximizePanel(_:)):
            menuItem.state = editorViewModel.maximizedPanel != nil ? .on : .off
            return !isTextInputFocused
                && (editorViewModel.maximizedPanel != nil || editorViewModel.focusedPanel != nil)
        case #selector(setLayoutDefault(_:)):
            menuItem.state = editorViewModel.layoutPreset == .default ? .on : .off
            return editorViewModel.workspaceFocus == .edit
        case #selector(setLayoutMedia(_:)):
            menuItem.state = editorViewModel.layoutPreset == .media ? .on : .off
            return editorViewModel.workspaceFocus == .edit
        case #selector(setLayoutVertical(_:)):
            menuItem.state = editorViewModel.layoutPreset == .vertical ? .on : .off
            return editorViewModel.workspaceFocus == .edit
        case #selector(setWorkspaceMedia(_:)):
            menuItem.state = editorViewModel.workspaceFocus == .media ? .on : .off
            return true
        case #selector(setWorkspaceProduction(_:)):
            menuItem.state = editorViewModel.workspaceFocus == .production ? .on : .off
            return true
        case #selector(setWorkspaceEdit(_:)):
            menuItem.state = editorViewModel.workspaceFocus == .edit ? .on : .off
            return true
        case #selector(setWorkspacePostproduction(_:)):
            menuItem.state = editorViewModel.workspaceFocus == .postproduction ? .on : .off
            return true
        case #selector(setWorkspaceExport(_:)):
            menuItem.state = editorViewModel.workspaceFocus == .export ? .on : .off
            return true
        case #selector(toggleTheater(_:)):
            menuItem.state = editorViewModel.theaterActive ? .on : .off
            return !isTextInputFocused
        case #selector(playPause(_:)), #selector(stepFrameForward(_:)), #selector(stepFrameBackward(_:)),
             #selector(skipFramesForward(_:)), #selector(skipFramesBackward(_:)):
            return !isTextInputFocused && editorViewModel.activePreviewTab.clipType != .document
                && editorViewModel.activePreviewTab.clipType != .image
        case #selector(splitAtPlayhead(_:)),
             #selector(trimStartToPlayhead(_:)),
             #selector(trimEndToPlayhead(_:)):
            return canHandleTimelineEditShortcut()
        case #selector(addTimelineMarker(_:)):
            return canHandleTimelineEditShortcut()
        case #selector(showTimelineMarkers(_:)):
            return editorViewModel.canPresentMarkerPanel
        case #selector(deleteSelectedClips(_:)):
            if canHandleMediaShortcut() {
                return !editorViewModel.selectedFolderIds.isEmpty
                    || !editorViewModel.selectedMediaAssetIds.isEmpty
            }
            return canHandleTimelineEditShortcut() && !editorViewModel.selectedClipIds.isEmpty

        case #selector(selectAll(_:)):
            return canHandleMediaShortcut() ? !editorViewModel.mediaPanelOrderedItemIds.isEmpty
                : canHandleTimelineEditShortcut() && !editorViewModel.timeline.tracks.flatMap(\.clips).isEmpty
        case #selector(copy(_:)), #selector(cut(_:)):
            return canHandleClipboardShortcut() && !editorViewModel.selectedClipIds.isEmpty
        case #selector(paste(_:)):
            if canHandleMediaShortcut() {
                return MediaTab.clipboardHasImportableMedia()
            }
            return canHandleClipboardShortcut() && editorViewModel.canPasteClips
        default:
            return true
        }
    }
}
