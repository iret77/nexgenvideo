import SwiftUI

enum ModelsPaneProjection {
    struct Row: Identifiable, Equatable {
        let id: String
        let displayName: String
        var providers: String = ""
    }

    struct Section: Identifiable, Equatable {
        let id: String
        let title: String
        let rows: [Row]
    }

    struct SetupRow: Identifiable, Equatable {
        let id: String
        let displayName: String
        let detail: String
        let isDefault: Bool
        /// Why the agent skips the model, or a lifecycle note.
        let warning: String?
    }

    struct DiscoveryLine: Equatable {
        let label: String
        let detail: String?
        let tone: SettingsTone
    }

    static func sections(
        image: [Row],
        video: [Row],
        audio: [Row],
        upscale: [Row] = [],
        query: String,
        canRun: (String) -> Bool
    ) -> [Section] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func filtered(_ rows: [Row]) -> [Row] {
            rows.filter {
                canRun($0.id) && (q.isEmpty || $0.displayName.lowercased().contains(q)
                    || $0.providers.lowercased().contains(q))
            }.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        }
        return [
            Section(id: "image", title: "Image", rows: filtered(image)),
            Section(id: "video", title: "Video", rows: filtered(video)),
            Section(id: "audio", title: "Audio", rows: filtered(audio)),
            Section(id: "upscale", title: "Upscaling", rows: filtered(upscale)),
        ].filter { !$0.rows.isEmpty }
    }

    static func setupRows(_ setup: ModelSetup, index: ModelCatalogIndex) -> [SetupRow] {
        let defaultID = setup.usesAutomaticFallback ? nil : setup.effectiveIDs.first
        return setup.modelIDs.map { id in
            SetupRow(
                id: id,
                displayName: displayName(id, index: index),
                detail: index.listing(id).map { detail($0, tags: index.tags[id]) } ?? "",
                isDefault: id == defaultID,
                warning: warning(id, index: index)
            )
        }
    }

    static func displayName(_ id: String, index: ModelCatalogIndex) -> String {
        index.listing(id)?.displayName ?? ModelCatalog.deriveLogicalId(id)
    }

    static func detail(_ listing: ModelListing, tags: ModelTags?) -> String {
        let providers = (tags?.providers ?? []).map(\.displayName).joined(separator: " · ")
        return [listing.identity.generation, listing.identity.variantLabel, tierName(listing.identity.tier), providers]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func warning(_ id: String, index: ModelCatalogIndex) -> String? {
        guard let listing = index.listing(id) else { return String(localized: "Not available") }
        guard index.isRunnable(id) else { return String(localized: "Can't run") }
        return statusText(listing.metadata)
    }

    /// The Automatic button only has work to do for a manual setup.
    static func canResetToAutomatic(_ setup: ModelSetup) -> Bool { setup.mode == .manual }

    static func modeText(_ setup: ModelSetup) -> String {
        switch setup.mode {
        case .automatic:
            String(localized: "Automatic. NexGenVideo picks the newest models you can run by evidenced quality and fit, and keeps them current.")
        case .manual:
            String(localized: "Manual. NexGenVideo doesn't change your choice.")
        }
    }

    static func fallbackText(_ setup: ModelSetup, index: ModelCatalogIndex) -> String? {
        guard setup.usesAutomaticFallback else { return nil }
        guard !setup.automaticIDs.isEmpty else {
            return String(localized: "No model can run for this use case. Connect a provider in Providers.")
        }
        let names = setup.automaticIDs.map { displayName($0, index: index) }.joined(separator: ", ")
        return String(localized: "No model here can run, so the automatic choice is used: \(names).")
    }

    static func changeText(_ change: ModelSetupChange, index: ModelCatalogIndex) -> String {
        let removed = change.removed.map { displayName($0, index: index) }.joined(separator: ", ")
        let added = change.added.map { displayName($0, index: index) }.joined(separator: ", ")
        if removed.isEmpty { return String(localized: "Updated automatically: added \(added).") }
        if added.isEmpty { return String(localized: "Updated automatically: removed \(removed).") }
        return String(localized: "Updated automatically: \(removed) → \(added).")
    }

    /// A setup matches by use case or by any member's name, family, endpoint or provider.
    static func setupMatches(_ setup: ModelSetup, query: String, index: ModelCatalogIndex) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        if setup.task.sectionTitle.lowercased().contains(q) { return true }
        return setup.modelIDs.contains { id in
            index.tags[id]?.searchText.contains(q) ?? id.lowercased().contains(q)
        }
    }

    /// Runnable first, then newest, best known, by name.
    static func addCandidates(
        _ listings: [ModelListing],
        index: ModelCatalogIndex,
        filter: ModelTagFilter
    ) -> [ModelListing] {
        func key(_ listing: ModelListing) -> (Int, Int, Int) {
            let tags = index.tags[listing.id]
            return (
                index.isRunnable(listing.id) ? 0 : 1,
                tags.flatMap { ModelTags.Status.allCases.firstIndex(of: $0.status) } ?? ModelTags.Status.allCases.count,
                tags.flatMap { ModelKnowledgeConfidence.allCases.firstIndex(of: $0.knowledge) }
                    ?? ModelKnowledgeConfidence.allCases.count
            )
        }
        return listings.filter { index.tags[$0.id].map(filter.matches) ?? false }.sorted { lhs, rhs in
            let left = key(lhs), right = key(rhs)
            if left != right { return left < right }
            let order = lhs.displayName.localizedStandardCompare(rhs.displayName)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }

    static func tierName(_ tier: ModelTier) -> String {
        switch tier {
        case .draft: String(localized: "Draft")
        case .production: String(localized: "Production")
        case .premium: String(localized: "Premium")
        }
    }

    static func statusText(_ metadata: ModelEndpointMetadata) -> String? {
        if metadata.status == .deprecated { return String(localized: "Deprecated") }
        guard let retiresAt = metadata.retiresAt else { return nil }
        return String(localized: "Retires \(retiresAt.formatted(date: .abbreviated, time: .omitted))")
    }

    static func discoveryLine(_ status: ModelDiscoveryStatus, now: Date = Date()) -> DiscoveryLine {
        func lastUpdated(_ date: Date?) -> String? {
            date.map { String(localized: "Last updated \(timeText($0, now: now))") }
        }
        switch status {
        case .refreshing(let date, let message):
            let detail = [message, lastUpdated(date)].compactMap { $0 }.joined(separator: " ")
            return DiscoveryLine(label: String(localized: "Refreshing…"), detail: detail.isEmpty ? nil : detail,
                tone: .neutral)
        case .updated(let date):
            let label = date.map { String(localized: "Updated \(timeText($0, now: now))") } ?? String(localized: "Up to date")
            return DiscoveryLine(label: label, detail: nil, tone: .success)
        case .partial(let date, let message):
            let detail = [message, lastUpdated(date)].compactMap { $0 }.joined(separator: " ")
            return DiscoveryLine(label: String(localized: "Partially updated"), detail: detail.isEmpty ? nil : detail,
                tone: .warning)
        case .failed(let message, let date):
            let detail = [message, lastUpdated(date)].compactMap { $0 }.joined(separator: " ")
            return DiscoveryLine(label: String(localized: "Refresh failed"), detail: detail.isEmpty ? nil : detail,
                tone: .error)
        }
    }

    static func timeText(_ date: Date, now: Date) -> String {
        Calendar.current.isDate(date, inSameDayAs: now)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(date: .abbreviated, time: .shortened)
    }
}

