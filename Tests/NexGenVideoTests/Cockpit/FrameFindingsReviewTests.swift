import AppKit
import NexGenEngine
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Frame findings on the review page", .serialized)
@MainActor
struct FrameFindingsReviewTests {
    @Test("every finding takes its whole height on the page instead of a scroll view of its own")
    func findingsScrollWithThePage() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("frame-findings-\(UUID().uuidString)", isDirectory: true)
        let harness = ToolHarness()
        defer {
            harness.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: directory)
        }
        let root = try ProjectScaffold.initProject(home: directory.appendingPathComponent("proj", isDirectory: true), name: "review")
        let image = root.appendingPathComponent("frames/one.png")
        try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ProductionPlanningAcceptanceFixture.imageBytes(index: 0).write(to: image)
        let digest = try FileDigest.sha256(of: image)
        let shots = (1...12).map { "s\($0)" }
        for shot in shots {
            try saveFrameAudit(FrameAudit(shotId: shot, renderPath: "frames/one.png", renderSha256: digest, generated: "fixture",
                auditor: "fixture", checks: ["framing": AuditCheck(status: .minor, expected: "wide", observed: "medium-wide")],
                overall: .minor), dataRoot: root)
        }
        let manifest = FramesManifest(project: "review", generated: "fixture", shots: shots.map {
            ShotFrames(shotId: $0, keyframeStrategy: "start", frames: [FrameEntry(role: "start", path: "frames/one.png")])
        })
        try JSONEncoder().encode(manifest).write(to: root.appendingPathComponent(PipelineLayout.framesManifestFile))
        _ = try harness.openProject(dataRoot: root)

        _ = NSApplication.shared
        let size = NSSize(width: 480, height: 1_200)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: VStack { FrameFindingsReviewView() }.environment(harness.editor)
            .environment(\.pipelineAcceptanceProbes, true).frame(width: size.width, height: size.height, alignment: .top))
        window.contentView = host
        window.orderFront(nil)
        for _ in 0..<500 {
            host.layoutSubtreeIfNeeded()
            if findings(host).count == shots.count { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(findings(host).count == shots.count)
        #expect(scrollViews(host).isEmpty)
    }

    private func findings(_ view: NSView) -> [String] {
        let own = (view as? AppRelaunchClickProbeView)?.identifier?.rawValue
        return (own.map { $0.hasPrefix("frames.audit.open.") ? [$0] : [] } ?? []) + view.subviews.flatMap { findings($0) }
    }

    private func scrollViews(_ view: NSView) -> [NSScrollView] {
        view.subviews.flatMap { (($0 as? NSScrollView).map { [$0] } ?? []) + scrollViews($0) }
    }
}
