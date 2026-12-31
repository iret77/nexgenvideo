import AppKit
import SwiftUI
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Keyframe lane geometry")
struct KeyframesLaneLayoutTests {
    @Test func everyKeyframeHasItsOwnMenuAreaAtItsDiamond() throws {
        var clip = Fixtures.clip(id: "clip", start: 0, duration: 120)
        clip.opacityTrack = .init(keyframes: [.init(frame: 30, value: 0.25), .init(frame: 90, value: 0.75)])
        let editor = EditorViewModel()
        editor.timeline = Fixtures.timeline(tracks: [Fixtures.videoTrack(clips: [clip])])
        let host = NSHostingView(rootView: KeyframesPanel(clip: clip).environment(editor)
            .environment(\.pipelineAcceptanceProbes, true).frame(width: 320, height: 400))
        host.setFrameSize(.init(width: 320, height: 400))
        host.layoutSubtreeIfNeeded()
        func frame(_ identifier: String) throws -> NSRect {
            let view = try #require(find(identifier, in: host))
            return view.convert(view.bounds, to: host)
        }
        let lane = try frame("editing.keyframe-lane.opacity")
        for keyframe in [30, 90] {
            let area = try frame("editing.keyframe.opacity.\(keyframe)")
            let diamond = lane.minX + KeyframesMetrics.xForFrame(keyframe, clipStart: 0, span: 120, width: lane.width)
            #expect(abs(area.midX - diamond) < 1)
            #expect(abs(area.width - AppTheme.Timeline.keyframeHitTolerance * 2) < 1)
        }
    }

    @Test func theAreaUnderThePointerSurvivesTheMoveOfItsKeyframe() throws {
        var clip = Fixtures.clip(id: "clip", start: 0, duration: 120)
        clip.opacityTrack = .init(keyframes: [.init(frame: 30, value: 0.25), .init(frame: 90, value: 0.75)])
        let editor = EditorViewModel()
        editor.timeline = Fixtures.timeline(tracks: [Fixtures.videoTrack(clips: [clip])])
        func panel(_ clip: Clip) -> some View {
            KeyframesPanel(clip: clip).environment(editor)
                .environment(\.pipelineAcceptanceProbes, true).frame(width: 320, height: 400)
        }
        let host = NSHostingView(rootView: panel(clip))
        host.setFrameSize(.init(width: 320, height: 400))
        host.layoutSubtreeIfNeeded()
        let pressed = try #require(find("editing.keyframe.opacity.90", in: host))
        clip.moveKeyframe(for: .opacity, from: 90, to: 80)
        host.rootView = panel(clip)
        host.layoutSubtreeIfNeeded()
        #expect(find("editing.keyframe.opacity.80", in: host) === pressed)
        #expect(find("editing.keyframe.opacity.90", in: host) == nil)
    }

    @Test func aDragLeftByAMenuDoesNotTakeTheNextPress() {
        let left = KeyframeDrag(start: .init(x: 33, y: 11), originalFrame: 30, currentFrame: 30)
        #expect(left.belongs(to: .init(x: 33, y: 11), frames: [30, 90]))
        #expect(!left.belongs(to: .init(x: 98, y: 11), frames: [30, 90]))
        #expect(!left.belongs(to: .init(x: 33, y: 11), frames: [90]))
    }

    private func find(_ identifier: String, in view: NSView) -> NSView? {
        if view.identifier?.rawValue == identifier { return view }
        return view.subviews.lazy.compactMap { find(identifier, in: $0) }.first
    }
}
