import Foundation
import Testing
@testable import NexGenEngine
@testable import MusicvideoPlugin

/// Port of `plugins/musicvideo/tests/test_patterns.py`.
@Suite("Musicvideo Patterns", .serialized)
struct PatternsTests {
    @Test("pattern library loads and validates")
    func libraryLoadsAndValidates() throws {
        // However many are authored — the pack loads what is bundled, no fixed count.
        #expect(!(try Patterns.loadAllPatterns()).isEmpty)
    }
}
