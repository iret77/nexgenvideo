import Foundation

extension ToolExecutor {
    private static let searchLimit = 10
    static let listModelsTagFilterKeys = [
        "capabilities", "tier", "provider", "min_duration_seconds", "min_resolution", "status", "kind", "knowledge",
    ]

    /// Setups per use case; with `task` that setup's pool, with tag filters a search for the task, ranked by `needs`.
    /// A usable project preference comes first and is binding.
    func listModels(_ args: [String: Any], preferences: ProjectModelPreferences = ProjectModelPreferences()) throws -> ToolResult {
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
        let needs = Set(args.stringArray("needs"))
        if !needs.isEmpty, task == nil {
            return .error("needs ranks one use case. Call list_models with task and needs.")
        }
        let activation = providerActivation()
        let index = try modelCatalog.requireIndex(activation: activation)
        let state = ModelSetupState(index: index, choices: modelSetupChoices(), protectedIDs: [])
        func matchesType(_ id: String) -> Bool {
            typeFilter.map { index.listing(id)?.kind.rawValue == $0 } ?? true
        }
        func projectRoute(_ task: GenerationTask) -> ProjectModelRoute {
            ProjectModelRouting.route(for: task, preferences: preferences, state: state, isEnabled: { self.isModelEnabled($0) })
        }
        /// The project's choice counts as enabled for the project.
        func usable(_ id: String, _ route: ProjectModelRoute?) -> Bool {
            index.isRunnable(id) && (isModelEnabled(id) || (route?.source == .project && route?.preferredID == id))
        }
        func ordered(_ setupIDs: [String], _ route: ProjectModelRoute) -> [String] {
            guard route.source == .project, let preferred = route.preferredID else { return setupIDs }
            return [preferred] + setupIDs.filter { $0 != preferred }
        }

        var body: [String: Any] = ["loaded": modelCatalog.isLoaded]
        let listedIDs: [String]
        if let task, let filter {
            let route = projectRoute(task)
            listedIDs = searchIDs(task: task, filter: filter, needs: needs, state: state).filter(matchesType)
            body["task"] = task.rawValue
            body["models"] = listedIDs.map { id -> [String: Any] in
                var info = modelInfo(id, index: index, detailed: true, activation: activation, needs: needs)
                info["inSetup"] = state.setup(for: task)?.modelIDs.contains(id) ?? false
                info["usable"] = usable(id, route)
                return info
            }
            body["note"] = "Models with usable false are outside the user's setup for \(task.sectionTitle). To use one, "
                + "call propose_model with the capability the setup lacks; the user chooses it for this generation or "
                + "for this project."
        } else if let task {
            let setup = state.setup(for: task)
            let route = projectRoute(task)
            let pool = ordered(Self.fitOrder(setup?.effectiveIDs ?? [], task: task, needs: needs, index: index), route)
            listedIDs = pool.filter { usable($0, route) && matchesType($0) }
            body["task"] = task.rawValue
            if let setup {
                body["setup"] = Self.setupInfo(setup)
                let skipped = setup.modelIDs.filter { !setup.runnableIDs.contains($0) }
                if !skipped.isEmpty { body["skipped"] = skipped.map(ModelCatalog.deriveLogicalId) }
            }
            body["models"] = listedIDs.map { id -> [String: Any] in
                var info = modelInfo(id, index: index, detailed: true, activation: activation, needs: needs)
                if route.source == .project, id == route.preferredID { info["projectPreference"] = true }
                return info
            }
            let binding = route.source == .project && listedIDs.first == route.preferredID
            body["choice"] = binding ? "project" : "fit"
            if let preference = Self.projectPreferenceInfo(route, preferences: preferences) {
                body["project_preference"] = preference
            }
            body["pick"] = binding
                ? "The project prefers \(route.preferredID.map(ModelCatalog.deriveLogicalId) ?? "") for this use case: "
                    + "use it. Choose another model only when the request "
                    + "needs a capability it lacks, and say which. To change the project's model, call propose_model; "
                    + "the user decides."
                : "Pick by fit: drop models that lack a capability the request needs (duration, aspect ratio, frames, "
                    + "references, voice, asset type), then choose the one whose tier and knowledge card fit the request "
                    + "best, and state the reason in one sentence. Pass needs to rank these models by the knowledge tags "
                    + "the request depends on. Price is never a reason. When no card says enough to decide, call "
                    + "propose_model and let the user choose."
        } else {
            let setupRoutes = state.setups.map { projectRoute($0.task) }
            listedIDs = Self.unique(zip(state.setups, setupRoutes).flatMap { setup, route in
                ordered(setup.effectiveIDs, route).filter { usable($0, route) }
            }).filter(matchesType)
            body["setups"] = zip(state.setups, setupRoutes).map { setup, route -> [String: Any] in
                var info = Self.setupInfo(setup)
                info["task"] = setup.task.rawValue
                let models = ordered(setup.effectiveIDs, route).filter { usable($0, route) }
                info["models"] = models.map(ModelCatalog.deriveLogicalId)
                info["choice"] = route.source == .project && models.first == route.preferredID ? "project" : "fit"
                if let preference = Self.projectPreferenceInfo(route, preferences: preferences) {
                    info["project_preference"] = preference
                }
                return info
            }
            body["models"] = listedIDs.map {
                modelInfo($0, index: index, detailed: typeFilter != nil, activation: activation, needs: [])
            }
            body["hint"] = "Summary only. Call list_models with task for that setup's models and capabilities."
        }

        let scopedIDs: Set<String>? = task == nil && typeFilter == nil ? nil : Set(listedIDs)
        let routes = productionRouteCandidates(activation).filter {
            $0.candidate.providerActivated && $0.candidate.liveAvailable
                && (isModelEnabled($0.modelID) || listedIDs.contains($0.modelID))
                && (scopedIDs?.contains($0.modelID) ?? true)
        }
        if let data = try? JSONEncoder().encode(routes.map(\.candidate)),
           var encoded = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for (index, route) in routes.enumerated() {
                encoded[index].removeValue(forKey: "preference_score")
                if route.candidate.capabilities.offering.modality == .image, let target = route.target,
                   let price = LiveGenerationPricing.fixedImagePriceUSD(target: target) {
                    encoded[index]["estimated_cost"] = price
                    encoded[index]["cost_currency"] = "USD"
                    encoded[index]["cost_unit"] = "image"
                    encoded[index]["cost_status"] = "known"
                } else {
                    encoded[index]["estimated_cost"] = NSNull()
                    encoded[index]["cost_status"] = "unknown"
                }
            }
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

    /// Runnable matches for the task: setup members first, in setup order or ranked by `needs`, then the others by rank.
    private func searchIDs(
        task: GenerationTask,
        filter: ModelTagFilter,
        needs: Set<String>,
        state: ModelSetupState
    ) -> [String] {
        let index = state.index
        let matches = index.listings(serving: task).filter { listing in
            index.isRunnable(listing.id) && (index.tags[listing.id].map(filter.matches) ?? false)
        }
        let ranked = ModelShortlist.rank(
            task: task,
            requirements: ModelRequirements(tags: needs),
            candidates: matches.map { $0.candidate(for: task) },
            profileTier: nil
        ).rankedIDs
        let members = state.setup(for: task)?.modelIDs ?? []
        let inSetup = needs.isEmpty ? members.filter(ranked.contains) : ranked.filter(members.contains)
        let ordered = inSetup + ranked.filter { !members.contains($0) }
        return Array(ordered.prefix(Self.searchLimit))
    }

    /// The pool ranked by the knowledge tags a request needs; without needs, the setup's own order.
    static func fitOrder(_ ids: [String], task: GenerationTask, needs: Set<String>, index: ModelCatalogIndex) -> [String] {
        guard !needs.isEmpty else { return ids }
        let ranked = ModelShortlist.rank(
            task: task,
            requirements: ModelRequirements(tags: needs),
            candidates: ids.compactMap { index.listing($0)?.candidate(for: task) },
            profileTier: nil
        ).rankedIDs
        return ranked + ids.filter { !ranked.contains($0) }
    }

    /// What the project prefers for the task and, when it can't run, why the agent picks from the setup instead.
    private static func projectPreferenceInfo(_ route: ProjectModelRoute, preferences: ProjectModelPreferences) -> [String: Any]? {
        if preferences.isUnreadable {
            return ["usable": false, "reason": "unreadable",
                    "note": "This project's preferred models can't be read, so pick from the setup by fit."]
        }
        guard let preferred = route.preferredID else { return nil }
        var info: [String: Any] = ["model": ModelCatalog.deriveLogicalId(preferred), "usable": route.problem == nil]
        if let problem = route.problem {
            info["reason"] = problem.rawValue
            info["note"] = "The project's preferred model can't be used, so pick from the setup by fit. Tell the user "
                + "once; they can choose another preferred model in Project Settings."
        }
        return info
    }

    private static func setupInfo(_ setup: ModelSetup) -> [String: Any] {
        let reason: String
        switch setup.mode {
        case .automatic:
            reason = "Automatic: the best newest runnable model of each known family first, then a missing tier; "
                + "ranked by evidenced knowledge, then fit; price only breaks ties."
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
        activation: ProviderActivation,
        needs: Set<String>
    ) -> [String: Any] {
        var info: [String: Any] = detailed ? capabilityInfo(id, activation: activation) ?? [:] : [:]
        info["id"] = ModelCatalog.deriveLogicalId(id)
        guard let listing = index.listing(id) else { return info }
        if listing.kind == .image { info["catalog_model_id"] = id }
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
        if let card = listing.card, card.hasClaims {
            info["knowledgeCard"] = Self.knowledgeCardInfo(card)
            if !needs.isEmpty { info["fit"] = card.tags.filter(needs.contains) }
        }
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
        if let generation = card.inheritedFromGeneration { info["inheritedFrom"] = generation }
        return info
    }

    private static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
}
