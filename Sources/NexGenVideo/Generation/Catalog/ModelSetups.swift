import Foundation

enum ModelSetupMode: String, Sendable {
    case automatic
    case manual
}

/// The models one use case allows; the agent picks among them by fit, panels start with the first.
struct ModelSetup: Sendable, Equatable, Identifiable {
    static let capacity = 4

    let task: GenerationTask
    let mode: ModelSetupMode
    /// Stored order; a manual setup keeps models that can no longer run.
    let modelIDs: [String]
    let runnableIDs: [String]
    /// The heuristic's current result, also for a manual setup.
    let automaticIDs: [String]

    var id: String { task.rawValue }
    var usesAutomaticFallback: Bool { mode == .manual && runnableIDs.isEmpty }
    /// What pickers and the agent use: runnable members, or the automatic result when none can run.
    var effectiveIDs: [String] { usesAutomaticFallback ? automaticIDs : runnableIDs }
    var isFull: Bool { modelIDs.count >= Self.capacity }
}

/// The user's persisted setup choices.
struct ModelSetupChoices: Sendable, Equatable {
    var manual: [GenerationTask: [String]] = [:]
    /// Models disabled before setups existed; the heuristic never picks them.
    var excluded: Set<String> = []
}

struct ModelSetupChange: Sendable, Equatable {
    let removed: [String]
    let added: [String]

    init?(seen: [String], current: [String]) {
        removed = seen.filter { !current.contains($0) }
        added = current.filter { !seen.contains($0) }
        if removed.isEmpty, added.isEmpty { return nil }
    }
}

enum ModelSetupHeuristic {
    /// Tier representatives in default order.
    static let tierOrder: [ModelTier] = [.production, .premium, .draft]

    /// Evidenced strengths that widen what a model fits without a request; speed is the draft tier's job, not fit.
    static let fitTags = Set(ModelKnowledgeTag.all).subtracting([ModelKnowledgeTag.fastIteration])

    /// Newest runnable generation per family, ranked by evidenced knowledge, then fit; price only breaks ties.
    /// Every known family first gets one place for its best model, so a second model of one family never crowds out
    /// another family's top model; free places then cover a missing tier, then further models, and unknown families
    /// fill what is left. The result lists the tier representatives in default order, then the rest.
    static func automaticIDs(
        for task: GenerationTask,
        index: ModelCatalogIndex,
        excluded: Set<String>
    ) -> [String] {
        let pool = index.listings(serving: task).filter { listing in
            guard index.isRunnable(listing.id), !excluded.contains(listing.id),
                  let tags = index.tags[listing.id] else { return false }
            return tags.kind == .model && tags.status != .deprecated
        }
        let newest = ModelShortlist.rank(
            task: task,
            requirements: ModelRequirements(tags: fitTags),
            candidates: pool.map { $0.candidate(for: task) },
            profileTier: nil,
            order: .evidenceFirst
        ).entries.filter { $0.isNewestGeneration }
        func isKnown(_ entry: ModelShortlist.Entry) -> Bool {
            index.listing(entry.candidate.id)?.isRecognizedFamily ?? false
        }
        let known = newest.filter(isKnown)
        let ordered = known + newest.filter { !isKnown($0) }
        let leaders = known.isEmpty ? ordered : known

        var picked: [ModelShortlist.Entry] = []
        func take(_ entry: ModelShortlist.Entry) {
            guard picked.count < ModelSetup.capacity,
                  !picked.contains(where: { $0.candidate.id == entry.candidate.id }) else { return }
            picked.append(entry)
        }
        func covers(_ tier: ModelTier) -> Bool { picked.contains { $0.candidate.identity.tier == tier } }
        for entry in leaders where !picked.contains(where: {
            $0.candidate.identity.familyKey == entry.candidate.identity.familyKey
        }) {
            take(entry)
        }
        for tier in tierOrder where !covers(tier) {
            if let entry = leaders.first(where: { $0.candidate.identity.tier == tier }) { take(entry) }
        }
        for entry in ordered { take(entry) }
        let representatives = tierOrder.compactMap { tier in picked.first { $0.candidate.identity.tier == tier } }
        let rest = picked.filter { entry in !representatives.contains { $0.candidate.id == entry.candidate.id } }
        return (representatives + rest).map(\.candidate.id)
    }
}

/// Setups for one catalog revision plus the enabled set derived from them.
struct ModelSetupState: Sendable {
    let index: ModelCatalogIndex
    let setups: [ModelSetup]
    /// Union of every setup's members and effective models.
    let enabledIDs: Set<String>
    /// Models an open project's approved route uses or its user chose, preferred or for one generation.
    let protectedIDs: Set<String>
    let excludedIDs: Set<String>
    private let restrictedTasks: Set<GenerationTask>

    static let empty = ModelSetupState(index: .empty, choices: ModelSetupChoices(), protectedIDs: [])

    /// A setup exists for each use case with a runnable model, and for each manual choice.
    init(index: ModelCatalogIndex, choices: ModelSetupChoices, protectedIDs: Set<String>) {
        var setups: [ModelSetup] = []
        for task in GenerationTask.allCases {
            let manual = choices.manual[task]
            let servable = index.listings(serving: task).contains { index.isRunnable($0.id) }
            guard manual != nil || servable else { continue }
            let automatic = ModelSetupHeuristic.automaticIDs(for: task, index: index, excluded: choices.excluded)
            let members = manual ?? automatic
            setups.append(ModelSetup(
                task: task,
                mode: manual == nil ? .automatic : .manual,
                modelIDs: members,
                runnableIDs: members.filter(index.isRunnable),
                automaticIDs: automatic
            ))
        }
        self.index = index
        self.setups = setups
        enabledIDs = Set(setups.flatMap { $0.modelIDs + $0.effectiveIDs })
        self.protectedIDs = protectedIDs
        excludedIDs = choices.excluded
        restrictedTasks = Set(setups.map(\.task))
    }

    func setup(for task: GenerationTask) -> ModelSetup? {
        setups.first { $0.task == task }
    }

    /// A use case without a setup has nothing runnable to restrict, so its models stay as before setups.
    func isEnabled(_ id: String) -> Bool { isEnabled(id, approvedIDs: protectedIDs) }

    /// `approvedIDs` are the models of the asking project's own routes and choices.
    func isEnabled(_ id: String, approvedIDs: Set<String>) -> Bool {
        if index.overview.hiddenIDs.contains(id) { return false }
        if enabledIDs.contains(id) || approvedIDs.contains(id) { return true }
        let tasks = index.listing(id)?.tasks ?? []
        return !tasks.contains(where: restrictedTasks.contains) && !excludedIDs.contains(id)
    }
}
