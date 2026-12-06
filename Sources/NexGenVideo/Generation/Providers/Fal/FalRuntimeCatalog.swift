import Foundation
import os

/// Last-known-good result of fal discovery: the live endpoint set plus every schema read for it.
struct FalRuntimeCatalogSnapshot: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion = FalRuntimeCatalogSnapshot.currentSchemaVersion
    var savedAt: Date
    /// True once one discovery pass finished completely; only then may absence gate fal offers.
    var hasCompletedPass: Bool
    var liveEndpoints: [String: FalListedEndpoint]
    var contracts: [String: FalEndpointContract]
    var unusableSchemas: [String: FalUnusableSchema]
    /// Ids fal answered 404 for, with when; skipped until `FalRuntimeCatalog.goneEndpointLifetime` passed.
    var goneEndpointIDs: [String: Date]? = nil
}

struct FalRuntimePublication: Sendable {
    /// Curated entries whose endpoint is live, followed by schema-built runtime entries.
    let entries: [CatalogEntry]
    /// Nil until a pass completed, so a partial view never removes an offer.
    let liveEndpointIDs: Set<String>?
    let state: RuntimeCatalogDiscoveryState
    let revision: UInt64
}

struct FalRuntimeRefreshOutcome: Sendable {
    let publication: FalRuntimePublication
    let failure: RuntimeCatalogRefreshFailure?
}

/// Thread-safe store of fal models built from provider schemas; reads are synchronous.
final class FalRuntimeCatalog: Sendable {
    static let shared = FalRuntimeCatalog(
        storeURL: AppPaths.applicationSupport.appendingPathComponent("FalRuntimeCatalog.json", isDirectory: false)
    )

    static let bundledUnlistedEndpointIDs: [String] =
        (try? ModelKnowledge.bundled())?.seed.unlistedEndpointIDs ?? []
    static let goneEndpointLifetime: TimeInterval = 24 * 60 * 60
    /// An unfinished pass this young is continued instead of started over.
    static let resumeLifetime: TimeInterval = 60 * 60
    static let rateLimitWaitMessage = "fal.ai is limiting requests; the refresh continues automatically."

    private struct Built: Sendable {
        var models: [String: FalModel] = [:]
        var entries: [CatalogEntry] = []
        var exclusions: [FalSchemaExclusion] = []
    }

    private struct State: Sendable {
        var loaded = false
        var snapshot: FalRuntimeCatalogSnapshot?
        var built = Built()
        var discovery = RuntimeCatalogDiscoveryState.idle
        var revision: UInt64 = 0
        var resume: Resume?
    }

    private struct Resume: Sendable {
        let startedAt: Date
        let discovery: FalCatalogDiscovery
    }

    private let storeURL: URL?
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let loadGate = NSLock()

    init(storeURL: URL?) {
        self.storeURL = storeURL
    }

    // MARK: - Reads

    func model(for endpointID: String) -> FalModel? {
        ensureLoaded()
        return state.withLock { $0.built.models[endpointID] }
    }

    func exclusions() -> [FalSchemaExclusion] {
        ensureLoaded()
        return state.withLock { $0.built.exclusions }
    }

    func discoveryState() -> RuntimeCatalogDiscoveryState {
        ensureLoaded()
        return state.withLock { $0.discovery }
    }

    func snapshot() -> FalRuntimeCatalogSnapshot? {
        ensureLoaded()
        return state.withLock { $0.snapshot }
    }

    func publication() -> FalRuntimePublication {
        ensureLoaded()
        let (current, built, discovery, revision) = state.withLock {
            ($0.snapshot, $0.built, $0.discovery, $0.revision)
        }
        guard let snapshot = current else {
            return FalRuntimePublication(entries: [], liveEndpointIDs: nil, state: discovery, revision: revision)
        }
        let live = Set(snapshot.liveEndpoints.keys)
        return FalRuntimePublication(
            entries: FalModelRegistry.liveEntries(availableModelIds: live) + built.entries,
            liveEndpointIDs: snapshot.hasCompletedPass ? live : nil,
            state: discovery,
            revision: revision
        )
    }

    /// Curated ids and aliases, the last live set, then `extra`, without duplicates or recently gone ids.
    func knownEndpointIDs(extra: [String], now: Date = Date()) -> [String] {
        let current = snapshot()
        let previous = current.map { $0.liveEndpoints.keys.sorted() } ?? []
        let gone = Self.unexpired(current?.goneEndpointIDs ?? [:], now: now)
        var seen = Set<String>()
        return (FalModelRegistry.curatedEndpointCoverage.sorted() + previous + extra).filter {
            !$0.isEmpty && gone[$0] == nil && seen.insert($0).inserted
        }
    }

