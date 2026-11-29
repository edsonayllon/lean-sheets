import AppKit
import XCTest
@testable import LeanSheets
@testable import SheetCore

final class FindTests: XCTestCase {
    func testFindTakesTheCursorAndSearchesAfterTheToolbarAsksForACopy() throws {
        let s = try Session()
        s.show()
        func find(in view: NSView?) -> FindField? {
            guard let view else { return nil }
            return view as? FindField ?? view.subviews.lazy.compactMap { find(in: $0) }.first
        }
        let shown = try XCTUnwrap(s.window.toolbar?.items.lazy.compactMap { find(in: $0.view) }.first)
        // What the Customise Toolbar sheet does: asks for an item of its own, which goes away with the sheet.
        autoreleasepool {
            _ = s.controller.toolbar(s.window.toolbar!, itemForItemIdentifier: .search, willBeInsertedIntoToolbar: false)
        }
        s.controller.focusSearch(nil)
        XCTAssertTrue((s.window.firstResponder as? NSTextView)?.delegate === shown.field)

        shown.field.stringValue = "42"
        s.controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: shown.field))
        XCTAssertEqual(s.grid.matches, [Session.address("D7")])
    }
}
