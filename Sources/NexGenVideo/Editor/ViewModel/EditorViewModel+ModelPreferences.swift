import AppKit

extension EditorViewModel {
    /// Sets or clears (`nil`) the project's preferred model for a task as one undoable project edit.
    func setPreferredModel(_ id: String?, for task: GenerationTask) {
        var next = projectModelPreferences
        next.setModelID(id, for: task)
        guard next != projectModelPreferences else { return }
        swapModelPreferences(to: next, from: projectModelPreferences)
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
