import Foundation

@Observable
@MainActor
final class ModelPreferences {
    static let shared = ModelPreferences(
        setupSource: { ModelCatalog.shared.index(activation: ActivationCache.current) },
        routeProtection: { ModelRouteProtection.openProjectModelIDs() }
    )

    private static let disabledKey = "disabledModelIds"
    private static let manualSetupsKey = "modelSetups.manual.v1"
    private static let seenAutomaticKey = "modelSetups.automaticSeen.v1"

    /// Explicit disables; the key predates setups and keeps its meaning, so stored choices carry over.
    private(set) var disabledIds: Set<String>
    private(set) var manualSetups: [GenerationTask: [String]]
    /// The automatic result the user last saw in Settings, per use case.
    private(set) var seenAutomatic: [GenerationTask: [String]]
    /// Bumped whenever the derived setups may change, so observers re-read them.
    private(set) var revision = 0
    private let defaults: UserDefaults
    @ObservationIgnored private var setupSource: (@MainActor () -> ModelCatalogIndex)?
    @ObservationIgnored private let routeProtection: (@MainActor () -> Set<String>)?
    @ObservationIgnored private var cachedState: ModelSetupState?
    @ObservationIgnored private var cachedProtectedIDs: Set<String>?
    @ObservationIgnored private var cachedRoutedIDs: [URL: Set<String>] = [:]
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// Without `setupSource` there are no setups and every model not explicitly disabled stays enabled.
    init(
        defaults: UserDefaults = .standard,
        setupSource: (@MainActor () -> ModelCatalogIndex)? = nil,
        routeProtection: (@MainActor () -> Set<String>)? = nil
    ) {
        self.defaults = defaults
        disabledIds = Set(defaults.stringArray(forKey: Self.disabledKey) ?? [])
        manualSetups = Self.read(Self.manualSetupsKey, from: defaults)
        seenAutomatic = Self.read(Self.seenAutomaticKey, from: defaults)
        self.setupSource = setupSource
        self.routeProtection = routeProtection
        if setupSource != nil { observeSetupInputs() }
    }

    /// Derives setups from `catalog`, for a catalog created with these preferences.
    func useSetups(
        from catalog: ModelCatalog,
        activation: @escaping @MainActor () -> ProviderActivation
    ) {
        let start = setupSource == nil
        setupSource = { [weak catalog] in
            guard let catalog else { return .empty }
            return catalog.index(activation: activation())
        }
        if start { observeSetupInputs() }
        invalidateSetups()
    }

    var hasSetups: Bool { setupSource != nil }

    var choices: ModelSetupChoices {
        ModelSetupChoices(manual: manualSetups, excluded: disabledIds)
    }

    var state: ModelSetupState {
        _ = revision
        if let cachedState {
            // Reading the source starts the renewal, whose end invalidates this state.
            if cachedState.index.isOutdated(at: Date()) { _ = setupSource?() }
            return cachedState
        }
        guard let setupSource else { return .empty }
        let protectedIDs = cachedProtectedIDs ?? routeProtection?() ?? []
        cachedProtectedIDs = protectedIDs
        let fresh = ModelSetupState(index: setupSource(), choices: choices, protectedIDs: protectedIDs)
        cachedState = fresh
        return fresh
    }

    var setups: [ModelSetup] { state.setups }

    func setup(for task: GenerationTask) -> ModelSetup? { state.setup(for: task) }

    /// Enabled in any open project. A project's own work asks `isEnabled(_:in:)`.
    func isEnabled(_ id: String) -> Bool {
        guard setupSource != nil else {
            _ = revision
            return !disabledIds.contains(id)
        }
        return state.isEnabled(id)
    }

    /// Enabled for one project: the setups plus that project's own routes and choices; without a project only the setups.
    func isEnabled(_ id: String, in project: EditorViewModel?) -> Bool {
        guard setupSource != nil else { return isEnabled(id) }
        return state.isEnabled(id, approvedIDs: project.map { approvedIDs($0) } ?? [])
    }

    private func approvedIDs(_ project: EditorViewModel) -> Set<String> {
        let chosen = ModelRouteProtection.chosenModelIDs(editor: project)
        guard let root = project.workingRoot else { return chosen }
        let routed = cachedRoutedIDs[root] ?? ModelRouteProtection.routedModelIDs(workingRoot: root)
        cachedRoutedIDs[root] = routed
        return chosen.union(routed)
    }

    private func forgetProtection() {
        cachedProtectedIDs = nil
        cachedRoutedIDs = [:]
    }

    /// Re-reads what was read before; most pipeline work leaves the models alone, and then nothing is invalidated.
    private func refreshProtection() {
        let routed = Dictionary(uniqueKeysWithValues: cachedRoutedIDs.keys.map {
            ($0, ModelRouteProtection.routedModelIDs(workingRoot: $0))
        })
        let protected = cachedProtectedIDs.map { routeProtection?() ?? $0 }
        guard routed != cachedRoutedIDs || protected != cachedProtectedIDs else { return }
        cachedRoutedIDs = routed
        cachedProtectedIDs = protected
        invalidateSetups()
    }

    /// A name in a Brief resolves against the catalog, so a new index also renews the protected models.
    func catalogChanged() {
        forgetProtection()
        invalidateSetups()
    }

