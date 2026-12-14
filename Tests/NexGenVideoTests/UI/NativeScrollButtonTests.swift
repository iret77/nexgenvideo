import AppKit
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
struct NativeScrollButtonTests {
    @MainActor private final class MethodBasedAXElement {
        var role: NSAccessibility.Role
        var frame: NSRect
        var children: [Any] = []

        init(role: NSAccessibility.Role, frame: NSRect) {
            self.role = role
            self.frame = frame
        }

        @objc func accessibilityRole() -> NSAccessibility.Role? { role }
        @objc func accessibilityFrame() -> NSRect { frame }
        @objc func accessibilityChildren() -> [Any]? { children }
    }

    @Test func scrollHitRequiresOneActualButtonAtThePointer() throws {
        let frame = NSRect(x: 10, y: 30, width: 140, height: 24)
        let point = NSPoint(x: frame.midX, y: frame.midY)
        let group = MethodBasedAXElement(role: .group, frame: frame)
        let button = MethodBasedAXElement(role: .button, frame: frame)
        let sibling = MethodBasedAXElement(role: .button, frame: frame.offsetBy(dx: 0, dy: 28))
        var trace: [[String: Any]] = []
        func hit() throws -> AnyObject {
            try NativeAcceptancePointer.scrollButton(in: [group], at: point, trace: &trace)
        }
        group.children = [sibling]
        #expect(throws: GateBlocked.self) { _ = try hit() }
        group.children.append(button)
        let actual = try hit()
        #expect(actual === button)
        sibling.frame = frame
        #expect(throws: GateBlocked.self) { _ = try hit() }
        sibling.role = .checkBox
        #expect(throws: GateBlocked.self) { _ = try hit() }
    }
}
