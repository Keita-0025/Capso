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

    func testLegacyShortcutMigrationKeepsCustomBindingUnlessCurrentIsCustom() {
        let legacyDefault = KeyboardShortcuts.Shortcut(.m, modifiers: [.command])
        let customLegacy = KeyboardShortcuts.Shortcut(.c, modifiers: [.command])
        let currentDefault = KeyboardShortcuts.Shortcut(.eight, modifiers: [.command, .control, .option, .shift])
        let currentCustom = KeyboardShortcuts.Shortcut(.s, modifiers: [.option, .shift])

        let legacyName = KeyboardShortcuts.Name.legacyToggleCardLockCommandM
        XCTAssertEqual(legacyName.rawValue, "toggleCardLockCommandM")
        XCTAssertNil(legacyName.initialShortcut)
        XCTAssertEqual(
            CardLockShortcutMigration.shortcutToMigrate(currentShortcut: nil, legacyShortcut: customLegacy),
            customLegacy
        )
        XCTAssertEqual(
            CardLockShortcutMigration.shortcutToMigrate(currentShortcut: currentDefault, legacyShortcut: customLegacy),
            customLegacy
        )
        XCTAssertNil(
            CardLockShortcutMigration.shortcutToMigrate(currentShortcut: currentCustom, legacyShortcut: customLegacy)
        )
        XCTAssertNil(CardLockShortcutMigration.shortcutToMigrate(currentShortcut: nil, legacyShortcut: legacyDefault))
    }
}
