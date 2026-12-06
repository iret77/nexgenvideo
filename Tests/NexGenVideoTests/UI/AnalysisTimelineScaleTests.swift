import CoreGraphics
import Foundation
import Testing
@testable import NexGenVideo

@Suite("Analysis lane time scale")
struct AnalysisTimelineScaleTests {
    private func near(_ value: Double?, _ expected: Double) -> Bool {
        guard let value else { return false }
        return abs(value - expected) < 1e-9
    }

    @Test(arguments: [1, 2, 4, 8])
    func aClickAtOneFortyLandsAtOneFortyAtEveryZoom(_ zoom: Int) {
        let scale = AnalysisTimelineScale(duration: 199, viewportWidth: 640, zoom: zoom)
        #expect(scale.contentWidth == 640 * CGFloat(zoom))
        let x = scale.contentX(atTime: 100)
        #expect(abs(Double(x) - 100 / 199 * 640 * Double(zoom)) < 1e-9)
        #expect(near(scale.time(atContentX: x), 100))
    }

    @Test func zoomedContentMapsPointsBeyondTheFirstViewport() {
        let scale = AnalysisTimelineScale(duration: 200, viewportWidth: 500, zoom: 4)
        #expect(scale.contentWidth == 2000)
        #expect(scale.time(atContentX: 1000) == 100)
        #expect(scale.time(atContentX: 1750) == 175)
        #expect(scale.contentX(atTime: 100) == 1000)
        let fitted = AnalysisTimelineScale(duration: 200, viewportWidth: 500, zoom: 1)
        #expect(fitted.time(atContentX: 250) == 100)
        #expect(fitted.time(atContentX: 1000) == 200)
    }

    @Test func positionsOutsideTheSongClampToItsEnds() {
        let scale = AnalysisTimelineScale(duration: 120, viewportWidth: 400, zoom: 2)
        #expect(scale.time(atContentX: -30) == 0)
        #expect(scale.time(atContentX: 900) == 120)
        #expect(scale.contentX(atTime: -5) == 0)
        #expect(scale.contentX(atTime: 500) == 800)
    }

    @Test func invalidGeometryHasNoTime() {
        #expect(AnalysisTimelineScale(duration: 0, viewportWidth: 400, zoom: 1).time(atContentX: 10) == nil)
        #expect(AnalysisTimelineScale(duration: .nan, viewportWidth: 400, zoom: 1).time(atContentX: 10) == nil)
        #expect(AnalysisTimelineScale(duration: 120, viewportWidth: 0, zoom: 1).time(atContentX: 0) == nil)
        #expect(AnalysisTimelineScale(duration: 120, viewportWidth: 400, zoom: 1).time(atContentX: .nan) == nil)
        #expect(AnalysisTimelineScale(duration: 120, viewportWidth: .infinity, zoom: 1).contentWidth == 0)
        #expect(AnalysisTimelineScale(duration: 120, viewportWidth: 400, zoom: 0).contentWidth == 400)
    }

    @Test func rulerLabelsStayReadableAndDensifyWithZoom() {
        let minimum = AppTheme.Timeline.rulerMajorTickTargetPixels
        let fitted = AnalysisTimelineScale(duration: 199, viewportWidth: 640, zoom: 1)
        #expect(fitted.majorTickInterval(minimumSpacing: minimum) == 30)
        #expect(fitted.majorTicks(minimumSpacing: minimum) == [0, 30, 60, 90, 120, 150, 180])
        #expect(AnalysisTimelineScale(duration: 199, viewportWidth: 640, zoom: 4)
            .majorTickInterval(minimumSpacing: minimum) == 10)
        #expect(AnalysisTimelineScale(duration: 199, viewportWidth: 640, zoom: 8)
            .majorTickInterval(minimumSpacing: minimum) == 5)
        #expect(AnalysisTimelineScale(duration: 0, viewportWidth: 640, zoom: 1).majorTicks(minimumSpacing: minimum).isEmpty)
    }
}

@MainActor
@Suite("Analysis listening transport")
struct AnalysisListeningTransportTests {
    private func analysis(duration: Double = 120, sha: String = "track-a") throws -> AnalysisSurfaceData {
        let json = "{\"duration_s\":\(duration),\"song_path\":\"audio/Song.wav\",\"song_sha256\":\"\(sha)\"}"
        return try JSONDecoder().decode(AnalysisSurfaceData.self, from: Data(json.utf8))
    }

    private let source = URL(fileURLWithPath: "/analysis-fixture/audio/Song.wav")

    @Test func seekingMovesThePlayheadWithinTheSong() throws {
        let transport = AnalysisListeningTransport()
        transport.configure(analysis: try analysis(), sourceURL: source)
        transport.seek(to: 100)
        #expect(transport.position == 100)
        transport.seek(to: 500)
        #expect(transport.position == 120)
        transport.seek(to: -3)
        #expect(transport.position == 0)
        transport.seek(to: 42)
        transport.seek(to: .nan)
        #expect(transport.position == 42)
    }

    @Test func anotherTrackRewindsButTheSameTrackKeepsThePlayhead() throws {
        let transport = AnalysisListeningTransport()
        transport.configure(analysis: try analysis(), sourceURL: source)
        transport.seek(to: 30)
        transport.configure(analysis: try analysis(), sourceURL: source)
        #expect(transport.position == 30)
        transport.configure(analysis: try analysis(sha: "track-b"), sourceURL: source)
        #expect(transport.position == 0)
        transport.seek(to: 30)
        transport.configure(analysis: try analysis(sha: "track-b"), sourceURL: nil)
        #expect(transport.position == 0)
        #expect(!transport.canPlay)
    }

    @Test func spaceInTheProductionCenterBelongsToTheShownAnalysis() throws {
        let editor = EditorViewModel()
        #expect(editor.workspaceFocus == .production)
        editor.focusedPanel = .project
        #expect(!editor.toggleProductionArtifactPlayback())

        let transport = AnalysisListeningTransport()
        transport.configure(analysis: try analysis(), sourceURL: source)
        editor.analysisListening = transport
        #expect(editor.toggleProductionArtifactPlayback())
        #expect(!editor.isPlaying)

        editor.focusedPanel = .timeline
        #expect(!editor.toggleProductionArtifactPlayback())

        editor.focusedPanel = .project
        transport.configure(analysis: try analysis(), sourceURL: nil)
        #expect(editor.toggleProductionArtifactPlayback())
        #expect(!transport.isPreparing && !transport.isPlaying)
    }
}
