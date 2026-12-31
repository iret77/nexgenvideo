import Foundation
import Testing
@testable import NexGenEngine

/// Freeform parse (incl. pixel→ratio GCD reduction) and brief resolution.
@Suite("Aspect")
struct AspectTests {
    // MARK: - freeform parse

    @Test("freeform parse reduces pixel pairs to their semantic ratio")
    func freeformPixelReduction() {
        #expect(Aspect.parseFreeform("3:4 (960x1280)") == "3:4")
        #expect(Aspect.parseFreeform("960x1280") == "3:4")
        #expect(Aspect.parseFreeform("16:9") == "16:9")
        #expect(Aspect.parseFreeform("cinema, 2.39:1") == "239:100")
        #expect(Aspect.parseFreeform("2,39:1") == "239:100")
        #expect(Aspect.parseFreeform("no numbers here") == nil)
        #expect(Aspect.parseFreeform("0:5") == nil)
    }

    // MARK: - brief resolution

    @Test("resolve_brief_aspect returns enum value directly and parses OTHER")
    func resolveBriefAspect() throws {
        #expect(try Aspect.resolveBriefAspect(aspectRatio: "16:9", aspectRatioOther: nil) == "16:9")
        #expect(try Aspect.resolveBriefAspect(aspectRatio: "other", aspectRatioOther: "3:4 (960x1280)") == "3:4")
    }

    @Test("resolve_brief_aspect throws when OTHER has no parseable freeform")
    func resolveBriefAspectThrows() {
        #expect(throws: Aspect.Unresolvable.self) {
            try Aspect.resolveBriefAspect(aspectRatio: "other", aspectRatioOther: "")
        }
        #expect(throws: Aspect.Unresolvable.self) {
            try Aspect.resolveBriefAspect(aspectRatio: nil, aspectRatioOther: nil)
        }
    }

    @Test("A shot orders the Brief's format in the model's spelling and no other")
    func orderFollowsTheBrief() {
        #expect(Aspect.order(nil, brief: "9:16", offered: ["auto", "16:9", "9:16"]) == .ratio("9:16"))
        #expect(Aspect.order("16:9", brief: "16:9", offered: ["720:1280", "1280:720"]) == .ratio("1280:720"))
        #expect(Aspect.order("1:1", brief: "16:9", offered: ["1:1", "16:9"])
            == .refused("The shot orders 1:1; the Brief asks for 16:9."))
        #expect(Aspect.order(nil, brief: "4:5", offered: ["auto", "16:9", "1:1"])
            == .refused("The Brief asks for 4:5; the chosen model makes 16:9, 1:1."))
        #expect(Aspect.order(nil, brief: "16:9", offered: []) == .ratio(nil))
        #expect(Aspect.order("1:1", brief: "16:9", offered: []) == .refused("The shot orders 1:1; the Brief asks for 16:9."))
    }

    @Test("A pixel size typed in the Brief may be rounded, a typed ratio may not")
    func roundedBriefSize() {
        func order(_ typed: String, requested: String? = nil, offered: [String] = ["16:9", "4:3", "3:4"]) -> Aspect.Order {
            Aspect.order(requested, brief: Aspect.parseFreeform(typed) ?? "", typed: typed, offered: offered)
        }
        #expect(order("1104x832") == .ratio("4:3"))
        #expect(order("1104x832", requested: "4:3") == .ratio("4:3"))
        #expect(order("1104x832", offered: ["1.31:1", "4:3"]) == .ratio("4:3"))
        #expect(order("69:52") == .refused("The Brief asks for 69:52; the chosen model makes 16:9, 4:3, 3:4."))
        #expect(order("1000x800") == .refused("The Brief asks for 5:4; the chosen model makes 16:9, 4:3, 3:4."))
    }

    @Test("Ratios agree exactly, only a pixel size may be rounded")
    func ratiosAgreeExactly() {
        #expect(Aspect.order(nil, brief: "3:5", offered: ["16:9", "9:16"])
            == .refused("The Brief asks for 3:5; the chosen model makes 16:9, 9:16."))
        #expect(Aspect.order("9:16", brief: "3:5", offered: []) == .refused("The shot orders 9:16; the Brief asks for 3:5."))
        #expect(Aspect.order(nil, brief: "239:100", offered: ["2.35:1", "2.39:1"]) == .ratio("2.39:1"))
        #expect(Aspect.order(nil, brief: "239:100", offered: ["2.35:1"])
            == .refused("The Brief asks for 239:100; the chosen model makes 2.35:1."))
        #expect(Aspect.order(nil, brief: "16:9", offered: ["1344:768"]) == .ratio("1344:768"))
        #expect(Aspect.order(nil, brief: "3:4", offered: ["864:1184"])
            == .refused("The Brief asks for 3:4; the chosen model makes 864:1184."))
    }
}
