import AppKit
import AVKit
import Testing
@testable import NexGenVideo

@Suite("Wheel ownership beside an embedded player")
@MainActor
struct EmbeddedPlayerWheelOwnershipTests {
    @Test func pageOwnsWheelsBesideButNeverOverAnEmbeddedPlayer() {
        let outer = NSScrollView(), outerDocument = NSView()
        outer.documentView = outerDocument
        let player = AVPlayerView(), playerContent = NSView()
        outerDocument.addSubview(player)
        player.addSubview(playerContent)
        #expect(!ProductionVisualSourcesDriver.ownsWheelHit(player, scroll: outer))
        #expect(!ProductionVisualSourcesDriver.ownsWheelHit(playerContent, scroll: outer))
        #expect(ProductionVisualSourcesDriver.ownsWheelHit(outerDocument, scroll: outer))
    }
}
