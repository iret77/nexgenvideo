import SwiftUI

/// What Project Settings shows for the project's preferred models; free of view state so it can be tested.
struct ProjectModelPreferencesProjection: Equatable {
    struct Choice: Identifiable, Equatable {
        let id: String
        let name: String
    }

    struct Row: Identifiable, Equatable {
        let task: GenerationTask
        let preferredName: String
        let choices: [Choice]
        let setupDefaultName: String?
        /// Set when the preferred model can't be used and the setup default applies.
        let warning: String?
        let route: ProjectModelRoute

        var id: String { task.rawValue }
    }

    struct AddableTask: Identifiable, Equatable {
        let task: GenerationTask
        let choices: [Choice]

        var id: String { task.rawValue }
    }

    let rows: [Row]
    let addable: [AddableTask]
    let unreadable: Bool

    init(
        preferences: ProjectModelPreferences,
        state: ModelSetupState,
        catalogLoaded: Bool,
        isEnabled: (String) -> Bool
    ) {
        let index = state.index
        func choices(_ task: GenerationTask) -> [Choice] {
            ProjectModelRouting.choices(for: task, state: state)
                .map { Choice(id: $0, name: ProjectModelRouting.displayName($0, index: index)) }
        }
        rows = GenerationTask.allCases.compactMap { task -> Row? in
            let route = ProjectModelRouting.route(for: task, preferences: preferences, state: state, isEnabled: isEnabled)
            guard let preferredID = route.preferredID else { return nil }
            let preferredName = ProjectModelRouting.displayName(preferredID, index: index)
            let defaultName = route.setupDefaultID.map { ProjectModelRouting.displayName($0, index: index) }
            var warning: String?
            if catalogLoaded, let problem = route.problem {
                let fallback = defaultName.map { String(localized: "Using \($0) from the setup.") }
                    ?? String(localized: "No model in the setup can run.")
                warning = String(localized: "\(preferredName) can't be used.") + " "
                    + ProjectModelRouting.explanation(problem, task: task) + " " + fallback
            }
            return Row(task: task, preferredName: preferredName, choices: choices(task),
                       setupDefaultName: defaultName, warning: warning, route: route)
        }
        let preferred = Set(rows.map(\.task))
        addable = state.setups.map(\.task).filter { !preferred.contains($0) }.compactMap { task -> AddableTask? in
            let options = choices(task)
            return options.isEmpty ? nil : AddableTask(task: task, choices: options)
        }
        unreadable = preferences.isUnreadable
    }
}

/// Lists, changes and clears the project's preferred model per task.
struct ProjectModelPreferencesSection: View {
    @Environment(EditorViewModel.self) private var editor
    private let modelPreferences: ModelPreferences
    private let catalog: ModelCatalog

    init(modelPreferences: ModelPreferences? = nil, catalog: ModelCatalog? = nil) {
        self.modelPreferences = modelPreferences ?? .shared
        self.catalog = catalog ?? .shared
    }

    var body: some View {
        let catalogLoaded = catalog.isLoaded
        let projection = ProjectModelPreferencesProjection(
            preferences: editor.projectModelPreferences,
            state: modelPreferences.state,
            catalogLoaded: catalogLoaded,
            isEnabled: { modelPreferences.isEnabled($0, in: editor) }
        )
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            Text("PREFERRED MODELS")
                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                .tracking(AppTheme.Tracking.wide)
                .foregroundStyle(AppTheme.Text.mutedColor)
            Text(projection.rows.isEmpty
                 ? "No preferred models. The agent picks the model that fits each request from the setups in Settings → Models."
                 : "The agent uses these models in this project. For other use cases it picks the model that fits each request from its setup in Settings → Models.")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .fixedSize(horizontal: false, vertical: true)
            if projection.unreadable {
                Label("This project's preferred models can't be read; they may come from a newer NexGenVideo. Setup defaults apply. Choosing a preferred model replaces them.",
                      systemImage: "exclamationmark.triangle")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Status.warningColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !catalogLoaded && !projection.rows.isEmpty {
                Text("Models are still loading.")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.mutedColor)
            }
            ForEach(projection.rows) { row in
                preferenceRow(row)
            }
            if !projection.addable.isEmpty {
                addMenu(projection.addable)
            }
        }
    }

    private func preferenceRow(_ row: ProjectModelPreferencesProjection.Row) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text(row.task.sectionTitle)
                .interfaceFont(size: AppTheme.Typography.ui)
                .reviewAcceptanceProbe("project.settings.preferredModel.title." + row.task.rawValue, text: row.task.sectionTitle)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
            Menu {
                ForEach(row.choices) { choice in
                    Button {
                        editor.setPreferredModel(choice.id, for: row.task)
                    } label: {
                        HStack {
                            Text(choice.name)
                            Spacer()
                            if choice.id == row.route.preferredID { Image(systemName: "checkmark") }
                        }
                    }
                }
                Divider() // app-theme: native-menu-divider
                Button(row.setupDefaultName.map { String(localized: "Use Setup Default (\($0))") }
                       ?? String(localized: "Use Setup Default")) {
                    editor.setPreferredModel(nil, for: row.task)
                }
            } label: {
                menuLabel(row.preferredName, warning: row.warning != nil)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize(horizontal: false, vertical: true)
            .reviewAcceptanceProbe("project.settings.preferredModel." + row.task.rawValue, text: row.preferredName)
            if let warning = row.warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Status.warningColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .reviewAcceptanceProbe("project.settings.preferredModel.fallback." + row.task.rawValue, text: warning)
            }
        }
    }

    private func addMenu(_ tasks: [ProjectModelPreferencesProjection.AddableTask]) -> some View {
        Menu {
            ForEach(tasks) { item in
                Menu(item.task.sectionTitle) {
                    ForEach(item.choices) { choice in
                        Button(choice.name) { editor.setPreferredModel(choice.id, for: item.task) }
                    }
                }
            }
        } label: {
            HStack(spacing: AppTheme.Spacing.xxs) {
                Image(systemName: "plus")
                    .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                Text("Add Preferred Model")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
            .padding(.horizontal, AppTheme.Spacing.xs)
            .interfaceControlHeight()
            .hoverHighlight(cornerRadius: AppTheme.Radius.sm)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .reviewAcceptanceProbe("project.settings.preferredModel.add", text: "Add Preferred Model")
    }

    private func menuLabel(_ name: String, warning: Bool) -> some View {
        HStack(spacing: AppTheme.Spacing.xxs) {
            Text(name)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(warning ? AppTheme.Text.tertiaryColor : AppTheme.Text.secondaryColor)
                .lineLimit(1)
                .truncationMode(.middle)
            Image(systemName: "chevron.down")
                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.mutedColor)
        }
        .padding(.horizontal, AppTheme.Spacing.xs)
        .interfaceControlHeight()
        .hoverHighlight(cornerRadius: AppTheme.Radius.sm)
    }
}
