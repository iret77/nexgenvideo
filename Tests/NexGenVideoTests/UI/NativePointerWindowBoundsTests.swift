import CoreGraphics
import Testing
@testable import NexGenVideo

@Suite("Native pointer window-server bounds")
struct NativePointerWindowBoundsTests {
    // The bounds the window server reported for one unchanged 260 × 172 window in a release test run.
    private let withRim = CGRect(x: 382, y: 157, width: 260, height: 172)
    private let withoutRim = CGRect(x: 383, y: 158, width: 258, height: 170)

    @Test func theWindowServerRimIsTheSameWindow() {
        #expect(NativeAcceptancePointer.sameWindowServerBounds(withRim, withRim))
        #expect(NativeAcceptancePointer.sameWindowServerBounds(withRim, withoutRim))
        #expect(NativeAcceptancePointer.sameWindowServerBounds(withoutRim, withRim))
    }

    @Test func aMovedOrResizedWindowIsNotTheSameWindow() {
        #expect(!NativeAcceptancePointer.sameWindowServerBounds(withRim, withRim.offsetBy(dx: 1, dy: 0)))
        #expect(!NativeAcceptancePointer.sameWindowServerBounds(withRim, withRim.offsetBy(dx: 1, dy: 1)))
        #expect(!NativeAcceptancePointer.sameWindowServerBounds(withRim, withRim.insetBy(dx: 2, dy: 2)))
        #expect(!NativeAcceptancePointer.sameWindowServerBounds(withRim, withRim.insetBy(dx: 1, dy: 0)))
        #expect(!NativeAcceptancePointer.sameWindowServerBounds(withRim, CGRect(x: 382, y: 157, width: 258, height: 170)))
    }
}