    private static func unexpired(_ gone: [String: Date], now: Date) -> [String: Date] {
        gone.filter { now.timeIntervalSince($0.value) < goneEndpointLifetime }
    }

    // MARK: - Refresh

    /// Continues this session's unfinished pass; `onRateLimitWait` gets the waiting notice once.
    func refresh(
        using client: FalClient,
        extraKnownEndpointIDs: [String] = FalRuntimeCatalog.bundledUnlistedEndpointIDs,
        now: Date = Date(),
        onRateLimitWait: @escaping @Sendable (String) -> Void = { _ in }
    ) async -> FalRuntimeRefreshOutcome {
        beginRefresh()
        let cached = snapshot()
        let resume = state.withLock { current in
            current.resume.flatMap { now.timeIntervalSince($0.startedAt) < Self.resumeLifetime ? $0 : nil }
        }
        do {
            let discovery = try await client.discoverCatalog(
                knownEndpointIDs: knownEndpointIDs(extra: extraKnownEndpointIDs, now: now),
                cachedContracts: cached?.contracts ?? [:],
                cachedUnusableSchemas: cached?.unusableSchemas ?? [:],
                resuming: resume?.discovery,
                now: now,
                onRateLimitWait: { [self] _ in
                    if let notice = noteRateLimitWait() { onRateLimitWait(notice) }
                }
            )
            let next = discovery.isPartial ? Resume(startedAt: resume?.startedAt ?? now, discovery: discovery) : nil
            state.withLock { $0.resume = next }
            guard !discovery.liveEndpoints.isEmpty else {
                let failure = RuntimeCatalogRefreshFailure.transient(
                    discovery.issues.first ?? "fal.ai returned no live endpoint."
                )
                return FalRuntimeRefreshOutcome(publication: recordFailure(failure), failure: failure)
            }
            return FalRuntimeRefreshOutcome(publication: apply(discovery, now: now), failure: nil)
        } catch {
            let failure = RuntimeCatalogRefreshFailure.classify(error, provider: "fal.ai")
            return FalRuntimeRefreshOutcome(publication: recordFailure(failure), failure: failure)
        }
    }

    func beginRefresh() {
        ensureLoaded()
        state.withLock {
            $0.discovery = RuntimeCatalogDiscoveryState(phase: .refreshing, lastUpdated: $0.discovery.lastUpdated)
        }
    }

    /// The waiting notice, once per refresh.
    private func noteRateLimitWait() -> String? {
        let notice: String? = state.withLock { current in
            guard current.discovery.phase == .refreshing, current.discovery.message == nil else { return nil }
            current.discovery.message = Self.rateLimitWaitMessage
            return Self.rateLimitWaitMessage
        }
        return notice
    }

    /// A complete pass replaces the snapshot; a partial pass only adds and drops 404-proven endpoints.
    @discardableResult
    func apply(_ discovery: FalCatalogDiscovery, now: Date = Date()) -> FalRuntimePublication {
        ensureLoaded()
        let previous = state.withLock { $0.snapshot }
        var snapshot: FalRuntimeCatalogSnapshot
        if discovery.isPartial {
            var live = previous?.liveEndpoints ?? [:]
            live.merge(discovery.liveEndpoints) { _, new in new }
            var contracts = previous?.contracts ?? [:]
            contracts.merge(discovery.contracts) { _, new in new }
            var unusable = previous?.unusableSchemas ?? [:]
            unusable.merge(discovery.unusableSchemas) { _, new in new }
            for id in discovery.missingEndpointIDs { live[id] = nil }
            for id in discovery.contracts.keys { unusable[id] = nil }
            for id in discovery.unusableSchemas.keys { contracts[id] = nil }
            snapshot = FalRuntimeCatalogSnapshot(
                savedAt: now,
                hasCompletedPass: previous?.hasCompletedPass ?? false,
                liveEndpoints: live,
                contracts: contracts,
                unusableSchemas: unusable
            )
        } else {
            snapshot = FalRuntimeCatalogSnapshot(
                savedAt: now,
                hasCompletedPass: true,
                liveEndpoints: discovery.liveEndpoints,
                contracts: discovery.contracts,
                unusableSchemas: discovery.unusableSchemas
            )
        }
        let live = snapshot.liveEndpoints
        snapshot.contracts = snapshot.contracts.filter { live[$0.key] != nil }
        snapshot.unusableSchemas = snapshot.unusableSchemas.filter { live[$0.key] != nil }
        var gone = Self.unexpired(previous?.goneEndpointIDs ?? [:], now: now)
        for id in discovery.missingEndpointIDs where gone[id] == nil { gone[id] = now }
        snapshot.goneEndpointIDs = gone.filter { live[$0.key] == nil }
        let published = snapshot
        let built = Self.build(published)
        persist(published)
        let discoveryState = RuntimeCatalogDiscoveryState(
            phase: discovery.isPartial ? .partial : .completed,
            lastUpdated: now,
            message: discovery.isPartial ? Self.summary(discovery.issues) : nil
        )
        state.withLock {
            $0.snapshot = published
            $0.built = built
            $0.discovery = discoveryState
            $0.revision &+= 1
        }
        return publication()
    }

