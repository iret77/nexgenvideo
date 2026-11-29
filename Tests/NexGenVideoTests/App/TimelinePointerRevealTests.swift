import AppKit
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Timeline pointer targets are revealed the way a user would")
struct TimelinePointerRevealTests {
    // Build 161 at 960x640: an 842 x 137 pt lane clip view; a 3:19 song fits it at about 0.047 pt per frame.
    private let start = NSRect(x: 0, y: 0, width: 842, height: 137)
    private let ruler = AppTheme.Layout.rulerHeight

    private func reveal(_ target: NSRect, scrolled: NSRect, document: NSRect, lane: Bool = true) -> GenericNLEAcceptance.PointerReveal {
        let viewport = GenericNLEAcceptance.pointerViewport(visible: scrolled, rulerHeight: ruler, belowRuler: lane)
        return GenericNLEAcceptance.pointerReveal(target: target, viewport: viewport, scrolled: scrolled, document: document, lane: lane)
    }

    @Test func lanesExcludeTheStickyRuler() {
        let scrolled = NSRect(x: 0, y: 107, width: 842, height: 137)
        #expect(GenericNLEAcceptance.pointerViewport(visible: scrolled, rulerHeight: ruler, belowRuler: true)
            == NSRect(x: 1, y: 108 + ruler, width: 840, height: 135 - ruler))
        #expect(GenericNLEAcceptance.pointerViewport(visible: scrolled, rulerHeight: ruler, belowRuler: false)
            == NSRect(x: 1, y: 108, width: 840, height: 135))
    }

    @Test func visibleTargetKeepsItsCenter() {
        let clip = NSRect(x: 100, y: 86, width: 300, height: 46)
        #expect(reveal(clip, scrolled: start, document: NSRect(x: 0, y: 0, width: 842, height: 194)) == .point(NSPoint(x: 250, y: 109)))
    }

    @Test func subPointFrameAtTheTimelineStartZoomsAtTheNearestVisiblePoint() {
        let frameZero = NSRect(x: 0, y: 0, width: 0.047, height: ruler)
        #expect(reveal(frameZero, scrolled: start, document: NSRect(x: 0, y: 0, width: 842, height: 194), lane: false)
            == .zoomIn(anchor: NSPoint(x: 1, y: frameZero.midY)))
    }

    @Test func visibleRulerFrameAtTheTimelineStartClicksWithoutZoom() {
        let frameZero = NSRect(x: 0, y: 0, width: 4, height: ruler)
        #expect(reveal(frameZero, scrolled: start, document: NSRect(x: 0, y: 0, width: 842, height: 194), lane: false)
            == .point(NSPoint(x: 2, y: frameZero.midY)))
    }

    @Test func visibleSubPointRulerFrameZoomsBeforeItIsClicked() {
        let frame = NSRect(x: 400, y: 0, width: 0.047, height: ruler)
        #expect(reveal(frame, scrolled: start, document: NSRect(x: 0, y: 0, width: 842, height: 194), lane: false)
            == .zoomIn(anchor: NSPoint(x: frame.midX, y: frame.midY)))
        let zoomed = NSRect(x: 400, y: 0, width: GenericNLEAcceptance.pointerSpan, height: ruler)
        #expect(reveal(zoomed, scrolled: start, document: NSRect(x: 0, y: 0, width: 842, height: 194), lane: false)
            == .point(NSPoint(x: zoomed.midX, y: zoomed.midY)))
    }

    @Test func clipOnANewLowerTrackScrollsDownThenZoomsThenClicksItsCenter() {
        let document = NSRect(x: 0, y: 0, width: 842, height: 244)
        let clip = NSRect(x: 0, y: 136, width: 1.41, height: 46)
        let lanes = GenericNLEAcceptance.pointerViewport(visible: start, rulerHeight: ruler, belowRuler: true)
        #expect(reveal(clip, scrolled: start, document: document) == .scrollVertically(distance: clip.midY - lanes.midY))
        let scrolled = NSRect(x: 0, y: 107, width: 842, height: 137)
        #expect(reveal(clip, scrolled: scrolled, document: document) == .zoomIn(anchor: NSPoint(x: 1, y: clip.midY)))
        let zoomed = NSRect(x: 0, y: 136, width: 15, height: 46)
        #expect(reveal(zoomed, scrolled: scrolled, document: document) == .point(NSPoint(x: zoomed.midX, y: zoomed.midY)))
    }

    @Test func narrowVisibleClipZoomsBeforeItsCenterIsClicked() {
        let clip = NSRect(x: 200, y: 86, width: 8, height: 46)
        #expect(reveal(clip, scrolled: start, document: NSRect(x: 0, y: 0, width: 842, height: 194))
            == .zoomIn(anchor: NSPoint(x: clip.midX, y: clip.midY)))
    }

    @Test func partlyScrolledClipIsClickedInsideItsVisibleBody() {
        let scrolled = NSRect(x: 100, y: 0, width: 842, height: 137)
        let clip = NSRect(x: 80, y: 86, width: 40, height: 46)
        #expect(reveal(clip, scrolled: scrolled, document: NSRect(x: 0, y: 0, width: 3000, height: 194))
            == .point(NSPoint(x: 110.5, y: clip.midY)))
    }

    // Build 163 private run: after the vertical step the fit-all lanes had only 0.5 pt of horizontal slack.
    @Test func clipLeftOfAFitAllViewportZoomsInsteadOfAnImpossiblePan() {
        let scrolled = NSRect(x: 0.5, y: 106.5, width: 842, height: 137)
        let clip = NSRect(x: 0.5, y: 190, width: 1.41, height: 46)
        #expect(reveal(clip, scrolled: scrolled, document: NSRect(x: 0, y: 0, width: 842, height: 244))
            == .zoomIn(anchor: NSPoint(x: 1.5, y: clip.midY)))
    }

    @Test func offscreenTimeIsPannedTowardTheTarget() {
        let clip = NSRect(x: 2000, y: 86, width: 30, height: 46)
        let lanes = GenericNLEAcceptance.pointerViewport(visible: start, rulerHeight: ruler, belowRuler: true)
        #expect(reveal(clip, scrolled: start, document: NSRect(x: 0, y: 0, width: 3000, height: 194))
            == .scrollHorizontally(distance: clip.midX - lanes.midX))
    }

    @Test func laneHiddenUnderTheStickyRulerScrollsUp() {
        let scrolled = NSRect(x: 0, y: 70, width: 842, height: 137)
        let clip = NSRect(x: 100, y: 50, width: 50, height: 46)
        let lanes = GenericNLEAcceptance.pointerViewport(visible: scrolled, rulerHeight: ruler, belowRuler: true)
        #expect(reveal(clip, scrolled: scrolled, document: NSRect(x: 0, y: 0, width: 842, height: 300))
            == .scrollVertically(distance: clip.midY - lanes.midY))
    }

    @Test func laneBelowTheDocumentEndIsUnreachable() {
        #expect(reveal(NSRect(x: 100, y: 136, width: 50, height: 46), scrolled: start, document: start) == .unreachable)
    }

    // 960x640 at 1.5x text: a 124 pt lane view over 194 pt, where one wheel unit moved 1.87 to 2.35 pt.
    @Test(arguments: [1.87, 2.0, 2.35])
    func verticalWheelLearnsItsTravelInsteadOfOscillating(systemGain: Double) {
        let document = NSRect(x: 0, y: 0, width: 1387.5, height: 194)
        let clip = NSRect(x: 0, y: 86, width: 960, height: 46)
        var scrolled = NSRect(x: 0, y: 0, width: 842, height: 124)
        var rate = 1.0
        for _ in 0..<3 {
            switch reveal(clip, scrolled: scrolled, document: document) {
            case .point(let point):
                #expect(point == NSPoint(x: clip.midX, y: clip.midY))
                return
            case .scrollVertically(let distance):
                let units = GenericNLEAcceptance.timelineWheelDelta(distance, unitsPerPoint: 1 / rate)
                let y = min(document.maxY - scrolled.height, max(document.minY, scrolled.minY - Double(units) * systemGain))
                let moved = y - scrolled.minY
                scrolled.origin.y = y
                rate = GenericNLEAcceptance.wheelPointsPerUnit(rate, units: units, moved: moved,
                    atEdge: scrolled.minY <= document.minY + 1 || scrolled.maxY >= document.maxY - 1)
            default:
                Issue.record("The lane clip needs only vertical scrolling.")
                return
            }
        }
        Issue.record("The lane clip was not revealed within three wheel steps.")
    }

    @Test func wheelTravelIsObservedAndAnEdgeStopOnlyBoundsItFromBelow() {
        #expect(GenericNLEAcceptance.wheelPointsPerUnit(1, units: -31, moved: 58, atEdge: false) == 58.0 / 31)
        #expect(GenericNLEAcceptance.wheelPointsPerUnit(3, units: 35, moved: -70, atEdge: false) == 2)
        #expect(GenericNLEAcceptance.wheelPointsPerUnit(1, units: -35, moved: 70, atEdge: true) == 2)
        #expect(GenericNLEAcceptance.wheelPointsPerUnit(3, units: -35, moved: 70, atEdge: true) == 3)
        #expect(GenericNLEAcceptance.wheelPointsPerUnit(2, units: 10, moved: 0, atEdge: true) == 2)
    }

    @Test func wheelDeltaMovesTowardTheTargetInBoundedSteps() {
        #expect(GenericNLEAcceptance.timelineWheelDelta(500, unitsPerPoint: 1) == -60)
        #expect(GenericNLEAcceptance.timelineWheelDelta(-30, unitsPerPoint: 1) == 30)
        #expect(GenericNLEAcceptance.timelineWheelDelta(100, unitsPerPoint: 1 / Zoom.panSpeed) == -20)
        #expect(GenericNLEAcceptance.timelineWheelDelta(-0.2, unitsPerPoint: 1) == 1)
    }
}