struct ModelsPane: View {
    private let prefs: ModelPreferences
    private let catalog: ModelCatalog
    private let research: ModelCapabilityResearchController
    private let activation: @MainActor () -> ProviderActivation
    private let openProviders: @MainActor () -> Void
    private let discovery: ModelDiscoveryActions
    private let facts: ModelCatalogFacts?

    init(catalog: ModelCatalog = .shared, preferences: ModelPreferences = .shared,
         research: ModelCapabilityResearchController = .shared,
         activation: @escaping @MainActor () -> ProviderActivation = { .current() },
         openProviders: @escaping @MainActor () -> Void = { SettingsWindowController.shared.show(tab: .providers) },
         discovery: ModelDiscoveryActions = .live, facts: ModelCatalogFacts? = nil) {
        self.catalog = catalog; self.prefs = preferences; self.research = research
        self.activation = activation; self.openProviders = openProviders; self.discovery = discovery
        self.facts = facts
    }

    @State private var query = ""
    @State private var keyRevision = 0
    @State private var addingTo: GenerationTask?

    private var catalogFacts: ModelCatalogFacts { facts ?? .live(catalog: catalog) }
    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        _ = keyRevision
        let state = prefs.state
        let visible = state.setups.filter { ModelsPaneProjection.setupMatches($0, query: query, index: state.index) }
        var probedIDs = Set<String>()
        let probes = visible.map { setup in
            Set(setup.modelIDs.filter { probedIDs.insert($0).inserted })
        }
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            ModelCatalogRefreshControl(hasConnection: !activation().active.isEmpty, actions: discovery)
            discoveryStatusCard
            SettingsSection(
                "Model setups",
                subtitle: "Each use case offers up to four models. The agent picks the one that fits each request; panels start with the first. Generation uses only these and a project's preferred models."
            ) {
                searchBar
                if visible.isEmpty {
                    SettingsCard {
                        SettingsRow(title: emptyStateText(hasSetups: !state.setups.isEmpty)) {
                            if !isSearching {
                                Button("Open Providers", systemImage: "arrow.right", action: openProviders)
                            }
                        }
                    }
                }
            }
            ForEach(Array(visible.enumerated()), id: \.element.id) { offset, setup in
                setupSection(setup, index: state.index, probedIDs: probes[offset])
            }
            ModelCapabilityResearchPane(catalog: catalog, research: research, activation: activation,
                                        modelIDs: prefs.hasSetups ? state.enabledIDs.union(state.protectedIDs) : nil)
        }
        // The research pane stays empty until its records load, so it cannot start the load itself.
        .task { research.start() }
        .onAppear { prefs.establishAutomaticBaselines() }
        .onDisappear { prefs.markAutomaticChangesSeen() }
        .onReceive(NotificationCenter.default.publisher(for: .providerKeysChanged)) { _ in
            keyRevision += 1
        }
        .sheet(item: $addingTo) { task in
            ModelSetupAddSheet(task: task, preferences: prefs)
        }
    }

    private func emptyStateText(hasSetups: Bool) -> String {
        guard catalog.isLoaded else { return String(localized: "Loading models…") }
        if discovery.isRefreshing() { return String(localized: "Refreshing models…") }
        guard hasSetups else {
            return activation().active.isEmpty ? String(localized: "Connect a provider to see its models.")
                : String(localized: "No models are currently available. Refresh models, or review the connection in Providers.")
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(localized: "No setups match \"\(trimmed)\".")
    }

    private struct ProviderStatus: Identifiable {
        let provider: GenerationProvider
        let line: ModelsPaneProjection.DiscoveryLine
        var id: GenerationProvider { provider }
    }

    private var providerStatuses: [ProviderStatus] {
        let active = Set(activation().active.map(\.provider))
        let facts = catalogFacts
        return GenerationProvider.allCases.compactMap { provider in
            guard active.contains(provider), let status = facts.discoveryStatus(provider) else { return nil }
            return ProviderStatus(provider: provider, line: ModelsPaneProjection.discoveryLine(status))
        }
    }

    @ViewBuilder
    private var discoveryStatusCard: some View {
        let statuses = providerStatuses
        if !statuses.isEmpty {
            SettingsCard {
                ForEach(Array(statuses.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { SettingsDivider() }
                    SettingsRow(title: item.provider.displayName, subtitle: item.line.detail) {
                        SettingsStatusBadge(text: item.line.label, tone: item.line.tone)
                            .reviewAcceptanceProbe("settings.models.discovery." + item.provider.rawValue,
                                text: item.line.label)
                    }
                }
            }
        }
    }

    private var searchBar: some View {
        ModelSearchField(prompt: "Search use cases, models, families or providers", text: $query)
            .reviewAcceptanceProbe("settings.models.search", text: query)
    }

    private func setupSection(_ setup: ModelSetup, index: ModelCatalogIndex, probedIDs: Set<String>) -> some View {
        let rows = ModelsPaneProjection.setupRows(setup, index: index)
        let probe = "settings.models.setup." + setup.task.rawValue
        let canReset = ModelsPaneProjection.canResetToAutomatic(setup)
        let automaticHelp: LocalizedStringKey = canReset ? "Replace your choice with NexGenVideo's automatic setup."
            : "This setup is already automatic."
        return SettingsSection(setup.task.sectionTitle, subtitle: ModelsPaneProjection.modeText(setup)) {
            SettingsCard {
                if let change = prefs.automaticChange(for: setup.task) {
                    let text = ModelsPaneProjection.changeText(change, index: index)
                    SettingsNotice(text: text, systemImage: "arrow.triangle.2.circlepath", tone: .neutral)
                        .reviewAcceptanceProbe(probe + ".change", text: text)
                }
                if let fallback = ModelsPaneProjection.fallbackText(setup, index: index) {
                    SettingsNotice(text: fallback, systemImage: "exclamationmark.triangle", tone: .warning)
                        .reviewAcceptanceProbe(probe + ".fallback", text: fallback)
                }
                // At most four rows; a lazy stack would leave rows below the fold out of the view and accessibility tree.
                VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { position, row in
                        if position > 0 { SettingsDivider() }
                        setupRow(row, task: setup.task, position: position, count: rows.count,
                            probe: probe, isEnabledProbe: probedIDs.contains(row.id))
                    }
                }
                if !rows.isEmpty { SettingsDivider() }
                HStack(spacing: AppTheme.Spacing.sm) {
                    Button("Add Model…") { addingTo = setup.task }
                        .buttonStyle(.capsule(.secondary))
                        .disabled(setup.isFull)
                        .reviewAcceptanceProbe(probe + ".add", state: !setup.isFull)
                    if setup.isFull {
                        Text("Remove a model to add another.")
                            .interfaceFont(size: AppTheme.Typography.ui)
                            .foregroundStyle(AppTheme.Text.tertiaryColor)
                    }
                    Spacer(minLength: AppTheme.Spacing.md)
                    Button("Automatic") { prefs.resetToAutomatic(setup.task) }
                        .buttonStyle(.capsule(.secondary))
                        .disabled(!canReset)
                        .help(automaticHelp)
                        .reviewAcceptanceProbe(probe + ".automatic", state: canReset)
                }
                .padding(.horizontal, AppTheme.Spacing.lgXl)
                .padding(.vertical, AppTheme.Spacing.md)
            }
        }
    }

    @ViewBuilder
    private func setupRow(
        _ row: ModelsPaneProjection.SetupRow,
        task: GenerationTask,
        position: Int,
        count: Int,
        probe: String,
        isEnabledProbe: Bool
    ) -> some View {
        let subtitle = [row.isDefault ? String(localized: "Default") : nil, row.detail]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let content = SettingsRow(title: row.displayName, subtitle: subtitle) {
            if let warning = row.warning {
                SettingsStatusBadge(text: warning, tone: .warning)
            }
            iconButton("chevron.up", label: String(localized: "Move \(row.displayName) up"),
                help: String(localized: "Move up"),
                probe: probe + ".up." + row.id, isEnabled: position > 0) {
                prefs.move(row.id, in: task, by: -1)
            }
            iconButton("chevron.down", label: String(localized: "Move \(row.displayName) down"),
                help: String(localized: "Move down"),
                probe: probe + ".down." + row.id, isEnabled: position < count - 1) {
                prefs.move(row.id, in: task, by: 1)
            }
            iconButton("minus.circle", label: String(localized: "Remove \(row.displayName)"),
                help: String(localized: "Remove from this setup"),
                probe: probe + ".remove." + row.id, isEnabled: true) {
                prefs.remove(row.id, from: task)
            }
        }
        if isEnabledProbe {
            content.reviewAcceptanceProbe("settings.models.enabled." + row.id, text: String(prefs.isEnabled(row.id)))
        } else {
            content
        }
    }

    private func iconButton(
        _ systemImage: String,
        label: String,
        help: String,
        probe: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .interfaceFont(size: AppTheme.Typography.ui)
        }
        .buttonStyle(ToolbarIconButtonStyle())
        .disabled(!isEnabled)
        .help(help)
        .accessibilityLabel(label)
        .reviewAcceptanceProbe(probe, state: isEnabled)
    }
}

