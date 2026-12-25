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
}
