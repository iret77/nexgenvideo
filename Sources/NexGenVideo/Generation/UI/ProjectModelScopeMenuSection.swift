import SwiftUI

/// Menu section for a picked model: keep it for this request, or make it the project's model for the use case.
struct ProjectModelScopeMenuSection: View {
    let editor: EditorViewModel
    let modelID: String
    let modelName: String
    let task: GenerationTask

    var body: some View {
        Section("Use \(modelName) for \(task.sectionTitle)") {
            Picker("Use", selection: Binding(
                get: { ProjectModelChoicePlan.Scope.thisTime },
                set: { scope in
                    if scope == .always { editor.setPreferredModel(modelID, for: task) }
                }
            )) {
                ForEach(ProjectModelChoicePlan.Scope.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }
}