struct ModelSearchField: View {
    let prompt: LocalizedStringKey
    @Binding var text: String

    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "magnifyingglass")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.mutedColor)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.primaryColor)
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.smMd)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .fill(AppTheme.Background.raisedColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .strokeBorder(AppTheme.Border.primaryColor, lineWidth: AppTheme.BorderWidth.thin)
        )
    }
}

/// The model overview for one use case: every catalog model that serves it, searchable by tags.
struct ModelSetupAddSheet: View {
    let task: GenerationTask
    let preferences: ModelPreferences
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ModelTagFilter()

    private struct Chip: Identifiable {
        let id: String
        let title: String
        let isOn: Binding<Bool>
    }

    private struct Facet: Identifiable {
        let id: String
        let title: String
        let chips: [Chip]
    }

    private static let durationSteps: [Double] = [5, 10, 15, 30, 60]

    var body: some View {
        let state = preferences.state
        let index = state.index
        let setup = state.setup(for: task)
        let members = Set(setup?.modelIDs ?? [])
        let isFull = setup?.isFull ?? false
        let pool = index.listings(serving: task)
        let results = ModelsPaneProjection.addCandidates(pool, index: index, filter: filter)
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack {
                Text("Add Model to \(task.sectionTitle)")
                    .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                Spacer(minLength: AppTheme.Spacing.md)
                Button("Done") { dismiss() }
                    .buttonStyle(.capsule(.prominent, size: .regular))
                    .keyboardShortcut(.defaultAction)
                    .reviewAcceptanceProbe("settings.models.add.done")
            }
            ModelSearchField(prompt: "Search models, families, endpoints or providers", text: $filter.text)
                .reviewAcceptanceProbe("settings.models.add.search", text: filter.text)
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                ForEach(facets(pool: pool, index: index)) { facet in
                    facetRow(facet)
                }
            }
            Text(isFull ? String(localized: "This setup is full. Remove a model to add another.")
                : String(localized: "\(results.count) models"))
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
            ScrollView {
                SettingsCard {
                    LazyVStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { position, listing in
                            if position > 0 { SettingsDivider() }
                            resultRow(listing, index: index, isMember: members.contains(listing.id), isFull: isFull)
                        }
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.lgXl)
        .frame(width: AppTheme.Layout.modelSetupSheetWidth, height: AppTheme.Layout.modelSetupSheetHeight)
        .background(AppTheme.Background.surfaceColor)
    }