    /// Legacy switch: disabling also leaves every manual setup; enabling adds the model to its main use case.
    func setEnabled(_ id: String, _ enabled: Bool) {
        if enabled {
            disabledIds.remove(id)
        } else {
            disabledIds.insert(id)
            for (task, ids) in manualSetups where ids.contains(id) {
                manualSetups[task] = ids.filter { $0 != id }
            }
        }
        persist()
        forgetProtection()
        invalidateSetups()
        guard enabled, setupSource != nil, !isEnabled(id),
              let task = state.index.listing(id)?.primaryTask else { return }
        add(id, to: task)
    }

    func add(_ id: String, to task: GenerationTask) {
        let current = setup(for: task)?.modelIDs ?? []
        guard !current.contains(id), current.count < ModelSetup.capacity else { return }
        storeManual(current + [id], for: task)
    }

    func remove(_ id: String, from task: GenerationTask) {
        guard let current = setup(for: task)?.modelIDs, current.contains(id) else { return }
        storeManual(current.filter { $0 != id }, for: task)
    }

    /// Moves a model one place up (`-1`) or down (`1`).
    func move(_ id: String, in task: GenerationTask, by offset: Int) {
        guard var current = setup(for: task)?.modelIDs, let from = current.firstIndex(of: id),
              current.indices.contains(from + offset) else { return }
        current.swapAt(from, from + offset)
        storeManual(current, for: task)
    }

    func resetToAutomatic(_ task: GenerationTask) {
        guard manualSetups.removeValue(forKey: task) != nil else { return }
        forgetProtection()
        invalidateSetups()
        seenAutomatic[task] = setup(for: task)?.modelIDs
        persist()
    }

    /// The automatic change since the user last looked; `nil` for manual setups and first sightings.
    func automaticChange(for task: GenerationTask) -> ModelSetupChange? {
        guard let setup = setup(for: task), setup.mode == .automatic, let seen = seenAutomatic[task] else { return nil }
        return ModelSetupChange(seen: seen, current: setup.modelIDs)
    }

    /// Records first sightings silently so later automatic changes can be shown.
    func establishAutomaticBaselines() {
        recordSeen { seenAutomatic[$0.task] == nil }
    }

    func markAutomaticChangesSeen() {
        recordSeen { _ in true }
    }

    /// Fal endpoints in any setup or approved route; fal discovery looks them up even when unlisted.
    var pinnedFalEndpointIDs: [String] {
        guard setupSource != nil else { return [] }
        let current = state
        let ids = Set(current.setups.flatMap { $0.modelIDs + $0.effectiveIDs }).union(current.protectedIDs)
        return ids.filter { id in
            id.contains("/") && !id.hasPrefix(ElevenLabsDirectCatalog.idPrefix)
                && ProviderManifest.nominalProvider(forModelId: id) == .fal
        }.sorted()
    }

    func invalidateSetups() {
        cachedState = nil
        revision += 1
    }

    private func storeManual(_ ids: [String], for task: GenerationTask) {
        manualSetups[task] = ids
        persist()
        // Routes written since the last read must stay protected when a setup drops their model.
        forgetProtection()
        invalidateSetups()
    }

    private func recordSeen(_ include: (ModelSetup) -> Bool) {
        var changed = false
        for setup in setups where setup.mode == .automatic && include(setup)
            && seenAutomatic[setup.task] != setup.modelIDs {
            seenAutomatic[setup.task] = setup.modelIDs
            changed = true
        }
        if changed { persist() }
    }

    /// Synchronous on the posting thread. The catalog itself invalidates the setups before it announces a new index.
    private func observeSetupInputs() {
        let names: [Notification.Name] = [
            .providerKeysChanged, .projectDocumentSetChanged, .projectModelChoicesChanged, .projectPipelineChanged,
        ]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self.inputChanged(name) }
                } else {
                    Task { @MainActor in self.inputChanged(name) }
                }
            })
        }
    }

    /// Only the input that changed is re-read: keys for activation, open projects and their choices for protection.
    private func inputChanged(_ name: Notification.Name) {
        if name == .projectPipelineChanged { return refreshProtection() }
        if name == .providerKeysChanged { ActivationCache.invalidate() }
        if name == .projectDocumentSetChanged || name == .projectModelChoicesChanged { forgetProtection() }
        invalidateSetups()
    }

    private func persist() {
        defaults.set(disabledIds.sorted(), forKey: Self.disabledKey)
        defaults.set(Self.plist(manualSetups), forKey: Self.manualSetupsKey)
        defaults.set(Self.plist(seenAutomatic), forKey: Self.seenAutomaticKey)
    }

    private static func read(_ key: String, from defaults: UserDefaults) -> [GenerationTask: [String]] {
        let stored = defaults.dictionary(forKey: key) as? [String: [String]] ?? [:]
        var result: [GenerationTask: [String]] = [:]
        for (raw, ids) in stored {
            guard let task = GenerationTask(rawValue: raw) else { continue }
            result[task] = Array(ids.prefix(ModelSetup.capacity))
        }
        return result
    }

    private static func plist(_ value: [GenerationTask: [String]]) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: value.map { ($0.key.rawValue, $0.value) })
    }
}

/// Provider activation reads the Keychain; it changes only with `.providerKeysChanged`.
@MainActor
private enum ActivationCache {
    private static var cached: ProviderActivation?

    static var current: ProviderActivation {
        if let cached { return cached }
        let fresh = ProviderActivation.current()
        cached = fresh
        return fresh
    }

    static func invalidate() { cached = nil }
}
