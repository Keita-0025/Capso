import AppKit
import XCTest
@testable import Capso

@MainActor
final class HistorySearchFocusTests: XCTestCase {
    private final class KeyTestWindow: NSWindow {
        var simulatedIsKey = true
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { simulatedIsKey }
    }

    func testToolbarUsesHistorySearchFieldWithoutSystemFocusRing() throws {
        let model = HistoryToolbarModel()
        model.query = "invoice"
        let controller = HistoryToolbarController(model: model)

        let item = try XCTUnwrap(
            controller.toolbar(
                controller.toolbar,
                itemForItemIdentifier: NSToolbarItem.Identifier("CapsoHistorySearch"),
                willBeInsertedIntoToolbar: true
            ) as? NSSearchToolbarItem
        )

        let field = try XCTUnwrap(item.searchField as? HistorySearchField)
        XCTAssertEqual(field.stringValue, "invoice")
        XCTAssertEqual(field.focusRingType, .none)
        XCTAssertEqual(field.cell?.focusRingType, NSFocusRingType.none)
        XCTAssertEqual(field.focusRingMaskBounds, .zero)

        // Attempting to re-enable a system focus ring must remain suppressed.
        field.focusRingType = .exterior
        XCTAssertEqual(field.focusRingType, .none)
        XCTAssertEqual(field.cell?.focusRingType, NSFocusRingType.none)
    }

    func testFocusStateTracksFirstResponderAndWindowKeyStatus() throws {
        let window = KeyTestWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 320, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        defer { window.close() }

        let searchField = HistorySearchField(frame: NSRect(x: 20, y: 60, width: 220, height: 36))
        let otherField = NSTextField(frame: NSRect(x: 20, y: 20, width: 220, height: 24))
        window.contentView?.addSubview(searchField)
        window.contentView?.addSubview(otherField)
        window.layoutIfNeeded()

        XCTAssertFalse(searchField.isShowingCustomFocusForTesting)

        XCTAssertTrue(window.makeFirstResponder(searchField))
        XCTAssertTrue(searchField.isShowingCustomFocusForTesting)

        let editor = try XCTUnwrap(searchField.currentEditor() as? NSTextView)
        XCTAssertEqual(editor.focusRingType, .none)
        XCTAssertEqual(editor.superview?.focusRingType, NSFocusRingType.none)

        // Losing key window status dims the focus indicator; regaining key restores it.
        window.simulatedIsKey = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertFalse(searchField.isShowingCustomFocusForTesting)

        window.simulatedIsKey = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        XCTAssertTrue(searchField.isShowingCustomFocusForTesting)

        // Moving focus to another control turns off the search focus indicator and restores cursor color.
        XCTAssertTrue(window.makeFirstResponder(otherField))
        XCTAssertFalse(searchField.isShowingCustomFocusForTesting)
        XCTAssertEqual(editor.insertionPointColor, .controlAccentColor)
    }
}
