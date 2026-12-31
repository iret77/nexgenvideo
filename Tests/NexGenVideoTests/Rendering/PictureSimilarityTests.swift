import Testing
@testable import NexGenVideo

/// Expected values come from an independent port of ffmpeg's vf_ssim.c, not from this implementation.
@Suite("Structural similarity of picture planes")
struct PictureSimilarityTests {
    private static let ramp = plane { x, y in (x * 3 + y * 2) % 256 }

    private static func plane(width: Int = 64, height: Int = 48, _ level: (Int, Int) -> Int) -> PicturePlane {
        PicturePlane(width: width, height: height,
            samples: (0..<height).flatMap { y in (0..<width).map { x in UInt8(level(x, y)) } })
    }

    @Test func matchesTheFilterOnKnownPlanes() throws {
        #expect(PictureSimilarity.structural(Self.ramp, Self.ramp) == 1)
        let brighter = Self.plane { x, y in min(255, (x * 3 + y * 2) % 256 + 4) }
        let texture = Self.plane { x, y in (x * 37 + y * 91 + (x * y) % 17 * 5) % 256 }
        for (other, expected) in [(brighter, 0.9990181153164985), (texture, 0.00972686387492563)] {
            let value = try #require(PictureSimilarity.structural(Self.ramp, other))
            #expect(abs(value - expected) < 1e-9)
        }
        let flat = try #require(PictureSimilarity.structural(Self.plane { _, _ in 100 }, Self.plane { _, _ in 140 }))
        #expect(abs(flat - 0.9459461314137169) < 1e-9)
    }

    @Test func refusesPlanesItCannotCompare() {
        #expect(PictureSimilarity.structural(Self.ramp, Self.plane(width: 60, height: 48) { _, _ in 0 }) == nil)
        #expect(PictureSimilarity.structural(Self.plane(width: 4, height: 4) { _, _ in 0 }, Self.plane(width: 4, height: 4) { _, _ in 0 }) == nil)
    }
}
