import Foundation

extension ToolExecutor {
    private static let searchLimit = 10
    static let listModelsTagFilterKeys = [
        "capabilities", "tier", "provider", "min_duration_seconds", "min_resolution", "status", "kind", "knowledge",
    ]

    /// Setups per use case; with `task` that setup in order, with tag filters a search for the task.
    /// A usable project preference comes first and is the default.
    func listModels(_ args: [String: Any], preferences: ProjectModelPreferences = ProjectModelPreferences()) -> ToolResult {
        let typeFilter = args.string("type")
        let taskValue = args.string("task")
        let task = taskValue.flatMap(GenerationTask.init(rawValue:))
        if taskValue != nil, task == nil {
            return .error("task: expected one of \(GenerationTask.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        let filter = Self.tagFilter(args)
        if filter != nil, task == nil {
            return .error("Tag filters search one use case. Call list_models with task and the filters.")
        }
        let activation = providerActivation()
        let index = ModelCatalogOverview.index(catalog: modelCatalog, activation: activation)
        let state = ModelSetupState(index: index, choices: modelSetupChoices(), protectedIDs: [])
        let usable = { (id: String) -> Bool in index.isRunnable(id) && self.isModelEnabled(id) }
        func matchesType(_ id: String) -> Bool {
            typeFilter.map { index.listing(id)?.kind.rawValue == $0 } ?? true
        }
        func projectRoute(_ task: GenerationTask) -> ProjectModelRoute {
            ProjectModelRouting.route(for: task, preferences: preferences, state: state, isEnabled: { self.isModelEnabled($0) })
        }
        func ordered(_ setupIDs: [String], _ route: ProjectModelRoute) -> [String] {
            guard route.source == .project, let preferred = route.preferredID else { return setupIDs }
            return [preferred] + setupIDs.filter { $0 != preferred }
        }

        var body: [String: Any] = ["loaded": modelCatalog.isLoaded]
        let listedIDs: [String]
        if let task, let filter {
            listedIDs = searchIDs(task: task, filter: filter, state: state).filter(matchesType)
            body["task"] = task.rawValue
            body["models"] = listedIDs.map { id -> [String: Any] in
                var info = modelInfo(id, index: index, detailed: true, activation: activation)
                info["inSetup"] = state.setup(for: task)?.modelIDs.contains(id) ?? false
                info["usable"] = usable(id)
                return info
            }
            body["note"] = "Models with usable false are outside the user's setups. Name the capability the setup "
                + "lacks and ask the user to add the model to \(task.sectionTitle) in Settings → Models."
        } else if let task {
            let setup = state.setup(for: task)
            let route = projectRoute(task)
            listedIDs = ordered(setup?.effectiveIDs ?? [], route).filter { usable($0) && matchesType($0) }
            body["task"] = task.rawValue
            if let setup {
                body["setup"] = Self.setupInfo(setup)
                let skipped = setup.modelIDs.filter { !setup.runnableIDs.contains($0) }
                if !skipped.isEmpty { body["skipped"] = skipped.map(ModelCatalog.deriveLogicalId) }
            }
            body["models"] = listedIDs.enumerated().map { item -> [String: Any] in
                var info = modelInfo(item.element, index: index, detailed: true, activation: activation)
                if item.offset == 0 { info["default"] = true }
                if route.source == .project, item.element == route.preferredID { info["projectPreference"] = true }
                return info
            }
            if let first = listedIDs.first {
                body["default_source"] = route.source == .project && first == route.preferredID ? "project" : "setup"
            }
            if let preference = Self.projectPreferenceInfo(route, preferences: preferences) {
                body["project_preference"] = preference
            }
            body["pick"] = "Use models[0]: the project's preferred model when default_source is project, otherwise the "
                + "setup default. Choose another model only when the brief needs a capability models[0] lacks; then call "
                + "list_models with task and tag filters, and say which capability made you choose it. To change the "
                + "model this project uses for the task, call propose_model; the user decides."
        } else {
            let setupRoutes = state.setups.map { projectRoute($0.task) }
            listedIDs = Self.unique(zip(state.setups, setupRoutes).flatMap { ordered($0.effectiveIDs, $1) })
                .filter { usable($0) && matchesType($0) }
            body["setups"] = zip(state.setups, setupRoutes).map { setup, route -> [String: Any] in
                var info = Self.setupInfo(setup)
                info["task"] = setup.task.rawValue
                let models = ordered(setup.effectiveIDs, route).filter(usable)
                info["models"] = models.map(ModelCatalog.deriveLogicalId)
                if let first = models.first {
                    info["default_source"] = route.source == .project && first == route.preferredID ? "project" : "setup"
                }
                if let preference = Self.projectPreferenceInfo(route, preferences: preferences) {
                    info["project_preference"] = preference
                }
                return info
            }
            body["models"] = listedIDs.map { modelInfo($0, index: index, detailed: typeFilter != nil, activation: activation) }
            body["hint"] = "Summary only. Call list_models with task for that setup's models and capabilities."
        }

        let scopedIDs: Set<String>? = task == nil && typeFilter == nil ? nil : Set(listedIDs)
        let routes = productionRouteCandidates(activation).filter {
            $0.candidate.providerActivated && $0.candidate.liveAvailable && isModelEnabled($0.modelID)
                && (scopedIDs?.contains($0.modelID) ?? true)
        }.map(\.candidate)
        if let data = try? JSONEncoder().encode(routes),
           let encoded = try? JSONSerialization.jsonObject(with: data) {
            body["production_routes"] = encoded
        }
        body["execution_input_contract"] = PipelineExecutionIdentifierContract.discovery
        let discovery = catalogDiscoveryProgress()
        body["discovery"] = Self.discoveryInfo(discovery)
        if listedIDs.isEmpty {
            if index.runnableIDs.isEmpty, discovery.isRunning {
                body["note"] = "No usable models yet because model discovery is still running. Tell the user the "
                    + "models are still loading rather than guessing a model."
            } else {
                body["note"] = index.runnableIDs.isEmpty
                    ? "No usable models yet. Recommend the user activate a provider in Settings → Providers rather than guessing."
                    : "No usable model matches. Call list_models without arguments to see every setup, or ask the user "
                        + "to add a model in Settings → Models."
            }
        }
        guard let json = Self.jsonString(roundJSONFloatingPointNumbers(body, toPlaces: 3)) else {
            return .error("Failed to encode model list")
        }
        return .ok(json)
    }

    /// Never waits: while a pass runs, the answer names the providers whose models may still be missing.
    static func discoveryInfo(_ progress: CatalogDiscoveryProgress) -> [String: Any] {
        guard progress.isRunning else { return ["running": false] }
        let note = "Model discovery is still running, so models from pendingProviders may be missing. Work with the "
            + "models listed now; a generation call for a model not listed yet waits briefly for discovery itself. "
            + "Do not call list_models again just to wait."
        return ["running": true, "pendingProviders": progress.pendingProviders.map(\.rawValue), "note": note]
    }

    /// `nil` when no tag filter is present; schema validation has already rejected unknown values.
    static func tagFilter(_ args: [String: Any]) -> ModelTagFilter? {
        guard listModelsTagFilterKeys.contains(where: { args[$0] != nil }) else { return nil }
        var filter = ModelTagFilter()
        filter.capabilities = Set(args.stringArray("capabilities").compactMap(ModelTags.Capability.init(rawValue:)))
        filter.tiers = Set([args.string("tier").flatMap(ModelTier.init(rawValue:))].compactMap { $0 })
        filter.providers = Set([args.string("provider").flatMap(GenerationProvider.init(rawValue:))].compactMap { $0 })
        filter.minDurationSeconds = args.double("min_duration_seconds")
        filter.minResolution = args.string("min_resolution").flatMap(ModelTags.Resolution.init(rawValue:))
        filter.statuses = Set([args.string("status").flatMap(ModelTags.Status.init(rawValue:))].compactMap { $0 })
        if filter.statuses.isEmpty { filter.statuses = [.newest, .older] }
        filter.kinds = Set([args.string("kind").flatMap(ModelTags.Kind.init(rawValue:))].compactMap { $0 })
        filter.knowledge = Set([args.string("knowledge").flatMap(ModelKnowledgeConfidence.init(rawValue:))]
            .compactMap { $0 })
        return filter
    }

    /// Runnable matches for the task: setup members first, then shortlist order.
    private func searchIDs(task: GenerationTask, filter: ModelTagFilter, state: ModelSetupState) -> [String] {
        let index = state.index
        let matches = index.listings(serving: task).filter { listing in
            index.isRunnable(listing.id) && (index.tags[listing.id].map(filter.matches) ?? false)
        }
        let ranked = ModelShortlist.rank(
            task: task,
            requirements: ModelRequirements(),
            candidates: matches.map { $0.candidate(for: task) },
            profileTier: nil
        ).rankedIDs
        let members = state.setup(for: task)?.modelIDs ?? []
        let ordered = members.filter(ranked.contains) + ranked.filter { !members.contains($0) }
        return Array(ordered.prefix(Self.searchLimit))
    }

    /// What the project prefers for the task and, when it can't run, why the setup default applies instead.
    private static func projectPreferenceInfo(_ route: ProjectModelRoute, preferences: ProjectModelPreferences) -> [String: Any]? {
        if preferences.isUnreadable {
            return ["usable": false, "reason": "unreadable",
                    "note": "This project's preferred models can't be read, so the setup default applies."]
        }
        guard let preferred = route.preferredID else { return nil }
        var info: [String: Any] = ["model": ModelCatalog.deriveLogicalId(preferred), "usable": route.problem == nil]
        if let problem = route.problem {
            info["reason"] = problem.rawValue
            info["note"] = "The project's preferred model can't be used, so the setup default applies. Tell the user "
                + "once; they can choose another preferred model in Project Settings."
        }
        return info
    }

    private static func setupInfo(_ setup: ModelSetup) -> [String: Any] {
        let reason: String
        switch setup.mode {
        case .automatic:
            reason = "Automatic: the newest runnable models of known families, one per tier with production first; "
                + "verified knowledge first, price breaks ties."
        case .manual where setup.usesAutomaticFallback:
            reason = "The user's setup has no model that can run, so this is the automatic choice."
        case .manual:
            reason = "Chosen by the user in Settings → Models."
        }
        return ["mode": setup.mode.rawValue, "reason": reason]
    }

    private func modelInfo(
        _ id: String,
        index: ModelCatalogIndex,
        detailed: Bool,
        activation: ProviderActivation
    ) -> [String: Any] {
        var info: [String: Any] = detailed ? capabilityInfo(id, activation: activation) ?? [:] : [:]
        info["id"] = ModelCatalog.deriveLogicalId(id)
        guard let listing = index.listing(id) else { return info }
        info["displayName"] = listing.displayName
        info["type"] = listing.kind.rawValue
        info["family"] = listing.identity.familyKey
        info["familyName"] = listing.identity.familyName
        if let generation = listing.identity.generation { info["generation"] = generation }
        info["tier"] = listing.identity.tier.rawValue
        if let variant = listing.identity.variantLabel { info["variant"] = variant }
        info["tasks"] = listing.tasks.map(\.rawValue)
        if listing.isWorldModel { info["worldModel"] = true }
        if let tags = index.tags[id] {
            info["status"] = tags.status.rawValue
            info["kind"] = tags.kind.rawValue
            info["knowledge"] = tags.knowledge.rawValue
            if detailed, !tags.capabilities.isEmpty {
                info["capabilityTags"] = tags.capabilities.map(\.rawValue).sorted()
            }
        }
        if let replacement = listing.metadata.replacement {
            info["replacement"] = ModelCatalog.deriveLogicalId(replacement)
        }
        if let retiresAt = listing.metadata.retiresAt { info["retiresAt"] = ISO8601DateFormatter().string(from: retiresAt) }
        guard detailed else { return info }
        if let card = listing.card, card.hasClaims { info["knowledgeCard"] = Self.knowledgeCardInfo(card) }
        if let card = modelCatalog.cardsById[id] {
            var hosted: [String: Any] = [:]
            if let value = card.strengths { hosted["strengths"] = value }
            if let value = card.weaknesses { hosted["weaknesses"] = value }
            if let value = card.bestFor { hosted["bestFor"] = value }
            if let value = card.rank { hosted["rank"] = value }
            if let value = card.tags { hosted["tags"] = value }
            if !hosted.isEmpty { info["card"] = hosted }
        }
        return info
    }

    private func capabilityInfo(_ id: String, activation: ProviderActivation) -> [String: Any]? {
        switch modelCatalog.byId[id] {
        case .video(let model)?:
            return Self.videoModelInfo(model, includeType: true, catalog: modelCatalog, activation: activation)
        case .image(let model)?:
            return Self.imageModelInfo(model, includeType: true)
        case .audio(let model)?:
            return Self.audioModelInfo(model)
        case .upscale(let model)?:
            return Self.upscaleModelInfo(model)
        case nil:
            return nil
        }
    }

    private static func knowledgeCardInfo(_ card: ModelFamilyCard) -> [String: Any] {
        var info: [String: Any] = ["confidence": card.confidence.rawValue]
        if !card.strengths.isEmpty { info["strengths"] = card.strengths }
        if !card.weaknesses.isEmpty { info["weaknesses"] = card.weaknesses }
        if let bestFor = card.bestFor { info["bestFor"] = bestFor }
        if !card.tags.isEmpty { info["tags"] = card.tags }
        if let source = card.source { info["source"] = source }
        return info
    }

    private static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
}
