import Foundation
import MCP
import NexGenEngine
import Observation

@MainActor
struct ModelDiscoveryActions {
    let isRefreshing: () -> Bool
    let refresh: () -> Void

    static var live: Self {
        .init(isRefreshing: { CatalogDiscovery.isRefreshing }, refresh: CatalogDiscovery.refresh)
    }
}

struct CatalogDiscoveryProgress: Sendable, Equatable {
    let isRunning: Bool
    /// Providers whose result the running pass has not published yet.
    let pendingProviders: [GenerationProvider]

    static let idle = CatalogDiscoveryProgress(isRunning: false, pendingProviders: [])

    /// A pending provider has no discovered models in `catalog` yet, so what it offers is still unknown.
    @MainActor
    func awaitsFirstCatalog(in catalog: ModelCatalog) -> Bool {
        pendingProviders.contains { catalog.discoveredModelCount(for: $0) == 0 }
    }
}

protocol MCPCatalogClient: MCPToolCalling {
    func discoverTools() async throws -> [MCPProviderClient.DiscoveredTool]
    func disconnect() async
    func discoveryChecks() async -> [ProviderToolSchemaCheck]
}

extension MCPCatalogClient {
    func discoveryChecks() async -> [ProviderToolSchemaCheck] { [] }
}

extension MCPProviderClient: MCPCatalogClient {}

/// Runtime model discovery — the layer that makes activation, not a hardcoded list, decide what the
/// catalog offers. Two sources, one write:
///
/// - **MCP providers** (#163): NGV connects as the MCP client, learns the provider's generate tools
///   (`tools/list`), enumerates its models. The pure mapping is `MCPModelDiscovery`.
/// - **Direct-API image providers** (#212): the provider's own model list decides which registry
///   entries are really reachable on this key (`DirectImageDiscovery`).
///
/// Each provider publishes its own discovered slice as soon as it finishes. This prevents a slow
/// provider from hiding already-runnable models from the open generation and approval surfaces.
///
/// Self-correcting: each refresh rediscovers every activated provider, so a signed-out provider's (or
/// a revoked key's) models vanish (usable-only, #159). Runs at launch and on every
/// `.providerKeysChanged` (sign-in / sign-out / key change), coalescing overlapping runs.
@MainActor
enum CatalogDiscovery {
    struct MCPDiscoveryResult: Sendable {
        let entries: [CatalogEntry]
        let modelListingIsComplete: Bool
        let detailEnrichmentIsComplete: Bool
        let modelDiagnostics: [MCPModelDiscovery.ModelDiagnostic]
        let schemaChecks: [ProviderToolSchemaCheck]
        /// Why a complete discovery produced no runnable model.
        let emptyReason: String?

        init(entries: [CatalogEntry], modelListingIsComplete: Bool, detailEnrichmentIsComplete: Bool,
             modelDiagnostics: [MCPModelDiscovery.ModelDiagnostic], schemaChecks: [ProviderToolSchemaCheck] = [],
             emptyReason: String? = nil) {
            self.entries = entries; self.modelListingIsComplete = modelListingIsComplete
            self.detailEnrichmentIsComplete = detailEnrichmentIsComplete; self.modelDiagnostics = modelDiagnostics
            self.schemaChecks = schemaChecks; self.emptyReason = emptyReason
        }
    }

    enum MCPListingPublicationDecision: Equatable, Sendable {
        case publish
        case withholdIncompleteFirstRefresh
        case preserveLastKnownGood
    }

    private struct EnumerationResult: Sendable {
        let models: [MCPModelDiscovery.ModelItem]
        let isComplete: Bool
        let diagnostics: [MCPModelDiscovery.ModelDiagnostic]
    }

    private struct EnrichmentResult: Sendable {
        let models: [MCPModelDiscovery.ModelItem]
        let isComplete: Bool
    }

    private struct DetailCacheKey: Hashable, Sendable {
        let provider: GenerationProvider
        let modelID: String
    }

    private struct DetailCacheValue: Sendable {
        let listedModel: MCPModelDiscovery.ModelItem
        let details: [MCPModelDiscovery.ModelItem]
    }

    private struct DetailRequest: Sendable {
        let index: Int
        let key: DetailCacheKey
        let cacheGeneration: UInt64
        let model: MCPModelDiscovery.ModelItem
        let arguments: [String: String]
        let staleDetails: [MCPModelDiscovery.ModelItem]
    }

    private enum DetailResponse: Sendable {
        case success(DetailRequest, [MCPModelDiscovery.ModelItem])
        case failure(DetailRequest, String)
    }

    struct ProviderResult: Sendable {
        let provider: GenerationProvider
        let mcpConfigured: Bool
        let oauthConnected: Bool
        let entries: [CatalogEntry]
        let directResult: DirectImageDiscovery.Result
        let mcpModelListingIsComplete: Bool
        let mcpDetailEnrichmentIsComplete: Bool
        let mcpSchemaChecks: [ProviderToolSchemaCheck]
        let directObservedAt: String?
        let liveEndpointIDs: Set<String>?
        let runtimeState: RuntimeCatalogDiscoveryState?
        let mcpEmptyReason: String?

        init(
            provider: GenerationProvider,
            mcpConfigured: Bool,
            oauthConnected: Bool,
            entries: [CatalogEntry],
            directResult: DirectImageDiscovery.Result = .inactive,
            mcpModelListingIsComplete: Bool = true,
            mcpDetailEnrichmentIsComplete: Bool = true,
            mcpSchemaChecks: [ProviderToolSchemaCheck] = [],
            directObservedAt: String? = nil,
            liveEndpointIDs: Set<String>? = nil,
            runtimeState: RuntimeCatalogDiscoveryState? = nil,
            mcpEmptyReason: String? = nil
        ) {
            self.provider = provider
            self.mcpConfigured = mcpConfigured
            self.oauthConnected = oauthConnected
            self.entries = entries
            self.directResult = directResult
            self.mcpModelListingIsComplete = mcpModelListingIsComplete
            self.mcpDetailEnrichmentIsComplete = mcpDetailEnrichmentIsComplete
            self.mcpSchemaChecks = mcpSchemaChecks
            self.directObservedAt = directObservedAt
            self.liveEndpointIDs = liveEndpointIDs
            self.runtimeState = runtimeState
            self.mcpEmptyReason = mcpEmptyReason
        }
    }

