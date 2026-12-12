import AppKit
import XCTest
@testable import Capso
import RecordingKit

@MainActor
final class RecordingControlsEscapeTests: XCTestCase {
    func testRecordingBarNeverTakesTheKeyboardOnItsOwn() throws {
        let harness = try makeBar()
        defer { harness.bar.close() }

        // A click or drag on the bar, or AppKit picking a new key window,
        // must not move typing (and Esc) away from the recorded app (#17).
        XCTAssertFalse(harness.bar.canBecomeKey)
    }

    func testEscapeOnTheRecordingBarDiscardsTheRecording() throws {
        let harness = try makeBar()
        defer { harness.bar.close() }

        harness.bar.keyDown(with: try makeEscape(windowNumber: harness.bar.windowNumber))

        XCTAssertEqual(harness.discards(), 1)
        XCTAssertEqual(harness.stops(), 0)
        // The rest of the press is swallowed; its keyUp ends that.
        let swallower = EscapeKeyPressSwallower.shared
        XCTAssertTrue(swallower.isSwallowing)
        XCTAssertNil(swallower.handle(try makeEscape(windowNumber: 0, type: .keyUp)))
        XCTAssertFalse(swallower.isSwallowing)
    }

    func testHeldEscapeRepeatDoesNotDiscardTheRecording() throws {
        let harness = try makeBar()
        defer { harness.bar.close() }

        harness.bar.keyDown(with: try makeEscape(windowNumber: harness.bar.windowNumber, isARepeat: true))

        XCTAssertEqual(harness.discards(), 0)
    }

    func testPolicyDiscardsImmediatelyWithinGraceWindow() {
        var policy = RecordingEscapeDiscardPolicy(instantDiscardWindow: 2.0, doublePressInterval: 0.6)
        policy.reset(recordingStartTime: 100.0)

        XCTAssertTrue(policy.handleEscape(at: 101.5))
    }

    func testPolicyRequiresDoublePressAfterGraceWindow() {
        var policy = RecordingEscapeDiscardPolicy(instantDiscardWindow: 2.0, doublePressInterval: 0.6)
        policy.reset(recordingStartTime: 100.0)

        // First press after grace window does not discard.
        XCTAssertFalse(policy.handleEscape(at: 103.0))
        // Second press within interval discards.
        XCTAssertTrue(policy.handleEscape(at: 103.4))
    }

    func testPolicyIgnoresSlowDoublePressAfterGraceWindow() {
        var policy = RecordingEscapeDiscardPolicy(instantDiscardWindow: 2.0, doublePressInterval: 0.6)
        policy.reset(recordingStartTime: 100.0)

        XCTAssertFalse(policy.handleEscape(at: 103.0))
        // Too slow: treated as a new first press.
        XCTAssertFalse(policy.handleEscape(at: 104.0))
        // Quick follow-up now discards.
        XCTAssertTrue(policy.handleEscape(at: 104.3))
    }

    private struct Harness {
        let bar: RecordingControlsWindow
        let discards: () -> Int
        let stops: () -> Int
    }

    private func makeBar() throws -> Harness {
        var discards = 0
        var stops = 0
        let bar = RecordingControlsWindow(
            recordingFrame: CGRect(x: 200, y: 200, width: 640, height: 360),
            screen: try XCTUnwrap(NSScreen.main),
            recorder: ScreenRecorder(),
            onStop: { stops += 1 },
            onDiscard: { discards += 1 }
        )
        return Harness(bar: bar, discards: { discards }, stops: { stops })
    }

    private func makeEscape(
        windowNumber: Int,
        type: NSEvent.EventType = .keyDown,
        isARepeat: Bool = false
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: windowNumber,
            context: nil,
            characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}",
            isARepeat: isARepeat,
            keyCode: 53
        ))
    }
}