    @discardableResult
    func recordFailure(_ failure: RuntimeCatalogRefreshFailure) -> FalRuntimePublication {
        ensureLoaded()
        state.withLock {
            $0.discovery = RuntimeCatalogDiscoveryState(
                phase: .failed,
                lastUpdated: $0.snapshot?.savedAt,
                message: failure.message
            )
            $0.revision &+= 1
        }
        return publication()
    }

    // MARK: - Persistence

    func loadPersisted() {
        ensureLoaded()
    }

    /// Reads and builds the persisted snapshot off the caller's thread; launch starts this first.
    func preload() {
        guard !state.withLock({ $0.loaded }) else { return }
        Task.detached(priority: .userInitiated) { [self] in ensureLoaded() }
    }

    private func ensureLoaded() {
        guard !state.withLock({ $0.loaded }) else { return }
        // A reader arriving during the preload waits for it instead of building a second copy.
        loadGate.lock()
        defer { loadGate.unlock() }
        guard !state.withLock({ $0.loaded }) else { return }
        let snapshot = storeURL.flatMap(Self.readSnapshot)
        let built = snapshot.map(Self.build) ?? Built()
        state.withLock {
            $0.loaded = true
            $0.snapshot = snapshot
            $0.built = built
            if let snapshot {
                $0.discovery = RuntimeCatalogDiscoveryState(
                    phase: snapshot.hasCompletedPass ? .completed : .partial,
                    lastUpdated: snapshot.savedAt
                )
            }
            $0.revision &+= 1
        }
    }

    private static func readSnapshot(at url: URL) -> FalRuntimeCatalogSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            let snapshot = try JSONDecoder().decode(FalRuntimeCatalogSnapshot.self, from: data)
            guard snapshot.schemaVersion == FalRuntimeCatalogSnapshot.currentSchemaVersion else { return nil }
            return snapshot
        } catch {
            Log.generation.notice("fal runtime catalog could not be read: \(error.localizedDescription)")
            return nil
        }
    }

    private func persist(_ snapshot: FalRuntimeCatalogSnapshot) {
        guard let storeURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: storeURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(snapshot).write(to: storeURL, options: .atomic)
        } catch {
            Log.generation.notice("fal runtime catalog could not be saved: \(error.localizedDescription)")
        }
    }

    // MARK: - Building

    private static func build(_ snapshot: FalRuntimeCatalogSnapshot) -> Built {
        var built = Built()
        let curated = FalModelRegistry.curatedEndpointCoverage
        for id in snapshot.liveEndpoints.keys.sorted() where !curated.contains(id) {
            guard let contract = snapshot.contracts[id] else {
                built.exclusions.append(FalSchemaExclusion(
                    endpointID: id,
                    reason: snapshot.unusableSchemas[id]?.reason ?? "its OpenAPI schema has not been read yet"
                ))
                continue
            }
            switch FalModel.schemaModel(from: contract) {
            case .failure(let exclusion):
                built.exclusions.append(exclusion)
            case .success(let model):
                if let reason = videoContractViolation(model.entry) {
                    built.exclusions.append(FalSchemaExclusion(endpointID: id, reason: reason))
                    continue
                }
                built.models[id] = model
                built.entries.append(model.entry)
            }
        }
        return built
    }

    /// Mirrors the catalog's video offering contract so an entry it would drop is excluded with a reason.
    static func videoContractViolation(_ entry: CatalogEntry) -> String? {
        guard entry.kind == .video else { return nil }
        guard let offer = entry.offers?.first,
              let policy = offer.productionInputPolicy,
              let capabilities = offer.resolvedVideoCapabilities,
              capabilities.schemaVersion == 1,
              capabilities.inputPolicy == policy else {
            return "its video input limits could not be resolved from the schema"
        }
        return capabilities.contractViolation.map { "its video capability contract is invalid (\($0))" }
    }

    private static func summary(_ issues: [String]) -> String {
        guard let first = issues.first else { return "Part of the fal.ai catalog could not be refreshed." }
        return issues.count == 1 ? first : "\(first) (\(issues.count - 1) more)"
    }
}