    @Observable fileprivate final class Activity {
        var running = false
    }
    private static let activity = Activity()
    private static var running: Bool {
        get { activity.running }
        set { activity.running = newValue }
    }
    static var isRefreshing: Bool { running }
    private static var queued = false
    private static var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private static var lastCompletedAt: Date?
    private static var observer: NSObjectProtocol?
    private static var detailCache: [DetailCacheKey: DetailCacheValue] = [:]
    private(set) static var detailCacheGeneration: UInt64 = 0
    private(set) static var directCredentialGeneration: UInt64 = 0
    /// Bound the enumeration so a misbehaving or huge provider catalog can't loop or balloon memory.
    nonisolated private static let maxPagesPerModality = 12
    nonisolated private static let maxModelsPerProvider = 400
    nonisolated private static let maxConcurrentDetailRequests = 4
    /// Endpoint ids the user enabled or selected; fal discovery looks them up even when unlisted.
    static var pinnedFalEndpointIDs: @MainActor () async -> [String] = { [] }
    private static var publishedFalRevision: UInt64 = 0
    /// A fal or ElevenLabs listing this recent satisfies `ensureCurrent` without another provider pass.
    static let runtimeListingFreshness: TimeInterval = 60 * 60
    private static var forcesRuntimeListings = false
    private static var runtimeListingPasses: [GenerationProvider: RuntimeListingPass] = [:]
    /// Providers the running pass checks and has not published yet, whatever state they keep meanwhile.
    private static var checkingProviders: Set<GenerationProvider> = []

    struct RuntimeListingPass: Sendable, Equatable {
        let credentialGeneration: UInt64
        let completedAt: Date
    }

    struct ProviderAccess {
        let hasMCPConfig: (GenerationProvider) -> Bool
        let hasOAuthSignIn: (GenerationProvider) -> Bool
        let hasKey: (GenerationProvider) -> Bool

        static var live: Self {
            .init(
                hasMCPConfig: { ProviderMCP.hasConfig($0) },
                hasOAuthSignIn: { ProviderOAuthStore.load($0) != nil },
                hasKey: { ProviderKeychain.load($0) != nil }
            )
        }
    }

    /// What a pass checks and the states it shows, fixed when the pass starts.
    struct PassStart: Sendable {
        let credentialGeneration: UInt64
        let providers: [GenerationProvider]
        let configuredOAuthProviders: Set<GenerationProvider>
        let pending: Set<GenerationProvider>
        let providerStates: [GenerationProvider: ProviderDiscoveryState]
        let directDiscoveries: [GenerationProvider]
        let refreshingListings: [GenerationProvider]
    }

