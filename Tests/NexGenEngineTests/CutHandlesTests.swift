import Foundation
import Testing
@testable import MusicvideoPlugin
@testable import NexGenEngine

/// Cut handles as content (#213) — derivation from planned transitions + global override, gross
/// duration, the temporal-structure prompt, and backward-compatible decode.
@Suite("cut handles (#213)")
struct CutHandlesTests {
    static func shot(
        _ id: String, start: Double = 0, duration: Double = 4, tin: TransitionType = .hardCut,
        tout: TransitionType = .hardCut, motion: String? = nil, visual: String = "a figure walks"
    ) throws -> Shot {
        try Shot(id: id, section: "verse", timeStart: start, timeEnd: start + duration, durationS: duration,
                 type: .performance, description: "d", visualPrompt: visual, motion: motion, mood: "m",
                 transitionIn: tin, transitionOut: tout)
    }

    static func shotlist(_ shots: [Shot]) throws -> Shotlist {
        try Shotlist(schema_: shotlistSchemaVersion, mode: .beat, project: "p",
                     song: try Song(title: "t", audioPath: "audio/s.wav", analysisPath: "analysis/s.json",
                                    bpm: 120, tempoMultiplier: 1, durationS: 180),
                     generated: "t", generator: "g", shots: shots)
    }

    // MARK: - Derivation

    @Test("a hard-cut shot carries no handle: gross equals net")
    func hardCutNoHandle() throws {
        let s = try Self.shot("s001")
        let h = CutHandles.handles(for: s, forceAll: false)
        #expect(h.pre == 0 && h.post == 0)
        #expect(CutHandles.grossDuration(for: s, forceAll: false) == 4)
        #expect(CutHandles.temporalStructure(for: s, forceAll: false) == nil)
    }

    @Test("a fade side gets a handle on that side only")
    func fadeSideGetsHandle() throws {
        let s = try Self.shot("s001", tout: .fade)
        let h = CutHandles.handles(for: s, forceAll: false)
        #expect(h.pre == 0)
        #expect(h.post == CutHandles.handleSeconds)
        #expect(CutHandles.grossDuration(for: s, forceAll: false) == 4 + CutHandles.handleSeconds)
    }

    @Test("crossfade on both sides handles both")
    func crossfadeBothSides() throws {
        let s = try Self.shot("s001", tin: .crossfade, tout: .crossfade)
        let h = CutHandles.handles(for: s, forceAll: false)
        #expect(h.pre == CutHandles.handleSeconds && h.post == CutHandles.handleSeconds)
    }

    @Test("the global override forces handles on a hard-cut shot")
    func globalOverrideForcesHandles() throws {
        let s = try Self.shot("s001")  // hard cut both sides
        let h = CutHandles.handles(for: s, forceAll: true)
        #expect(h.pre == CutHandles.handleSeconds && h.post == CutHandles.handleSeconds)
        #expect(CutHandles.grossDuration(for: s, forceAll: true) == 4 + 2 * CutHandles.handleSeconds)
    }

    @Test("the orderable gross is a whole second, even for a fractional beat-derived net")
    func orderableGrossIsWholeSecond() throws {
        // A beat-derived net is routinely fractional; the ordered duration must still be orderable.
        let s = try Self.shot("s001", duration: 3.5, tout: .fade)
        #expect(CutHandles.grossDuration(for: s, forceAll: false) == 4.5)
        #expect(CutHandles.orderableGrossDuration(for: s, forceAll: false) == 5)  // ceil(4.5)
        // Already whole → unchanged, no gratuitous inflation.
        let whole = try Self.shot("s002", duration: 4, tout: .fade)
        #expect(CutHandles.orderableGrossDuration(for: whole, forceAll: false) == 5)
    }

    @Test("orderable gross never rounds below a renderable second")
    func orderableGrossFloor() throws {
        let tiny = try Self.shot("s001", duration: 0.4)
        #expect(CutHandles.orderableGrossDuration(for: tiny, forceAll: false) >= 1)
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
        let s = try Self.shot("s001", tin: .fade, tout: .fade)
        let text = try #require(CutHandles.temporalStructure(for: s, forceAll: false))
        #expect(text.lowercased().contains("micro-motion"))
        #expect(text.contains("action"))
        #expect(text.lowercased().contains("hold"))
    }

    // MARK: - Cost bills gross

    @Test("estimate feeds the gross duration into billing — handled bills at least as much as plain")
    func estimateBillsGross() throws {
        let plain = try Self.shotlist([try Self.shot("s001")])
        let handled = try Self.shotlist([try Self.shot("s001", tout: .fade)])
        let costs = CostsConfig.bundledDefault
        let ePlain = estimate(shotlist: plain, costs: costs, phase: .final)
        let eHandled = estimate(shotlist: handled, costs: costs, phase: .final)
        // The billed duration can be clamped to the model's min/max, so assert the relationship, not a
        // fixed number. The exact gross is pinned config-independently on CutHandles.grossDuration above.
        #expect(eHandled.shotEstimates[0].eur >= ePlain.shotEstimates[0].eur)
        #expect(eHandled.shotEstimates[0].durationS >= ePlain.shotEstimates[0].durationS)
    }

    @Test("a handled shot is priced at exactly the whole second the agent is told to order")
    func pricesTheOrderedDuration() throws {
        // Fractional net + a fade handle: ordered = ceil(3.5 + 1) = 5s. Pricing the raw 4.5 would
        // under-estimate, and the budget stop (#198) is pre-flight — an under-estimate lets spend
        // through that the user's limit should have blocked. Asserted on the pricing input directly, so
        // it holds regardless of the provider's own min/max clamp.
        let handled = try Self.shot("s001", duration: 3.5, tout: .fade)
        let priced = seedanceRenderDuration(
            handled, costs: CostsConfig.bundledDefault, mode: .beat, forceHandles: false)
        #expect(priced == 5)
        #expect(priced == Double(CutHandles.orderableGrossDuration(for: handled, forceAll: false)))
    }

    @Test("an unhandled shot's pricing is untouched by #213")
    func unhandledPricingUnchanged() throws {
        // No handle → the shot's own (possibly fractional) duration reaches pricing exactly as before.
        // What the agent rounds a bare fractional net to is a separate, pre-existing question.
        let plain = try Self.shot("s001", duration: 3.5)
        let priced = seedanceRenderDuration(
            plain, costs: CostsConfig.bundledDefault, mode: .beat, forceHandles: false)
        #expect(priced == 3.5)
    }

    @Test("forceHandles feeds a larger gross into billing than the un-forced pass")
    func estimateForceHandles() throws {
        let sl = try Self.shotlist([try Self.shot("s001")])
        let costs = CostsConfig.bundledDefault
        let plain = estimate(shotlist: sl, costs: costs, phase: .final, forceHandles: false)
        let forced = estimate(shotlist: sl, costs: costs, phase: .final, forceHandles: true)
        #expect(forced.shotEstimates[0].durationS >= plain.shotEstimates[0].durationS)
    }

    // MARK: - Backward compatibility

    @Test("a shotlist shot without transition fields decodes as hard cut")
    func decodeDefaultsHardCut() throws {
        let json = """
        {"id":"s001","time_start":0,"time_end":4,"duration_s":4,"type":"performance",
         "description":"d","visual_prompt":"p","mood":"m"}
        """
        let shot = try JSONDecoder().decode(Shot.self, from: Data(json.utf8))
        #expect(shot.transitionIn == .hardCut)
        #expect(shot.transitionOut == .hardCut)
        #expect(CutHandles.grossDuration(for: shot, forceAll: false) == 4)
    }
}
