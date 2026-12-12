import AppKit
import XCTest
@testable import Capso
import SharedKit

@MainActor
final class CaptureOverlayInteractionTests: XCTestCase {
    func testInstalledKeyMonitorConsumesEscapeThatCancels() throws {
        let (settings, defaultsSuiteName) = makeSettings()
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName) }

        let window = CaptureOverlayWindow(
            screen: try XCTUnwrap(NSScreen.main),
            settings: settings,
            handlesGlobalKeyEvents: true
        )
        var cancellationCount = 0
        window.onCancelled = { cancellationCount += 1 }

        let handler = window.makeLocalKeyMonitorHandler()
        let escape = try makeEscapeEvent(windowNumber: window.windowNumber)

        XCTAssertNil(handler(escape))
        XCTAssertEqual(cancellationCount, 1)

        let swallower = EscapeKeyPressSwallower.shared
        XCTAssertTrue(swallower.isSwallowing)
        XCTAssertNil(swallower.handle(try makeEscapeEvent(windowNumber: 0, type: .keyUp)))
        XCTAssertFalse(swallower.isSwallowing)
    }

    // MARK: - Shift square lock

    func testShiftPressedBeforeFirstDragKeepsSelectionAnchoredAtPressPoint() throws {
        let (settings, defaultsSuiteName) = makeSettings()
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName) }

        let view = makeAreaOverlayView(settings: settings)
        view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: NSPoint(x: 180, y: 140)))
        view.flagsChanged(with: try makeFlagsChangedEvent(modifierFlags: .shift))

        XCTAssertEqual(view.selectionRect, CGRect(x: 180, y: 140, width: 0, height: 0))
    }

    func testShiftDuringDragSquaresSelectionFromLastPointerLocation() throws {
        let (settings, defaultsSuiteName) = makeSettings()
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName) }

        let view = makeAreaOverlayView(settings: settings)
        view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: NSPoint(x: 180, y: 140)))
        view.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: NSPoint(x: 300, y: 200)))
        XCTAssertEqual(view.selectionRect, CGRect(x: 180, y: 140, width: 120, height: 60))

        view.flagsChanged(with: try makeFlagsChangedEvent(modifierFlags: .shift))
        XCTAssertEqual(view.selectionRect, CGRect(x: 180, y: 140, width: 120, height: 120))

        view.flagsChanged(with: try makeFlagsChangedEvent(modifierFlags: []))
        XCTAssertEqual(view.selectionRect, CGRect(x: 180, y: 140, width: 120, height: 60))
    }

    func testSecondDragDoesNotReusePreviousDragEndpoint() throws {
        let (settings, defaultsSuiteName) = makeSettings()
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName) }

        let view = makeAreaOverlayView(settings: settings)
        view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: NSPoint(x: 180, y: 140)))
        view.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: NSPoint(x: 400, y: 300)))
        view.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: NSPoint(x: 400, y: 300)))

        view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: NSPoint(x: 100, y: 100)))
        view.flagsChanged(with: try makeFlagsChangedEvent(modifierFlags: .shift))

        XCTAssertEqual(view.selectionRect, CGRect(x: 100, y: 100, width: 0, height: 0))
    }

    func testPlainTapInAreaModeCancelsOverlay() throws {
        let (settings, defaultsSuiteName) = makeSettings()
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName) }

        let view = makeAreaOverlayView(settings: settings)
        var cancellationCount = 0
        var completedRect: CGRect?
        view.onCancel = { cancellationCount += 1 }
        view.onSelectionComplete = { completedRect = $0 }

        view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: NSPoint(x: 180, y: 140)))
        view.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: NSPoint(x: 180, y: 140)))

        XCTAssertEqual(cancellationCount, 1)
        XCTAssertNil(completedRect)
    }

    func testRightClickInAreaModeCancelsOverlay() throws {
        let (settings, defaultsSuiteName) = makeSettings()
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName) }

        let view = makeAreaOverlayView(settings: settings)
        var cancellationCount = 0
        view.onCancel = { cancellationCount += 1 }

        view.rightMouseDown(with: try makeMouseEvent(.rightMouseDown, at: NSPoint(x: 180, y: 140)))

        XCTAssertEqual(cancellationCount, 1)
    }

    func testRightClickDuringDragCancelsCurrentSelectionWithoutClosingOverlay() throws {
        let (settings, defaultsSuiteName) = makeSettings()
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName) }

        let view = makeAreaOverlayView(settings: settings)
        var cancellationCount = 0
        view.onCancel = { cancellationCount += 1 }

        view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: NSPoint(x: 180, y: 140)))
        view.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: NSPoint(x: 300, y: 260)))
        XCTAssertEqual(view.selectionRect, CGRect(x: 180, y: 140, width: 120, height: 120))

        view.rightMouseDown(with: try makeMouseEvent(.rightMouseDown, at: NSPoint(x: 300, y: 260)))

        XCTAssertEqual(cancellationCount, 0)
        XCTAssertEqual(view.selectionRect, CGRect(x: 300, y: 260, width: 0, height: 0))
    }

    func testThinDragInAreaModeDoesNotCancelOverlay() throws {
        let (settings, defaultsSuiteName) = makeSettings()
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName) }

        let view = makeAreaOverlayView(settings: settings)
        var cancellationCount = 0
        var completedRect: CGRect?
        view.onCancel = { cancellationCount += 1 }
        view.onSelectionComplete = { completedRect = $0 }

        view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: NSPoint(x: 180, y: 140)))
        view.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: NSPoint(x: 260, y: 142)))
        view.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: NSPoint(x: 260, y: 142)))

        XCTAssertEqual(cancellationCount, 0)
        XCTAssertNil(completedRect)
    }

    func testFlagsMonitorPathAppliesSquareLockWhenViewIsNotFirstResponder() throws {
        let (settings, defaultsSuiteName) = makeSettings()
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName) }

        let view = makeAreaOverlayView(settings: settings)
        view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: NSPoint(x: 180, y: 140)))
        view.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: NSPoint(x: 300, y: 200)))

        view.handleFlagsChanged(try makeFlagsChangedEvent(modifierFlags: .shift))

        XCTAssertEqual(view.selectionRect, CGRect(x: 180, y: 140, width: 120, height: 120))
    }

    func testShiftPlusCDuringDragCentersSelectionOnClick() throws {
        let (settings, defaultsSuiteName) = makeSettings()
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName) }

        let view = makeAreaOverlayView(settings: settings)
        view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: NSPoint(x: 180, y: 140)))
        view.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: NSPoint(x: 300, y: 200)))
        view.handleFlagsChanged(try makeFlagsChangedEvent(modifierFlags: .shift))
        XCTAssertEqual(view.selectionRect, CGRect(x: 180, y: 140, width: 120, height: 120))

        view.handleCenterLockKeyEvent(try makeKeyEvent(keyCode: 8, characters: "c", modifierFlags: .shift))
        XCTAssertEqual(view.selectionRect, CGRect(x: 60, y: 20, width: 240, height: 240))
    }

    func testReleasingCRestoresCornerAnchoredSquare() throws {
        let (settings, defaultsSuiteName) = makeSettings()
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName) }

        let view = makeAreaOverlayView(settings: settings)
        view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: NSPoint(x: 180, y: 140)))
        view.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: NSPoint(x: 300, y: 200), modifierFlags: .shift))
        view.handleFlagsChanged(try makeFlagsChangedEvent(modifierFlags: .shift))
        view.handleCenterLockKeyEvent(try makeKeyEvent(keyCode: 8, characters: "c", modifierFlags: .shift))
        XCTAssertEqual(view.selectionRect, CGRect(x: 60, y: 20, width: 240, height: 240))

        view.handleCenterLockKeyEvent(try makeKeyEvent(
            type: .keyUp,
            keyCode: 8,
            characters: "c",
            modifierFlags: .shift
        ))
        XCTAssertEqual(view.selectionRect, CGRect(x: 180, y: 140, width: 120, height: 120))
    }

    func testReleasingShiftRestoresFreeDragWhileCIsHeld() throws {
        let (settings, defaultsSuiteName) = makeSettings()
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName) }

        let view = makeAreaOverlayView(settings: settings)
        view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: NSPoint(x: 180, y: 140)))
        view.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: NSPoint(x: 300, y: 200)))
        view.handleFlagsChanged(try makeFlagsChangedEvent(modifierFlags: .shift))
        view.handleCenterLockKeyEvent(try makeKeyEvent(keyCode: 8, characters: "c", modifierFlags: .shift))
        view.handleFlagsChanged(try makeFlagsChangedEvent(modifierFlags: []))

        XCTAssertEqual(view.selectionRect, CGRect(x: 180, y: 140, width: 120, height: 60))
    }

    func testCWithoutShiftDoesNotCenter() throws {
        let (settings, defaultsSuiteName) = makeSettings()
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName) }

        let view = makeAreaOverlayView(settings: settings)
        view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: NSPoint(x: 180, y: 140)))
        view.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: NSPoint(x: 300, y: 200)))
        view.handleCenterLockKeyEvent(try makeKeyEvent(keyCode: 8, characters: "c", modifierFlags: []))

        XCTAssertEqual(view.selectionRect, CGRect(x: 180, y: 140, width: 120, height: 60))
    }

    func testCommandShiftCDoesNotCenter() throws {
        let (settings, defaultsSuiteName) = makeSettings()
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName) }

        let view = makeAreaOverlayView(settings: settings)
        view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: NSPoint(x: 180, y: 140)))
        view.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: NSPoint(x: 300, y: 200)))
        view.handleFlagsChanged(try makeFlagsChangedEvent(modifierFlags: .shift))
        view.handleCenterLockKeyEvent(try makeKeyEvent(
            keyCode: 8,
            characters: "c",
            modifierFlags: [.command, .shift]
        ))

        XCTAssertEqual(view.selectionRect, CGRect(x: 180, y: 140, width: 120, height: 120))
    }

    func testCustomCenterLockKeyIsHonored() throws {
        let (settings, defaultsSuiteName) = makeSettings()
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName) }
        settings.squareCenterLockShortcut = SquareCenterLockShortcut(keyCode: 7, displayCharacter: "X")

        let view = makeAreaOverlayView(settings: settings)
        view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: NSPoint(x: 180, y: 140)))
        view.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: NSPoint(x: 300, y: 200)))
        view.handleFlagsChanged(try makeFlagsChangedEvent(modifierFlags: .shift))
        view.handleCenterLockKeyEvent(try makeKeyEvent(keyCode: 8, characters: "c", modifierFlags: .shift))
        XCTAssertEqual(view.selectionRect, CGRect(x: 180, y: 140, width: 120, height: 120))

        view.handleCenterLockKeyEvent(try makeKeyEvent(keyCode: 7, characters: "x", modifierFlags: .shift))
        XCTAssertEqual(view.selectionRect, CGRect(x: 60, y: 20, width: 240, height: 240))
    }

    func testCenterLockKeyIsIgnoredInWindowSelectionMode() throws {
        let (settings, defaultsSuiteName) = makeSettings()
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName) }

        let view = makeAreaOverlayView(settings: settings)
        view.setMode(.windowSelection([]))
        view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: NSPoint(x: 180, y: 140)))
        view.handleFlagsChanged(try makeFlagsChangedEvent(modifierFlags: .shift))
        view.handleCenterLockKeyEvent(try makeKeyEvent(keyCode: 8, characters: "c", modifierFlags: .shift))

        XCTAssertEqual(view.selectionRect, .zero)
    }

    private func makeAreaOverlayView(settings: AppSettings) -> CaptureOverlayView {
        let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let view = CaptureOverlayView(frame: frame, settings: settings)
        let hostWindow = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        hostWindow.contentView = view
        view.setMode(.area)
        return view
    }

    private func makeMouseEvent(
        _ type: NSEvent.EventType,
        at location: NSPoint,
        modifierFlags: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type,
            location: location,
            modifierFlags: modifierFlags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
    }

    private func makeSettings() -> (AppSettings, String) {
        let suiteName = "CaptureOverlayInteractionTests.\(UUID().uuidString)"
        return (AppSettings(defaults: UserDefaults(suiteName: suiteName)!), suiteName)
    }

    private func makeEscapeEvent(windowNumber: Int, type: NSEvent.EventType = .keyDown) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: windowNumber,
            context: nil,
            characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false,
            keyCode: 53
        ))
    }

    private func makeFlagsChangedEvent(
        modifierFlags: NSEvent.ModifierFlags,
        keyCode: UInt16 = 56
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .flagsChanged,
            location: .zero,
            modifierFlags: modifierFlags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode
        ))
    }

    private func makeKeyEvent(
        type: NSEvent.EventType = .keyDown,
        keyCode: UInt16,
        characters: String,
        modifierFlags: NSEvent.ModifierFlags
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: modifierFlags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ))
    }
}
