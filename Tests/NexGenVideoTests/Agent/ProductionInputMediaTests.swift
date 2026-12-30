import Foundation
import Testing
import NexGenEngine
@testable import NexGenVideo

@Suite("Production input media bindings")
struct ProductionInputMediaTests {
    @Test("selected range and exact source bytes cannot change under a preparation receipt")
    func rejectsChangedRangeAndSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceBytes = Data("original source bytes".utf8)
        let outputBytes = Data("encoded selected range bytes".utf8)
        try sourceBytes.write(to: root.appendingPathComponent("source.mov"))
        try outputBytes.write(to: root.appendingPathComponent("selected.mov"))
        let timebase = RationalTimebaseV1(ticksPerSecond: 600, fpsNumerator: 30)
        let source = CanonicalArtifactReferenceV1(id: "original", role: "source", path: "source.mov", sha256: FileDigest.sha256(of: sourceBytes))
        let selection = PipelineProductionInputMedia.Selection(source: source, timebase: timebase, startTicks: 600, durationTicks: 1200, modality: .video)
        let receipt = PipelineProductionInputMedia.Receipt(schema: "production-input-media/v1", selection: selection,
            output: .init(id: "selected", role: "core.source-video", path: "selected.mov", sha256: FileDigest.sha256(of: outputBytes)),
            durationValue: 1200, durationTimescale: 600, encoder: "avfoundation-highest-quality-mov/v1", recordedAt: "2026-10-18T12:00:00Z")
        try PipelineProductionInputMedia.require(receipt, selection: selection, dataRoot: root)
        let changedRange = PipelineProductionInputMedia.Selection(source: source, timebase: timebase, startTicks: 0, durationTicks: 1200, modality: .video)
        #expect(throws: (any Error).self) { try PipelineProductionInputMedia.require(receipt, selection: changedRange, dataRoot: root) }
        try Data("substituted selected bytes".utf8).write(to: root.appendingPathComponent("selected.mov"))
        #expect(throws: (any Error).self) { try PipelineProductionInputMedia.require(receipt, selection: selection, dataRoot: root) }
        try outputBytes.write(to: root.appendingPathComponent("selected.mov"))
        try PipelineProductionInputMedia.require(receipt, selection: selection, dataRoot: root)
        try Data("substituted original bytes".utf8).write(to: root.appendingPathComponent("source.mov"))
        #expect(throws: (any Error).self) { try PipelineProductionInputMedia.require(receipt, selection: selection, dataRoot: root) }
    }

    @Test("receipt duration must match the selected range")
    func rejectsDifferentOutputDuration() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("source".utf8)
        try bytes.write(to: root.appendingPathComponent("source.mov"))
        let source = CanonicalArtifactReferenceV1(id: "source", role: "source", path: "source.mov", sha256: FileDigest.sha256(of: bytes))
        let selection = PipelineProductionInputMedia.Selection(source: source, timebase: .init(ticksPerSecond: 600, fpsNumerator: 30),
            startTicks: 600, durationTicks: 600, modality: .video)
        let selected = Data("selected output bytes".utf8)
        try selected.write(to: root.appendingPathComponent("selected.mov"))
        func receipt(duration: Int64) -> PipelineProductionInputMedia.Receipt {
            .init(schema: "production-input-media/v1", selection: selection,
                output: .init(id: "selected", role: "core.source-video", path: "selected.mov", sha256: FileDigest.sha256(of: selected)),
                durationValue: duration, durationTimescale: 600,
                encoder: "avfoundation-highest-quality-mov/v1", recordedAt: "2026-10-18T12:00:00Z")
        }
        try PipelineProductionInputMedia.require(receipt(duration: 600), selection: selection, dataRoot: root)
        #expect(throws: (any Error).self) { try PipelineProductionInputMedia.require(receipt(duration: 1200), selection: selection, dataRoot: root) }
    }

    @Test("a sound may miss the range by one sample of the rate it was written at, not of the clock it names")
    func soundToleranceFollowsTheWrittenRate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("song".utf8)
        for name in ["song.wav", "range.m4a"] { try bytes.write(to: root.appendingPathComponent(name)) }
        let hash = FileDigest.sha256(of: bytes)
        let selection = PipelineProductionInputMedia.Selection(source: .init(id: "song", role: "source", path: "song.wav", sha256: hash),
            timebase: .init(ticksPerSecond: 96_000, fpsNumerator: 30), startTicks: 0, durationTicks: 96_000, modality: .audio)
        func accepts(_ value: Int64, _ clock: Int32, rate: Int?) -> Bool {
            let receipt = PipelineProductionInputMedia.Receipt(schema: "production-input-media/v1", selection: selection,
                output: .init(id: "range", role: "core.audio-timing", path: "range.m4a", sha256: hash), durationValue: value, durationTimescale: clock,
                encoder: "avfoundation-apple-m4a/v1", recordedAt: "2026-10-18T12:00:00Z", sampleRate: rate)
            return (try? PipelineProductionInputMedia.require(receipt, selection: selection, dataRoot: root)) != nil
        }
        #expect(accepts(47_999, 48_000, rate: 48_000))
        #expect(!accepts(7_999, 8_000, rate: 48_000))
        #expect(!accepts(48_000, 48_000, rate: 7_000))
        // Receipts from before the rate was recorded.
        #expect(accepts(44_099, 44_100, rate: nil))
        #expect(!accepts(8_999, 9_000, rate: nil))
    }
}
