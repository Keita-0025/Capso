import KeyboardShortcuts
import XCTest
@testable import Capso

final class CardLockShortcutTests: XCTestCase {
    func testCardLockKeepsStoredNameAndDefaultsToHyperEight() throws {
        let name = KeyboardShortcuts.Name.toggleCardLock
        // Bindings are saved under `KeyboardShortcuts_<rawValue>`; renaming
        // drops the binding the user already recorded.
        XCTAssertEqual(name.rawValue, "toggleCardLock")

        // Karabiner turns Left Command-M into this exact Carbon chord.
        let shortcut = try XCTUnwrap(name.initialShortcut)
        XCTAssertEqual(shortcut.carbonKeyCode, 28)
        XCTAssertEqual(shortcut.carbonModifiers, 6912)
    }
}
