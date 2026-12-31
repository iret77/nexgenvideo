import AppKit
import NexGenEngine
import SwiftUI
import Testing
@testable import NexGenVideo

@MainActor
struct NativeScrollButtonTests {
    @MainActor private final class MethodBasedAXElement {
        var role: NSAccessibility.Role
        var frame: NSRect
        var children: [Any] = []
        var label: String?

        init(role: NSAccessibility.Role, frame: NSRect) {
            self.role = role
            self.frame = frame
        }

        @objc func accessibilityRole() -> NSAccessibility.Role? { role }
        @objc func accessibilityFrame() -> NSRect { frame }
        @objc func accessibilityChildren() -> [Any]? { children }
        @objc func accessibilityLabel() -> String? { label }
    }

    @Test func sheetButtonsAreNamedWithoutAFormalProtocol() {
        let frame = NSRect(x: 10, y: 30, width: 24, height: 24)
        let group = MethodBasedAXElement(role: .group, frame: frame)
        let named = MethodBasedAXElement(role: .button, frame: frame)
        let unnamed = MethodBasedAXElement(role: .button, frame: frame.offsetBy(dx: 30, dy: 0))
        named.label = "Fit"
        group.children = [named, unnamed]
        let read = ProductionImageViewerAcceptance.buttonNames(in: [group]).sorted { $0.frame.minX < $1.frame.minX }
        #expect(read.map(\.name) == ["Fit", ""])
        #expect(read.map(\.frame) == [named.frame, unnamed.frame])
    }

    @Test func tabStepsThroughEveryPictureAndLeavesAtTheEnds() {
        let order = ["a", "b", "c"]
        #expect(PictureTabOrder.neighbor(of: "b", by: 1, in: order) == "c")
        #expect(PictureTabOrder.neighbor(of: "b", by: -1, in: order) == "a")
        #expect(PictureTabOrder.neighbor(of: "c", by: 1, in: order) == nil)
        #expect(PictureTabOrder.neighbor(of: "a", by: -1, in: order) == nil)
        #expect(PictureTabOrder.delta(key: .tab, modifiers: []) == 1)
        #expect(PictureTabOrder.delta(key: .tab, modifiers: .shift) == -1)
        #expect(PictureTabOrder.delta(key: KeyEquivalent("\u{19}"), modifiers: .shift) == -1)
        #expect(PictureTabOrder.delta(key: .tab, modifiers: .control) == nil)
        #expect(PictureTabOrder.delta(key: .return, modifiers: []) == nil)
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
