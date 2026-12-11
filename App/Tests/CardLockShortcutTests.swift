import KeyboardShortcuts
import XCTest
@testable import Capso

final class CardLockShortcutTests: XCTestCase {
    func testCardLockKeepsStoredNamesAndDefaultsToHyperEight() throws {
        let name = KeyboardShortcuts.Name.toggleCardLock
        let legacyName = KeyboardShortcuts.Name.legacyToggleCardLockCommandM
        // Bindings are saved under `KeyboardShortcuts_<rawValue>`; renaming
        // drops the binding the user already recorded.
        XCTAssertEqual(name.rawValue, "toggleCardLock")
        XCTAssertEqual(legacyName.rawValue, "toggleCardLockCommandM")
        XCTAssertNil(legacyName.initialShortcut)

        // Karabiner turns Left Command-M into this exact Carbon chord.
        let shortcut = try XCTUnwrap(name.initialShortcut)
        XCTAssertEqual(shortcut.carbonKeyCode, 28)
        XCTAssertEqual(shortcut.carbonModifiers, 6912)
    }
}
