import Foundation

/// Which model a task uses in one project: a usable project preference wins over the setup default.
struct ProjectModelRoute: Sendable, Equatable {
    enum Source: String, Sendable {
        case project
        case setup
    }

    enum Problem: String, Sendable {
        case notInCatalog = "not_in_catalog"
        case taskUnsupported = "task_unsupported"
        case notRunnable = "not_runnable"
        case notEnabled = "not_enabled"
    }

    let task: GenerationTask
    let preferredID: String?
    /// Why the preferred model can't be used; `nil` when it can or when there is none.
    let problem: Problem?
    /// The setup's first usable model.
    let setupDefaultID: String?

    var source: Source { preferredID != nil && problem == nil ? .project : .setup }
    var modelID: String? { source == .project ? preferredID : setupDefaultID }
    var fallsBack: Bool { preferredID != nil && problem != nil }
}

enum ProjectModelRouting {
    static func route(
        for task: GenerationTask,
        preferences: ProjectModelPreferences,
        state: ModelSetupState,
        isEnabled: (String) -> Bool
    ) -> ProjectModelRoute {
        let index = state.index
        let preferredID = preferences.isUnreadable ? nil : preferences.modelID(for: task)
        return ProjectModelRoute(
            task: task,
            preferredID: preferredID,
            problem: preferredID.flatMap { problem(with: $0, for: task, index: index, isEnabled: isEnabled) },
            setupDefaultID: state.setup(for: task)?.effectiveIDs.first {
                index.isRunnable($0) && isEnabled($0)
            }
        )
    }

    /// The model a picker starts a job with: the routed model of the first use case, most specific first,
    /// that the picker offers. The agent's `generate_*` default follows the same route.
    static func routedModelID(
        for tasks: [GenerationTask],
        offered: [String],
        preferences: ProjectModelPreferences,
        state: ModelSetupState,
        isEnabled: (String) -> Bool
    ) -> String? {
        for task in tasks {
            if let id = route(for: task, preferences: preferences, state: state, isEnabled: isEnabled).modelID,
               offered.contains(id) {
                return id
            }
        }
        return nil
    }

    /// Whether a model picked for one job is now the project's preference the picker routes to: the pick no longer
    /// overrides the route, so the picker follows it again and a later preference change, such as Use Setup
    /// Default, reaches the picker.
    static func isRoutedPreference(
        _ id: String,
        for tasks: [GenerationTask],
        offered: [String],
        preferences: ProjectModelPreferences,
        state: ModelSetupState,
        isEnabled: (String) -> Bool
    ) -> Bool {
        for task in tasks {
            let route = route(for: task, preferences: preferences, state: state, isEnabled: isEnabled)
            if let routed = route.modelID, offered.contains(routed) {
                return route.source == .project && routed == id
            }
        }
        return false
    }

    static func problem(
        with id: String,
        for task: GenerationTask,
        index: ModelCatalogIndex,
        isEnabled: (String) -> Bool
    ) -> ProjectModelRoute.Problem? {
        guard let listing = index.listing(id) else { return .notInCatalog }
        guard listing.tasks.contains(task) else { return .taskUnsupported }
        guard index.isRunnable(id) else { return .notRunnable }
        guard isEnabled(id) else { return .notEnabled }
        return nil
    }

    /// Choosing the model "Always in This Project" would change the preference, and the model can be one.
    static func canPrefer(
        _ id: String,
        for task: GenerationTask,
        preferences: ProjectModelPreferences,
        state: ModelSetupState,
        isEnabled: (String) -> Bool
    ) -> Bool {
        preferences.modelID(for: task) != id && problem(with: id, for: task, index: state.index, isEnabled: isEnabled) == nil
    }

    /// Models a project can prefer for the task: the setup's usable models in order, then other usable ones.
    static func choices(
        for task: GenerationTask,
        state: ModelSetupState,
        isEnabled: (String) -> Bool
    ) -> [String] {
        let index = state.index
        let setupIDs = state.setup(for: task)?.effectiveIDs ?? []
        let ordered = setupIDs + index.listings(serving: task).map(\.id).filter { !setupIDs.contains($0) }
        var seen = Set<String>()
        return ordered.filter { id in
            seen.insert(id).inserted && problem(with: id, for: task, index: index, isEnabled: isEnabled) == nil
        }
    }

    static func displayName(_ id: String, index: ModelCatalogIndex) -> String {
        index.listing(id)?.displayName ?? ModelCatalog.deriveLogicalId(id)
    }

    static func explanation(_ problem: ProjectModelRoute.Problem, task: GenerationTask) -> String {
        switch problem {
        case .notInCatalog: String(localized: "It's no longer in the model catalog.")
        case .taskUnsupported: String(localized: "It no longer supports \(task.sectionTitle).")
        case .notRunnable: String(localized: "None of your connected providers can run it.")
        case .notEnabled: String(localized: "It isn't in your setups in Settings → Models.")
        }
    }
}