    /// Observe activation changes and run an initial pass. Idempotent — safe to call once at launch.
    static func start() {
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: .providerKeysChanged, object: nil, queue: nil
            ) { _ in
                Task { @MainActor in
                    invalidateDetailCache()
                    invalidateCredentialBoundDiscovery()
                    ElevenLabsDirectCatalog.reset()
                    refresh()
                }
            }
        }
        publishPersistedFalCatalog()
        refresh()
    }

    /// Shows the last-known-good fal catalog while the first refresh runs.
    private static func publishPersistedFalCatalog(catalog: ModelCatalog = .shared) {
        guard ProviderKeychain.load(.fal) != nil else { return }
        let generation = directCredentialGeneration
        Task.detached(priority: .utility) {
            let publication = FalRuntimeCatalog.shared.publication()
            await MainActor.run {
                guard generation == directCredentialGeneration,
                      publication.revision > publishedFalRevision,
                      !publication.entries.isEmpty,
                      catalog.discoveredModelCount(for: .fal) == 0 else { return }
                publishedFalRevision = publication.revision
                catalog.applyDiscovered(publication.entries, for: .fal, liveEndpointIDs: publication.liveEndpointIDs)
                let refreshing = catalog.runtimeCatalogDiscovery[.fal]?.phase == .refreshing
                catalog.setRuntimeCatalogDiscoveryState(
                    refreshing
                        ? RuntimeCatalogDiscoveryState(phase: .refreshing, lastUpdated: publication.state.lastUpdated)
                        : publication.state,
                    for: .fal
                )
            }
        }
    }

    /// Re-discover all activated MCP providers. Coalesces: a trigger during a run schedules exactly one
    /// more run after it finishes, so a burst of notifications collapses to a single follow-up.
    static func refresh() {
        requestRefresh(forcingRuntimeListings: true)
    }

    private static func requestRefresh(forcingRuntimeListings: Bool) {
        if forcingRuntimeListings { forcesRuntimeListings = true }
        guard !running else {
            queued = true
            showQueuedLocalApps(in: .shared, access: .live)
            return
        }
        running = true
        runPasses(begin: beginPass, run: runPass, isQueued: { queued }, ended: endPasses)
    }

    /// A local app switched on during a pass is checked by the next one; until then it is not shown as disabled.
    static func showQueuedLocalApps(in catalog: ModelCatalog, access: ProviderAccess) {
        for provider in GenerationProvider.allCases where provider.mcpCapability?.auth == .localApp && access.hasMCPConfig(provider) {
            switch catalog.providerDiscovery[provider] {
            case .inactive, nil: catalog.setProviderDiscoveryState(.checking, for: provider)
            case .checking, .ready, .stale, .actionRequired, .unavailable: break
            }
        }
    }

    /// Starts the first pass before returning, so a caller checking at once sees what it will publish.
    static func runPasses<Pass: Sendable>(
        begin: @escaping @MainActor () -> Pass,
        run: @escaping @MainActor (Pass) async -> Void,
        isQueued: @escaping @MainActor () -> Bool,
        ended: @escaping @MainActor () -> Void
    ) {
        let first = begin()
        Task { @MainActor in
            var pass = first
            while true {
                await run(pass)
                guard isQueued() else { break }
                pass = begin()
            }
            ended()
        }
    }

    private static func endPasses() {
        running = false
        lastCompletedAt = Date()
        let completedWaiters = waiters.values
        waiters.removeAll()
        for waiter in completedWaiters { waiter.resume(returning: true) }
        ModelAvailabilityGate.shared.passEnded()
    }

    /// Starts a background pass when the last one is older than `maxAge`; never waits.
    static func revalidate(maxAge: TimeInterval = 60) {
        guard !running else { return }
        if let lastCompletedAt, Date().timeIntervalSince(lastCompletedAt) <= maxAge { return }
        requestRefresh(forcingRuntimeListings: false)
    }

    static func invalidateDetailCache() {
        detailCacheGeneration &+= 1
        detailCache.removeAll()
    }

    static func invalidateCredentialBoundDiscovery(catalog: ModelCatalog = .shared) {
        directCredentialGeneration &+= 1
        for provider in DirectImageDiscovery.providers {
            catalog.applyDiscovered([], for: provider)
            catalog.setProviderDiscoveryState(.inactive, for: provider)
        }
        catalog.applyDiscovered([], for: .elevenlabs)
        catalog.setRuntimeCatalogDiscoveryState(.idle, for: .elevenlabs)
    }

    /// A result bound to a key or an account from a pass that began before a key change is dropped.
    static func acceptsResult(for provider: GenerationProvider, passGeneration: UInt64) -> Bool {
        let credentialBound = DirectImageDiscovery.providers.contains(provider) || provider == .elevenlabs
            || provider.mcpCapability?.auth == .oauth
        return !credentialBound || passGeneration == directCredentialGeneration
    }

    /// A rate-limit wait keeps fal refreshing and says why; a finished pass's state stays.
    static func showFalRateLimitWait(_ notice: String, catalog: ModelCatalog = .shared) {
        guard var state = catalog.runtimeCatalogDiscovery[.fal], state.phase == .refreshing else { return }
        state.message = notice
        catalog.setRuntimeCatalogDiscoveryState(state, for: .fal)
    }

    static func runtimeListingIsFresh(
        _ pass: RuntimeListingPass?,
        credentialGeneration: UInt64,
        now: Date
    ) -> Bool {
        guard let pass, pass.credentialGeneration == credentialGeneration else { return false }
        let age = now.timeIntervalSince(pass.completedAt)
        return age >= 0 && age < runtimeListingFreshness
    }

    /// A pass is running and these providers have not published their result yet; never waits.
    static func progress() -> CatalogDiscoveryProgress {
        progress(isRunning: running, checking: checkingProviders)
    }

    static func progress(isRunning: Bool, checking: Set<GenerationProvider>) -> CatalogDiscoveryProgress {
        guard isRunning else { return .idle }
        return CatalogDiscoveryProgress(
            isRunning: true,
            pendingProviders: GenerationProvider.allCases.filter { checking.contains($0) }
        )
    }

    /// False when the wait ended before a discovery pass completed, so the catalog may still change.
    @discardableResult
    static func ensureCurrent(
        maxAge: TimeInterval = 60,
        maxWait: TimeInterval = 60
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        if let lastCompletedAt,
           !running,
           Date().timeIntervalSince(lastCompletedAt) <= maxAge {
            return true
        }
        let waiterID = UUID()
        let timeout = Task { @MainActor in
            let boundedWait = maxWait.isFinite ? max(0, min(maxWait, 60)) : 10
            do {
                if boundedWait > 0 { try await Task.sleep(nanoseconds: UInt64(boundedWait * 1_000_000_000)) }
                try Task.checkCancellation()
            } catch { return }
            guard let waiter = waiters.removeValue(forKey: waiterID) else { return }
            Log.generation.notice("catalog readiness wait ended after \(boundedWait)s; discovery continues")
            waiter.resume(returning: false)
        }
        defer { timeout.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                waiters[waiterID] = continuation
                if !running { requestRefresh(forcingRuntimeListings: false) }
            }
        } onCancel: {
            Task { @MainActor in waiters.removeValue(forKey: waiterID)?.resume(returning: false) }
        }
    }

    private static func beginPass() -> PassStart {
        queued = false
        let start = passStart(
            credentialGeneration: directCredentialGeneration,
            forced: forcesRuntimeListings,
            runtimeListingPasses: runtimeListingPasses,
            now: Date(),
            catalog: .shared,
            access: .live
        )
        forcesRuntimeListings = false
        // Catalog changes below wake waiting calls, which must already see the whole pending set.
        checkingProviders = start.pending
        showChecking(start, in: .shared)
        return start
    }

    /// Reads the catalog and the provider setup; changes nothing.
    static func passStart(
        credentialGeneration: UInt64,
        forced: Bool,
        runtimeListingPasses: [GenerationProvider: RuntimeListingPass],
        now: Date,
        catalog: ModelCatalog,
        access: ProviderAccess
    ) -> PassStart {
        let providers = GenerationProvider.allCases.filter { provider in
            guard !forced, provider == .fal || provider == .elevenlabs,
                  !access.hasMCPConfig(provider) else { return true }
            return !runtimeListingIsFresh(
                runtimeListingPasses[provider], credentialGeneration: credentialGeneration, now: now
            )
        }
        let configuredOAuthProviders = Set(providers.filter { provider in
            guard provider.mcpCapability?.auth == .oauth else { return false }
            if access.hasMCPConfig(provider) || access.hasOAuthSignIn(provider) {
                return true
            }
            if catalog.discoveredModelCount(for: provider) > 0 {
                return true
            }
            switch catalog.providerDiscovery[provider] {
            case .checking, .ready, .stale, .actionRequired, .unavailable:
                return true
            case .inactive, .none:
                return false
            }
        })
        // A pass that is not forced by a sign-in or key change revalidates in the background.
        let revalidating = !forced
        var pending: Set<GenerationProvider> = []
        var providerStates: [GenerationProvider: ProviderDiscoveryState] = [:]
        var directDiscoveries: [GenerationProvider] = []
        for provider in providers where provider.mcpCapability != nil {
            providerStates[provider] = beginChecking(
                provider,
                current: catalog.providerDiscovery[provider],
                isConfigured: access.hasMCPConfig(provider),
                revalidating: revalidating,
                pending: &pending
            )
        }
        for provider in providers where DirectImageDiscovery.providers.contains(provider) {
            let hasKey = access.hasKey(provider)
            if hasKey { directDiscoveries.append(provider) }
            providerStates[provider] = beginChecking(
                provider,
                current: catalog.providerDiscovery[provider],
                isConfigured: hasKey,
                revalidating: revalidating,
                pending: &pending
            )
        }
        let refreshingListings = [GenerationProvider.fal, .elevenlabs].filter {
            providers.contains($0) && access.hasKey($0)
        }
        pending.formUnion(refreshingListings)
        return PassStart(
            credentialGeneration: credentialGeneration,
            providers: providers,
            configuredOAuthProviders: configuredOAuthProviders,
            pending: pending,
            providerStates: providerStates,
            directDiscoveries: directDiscoveries,
            refreshingListings: refreshingListings
        )
    }

    static func showChecking(_ start: PassStart, in catalog: ModelCatalog) {
        for provider in start.directDiscoveries {
            catalog.beginDirectDiscovery(for: provider)
        }
        for provider in start.providers {
            guard let state = start.providerStates[provider] else { continue }
            catalog.setProviderDiscoveryState(state, for: provider)
        }
        for provider in start.refreshingListings {
            catalog.setRuntimeCatalogDiscoveryState(
                RuntimeCatalogDiscoveryState(
                    phase: .refreshing,
                    lastUpdated: catalog.runtimeCatalogDiscovery[provider]?.lastUpdated
                ),
                for: provider
            )
        }
    }

    private static func runPass(_ start: PassStart) async {
        let credentialGeneration = start.credentialGeneration
        let providers = start.providers
        let configuredOAuthProviders = start.configuredOAuthProviders
        var modelCount = 0
        var providerCount = 0
        await forEachProviderResult(
            providers,
            operation: { provider in
                let mcpConfigured = ProviderMCP.hasConfig(provider)
                var mcpResult = MCPDiscoveryResult(
                    entries: [],
                    modelListingIsComplete: true,
                    detailEnrichmentIsComplete: true,
                    modelDiagnostics: []
                )
                if mcpConfigured {
                    mcpResult = await discoverResult(provider)
                }
                let directResult: DirectImageDiscovery.Result
                var liveEndpointIDs: Set<String>?
                var runtimeState: RuntimeCatalogDiscoveryState?
                var observedAt: Date?
                if provider == .fal, let apiKey = ProviderKeychain.load(.fal) {
                    let outcome = await FalRuntimeCatalog.shared.refresh(
                        using: FalClient(apiKey: apiKey),
                        extraKnownEndpointIDs: FalRuntimeCatalog.bundledUnlistedEndpointIDs + pinnedFalEndpointIDs(),
                        onRateLimitWait: { notice in
                            Task { @MainActor in showFalRateLimitWait(notice) }
                        }
                    )
                    directResult = falDirectResult(outcome)
                    liveEndpointIDs = outcome.publication.liveEndpointIDs
                    runtimeState = outcome.publication.state
                    observedAt = outcome.publication.state.lastUpdated
                } else if provider == .elevenlabs, let apiKey = ProviderKeychain.load(.elevenlabs) {
                    let outcome = await ElevenLabsDirectCatalog.refresh(using: ElevenLabsClient(apiKey: apiKey))
                    directResult = runtimeDirectResult(entries: outcome.entries, failure: outcome.failure)
                    runtimeState = outcome.state
                } else {
                    directResult = await DirectImageDiscovery.discover(provider)
                }
                let directObservedAt: String?
                if case .success = directResult {
                    directObservedAt = ISO8601DateFormatter().string(from: observedAt ?? Date())
                } else { directObservedAt = nil }
                return ProviderResult(
                    provider: provider,
                    mcpConfigured: mcpConfigured,
                    oauthConnected: ProviderOAuthStore.isConnected(provider),
                    entries: mcpResult.entries,
                    directResult: directResult,
                    mcpModelListingIsComplete: mcpResult.modelListingIsComplete,
                    mcpDetailEnrichmentIsComplete: mcpResult.detailEnrichmentIsComplete,
                    mcpSchemaChecks: mcpResult.schemaChecks,
                    directObservedAt: directObservedAt,
                    liveEndpointIDs: liveEndpointIDs,
                    runtimeState: runtimeState,
                    mcpEmptyReason: mcpResult.emptyReason
                )
            },
            consume: { result in
                let provider = result.provider
                checkingProviders.remove(provider)
                guard acceptsResult(for: provider, passGeneration: credentialGeneration) else { return }
                if provider == .fal || provider == .elevenlabs {
                    runtimeListingPasses[provider] = nil
                    if case .success(let entries) = result.directResult, let state = result.runtimeState,
                       state.phase == .completed || state.phase == .partial {
                        runtimeListingPasses[provider] = RuntimeListingPass(
                            credentialGeneration: credentialGeneration, completedAt: Date()
                        )
                        if provider == .elevenlabs { ElevenLabsDirectCatalog.publish(entries, discovery: state) }
                    }
                    // A rejected key drops the direct models from the catalog, so their ids must not stay resolvable.
                    // Removing the key resets through the key-change observer.
                    if provider == .elevenlabs {
                        switch result.directResult {
                        case .authenticationFailure, .unavailableFailure: ElevenLabsDirectCatalog.reset()
                        case .inactive, .success, .transientFailure: break
                        }
                    }
                }
                var publishedEntries = result.entries
                var directState: ProviderDiscoveryState?
                let retainedCount = ModelCatalog.shared.discoveredModelCount(for: provider)
                switch result.directResult {
                case .inactive:
                    break
                case .success(let entries):
                    publishedEntries += entries
                    switch result.runtimeState?.phase {
                    case .partial?, .failed?:
                        directState = .stale(
                            modelCount: entries.count,
                            message: result.runtimeState?.message
                                ?? "Model refresh is incomplete. The last verified catalog remains available."
                        )
                    default:
                        directState = .ready(modelCount: entries.count)
                    }
                case .authenticationFailure(let message):
                    directState = .actionRequired(message)
                case .unavailableFailure(let message):
                    directState = .unavailable(message)
                case .transientFailure(let message):
                    if retainedCount > 0 {
                        directState = .stale(modelCount: retainedCount, message: message)
                    } else {
                        directState = .unavailable(message)
                    }
                }
                let preserveDirectCatalog = DirectImageDiscovery.preservesLastKnownGood(
                    after: result.directResult,
                    currentModelCount: retainedCount
                )
                let mcpPublicationDecision = result.mcpConfigured && result.oauthConnected
                    ? mcpListingPublicationDecision(
                        listingIsComplete: result.mcpModelListingIsComplete,
                        retainedModelCount: retainedCount
                    )
                    : .publish
                if result.mcpConfigured,
                   provider.mcpCapability?.auth == .oauth,
                   !result.oauthConnected {
                    publishedEntries = []
                }
                if preserveDirectCatalog || mcpPublicationDecision != .publish {
                    publishedEntries = []
                } else {
                    ModelCatalog.shared.applyDiscovered(
                        publishedEntries,
                        for: provider,
                        liveEndpointIDs: result.liveEndpointIDs
                    )
                    if provider == .fal { publishedFalRevision = .max }
                    ModelCatalog.shared.recordRouteChecks(GenerationRouteReceipt.checks(entries: publishedEntries,
                        provider: provider, schemas: result.mcpSchemaChecks, directObservedAt: result.directObservedAt), for: provider)
                }
                let visibleCount = publishedEntries.isEmpty
                    ? ModelCatalog.shared.discoveredModelCount(for: provider)
                    : publishedEntries.count
                if visibleCount > 0 {
                    providerCount += 1
                    modelCount += visibleCount
                }
                if provider.mcpCapability?.auth == .oauth {
                    let state = oauthDiscoveryState(
                        oauthConnected: result.oauthConnected,
                        wasConfigured: configuredOAuthProviders.contains(provider),
                        publication: mcpPublicationDecision,
                        retainedModelCount: retainedCount,
                        publishedModelCount: publishedEntries.count,
                        detailEnrichmentIsComplete: result.mcpDetailEnrichmentIsComplete,
                        emptyReason: result.mcpEmptyReason
                    )
                    ModelCatalog.shared.setProviderDiscoveryState(state, for: provider)
                } else if provider.mcpCapability?.auth == .localApp {
                    let state = localAppDiscoveryState(
                        provider,
                        isEnabled: result.mcpConfigured,
                        enabledMeanwhile: queued && ProviderMCP.hasConfig(provider),
                        answered: result.mcpModelListingIsComplete,
                        modelCount: publishedEntries.count,
                        emptyReason: result.mcpEmptyReason
                    )
                    ModelCatalog.shared.setProviderDiscoveryState(state, for: provider)
                } else if DirectImageDiscovery.providers.contains(provider) {
                    let state = ProviderKeychain.load(provider) == nil
                        ? ProviderDiscoveryState.inactive
                        : directState ?? .unavailable(
                            "The saved key could not load an active image-model catalog. Check the key and connection."
                        )
                    ModelCatalog.shared.setProviderDiscoveryState(state, for: provider)
                }
                if let runtimeState = result.runtimeState {
                    ModelCatalog.shared.setRuntimeCatalogDiscoveryState(runtimeState, for: provider)
                } else if provider == .fal || provider == .elevenlabs {
                    ModelCatalog.shared.setRuntimeCatalogDiscoveryState(.idle, for: provider)
                }
                if result.mcpConfigured || ProviderKeychain.load(provider) != nil {
                    Log.generation.notice(
                        "catalog provider=\(provider.rawValue) mcp=\(result.mcpConfigured) models=\(visibleCount)"
                    )
                }
            }
        )
        checkingProviders = []
        Log.generation.notice(
            "catalog discovery: \(providerCount) provider(s), \(modelCount) model(s)"
        )
    }

    /// A failed refresh that still holds a last-known-good catalog publishes it, marked stale.
    static func falDirectResult(_ outcome: FalRuntimeRefreshOutcome) -> DirectImageDiscovery.Result {
        switch outcome.failure {
        case .transient?, .unavailable?:
            if !outcome.publication.entries.isEmpty { return .success(outcome.publication.entries) }
        case .authentication?, nil:
            break
        }
        return runtimeDirectResult(entries: outcome.publication.entries, failure: outcome.failure)
    }

    static func runtimeDirectResult(
        entries: [CatalogEntry]?,
        failure: RuntimeCatalogRefreshFailure?
    ) -> DirectImageDiscovery.Result {
        switch failure {
        case .authentication(let message)?: return .authenticationFailure(message)
        case .unavailable(let message)?: return .unavailableFailure(message)
        case .transient(let message)?: return .transientFailure(message)
        case nil: return .success(entries ?? [])
        }
    }

    static func oauthDisconnectedState(
        wasConfigured: Bool
    ) -> ProviderDiscoveryState {
        wasConfigured
            ? .actionRequired("Sign in again to refresh this provider's models.")
            : .inactive
    }

    /// A configured provider stays pending until it publishes, also while it keeps a verified state.
    static func beginChecking(
        _ provider: GenerationProvider,
        current: ProviderDiscoveryState?,
        isConfigured: Bool,
        revalidating: Bool,
        pending: inout Set<GenerationProvider>
    ) -> ProviderDiscoveryState {
        if isConfigured { pending.insert(provider) }
        return stateWhileChecking(current: current, isConfigured: isConfigured, revalidating: revalidating)
    }

    /// The state a provider shows while a pass checks it. A background revalidation keeps a verified
    /// result usable until the pass replaces it; a first or forced pass fails closed until it ends.
    nonisolated static func stateWhileChecking(
        current: ProviderDiscoveryState?,
        isConfigured: Bool,
        revalidating: Bool
    ) -> ProviderDiscoveryState {
        guard isConfigured else { return .inactive }
        if revalidating, let current {
            switch current {
            case .ready, .stale:
                return current
            case .inactive, .checking, .actionRequired, .unavailable:
                break
            }
        }
        return .checking
    }

    static func localAppDiscoveryState(
        _ provider: GenerationProvider,
        isEnabled: Bool,
        enabledMeanwhile: Bool = false,
        answered: Bool,
        modelCount: Int,
        emptyReason: String? = nil
    ) -> ProviderDiscoveryState {
        guard isEnabled else { return enabledMeanwhile ? .checking : .inactive }
        guard answered else {
            return .unavailable("\(provider.displayName) does not answer. Open the app on this Mac, then choose Refresh models.")
        }
        guard modelCount > 0 else {
            return .unavailable(emptyReason ?? "\(provider.displayName) offers no model this app can run.")
        }
        return .ready(modelCount: modelCount)
    }

    static func oauthDiscoveryState(
        oauthConnected: Bool,
        wasConfigured: Bool,
        publication: MCPListingPublicationDecision,
        retainedModelCount: Int,
        publishedModelCount: Int,
        detailEnrichmentIsComplete: Bool,
        emptyReason: String?
    ) -> ProviderDiscoveryState {
        guard oauthConnected else { return oauthDisconnectedState(wasConfigured: wasConfigured) }
        switch publication {
        case .preserveLastKnownGood:
            return .stale(
                modelCount: retainedModelCount,
                message: "Model refresh is incomplete. The last verified catalog remains available."
            )
        case .withholdIncompleteFirstRefresh:
            return .unavailable("Model refresh is incomplete. Check the connection and try again.")
        case .publish:
            break
        }
        guard publishedModelCount > 0 else {
            return .unavailable(emptyReason ?? "Model discovery failed. Check the connection or sign in again.")
        }
        guard detailEnrichmentIsComplete else {
            return .stale(
                modelCount: publishedModelCount,
                message: "Some model details could not be refreshed. Try again later."
            )
        }
        return .ready(modelCount: publishedModelCount)
    }

    static func mcpListingPublicationDecision(
        listingIsComplete: Bool,
        retainedModelCount: Int
    ) -> MCPListingPublicationDecision {
        guard !listingIsComplete else { return .publish }
        return retainedModelCount > 0
            ? .preserveLastKnownGood
            : .withholdIncompleteFirstRefresh
    }

    static func forEachProviderResult(
        _ providers: [GenerationProvider],
        operation: @escaping @Sendable @MainActor (GenerationProvider) async -> ProviderResult,
        consume: @MainActor (ProviderResult) -> Void
    ) async {
        await withTaskGroup(of: ProviderResult.self) { group in
            for provider in providers {
                group.addTask {
                    await operation(provider)
                }
            }
            for await result in group {
                consume(result)
            }
        }
    }

    nonisolated private static func discoverResult(_ provider: GenerationProvider) async -> MCPDiscoveryResult {
        let cacheGeneration = await detailCacheGeneration
        guard let client = await ProviderMCP.client(for: provider) else {
            return MCPDiscoveryResult(
                entries: [],
                modelListingIsComplete: false,
                detailEnrichmentIsComplete: false,
                modelDiagnostics: []
            )
        }
        return await discoverResult(provider, client: client, cacheGeneration: cacheGeneration)
    }

    nonisolated static func discover(
        _ provider: GenerationProvider,
        client: any MCPCatalogClient,
        capabilityResolver: ModelCapabilityResolver? = CatalogCapabilityRuntime.resolver
    ) async -> [CatalogEntry] {
        await discoverResult(
            provider,
            client: client,
            capabilityResolver: capabilityResolver
        ).entries
    }

    /// Reads the provider's tool and model lists off the main actor. `cacheGeneration` is the one the client was
    /// created in; a client from before a key change neither reads nor fills the detail cache.
    nonisolated static func discoverResult(
        _ provider: GenerationProvider,
        client: any MCPCatalogClient,
        capabilityResolver: ModelCapabilityResolver? = CatalogCapabilityRuntime.resolver,
        cacheGeneration: UInt64? = nil
    ) async -> MCPDiscoveryResult {
        do {
            let tools = try await client.discoverTools()
            let discoveredToolsByModality = MCPModelDiscovery.generateToolsByModality(tools)
            let toolsByModality = discoveredToolsByModality.filter { _, name in
                guard let tool = tools.first(where: { $0.name == name }) else { return false }
                return MCPGenerationExecutor.hasProvenResultPath(
                    generationTool: tool,
                    tools: tools
                )
            }
            guard !toolsByModality.isEmpty else {
                await client.disconnect()
                let gap = MCPGenerationExecutor.lifecycleGap(tools: tools) ?? "no media result"
                let reason = discoveredToolsByModality.isEmpty
                    ? "\(provider.displayName)'s MCP exposes no generation tool NexGenVideo recognizes."
                    : "\(provider.displayName)'s generation tools offer no result path NexGenVideo can follow: \(gap)."
                Log.generation.notice("catalog empty provider=\(provider.rawValue): \(reason)")
                return MCPDiscoveryResult(
                    entries: [],
                    modelListingIsComplete: true,
                    detailEnrichmentIsComplete: true,
                    modelDiagnostics: [],
                    emptyReason: reason
                )
            }
            var entries: [CatalogEntry] = []
            var modelListingIsComplete = true
            var detailEnrichmentIsComplete = true
            var modelDiagnostics: [MCPModelDiscovery.ModelDiagnostic] = []
            var usedModelCatalog = false
            var emptyReason: String?
            let allowsLocalMedia = MCPMediaUpload.supportsUploadContract(tools)
            // Some providers advertise the selected model as a free-form field and expose the full
            // catalog through a separate tool; enumerate it before mapping the generation schema.
            if let hint = provider.mcpModelCatalog, tools.contains(where: { $0.name == hint.tool }) {
                usedModelCatalog = true
                let enumeration = await enumerate(
                    provider: provider,
                    client: client,
                    hint: hint,
                    modalities: Array(toolsByModality.keys)
                )
                let enrichment: EnrichmentResult
                if enumeration.isComplete {
                    enrichment = await enrichMediaContracts(
                        enumeration.models,
                        provider: provider,
                        client: client,
                        hint: hint,
                        cacheGeneration: cacheGeneration
                    )
                } else {
                    enrichment = EnrichmentResult(
                        models: enumeration.models,
                        isComplete: false
                    )
                }
                modelListingIsComplete = enumeration.isComplete
                detailEnrichmentIsComplete = enrichment.isComplete
                modelDiagnostics.append(contentsOf: enumeration.diagnostics)
                let schemas = Dictionary(uniqueKeysWithValues: toolsByModality.compactMap { modality, name in
                    tools.first(where: { $0.name == name }).map { (modality, $0.inputSchema) }
                })
                guard let capabilityResolver else {
                    throw CatalogCapabilityRuntimeError.unavailable
                }
                let capabilityResult = MCPModelDiscovery.resolveOfferingCapabilitiesResult(
                    models: enrichment.models,
                    toolsByModality: toolsByModality,
                    provider: provider,
                    resolver: capabilityResolver,
                    observedAt: CatalogCapabilityRuntime.observationTimestamp()
                )
                modelDiagnostics.append(contentsOf: capabilityResult.diagnostics)
                let capabilityModelIDs = Set(capabilityResult.capabilities.keys)
                let mapping = MCPModelDiscovery.catalogEntriesResult(
                    models: enrichment.models.filter {
                        capabilityModelIDs.contains($0.id)
                    },
                    toolsByModality: toolsByModality,
                    toolSchemasByModality: schemas,
                    allowsLocalMedia: allowsLocalMedia,
                    resolvedCapabilities: capabilityResult.capabilities,
                    provider: provider)
                entries = mapping.entries
                modelDiagnostics.append(contentsOf: mapping.diagnostics)
                if entries.isEmpty {
                    emptyReason = catalogEmptyReason(
                        provider: provider,
                        models: enrichment.models,
                        diagnostics: modelDiagnostics,
                        toolsByModality: toolsByModality,
                        schemas: schemas,
                        allowsLocalMedia: allowsLocalMedia
                    )
                }
            }
            if entries.isEmpty, !usedModelCatalog {
                let usableGenerationTools = tools.filter { tool in
                    toolsByModality.values.contains(tool.name)
                }
                entries = MCPModelDiscovery.catalogEntriesFromTools(
                    usableGenerationTools,
                    provider: provider
                )
                if entries.isEmpty, let gap = MCPModelDiscovery.toolOnlySchemaFailure(
                    usableGenerationTools,
                    provider: provider
                ) {
                    emptyReason = argumentShapeReason(provider: provider, tool: gap.tool, failure: gap.failure)
                } else if entries.isEmpty {
                    emptyReason = "\(provider.displayName)'s generation tools offer no model NexGenVideo can run."
                }
            }
            let schemaChecks = await client.discoveryChecks()
            await client.disconnect()
            for diagnostic in modelDiagnostics {
                let modelID = diagnostic.modelID ?? "unknown"
                Log.generation.notice(
                    "catalog model skipped provider=\(provider.rawValue) model=\(modelID) reason=\(diagnostic.kind.rawValue)"
                )
            }
            if let emptyReason {
                Log.generation.notice("catalog empty provider=\(provider.rawValue): \(emptyReason)")
            }
            return MCPDiscoveryResult(
                entries: entries,
                modelListingIsComplete: modelListingIsComplete,
                detailEnrichmentIsComplete: detailEnrichmentIsComplete,
                modelDiagnostics: modelDiagnostics,
                schemaChecks: schemaChecks,
                emptyReason: emptyReason
            )
        } catch {
            await client.disconnect()
            Log.generation.notice("MCP discovery failed for \(provider.rawValue): \(error.localizedDescription)")
            return MCPDiscoveryResult(
                entries: [],
                modelListingIsComplete: false,
                detailEnrichmentIsComplete: false,
                modelDiagnostics: []
            )
        }
    }

    nonisolated private static func catalogEmptyReason(
        provider: GenerationProvider,
        models: [MCPModelDiscovery.ModelItem],
        diagnostics: [MCPModelDiscovery.ModelDiagnostic],
        toolsByModality: [MCPModelDiscovery.Modality: String],
        schemas: [MCPModelDiscovery.Modality: Value],
        allowsLocalMedia: Bool
    ) -> String {
        for diagnostic in diagnostics where diagnostic.kind == .generationSchemaIncompatible {
            guard let model = models.first(where: { $0.id == diagnostic.modelID }),
                  let modality = MCPModelDiscovery.modalityOf(model),
                  let tool = toolsByModality[modality],
                  let schema = schemas[modality],
                  let failure = MCPModelDiscovery.generationSchemaFailure(
                    model: model,
                    modality: modality,
                    schema: schema,
                    modelParam: model.id,
                    includeMedia: allowsLocalMedia
                  ) else { continue }
            return argumentShapeReason(provider: provider, tool: tool, failure: failure)
        }
        let name = provider.displayName
        if models.isEmpty {
            return diagnostics.isEmpty
                ? "\(name)'s model catalog listed no models."
                : "\(name) listed models in a format NexGenVideo cannot read."
        }
        return "None of the \(models.count) models \(name) listed can run in NexGenVideo."
    }

    nonisolated private static func argumentShapeReason(
        provider: GenerationProvider,
        tool: String,
        failure: String
    ) -> String {
        "\(provider.displayName)'s \(tool) takes arguments NexGenVideo cannot fill. \(failure)"
    }

    /// Page the provider's model-catalog tool, once per modality that has a generate tool (upscale is
    /// excluded — it has no catalog `type` and stays a REST/workflow op). Stops at the page/model caps
    /// or the first failing page.
    nonisolated private static func enumerate(
        provider: GenerationProvider,
        client: any MCPCatalogClient,
        hint: MCPModelCatalog,
        modalities: [MCPModelDiscovery.Modality]
    ) async -> EnumerationResult {
        var all: [MCPModelDiscovery.ModelItem] = []
        var indexByModelID: [String: Int] = [:]
        var isComplete = true
        var diagnostics: [MCPModelDiscovery.ModelDiagnostic] = []
        modalityLoop: for modality in modalities where modality != .upscale {
            guard all.count < maxModelsPerProvider else {
                isComplete = false
                Log.generation.notice(
                    "catalog listing reached model limit before modality provider=\(provider.rawValue) modality=\(modality.rawValue) limit=\(maxModelsPerProvider)"
                )
                break modalityLoop
            }
            var cursor: String?
            var seenCursors = Set<String>()
            var pages = 0
            repeat {
                var args = hint.listArgs
                if let typeArg = hint.typeArg { args[typeArg] = modality.rawValue }
                if let cursorArg = hint.cursorArg, let cursor { args[cursorArg] = cursor }
                let texts: [String]
                do {
                    texts = try await client.callTool(
                        name: hint.tool,
                        arguments: args.mapValues(Value.string)
                    )
                }
                catch {
                    isComplete = false
                    Log.generation.notice(
                        "catalog listing failed provider=\(provider.rawValue) modality=\(modality.rawValue): \(error.localizedDescription)"
                    )
                    break
                }
                let parsed = texts.map {
                    MCPModelDiscovery.parseListingResult(
                        $0,
                        defaultOutputType: modality.rawValue
                    )
                }
                let catalogPayloads = parsed.filter(\.isCatalogPayload)
                diagnostics.append(contentsOf: catalogPayloads.flatMap(\.modelDiagnostics))
                if catalogPayloads.isEmpty {
                    isComplete = false
                    Log.generation.notice(
                        "catalog listing returned no decodable catalog payload provider=\(provider.rawValue) modality=\(modality.rawValue)"
                    )
                } else if catalogPayloads.contains(where: { !$0.structuralIsComplete }) {
                    isComplete = false
                    Log.generation.notice(
                        "catalog listing was structurally incomplete provider=\(provider.rawValue) modality=\(modality.rawValue)"
                    )
                }
                let items = catalogPayloads.flatMap(\.items)
                let pageIsStructurallyComplete = !catalogPayloads.isEmpty
                    && catalogPayloads.allSatisfy(\.structuralIsComplete)
                let pagination = MCPModelDiscovery.PaginationEvidence.aggregating(
                    catalogPayloads.map(\.pagination)
                )
                if !pagination.isComplete {
                    isComplete = false
                    Log.generation.notice(
                        "catalog listing returned conflicting pagination provider=\(provider.rawValue) modality=\(modality.rawValue)"
                    )
                }
                var next = pageIsStructurallyComplete && pagination.isComplete
                    ? pagination.next
                    : nil
                if items.isEmpty, next != nil {
                    isComplete = false
                    next = nil
                    Log.generation.notice(
                        "catalog listing returned an empty page with continuation provider=\(provider.rawValue) modality=\(modality.rawValue)"
                    )
                }
                if items.isEmpty, next == nil, pages == 0 {
                    Log.generation.notice(
                        "catalog listing returned no models provider=\(provider.rawValue) modality=\(modality.rawValue)"
                    )
                }
                var exceededModelLimit = false
                for item in items where !item.id.isEmpty {
                    if let existingIndex = indexByModelID[item.id] {
                        all[existingIndex] = all[existingIndex].merging(
                            item,
                            resolvingMediaDetails: false
                        )
                    } else {
                        guard all.count < maxModelsPerProvider else {
                            exceededModelLimit = true
                            isComplete = false
                            Log.generation.notice(
                                "catalog listing exceeded model limit provider=\(provider.rawValue) limit=\(maxModelsPerProvider)"
                            )
                            break
                        }
                        indexByModelID[item.id] = all.count
                        all.append(item)
                    }
                }
                if exceededModelLimit { break modalityLoop }
                if let next, !seenCursors.insert(next).inserted {
                    isComplete = false
                    Log.generation.notice(
                        "catalog listing repeated cursor provider=\(provider.rawValue) modality=\(modality.rawValue)"
                    )
                    cursor = nil
                } else {
                    cursor = next
                }
                pages += 1
            } while cursor != nil && pages < maxPagesPerModality && all.count < maxModelsPerProvider
            if cursor != nil {
                isComplete = false
                if all.count >= maxModelsPerProvider { break modalityLoop }
            }
        }
        return EnumerationResult(
            models: all,
            isComplete: isComplete,
            diagnostics: diagnostics
        )
    }

    nonisolated private static func enrichMediaContracts(
        _ models: [MCPModelDiscovery.ModelItem],
        provider: GenerationProvider,
        client: any MCPCatalogClient,
        hint: MCPModelCatalog,
        cacheGeneration: UInt64?
    ) async -> EnrichmentResult {
        guard let detailArgs = hint.detailArgs,
              let detailModelArg = hint.detailModelArg else {
            return EnrichmentResult(models: models, isComplete: true)
        }
        let cache = await cachedDetails(for: cacheGeneration)
        var enriched = models
        var pending: [DetailRequest] = []
        for (index, model) in enriched.enumerated() {
            guard let modality = MCPModelDiscovery.modalityOf(model),
                  modality == .image || modality == .video else { continue }
            let key = DetailCacheKey(provider: provider, modelID: model.id)
            if let cached = cache.details[key], cached.listedModel == model {
                enriched[index] = cached.details.reduce(model) {
                    $0.merging($1, resolvingMediaDetails: true)
                }
                continue
            }
            var args = detailArgs
            args[detailModelArg] = model.id
            pending.append(DetailRequest(
                index: index,
                key: key,
                cacheGeneration: cache.generation,
                model: model,
                arguments: args,
                staleDetails: cache.details[key]?.details ?? []
            ))
        }
        var isComplete = true
        for batchStart in stride(
            from: 0,
            to: pending.count,
            by: maxConcurrentDetailRequests
        ) {
            let batchEnd = min(batchStart + maxConcurrentDetailRequests, pending.count)
            let batch = Array(pending[batchStart..<batchEnd])
            let responses = await withTaskGroup(
                of: DetailResponse.self,
                returning: [DetailResponse].self
            ) { group in
                for request in batch {
                    group.addTask {
                        await fetchDetail(request, tool: hint.tool, client: client)
                    }
                }
                var fetched: [DetailResponse] = []
                for await response in group { fetched.append(response) }
                return fetched
            }
            for response in responses {
                switch response {
                case .success(let request, let details) where !details.isEmpty:
                    await cacheDetails(details, for: request)
                    enriched[request.index] = details.reduce(request.model) {
                        $0.merging($1, resolvingMediaDetails: true)
                    }
                case .success(let request, _):
                    isComplete = false
                    Log.generation.notice(
                        "catalog detail returned no matching model provider=\(provider.rawValue) model=\(request.model.id)"
                    )
                    enriched[request.index] = request.staleDetails.reduce(request.model) {
                        $0.merging($1, resolvingMediaDetails: true)
                    }
                case .failure(let request, let message):
                    isComplete = false
                    Log.generation.notice(
                        "catalog detail failed provider=\(provider.rawValue) model=\(request.model.id): \(message)"
                    )
                    enriched[request.index] = request.staleDetails.reduce(request.model) {
                        $0.merging($1, resolvingMediaDetails: true)
                    }
                }
            }
        }
        return EnrichmentResult(models: enriched, isComplete: isComplete)
    }

    private static func cachedDetails(
        for generation: UInt64?
    ) -> (details: [DetailCacheKey: DetailCacheValue], generation: UInt64) {
        let generation = generation ?? detailCacheGeneration
        return (generation == detailCacheGeneration ? detailCache : [:], generation)
    }

    /// Details fetched before the cache was invalidated are not stored.
    private static func cacheDetails(_ details: [MCPModelDiscovery.ModelItem], for request: DetailRequest) {
        guard request.cacheGeneration == detailCacheGeneration else { return }
        detailCache[request.key] = DetailCacheValue(listedModel: request.model, details: details)
    }

    nonisolated private static func fetchDetail(
        _ request: DetailRequest,
        tool: String,
        client: any MCPCatalogClient
    ) async -> DetailResponse {
        do {
            let payloads = try await client.callTool(
                name: tool,
                arguments: request.arguments.mapValues(Value.string)
            )
            let parsed = payloads.map {
                MCPModelDiscovery.parseListingResult(
                    $0,
                    defaultOutputType: request.model.outputType,
                    context: .detail
                )
            }
            let catalogPayloads = parsed.filter(\.isCatalogPayload)
            guard !catalogPayloads.isEmpty else {
                return .failure(request, "No decodable model-detail payload")
            }
            guard catalogPayloads.allSatisfy(\.isComplete) else {
                return .failure(request, "Model-detail payload was only partially decoded")
            }
            let details = catalogPayloads.flatMap(\.items).filter { $0.id == request.model.id }
            return .success(request, details)
        } catch {
            return .failure(request, error.localizedDescription)
        }
    }
}
