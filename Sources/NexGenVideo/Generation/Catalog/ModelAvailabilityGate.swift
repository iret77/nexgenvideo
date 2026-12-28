import Foundation

/// Stale-while-revalidate: a call waits only while a pass may still add what it needs, once per pass.
@MainActor
final class ModelAvailabilityGate {
    enum Outcome: Sendable, Equatable {
        case usable
        /// No pass runs, so the call proceeds with the catalog as it is.
        case settled
        /// A pass still runs and its wait is spent.
        case stillLoading
    }

    static let shared = ModelAvailabilityGate(
        isRefreshing: { CatalogDiscovery.isRefreshing },
        revalidate: { CatalogDiscovery.revalidate() }
    )

    private struct Waiter {
        let isUsable: @MainActor () -> Bool
        let endsWithPass: Bool
        let continuation: CheckedContinuation<Outcome, Never>
    }

    private let isRefreshing: @MainActor () -> Bool
    private let revalidate: @MainActor () -> Void
    private let maxWait: TimeInterval
    private var passDeadline: Date?
    private var waiters: [UUID: Waiter] = [:]
    private var observer: NSObjectProtocol?

    /// The defaults suit a caller that supplies its own catalog: nothing refreshes, nothing waits.
    init(
        isRefreshing: @escaping @MainActor () -> Bool = { false },
        revalidate: @escaping @MainActor () -> Void = {},
        maxWait: TimeInterval = 60
    ) {
        self.isRefreshing = isRefreshing
        self.revalidate = revalidate
        self.maxWait = maxWait
        observeCatalog()
    }

    var waitingCalls: Int { waiters.count }

    func waitUntilUsable(_ isUsable: @escaping @MainActor () -> Bool) async -> Outcome {
        revalidate()
        if isUsable() { return .usable }
        guard isRefreshing(), !Task.isCancelled else { return .settled }
        let now = Date()
        let deadline = passDeadline ?? now.addingTimeInterval(maxWait)
        passDeadline = deadline
        let remaining = deadline.timeIntervalSince(now)
        guard remaining > 0 else { return .stillLoading }
        return await wait(remaining, endsWithPass: true, isUsable)
    }

    /// A model index is built with or without a running pass, and a pass that ends does not finish it.
    func waitForIndex(_ isFinished: @escaping @MainActor () -> Bool) async {
        guard !isFinished() else { return }
        _ = await wait(maxWait, endsWithPass: false, isFinished)
    }

    private func wait(
        _ remaining: TimeInterval, endsWithPass: Bool, _ isUsable: @escaping @MainActor () -> Bool
    ) async -> Outcome {
        let id = UUID()
        let timeout = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) } catch { return }
            self.resume(id, otherwise: .stillLoading)
        }
        defer { timeout.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: .stillLoading); return }
                self.waiters[id] = Waiter(isUsable: isUsable, endsWithPass: endsWithPass, continuation: continuation)
            }
        } onCancel: {
            Task { @MainActor in self.resume(id, otherwise: .stillLoading) }
        }
    }

    /// The running pass finished; its waiters proceed and the next pass gets a fresh wait.
    func passEnded() {
        passDeadline = nil
        for id in waiters.filter({ $0.value.endsWithPass }).keys { resume(id, otherwise: .settled) }
    }

    private func catalogChanged() {
        for id in Array(waiters.keys) { resume(id, otherwise: nil) }
    }

    private func resume(_ id: UUID, otherwise fallback: Outcome?) {
        guard let waiter = waiters[id] else { return }
        let outcome: Outcome
        if waiter.isUsable() {
            outcome = .usable
        } else if let fallback {
            outcome = fallback
        } else {
            return
        }
        waiters[id] = nil
        waiter.continuation.resume(returning: outcome)
    }

    private func observeCatalog() {
        observer = NotificationCenter.default.addObserver(forName: .modelCatalogChanged, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated { self.catalogChanged() }
            } else {
                Task { @MainActor in self.catalogChanged() }
            }
        }
    }
}