    private func resultRow(_ listing: ModelListing, index: ModelCatalogIndex, isMember: Bool, isFull: Bool) -> some View {
        let tags = index.tags[listing.id]
        let knowledge = tags.map { Self.knowledgeName($0.knowledge, inheritedFrom: listing.card?.inheritedFromGeneration) }
        let subtitle = [ModelsPaneProjection.detail(listing, tags: tags), knowledge]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return SettingsRow(title: listing.displayName, subtitle: subtitle) {
            if let warning = ModelsPaneProjection.warning(listing.id, index: index) {
                SettingsStatusBadge(text: warning, tone: .warning)
            }
            if tags?.kind == .tool {
                SettingsStatusBadge(text: String(localized: "Tool"), tone: .neutral)
            }
            if isMember {
                SettingsStatusBadge(text: String(localized: "In setup"), tone: .success)
            } else {
                Button("Add") { preferences.add(listing.id, to: task) }
                    .buttonStyle(.capsule(.secondary))
                    .disabled(isFull)
                    .accessibilityLabel(String(localized: "Add \(listing.displayName)"))
                    .reviewAcceptanceProbe("settings.models.add." + listing.id, state: !isFull)
            }
        }
    }

    private func facetRow(_ facet: Facet) -> some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
            Text(facet.title)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .frame(width: AppTheme.Layout.modelSetupFacetLabelWidth, alignment: .leading)
                .padding(.top, AppTheme.Spacing.xs)
            WrapLayout(spacing: AppTheme.Spacing.xs) {
                ForEach(facet.chips) { chip in
                    Button(chip.title) { chip.isOn.wrappedValue.toggle() }
                        .buttonStyle(.capsule(.secondary, isSelected: chip.isOn.wrappedValue))
                        .reviewAcceptanceProbe("settings.models.add.filter." + chip.id, state: chip.isOn.wrappedValue)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Only values that occur among this use case's models.
    private func facets(pool: [ModelListing], index: ModelCatalogIndex) -> [Facet] {
        let tags = pool.compactMap { index.tags[$0.id] }
        let tiers = ModelTier.allCases.filter { tier in tags.contains { $0.tier == tier } }
        let providers = GenerationProvider.allCases.filter { provider in tags.contains { $0.providers.contains(provider) } }
        let capabilities = ModelTags.Capability.allCases.filter { capability in
            tags.contains { $0.capabilities.contains(capability) }
        }
        let maxDuration = tags.compactMap(\.maxDurationSeconds).max() ?? 0
        let durations = Self.durationSteps.filter { $0 <= maxDuration }
        let resolutions = ModelTags.Resolution.allCases.filter { resolution in
            tags.contains { ($0.maxResolution.map { $0 >= resolution }) ?? false }
        }
        let statuses = ModelTags.Status.allCases.filter { status in tags.contains { $0.status == status } }
        let kinds = ModelTags.Kind.allCases.filter { kind in tags.contains { $0.kind == kind } }
        let knowledge = ModelKnowledgeConfidence.allCases.filter { level in tags.contains { $0.knowledge == level } }
        let facets = [
            Facet(id: "tier", title: String(localized: "Tier"), chips: tiers.map {
                Chip(id: "tier." + $0.rawValue, title: ModelsPaneProjection.tierName($0), isOn: member(\.tiers, $0))
            }),
            Facet(id: "provider", title: String(localized: "Provider"), chips: providers.map {
                Chip(id: "provider." + $0.rawValue, title: $0.displayName, isOn: member(\.providers, $0))
            }),
            Facet(id: "capability", title: String(localized: "Supports"), chips: capabilities.map {
                Chip(id: "capability." + $0.rawValue, title: Self.capabilityName($0), isOn: member(\.capabilities, $0))
            }),
            Facet(id: "duration", title: String(localized: "Length"), chips: durations.map {
                Chip(id: "duration." + String(Int($0)), title: String(localized: "\(Int($0)) s+"),
                    isOn: choice(\.minDurationSeconds, $0))
            }),
            Facet(id: "resolution", title: String(localized: "Resolution"), chips: resolutions.map {
                Chip(id: "resolution." + $0.rawValue, title: Self.resolutionName($0), isOn: choice(\.minResolution, $0))
            }),
            Facet(id: "status", title: String(localized: "Generation"), chips: statuses.map {
                Chip(id: "status." + $0.rawValue, title: Self.statusName($0), isOn: member(\.statuses, $0))
            }),
            Facet(id: "kind", title: String(localized: "Kind"), chips: kinds.map {
                Chip(id: "kind." + $0.rawValue, title: Self.kindName($0), isOn: member(\.kinds, $0))
            }),
            Facet(id: "knowledge", title: String(localized: "Knowledge"), chips: knowledge.map {
                Chip(id: "knowledge." + $0.rawValue, title: Self.knowledgeName($0), isOn: member(\.knowledge, $0))
            }),
        ]
        return facets.filter { !$0.chips.isEmpty }
    }

    private func member<Value: Hashable>(_ keyPath: WritableKeyPath<ModelTagFilter, Set<Value>>, _ value: Value) -> Binding<Bool> {
        Binding(
            get: { filter[keyPath: keyPath].contains(value) },
            set: { isOn in
                if isOn { filter[keyPath: keyPath].insert(value) } else { filter[keyPath: keyPath].remove(value) }
            }
        )
    }

    private func choice<Value: Equatable>(_ keyPath: WritableKeyPath<ModelTagFilter, Value?>, _ value: Value) -> Binding<Bool> {
        Binding(
            get: { filter[keyPath: keyPath] == value },
            set: { isOn in filter[keyPath: keyPath] = isOn ? value : nil }
        )
    }

    private static func capabilityName(_ capability: ModelTags.Capability) -> String {
        switch capability {
        case .nativeAudio: String(localized: "Native audio")
        case .startFrame: String(localized: "Start frame")
        case .endFrame: String(localized: "End frame")
        case .references: String(localized: "References")
        case .mask: String(localized: "Mask")
        case .transparency: String(localized: "Transparency")
        }
    }

    private static func resolutionName(_ resolution: ModelTags.Resolution) -> String {
        switch resolution {
        case .hd: String(localized: "720p+")
        case .fullHD: String(localized: "1080p+")
        case .uhd: String(localized: "4K")
        }
    }

    private static func statusName(_ status: ModelTags.Status) -> String {
        switch status {
        case .newest: String(localized: "Newest")
        case .older: String(localized: "Older")
        case .deprecated: String(localized: "Deprecated")
        }
    }

    private static func kindName(_ kind: ModelTags.Kind) -> String {
        switch kind {
        case .model: String(localized: "Models")
        case .tool: String(localized: "Tools")
        }
    }

    /// An inherited rating names the older generation it comes from.
    static func knowledgeName(_ knowledge: ModelKnowledgeConfidence, inheritedFrom generation: String? = nil) -> String {
        let name: String = switch knowledge {
        case .verified: String(localized: "Verified")
        case .researched: String(localized: "Researched")
        case .unrated: String(localized: "Unrated")
        }
        guard let generation else { return name }
        return String(localized: "\(name) (from \(generation))")
    }
}

struct ModelCatalogRefreshControl: View {
    let hasConnection: Bool
    let actions: ModelDiscoveryActions

    var body: some View {
        SettingsCard {
            SettingsRow(title: "Model list", subtitle: hasConnection
                ? "Refresh models from the providers you've set up. No content is generated."
                : "Connect a provider before refreshing its models.") {
                if actions.isRefreshing() { ProgressView().controlSize(.small) }
                Button(actions.isRefreshing() ? "Refreshing…" : "Refresh models") {
                    guard hasConnection, !actions.isRefreshing() else { return }
                    actions.refresh()
                }
                .disabled(!hasConnection || actions.isRefreshing())
                .reviewAcceptanceProbe("settings.catalog.refresh", state: hasConnection && !actions.isRefreshing())
            }
        }
    }
}
