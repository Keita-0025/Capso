import AppKit
import XCTest
@testable import Capso

/// The key boundary only reports a fresh ⌘V. The events here are built and
/// classified, never posted.
@MainActor
final class QuickAccessPasteCompletionObserverTests: XCTestCase {
    func testCommandVIsAPaste() throws {
        XCTAssertTrue(QuickAccessPasteCompletionObserver.isPaste(try key("v", flags: .maskCommand)))
    }

    func testPasteVariantsWithShiftAndOptionArePastes() throws {
        XCTAssertTrue(QuickAccessPasteCompletionObserver.isPaste(try key("V", flags: [.maskCommand, .maskShift])))
        XCTAssertTrue(QuickAccessPasteCompletionObserver.isPaste(
            try key("V", flags: [.maskCommand, .maskShift, .maskAlternate])
        ))
    }

    /// A layout that puts V on another key still pastes with ⌘ and that key.
    func testMatchesTheCharacterNotTheKeyCode() throws {
        XCTAssertTrue(QuickAccessPasteCompletionObserver.isPaste(try key("v", keyCode: 47, flags: .maskCommand)))
    }

    func testOtherKeysAndModifiersAreNotPastes() throws {
        XCTAssertFalse(QuickAccessPasteCompletionObserver.isPaste(try key("v", flags: [])))
        XCTAssertFalse(QuickAccessPasteCompletionObserver.isPaste(try key("v", flags: [.maskCommand, .maskControl])))
        XCTAssertFalse(QuickAccessPasteCompletionObserver.isPaste(try key("c", keyCode: 8, flags: .maskCommand)))
    }

    func testRepeatsAndKeyUpAreNotNewPastes() throws {
        XCTAssertFalse(QuickAccessPasteCompletionObserver.isPaste(try key("v", flags: .maskCommand, repeat: true)))
        XCTAssertFalse(QuickAccessPasteCompletionObserver.isPaste(try key("v", flags: .maskCommand, down: false)))
    }

    func testStopWithoutStartIsHarmless() {
        let observer = QuickAccessPasteCompletionObserver()
        observer.stop()
        observer.stop()
    }

    private func key(
        _ character: String,
        keyCode: CGKeyCode = 9,
        flags: CGEventFlags,
        repeat isRepeat: Bool = false,
        down: Bool = true
    ) throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: down))
        event.flags = flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
        event.keyboardSetUnicodeString(stringLength: 1, unicodeString: Array(character.utf16))
        return event
    }
}
