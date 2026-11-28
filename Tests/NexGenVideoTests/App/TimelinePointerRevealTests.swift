import AppKit
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Timeline pointer targets are revealed the way a user would")
struct TimelinePointerRevealTests {
    // Build 161 at 960x640: a 3:19 song fits the lanes at about 0.047 points per frame.
    private let lanes = NSRect(x: 1.5, y: 24.5, width: 852.5, height: 111)
    private let ruler = NSRect(x: 1.5, y: 0.5, width: 852.5, height: 135)
    private let start = NSRect(x: 0, y: 0, width: 842, height: 137)

    @Test func visibleTargetKeepsItsCenter() {
        let rect = NSRect(x: 100, y: 86, width: 300, height: 46)
        #expect(GenericNLEAcceptance.pointerReveal(target: rect, viewport: lanes, scrolled: start,
            document: NSRect(x: 0, y: 0, width: 842, height: 194), minimumWidth: 12, wholeHeight: true) == .point(NSPoint(x: 250, y: 109)))
    }

    @Test func subPointFrameAtTheTimelineStartZoomsIn() {
        let frameZero = NSRect(x: 0, y: -0.5, width: 0.047, height: 24)
        #expect(GenericNLEAcceptance.pointerReveal(target: frameZero, viewport: ruler, scrolled: start,
            document: NSRect(x: 0, y: 0, width: 842, height: 194), minimumWidth: 4, wholeHeight: false) == .zoomIn)
    }

    @Test func clipOnANewLowerTrackScrollsDownBeforeZooming() {
        let clip = NSRect(x: 0, y: 136, width: 1.41, height: 46)
        let document = NSRect(x: 0, y: 0, width: 842, height: 244)
        #expect(GenericNLEAcceptance.pointerReveal(target: clip, viewport: lanes, scrolled: start, document: document,
            minimumWidth: 12, wholeHeight: true) == .scrollVertically(distance: clip.midY - lanes.midY))
        let scrolled = NSRect(x: 0, y: 107, width: 842, height: 137)
        let lowered = lanes.offsetBy(dx: 0, dy: 107)
        #expect(GenericNLEAcceptance.pointerReveal(target: clip, viewport: lowered, scrolled: scrolled, document: document,
            minimumWidth: 12, wholeHeight: true) == .zoomIn)
        let zoomed = NSRect(x: 0, y: 136, width: 15, height: 46)
        #expect(GenericNLEAcceptance.pointerReveal(target: zoomed, viewport: lowered, scrolled: scrolled, document: document,
            minimumWidth: 12, wholeHeight: true) == .point(NSPoint(x: zoomed.midX, y: zoomed.midY)))
    }

    @Test func clipAtTheEdgeNeedsRoomForItsBody() {
        let clip = NSRect(x: 0, y: 86, width: 20, height: 46)
        let edge = NSRect(x: 12, y: 24.5, width: 852.5, height: 111)
        #expect(GenericNLEAcceptance.pointerReveal(target: clip, viewport: edge, scrolled: start,
            document: NSRect(x: 0, y: 0, width: 842, height: 194), minimumWidth: 12, wholeHeight: true) == .zoomIn)
        let partly = NSRect(x: -10, y: 86, width: 40, height: 46)
        let reveal = GenericNLEAcceptance.pointerReveal(target: partly, viewport: edge, scrolled: start,
            document: NSRect(x: 0, y: 0, width: 842, height: 194), minimumWidth: 12, wholeHeight: true)
        #expect(reveal == .point(NSPoint(x: 21, y: partly.midY)))
    }

    @Test func offscreenTimeIsPannedTowardTheTarget() {
        let clip = NSRect(x: 2000, y: 86, width: 30, height: 46)
        #expect(GenericNLEAcceptance.pointerReveal(target: clip, viewport: lanes, scrolled: start,
            document: NSRect(x: 0, y: 0, width: 3000, height: 194), minimumWidth: 12, wholeHeight: true)
            == .scrollHorizontally(distance: clip.midX - lanes.midX))
    }

    @Test func laneHiddenUnderTheStickyRulerScrollsUp() {
        let scrolled = NSRect(x: 0, y: 70, width: 842, height: 137)
        let viewport = NSRect(x: 1, y: 95, width: 840, height: 111)
        let clip = NSRect(x: 100, y: 50, width: 50, height: 46)
        #expect(GenericNLEAcceptance.pointerReveal(target: clip, viewport: viewport, scrolled: scrolled,
            document: NSRect(x: 0, y: 0, width: 842, height: 300), minimumWidth: 12, wholeHeight: true)
            == .scrollVertically(distance: clip.midY - viewport.midY))
    }

    @Test func laneBelowTheDocumentEndIsUnreachable() {
        let clip = NSRect(x: 100, y: 136, width: 50, height: 46)
        #expect(GenericNLEAcceptance.pointerReveal(target: clip, viewport: lanes, scrolled: start,
            document: start, minimumWidth: 12, wholeHeight: true) == .unreachable)
    }

    @Test func wheelDeltaMovesTowardTheTargetInBoundedSteps() {
        #expect(GenericNLEAcceptance.timelineWheelDelta(500, unitsPerPoint: 1) == -60)
        #expect(GenericNLEAcceptance.timelineWheelDelta(-30, unitsPerPoint: 1) == 30)
        #expect(GenericNLEAcceptance.timelineWheelDelta(100, unitsPerPoint: 1 / Zoom.panSpeed) == -20)
        #expect(GenericNLEAcceptance.timelineWheelDelta(-0.2, unitsPerPoint: 1) == 1)
    }
}
