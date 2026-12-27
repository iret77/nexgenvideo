import Foundation
import Testing

@testable import NexGenVideo

@MainActor
@Suite("Model availability: calls use the current catalog and wait at most once per discovery pass")
struct ModelAvailabilityGateTests {
    @MainActor final class Box {
        var usable = false
        var revalidations = 0
    }

    private func awaitRegistration(_ gate: ModelAvailabilityGate) async {
        for _ in 0..<10_000 where gate.waitingCalls == 0 { await Task.yield() }
        #expect(gate.waitingCalls == 1)
    }

    @Test("a catalog that serves the call never waits, even while a long pass runs")
    func usableCatalogNeverWaits() async {
        let box = Box()
        let gate = ModelAvailabilityGate(isRefreshing: { true }, revalidate: { box.revalidations += 1 }, maxWait: 30)
        let start = ContinuousClock.now
        for _ in 0..<3 {
            let outcome = await gate.waitUntilUsable { true }
            #expect(outcome == .usable)
        }
        #expect(start.duration(to: .now) < .seconds(5))
        #expect(box.revalidations == 3, "every call refreshes a stale catalog in the background")
        #expect(gate.waitingCalls == 0)
    }

    @Test("an unusable catalog waits once per pass, later calls of that pass answer at once")
    func unusableCatalogWaitsOncePerPass() async {
        let gate = ModelAvailabilityGate(isRefreshing: { true }, maxWait: 0.5)
        var start = ContinuousClock.now
        #expect(await gate.waitUntilUsable { false } == .stillLoading)
        #expect(start.duration(to: .now) >= .milliseconds(400))

        start = ContinuousClock.now
        for _ in 0..<2 {
            let outcome = await gate.waitUntilUsable { false }
            #expect(outcome == .stillLoading)
        }
        #expect(start.duration(to: .now) < .milliseconds(250), "the pass's wait is already spent")

        gate.passEnded()
        start = ContinuousClock.now
        #expect(await gate.waitUntilUsable { false } == .stillLoading)
        #expect(start.duration(to: .now) >= .milliseconds(400), "the next pass waits again")
    }

    @Test("a catalog change that makes the model usable ends the wait at once")
    func publicationEndsTheWait() async {
        let box = Box()
        let gate = ModelAvailabilityGate(isRefreshing: { true }, maxWait: 30)
        let start = ContinuousClock.now
        let waiting = Task { await gate.waitUntilUsable { box.usable } }
        await awaitRegistration(gate)
        NotificationCenter.default.post(name: .modelCatalogChanged, object: nil)
        #expect(gate.waitingCalls == 1, "a change that does not help keeps waiting")
        box.usable = true
        NotificationCenter.default.post(name: .modelCatalogChanged, object: nil)
        #expect(await waiting.value == .usable)
        #expect(start.duration(to: .now) < .seconds(5))
    }

    @Test("the end of the pass releases a waiting call with the catalog as it is")
    func passEndSettlesTheWait() async {
        let gate = ModelAvailabilityGate(isRefreshing: { true }, maxWait: 30)
        let waiting = Task { await gate.waitUntilUsable { false } }
        await awaitRegistration(gate)
        gate.passEnded()
        #expect(await waiting.value == .settled)
        #expect(await ModelAvailabilityGate().waitUntilUsable { false } == .settled,
            "without discovery behind the gate nothing waits")
    }

    @Test("the wait for the model index ends at the limit and on cancellation, not with a discovery pass", .timeLimit(.minutes(1)))
    func indexWaitIsBounded() async {
        await ModelAvailabilityGate(maxWait: 0.1).waitForIndex { false }

        let gate = ModelAvailabilityGate(maxWait: 3_600)
        let waiting = Task { await gate.waitForIndex { false } }
        await awaitRegistration(gate)
        gate.passEnded()
        #expect(gate.waitingCalls == 1)
        waiting.cancel()
        await waiting.value
        #expect(gate.waitingCalls == 0)
    }

    @Test("three generation calls start at once with a persisted fal catalog and wait only once without one")
    func generationCallsDuringALongPass() async throws {
        let entry = try #require(FalModelRegistry.model(for: "fal-ai/qwen-image")?.entry)
        let persisted = ModelCatalog()
        persisted.load(entries: [entry])
        persisted.applyDiscovered([entry], for: .fal)
        let immediate = await generateImageThreeTimes(persisted, entryID: entry.id, maxWait: 30)
        for (result, elapsed) in immediate {
            #expect(elapsed < .seconds(5))
            #expect(!ToolHarness.textOf(result).contains(ToolExecutor.catalogStillLoading))
        }

        let empty = ModelCatalog()
        empty.load(entries: [entry])
        let calls = await generateImageThreeTimes(empty, entryID: entry.id, maxWait: 2)
        for (result, _) in calls {
            #expect(result.isError)
            #expect(ToolHarness.textOf(result) == ToolExecutor.catalogStillLoading)
        }
        #expect(calls[0].1 >= .milliseconds(1_800))
        #expect(calls[1].1 < .seconds(1), "the pass's wait is already spent")
        #expect(calls[2].1 < .seconds(1))
    }

    /// Each call fails right after the gate on its empty prompt, so nothing reaches a provider.
    private func generateImageThreeTimes(
        _ catalog: ModelCatalog,
        entryID: String,
        maxWait: TimeInterval
    ) async -> [(ToolResult, Duration)] {
        let harness = ToolHarness(
            providerActivation: { ProviderActivation(active: [.init(provider: .fal, transport: .api)]) },
            modelCatalog: catalog,
            catalogReadiness: {
                Issue.record("A generation call waited for a completed discovery pass.")
                return true
            },
            modelAvailability: ModelAvailabilityGate(isRefreshing: { true }, maxWait: maxWait)
        )
        var calls: [(ToolResult, Duration)] = []
        for _ in 0..<3 {
            let start = ContinuousClock.now
            let result = await harness.runRaw("generate_image", args: ["prompt": "", "shotId": "none", "model": entryID])
            calls.append((result, start.duration(to: .now)))
        }
        return calls
    }
}
