import AppKit

extension EditorViewModel {
    /// Sets or clears (`nil`) the project's preferred model for a task as one undoable project edit. Preferences this
    /// build can't read are replaced only after the user confirms; `false` when they keep them.
    @discardableResult
    func setPreferredModel(_ id: String?, for task: GenerationTask) -> Bool {
        var next = projectModelPreferences
        if next.isUnreadable {
            guard confirmReplacingUnreadableModelPreferences() else { return false }
            next = next.replacingUnreadable()
        }
        next.setModelID(id, for: task)
        guard next != projectModelPreferences else { return true }
        swapModelPreferences(to: next, from: projectModelPreferences)
        return true
    }

    /// The file a newer app wrote into the open copy counts from now on, so a later choice asks before it replaces it.
    func adoptNewerModelPreferences() {
        guard let workingRoot, let saved = projectModelPreferences.newerSaved(in: workingRoot) else { return }
        projectModelPreferences = saved
    }

    static func confirmReplacingUnreadableModelPreferencesWithAlert() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Replace this project's preferred models?")
        alert.informativeText = String(
            localized: "They can't be read and may come from a newer NexGenVideo. Saving this choice replaces all of them."
        )
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "Replace"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func swapModelPreferences(to next: ProjectModelPreferences, from previous: ProjectModelPreferences) {
        let opensGroup = undoManager?.groupingLevel == 0
        if opensGroup { undoManager?.beginUndoGrouping() }
        undoManager?.registerUndo(withTarget: self) { editor in
            editor.swapModelPreferences(to: previous, from: next)
        }
        undoManager?.setActionName("Change Preferred Model")
        if opensGroup { undoManager?.endUndoGrouping() }
        projectModelPreferences = next
    }
}
