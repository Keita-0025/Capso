import AppKit
import XCTest
@testable import Capso
@testable import RecordingKit
import SharedKit

@MainActor
final class RecordingStartRequestTests: XCTestCase {
    func testStartRequestStopsARunningOrPausedRecording() {
        for state in [RecordingState.recording, .paused] {
            XCTAssertEqual(
                RecordingStartRequestOutcome.forState(state, isCountingDown: false, isStartingImmediately: false),
                .stopCurrentRecording,
                "\(state)"
            )
        }
    }

    func testStartRequestIsIgnoredWhileARecordingStartsOrFinishes() {
        for state in [RecordingState.preparing, .stopping] {
            XCTAssertEqual(
                RecordingStartRequestOutcome.forState(state, isCountingDown: false, isStartingImmediately: false),
                .ignore,
                "\(state)"
            )
        }
        XCTAssertEqual(
            RecordingStartRequestOutcome.forState(.idle, isCountingDown: true, isStartingImmediately: false),
            .ignore
        )
        XCTAssertEqual(
            RecordingStartRequestOutcome.forState(.idle, isCountingDown: false, isStartingImmediately: true),
            .ignore
        )
    }

    func testStartRequestStartsWhenNothingIsRecording() {
        XCTAssertEqual(
            RecordingStartRequestOutcome.forState(.idle, isCountingDown: false, isStartingImmediately: false),
            .start
        )
    }

    /// The menu bar, automation URLs and All-in-One call the start methods
    /// directly, without the shortcut toggle in front of them (#16).
    func testNoStartEntryPointOpensAFlowWhileARecordingIsStarting() async throws {
        let suiteName = "RecordingStartRequestTests.\(UUID().uuidString)"
        let settings = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        let screen = try XCTUnwrap(NSScreen.main)
        let coordinator = RecordingCoordinator(settings: settings)
        coordinator.recorder.state = .preparing
        // Other tests can leave flow windows behind; only new ones count.
        let windowsBefore = Set(visibleRecordingFlowWindows().map(ObjectIdentifier.init))
        defer {
            coordinator.recorder.state = .idle
            for window in visibleRecordingFlowWindows()
            where !windowsBefore.contains(ObjectIdentifier(window)) {
                window.close()
            }
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        coordinator.startRecordingFlow()
        coordinator.startFullScreenRecordingFlow()
        coordinator.startRecordingFlow(
            withSelectedArea: CGRect(x: 80, y: 90, width: 640, height: 360),
            screen: screen
        )
        try await Task.sleep(for: .milliseconds(250))

        let opened = visibleRecordingFlowWindows().filter { !windowsBefore.contains(ObjectIdentifier($0)) }
        XCTAssertTrue(opened.isEmpty, "Opened: \(opened.map { String(describing: type(of: $0)) })")
        XCTAssertNil(settings.lastRecordingArea)
        XCTAssertEqual(coordinator.recorder.state, .preparing)
    }

    private func visibleRecordingFlowWindows() -> [NSWindow] {
        NSApp.windows.filter { window in
            window.isVisible && (
                window is CaptureOverlayWindow
                    || window is RecordingSelectionModeWindow
                    || window is RecordingToolbarWindow
                    || window is SelectionBorderWindow
            )
        }
    }
}
