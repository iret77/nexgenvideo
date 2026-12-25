import Foundation
import Testing
@testable import NexGenEngine

/// Cut handles as content (#213) — the ordered length and the temporal-structure prompt.
@Suite("cut handles (#213)")
struct CutHandlesTests {
    @Test("the orderable gross is a whole second, even for a fractional beat-derived net", arguments: [
        (3.5, 5), (4.0, 5), (0.4, 2),
    ] as [(Double, Int)])
    func orderableGrossIsWholeSecond(net: Double, seconds: Int) {
        #expect(CutHandles.orderableGrossDuration(net: net, pre: 0, post: CutHandles.handleSeconds) == seconds)
    }

    // MARK: - Order on a route's offered lengths

    @Test("the full extra footage is ordered where the route allows it; the part after the shot is dropped first", arguments: [
        (4.0, Array(4...15), 6, 1.0, 1.0),
        (3.5, Array(4...15), 6, 1.0, 1.5),
        (3.0, [4, 6, 8], 6, 1.0, 2.0),
        (4.0, Array(2...5), 5, 1.0, 0.0),
        (4.5, [5, 10], 10, 1.0, 4.5),
        (4.5, [5], 5, 0.0, 0.5),
    ] as [(Double, [Int], Int, Double, Double)])
    func ordersWhatTheRouteOffers(net: Double, lengths: [Int], seconds: Int, pre: Double, post: Double) throws {
        let order = try #require(CutHandles.order(net: net, lengths: lengths))
        #expect(order.seconds == seconds)
        #expect(order.pre == pre)
        #expect(order.post == post)
    }

    @Test("a shot longer than every offered length has no order")
    func noOrderBeyondTheRoute() {
        #expect(CutHandles.order(net: 6, lengths: [4, 5]) == nil)
    }

    // MARK: - Temporal structure prompt

    @Test("temporal structure describes a held pre-beat and post-hold for a handled shot")
    func temporalStructureContent() throws {
        let text = try #require(CutHandles.temporalStructure(pre: 1, post: 1))
        #expect(text.lowercased().contains("micro-motion"))
        #expect(text.contains("action"))
        #expect(text.lowercased().contains("hold"))
        #expect(CutHandles.temporalStructure(pre: 0, post: 0) == nil)
        #expect(CutHandles.temporalStructure(pre: 0, post: 1)?.contains("Open with") == false)
    }
}
