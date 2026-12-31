import Testing
@testable import NexGenVideo

@Suite("Title bar double-click")
struct TitleBarDoubleClickTests {
    @Test("the title bar follows the macOS setting", arguments: [
        (nil, TitleBarDoubleClick.zoom), ("Maximize", .zoom), ("Fill", .zoom), ("Minimize", .minimize), ("None", .none),
    ] as [(String?, TitleBarDoubleClick)])
    func setting(value: String?, action: TitleBarDoubleClick) {
        #expect(TitleBarDoubleClick(setting: value) == action)
    }
}
