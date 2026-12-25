import Foundation
import Testing
@testable import MusicvideoPlugin
@testable import NexGenEngine

/// #166 — the scene-geometry half that isn't pixels: the typed 3D reference and the camera derivation
/// that makes a reverse shot land on real geometry instead of an invented wall.
@Suite("scene3d reference (#166)")
struct Scene3DTests {

    // MARK: - Reverse derivation

    @Test("the four cardinal walls all have an opposite")
    func cardinalWallsAllReverse() {
        #expect(Scene3DCamera.viewsWithoutReverse(in: defaultFourWallPovs).isEmpty)
        #expect(Scene3DCamera.reverse(of: "wide_front", in: defaultFourWallPovs)?.name == "wide_back")
        #expect(Scene3DCamera.reverse(of: "wide_back", in: defaultFourWallPovs)?.name == "wide_front")
        #expect(Scene3DCamera.reverse(of: "wide_left", in: defaultFourWallPovs)?.name == "wide_right")
        #expect(Scene3DCamera.reverse(of: "wide_right", in: defaultFourWallPovs)?.name == "wide_left")
    }

    /// The relationship that the original port got wrong: it asserted `back == −front` as VECTORS,
    /// which only holds for a level camera. The real POVs are tilted 5° down, and a camera turned
    /// around is still tilted 5° DOWN — so the vector identity fails while the views are still
    /// genuinely opposite. Reverses are a HEADING relation.
    @Test("reverses hold at a tilt, where the old vector identity does not")
    func reversesHoldAtTilt() {
        let front = PovSpec(name: "f", yawDegrees: 0)     // pitch −5 by default
        let back = PovSpec(name: "b", yawDegrees: 180)
        #expect(front.pitchDegrees == -5 && back.pitchDegrees == -5)
        // The vector identity the old test asserted is FALSE here — the tilt doesn't flip.
        #expect(EquirectProjector.basis(back).forward != -EquirectProjector.basis(front).forward)
        // The heading relation is what actually holds, and it's what we derive on.
        #expect(Scene3DCamera.areReverses(front, back))
    }

    @Test("yawDelta takes the short way around the wrap")
    func yawDeltaWraps() {
        #expect(Scene3DCamera.yawDelta(from: 170, to: -170) == 20)
        #expect(Scene3DCamera.yawDelta(from: -170, to: 170) == -20)
        #expect(Scene3DCamera.yawDelta(from: 0, to: 180) == 180)
        #expect(Scene3DCamera.yawDelta(from: 0, to: 0) == 0)
    }

    @Test("a POV set with no opposing view reports its orphans rather than inventing one")
    func orphanViewsReported() {
        let half = [PovSpec(name: "front", yawDegrees: 0), PovSpec(name: "right", yawDegrees: 90)]
        #expect(Scene3DCamera.reverse(of: "front", in: half) == nil)
        #expect(Set(Scene3DCamera.viewsWithoutReverse(in: half)) == Set(["front", "right"]))
    }

    @Test("nearest view resolves a heading across the wrap")
    func nearestAcrossWrap() {
        #expect(Scene3DCamera.nearest(toYaw: 170, in: defaultFourWallPovs)?.name == "wide_back")
        #expect(Scene3DCamera.nearest(toYaw: -175, in: defaultFourWallPovs)?.name == "wide_back")
        #expect(Scene3DCamera.nearest(toYaw: 10, in: defaultFourWallPovs)?.name == "wide_front")
        #expect(Scene3DCamera.nearest(toYaw: 0, in: []) == nil)
    }

    // MARK: - Typed schema

    @Test("a bible written before the POV set existed still decodes — no migration needed")
    func decodesLegacyFreeFormShape() throws {
        // The old shape was a free-form string map of which only `panorama` was ever read.
        let json = Data(#"{"panorama":"bible/room/pano.png"}"#.utf8)
        let scene3d = try JSONDecoder().decode(Scene3D.self, from: json)
        #expect(scene3d.panorama == "bible/room/pano.png")
        #expect(scene3d.povs.isEmpty)
        #expect(scene3d.provider.isEmpty)
    }

    @Test("an absent scene3d is an empty reference, not an error")
    func decodesEmpty() throws {
        let scene3d = try JSONDecoder().decode(Scene3D.self, from: Data("{}".utf8))
        #expect(scene3d.isEmpty)
    }

    @Test("the POV set round-trips as geometry, and its names are the sheet keys")
    func roundTripsGeometry() throws {
        let scene3d = Scene3D(
            panorama: "bible/room/pano.png",
            povs: defaultFourWallPovs.map(Scene3D.PovRecord.init),
            provider: "marble")
        let decoded = try JSONDecoder().decode(Scene3D.self, from: try JSONEncoder().encode(scene3d))
        #expect(decoded == scene3d)
        // The recorded geometry reconstructs the same specs the extractor cut with.
        #expect(decoded.specs.map(\.name) == defaultFourWallPovs.map(\.name))
        #expect(Scene3DCamera.reverse(of: "wide_front", in: decoded.specs)?.name == "wide_back")
    }
}
