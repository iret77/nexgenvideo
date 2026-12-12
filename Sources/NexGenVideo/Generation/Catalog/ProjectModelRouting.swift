import Foundation

/// Which model a task uses in one project: a usable project preference is binding; otherwise the agent picks from
/// the setup by fit, and a call without a model, like a panel, starts with the setup default.
struct ProjectModelRoute: Sendable, Equatable {
    enum Source: String, Sendable {
        case project
        case setup
    }

    enum Problem: String, Sendable {
        case notInCatalog = "not_in_catalog"
        case taskUnsupported = "task_unsupported"
        case notRunnable = "not_runnable"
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
            problem: preferredID.flatMap { problem(with: $0, for: task, index: index) },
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

    /// A project's choice counts as enabled for it, so only the catalog, the use case and a provider can rule it out.
    static func problem(
        with id: String,
        for task: GenerationTask,
        index: ModelCatalogIndex
    ) -> ProjectModelRoute.Problem? {
        guard let listing = index.listing(id) else { return .notInCatalog }
        guard listing.tasks.contains(task) else { return .taskUnsupported }
        guard index.isRunnable(id) else { return .notRunnable }
        return nil
    }

    /// Choosing the model "Always in This Project" would change the preference, and the model can be one.
    static func canPrefer(
        _ id: String,
        for task: GenerationTask,
        preferences: ProjectModelPreferences,
        state: ModelSetupState
    ) -> Bool {
        preferences.modelID(for: task) != id && problem(with: id, for: task, index: state.index) == nil
    }

    /// Models a project can choose for the task: the setup's models in order, then every other runnable model.
    static func choices(for task: GenerationTask, state: ModelSetupState) -> [String] {
        let index = state.index
        let setupIDs = state.setup(for: task)?.effectiveIDs ?? []
        let others = index.listings(serving: task).filter { listing in
            !setupIDs.contains(listing.id) && index.tags[listing.id]?.kind != .tool
                && index.tags[listing.id]?.status != .deprecated
        }
        let ordered = setupIDs + ModelShortlist.rank(
            task: task,
            requirements: ModelRequirements(tags: ModelSetupHeuristic.fitTags),
            candidates: others.map { $0.candidate(for: task) },
            profileTier: nil,
            order: .evidenceFirst
        ).rankedIDs
        var seen = Set<String>()
        return ordered.filter { id in
            seen.insert(id).inserted && problem(with: id, for: task, index: index) == nil
        }
    }

    static func alternatives(to proposedID: String, for task: GenerationTask, choices: [String], index: ModelCatalogIndex) -> [String] {
        let ranked = ModelShortlist.rank(task: task,
            requirements: ModelRequirements(tags: ModelSetupHeuristic.fitTags),
            candidates: choices.filter { $0 != proposedID }.compactMap { index.listing($0)?.candidate(for: task) },
            profileTier: nil, order: .evidenceFirst).rankedIDs
        var families = Set([index.listing(proposedID)?.identity.familyKey].compactMap { $0 })
        var diverse: [String] = []
        for id in ranked {
            if let family = index.listing(id)?.identity.familyKey, families.insert(family).inserted { diverse.append(id) }
        }
        return Array((diverse + ranked.filter { !diverse.contains($0) }).prefix(3))
    }

    static func displayName(_ id: String, index: ModelCatalogIndex) -> String {
        guard let listing = index.listing(id) else { return ModelCatalog.deriveLogicalId(id) }
        let duplicates = index.overview.listings.filter { $0.displayName.localizedCaseInsensitiveCompare(listing.displayName) == .orderedSame }
        guard duplicates.count > 1 else { return listing.displayName }
        func qualifier(_ item: ModelListing) -> String {
            let providers = index.tags[item.id]?.providers.map(\.displayName).sorted().joined(separator: ", ")
            return [item.identity.variantLabel, providers].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
        let detail = qualifier(listing)
        if !detail.isEmpty, duplicates.filter({ qualifier($0) == detail }).count == 1 {
            return "\(listing.displayName) · \(detail)"
        }
        let ordered = duplicates.sorted { $0.id < $1.id }
        let position = (ordered.firstIndex(where: { $0.id == id }) ?? 0) + 1
        let route = ModelCatalog.deriveLogicalId(id).split(separator: "/").map { $0.replacingOccurrences(of: "-", with: " ") }.joined(separator: " · ")
        return "\(listing.displayName) · \(route) (\(position))"
    }

    static func explanation(_ problem: ProjectModelRoute.Problem, task: GenerationTask) -> String {
        switch problem {
        case .notInCatalog: String(localized: "It's no longer in the model catalog.")
        case .taskUnsupported: String(localized: "It no longer supports \(task.sectionTitle).")
        case .notRunnable: String(localized: "None of your connected providers can run it.")
        }
    }
}
