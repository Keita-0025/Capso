import AppKit
import CaptureKit
import HistoryKit
import Quartz
import SharedKit
import XCTest
@testable import Capso

@MainActor
final class HistoryWindowLifetimeTests: XCTestCase {
    private func makeCoordinator() throws -> HistoryCoordinator {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try HistoryStore(directory: directory)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try FileManager.default.removeItem(at: directory)
        }
        for mode in [HistoryCaptureMode.area, .recording] {
            try store.insert(HistoryEntry(captureMode: mode, imageWidth: 8, imageHeight: 8,
                thumbnailFileName: "thumb.png", fullImageFileName: "original", fileSize: 0))
        }
        let coordinator = HistoryCoordinator(settings: AppSettings(defaults: defaults), store: store)
        coordinator.loadEntries()
        return coordinator
    }

    private func makeImage(width: Int = 8, height: Int = 6) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    private func openBehind(_ history: HistoryWindow) -> NSWindow {
        let window = history.prepareWindow()
        window.alphaValue = 0
        window.orderBack(nil)
        return window
    }

    private func waitUntil(
        timeout: Duration = .seconds(4),
        pollInterval: Duration = .milliseconds(25),
        _ condition: @MainActor () -> Bool
    ) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try await Task.sleep(for: pollInterval)
        }
        return true
    }

    func testLeavingReleasesContentAndReopeningPreservesHistoryFilterAndFrame() async throws {
        let coordinator = try makeCoordinator()
        let ids = coordinator.entries.map(\.id)
        XCTAssertEqual(ids.count, 2)
        let history = HistoryWindow(coordinator: coordinator)
        let original = openBehind(history)
        defer { original.close() }
        let customFrame = NSRect(x: 140, y: 180, width: 700, height: 500)
        original.setFrame(customFrame, display: false)
        let savedFrame = original.frame
        weak var content: NSView?
        content = original.contentView
        XCTAssertNotNil(content)
        history.model.query = "example"
        history.model.tab = .screenshots
        history.model.onTabChange?(.screenshots)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        let closed = try await waitUntil(timeout: .seconds(2)) { !original.isVisible && content == nil }
        XCTAssertTrue(closed)
        XCTAssertFalse(original.isVisible)
        XCTAssertNil(content)
        let reopened = openBehind(history)
        defer { reopened.close() }
        XCTAssertFalse(original === reopened)
        XCTAssertEqual(history.model.query, "example")
        XCTAssertEqual(history.model.tab, .screenshots)
        XCTAssertEqual(coordinator.currentFilter, .screenshots)
        XCTAssertEqual(reopened.frame, savedFrame)
        coordinator.setFilter(.all)
        XCTAssertEqual(coordinator.entries.map(\.id), ids)
    }

    func testProtectedActivityAndReturningCancelClose() async throws {
        let coordinator = try makeCoordinator()
        let history = HistoryWindow(coordinator: coordinator)
        let window = openBehind(history)
        defer { window.close() }
        for state in ["capture", "preview", "undo", "return"] {
            coordinator.isCaptureBusy = { state == "capture" }
            history.model.hasPendingClear = state == "undo"
            history.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
            if state == "preview" {
                history.model.isPreviewing = true
            }
            if state == "return" {
                history.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
            }
            try await Task.sleep(for: .milliseconds(650))
            XCTAssertTrue(window.isVisible, state)
        }
    }

    func testWaitsForCaptureToFinishWithoutAnotherFocusChange() async throws {
        let coordinator = try makeCoordinator()
        let history = HistoryWindow(coordinator: coordinator)
        let window = openBehind(history)
        defer { window.close() }
        coordinator.isCaptureBusy = { true }
        history.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        try await Task.sleep(for: .milliseconds(750))
        XCTAssertTrue(window.isVisible)
        coordinator.isCaptureBusy = { false }
        let closed = try await waitUntil { !window.isVisible && window.contentView == nil }
        XCTAssertTrue(closed)
        XCTAssertFalse(window.isVisible)
        XCTAssertNil(window.contentView)
    }

    func testStopProtectsHistoryBeforeAsyncWorkAndReleasesOnFailure() async throws {
        let coordinator = try makeCoordinator()
        let recording = RecordingCoordinator(settings: coordinator.settings)
        XCTAssertFalse(recording.keepsHistoryOpen)
        recording.stopRecording()
        XCTAssertTrue(recording.keepsHistoryOpen)
        let released = try await waitUntil(timeout: .seconds(2), pollInterval: .milliseconds(10)) {
            !recording.keepsHistoryOpen
        }
        XCTAssertTrue(released)
    }

    func testRecordingPreviewKeepsHistoryUntilDismissal() async throws {
        let coordinator = try makeCoordinator()
        let history = HistoryWindow(coordinator: coordinator)
        let window = openBehind(history)
        let preview = RecordingPreviewWindow(
            thumbnail: nil, duration: "00:02", state: RecordingPreviewState(), settings: coordinator.settings
        )
        preview.alphaValue = 0
        preview.orderBack(nil)
        defer { preview.close(); window.close() }
        history.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(window.isVisible)
        preview.orderOut(nil)
        let closed = try await waitUntil { !window.isVisible }
        XCTAssertTrue(closed)
    }

    func testQuickAccessWindowKeepsHistoryUntilDismissal() async throws {
        let coordinator = try makeCoordinator()
        let history = HistoryWindow(coordinator: coordinator)
        let window = openBehind(history)
        let quickAccess = QuickAccessWindow(
            result: CaptureResult(
                image: try makeImage(),
                mode: .area,
                captureRect: CGRect(x: 0, y: 0, width: 8, height: 6)
            ),
            settings: coordinator.settings,
            screen: try XCTUnwrap(NSScreen.main)
        )
        quickAccess.alphaValue = 0
        quickAccess.orderBack(nil)
        defer { quickAccess.close(); window.close() }
        history.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(window.isVisible)
        quickAccess.orderOut(nil)
        let closed = try await waitUntil { !window.isVisible && window.contentView == nil }
        XCTAssertTrue(closed)
    }

    func testMinimizingAndResigningReleaseEvenWhenHoverPreviewWasActive() async throws {
        let coordinator = try makeCoordinator()
        let history = HistoryWindow(coordinator: coordinator)
        let minimizedWindow = openBehind(history)
        defer { minimizedWindow.close() }
        history.model.isPreviewing = true
        history.windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification, object: minimizedWindow))
        let minimizedReleased = try await waitUntil(timeout: .seconds(2)) { minimizedWindow.contentView == nil }
        XCTAssertTrue(minimizedReleased)
        XCTAssertFalse(history.model.isPreviewing)

        let resignedWindow = openBehind(history)
        defer { resignedWindow.close() }
        history.model.isPreviewing = true
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        let resignedReleased = try await waitUntil(timeout: .seconds(2)) {
            !resignedWindow.isVisible && resignedWindow.contentView == nil
        }
        XCTAssertTrue(resignedReleased)
        XCTAssertFalse(history.model.isPreviewing)

        let editorSwitchWindow = openBehind(history)
        defer { editorSwitchWindow.close() }
        history.model.isPreviewing = true
        history.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: editorSwitchWindow))
        let editorSwitchReleased = try await waitUntil(timeout: .seconds(2)) {
            !editorSwitchWindow.isVisible && editorSwitchWindow.contentView == nil
        }
        XCTAssertTrue(editorSwitchReleased)
        XCTAssertFalse(history.model.isPreviewing)
    }

    func testHidingAppWithoutPendingClearReleasesContent() async throws {
        let coordinator = try makeCoordinator()
        let history = HistoryWindow(coordinator: coordinator)
        let window = openBehind(history)
        defer { window.close() }
        window.orderOut(nil)
        XCTAssertFalse(window.isVisible)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        let released = try await waitUntil(timeout: .seconds(2)) {
            window.contentView == nil && window.delegate == nil
        }
        XCTAssertTrue(released)
        let reopened = openBehind(history)
        defer { reopened.close() }
        XCTAssertFalse(window === reopened)
    }

    func testManualCloseAndHiddenWindowDuringUndoReleaseWhenClearFinishes() throws {
        let coordinator = try makeCoordinator()
        let history = HistoryWindow(coordinator: coordinator)
        let window = openBehind(history)
        history.model.hasPendingClear = true
        history.hide()
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(window === history.prepareWindow())
        history.model.hasPendingClear = false
        history.model.onClearFinished?()
        XCTAssertNil(window.contentView)
        XCTAssertFalse(window === history.prepareWindow())
        history.prepareWindow().close()

        let hiddenWindow = openBehind(history)
        history.model.hasPendingClear = true
        hiddenWindow.orderOut(nil)
        XCTAssertFalse(hiddenWindow.isVisible)
        history.model.hasPendingClear = false
        history.model.onClearFinished?()
        XCTAssertNil(hiddenWindow.contentView)
        XCTAssertNil(hiddenWindow.delegate)
        XCTAssertFalse(hiddenWindow === history.prepareWindow())
        history.prepareWindow().close()
    }

    func testDirectCloseClearsQuickLookDataSourceAndRejectsControl() throws {
        let coordinator = try makeCoordinator()
        let history = HistoryWindow(coordinator: coordinator)
        let window = openBehind(history)
        let panel = try XCTUnwrap(QLPreviewPanel.shared())
        panel.dataSource = window as? any QLPreviewPanelDataSource
        window.close()
        XCTAssertNil(window.contentView)
        XCTAssertFalse((panel.dataSource as AnyObject?) === window)
        XCTAssertFalse(window.acceptsPreviewPanelControl(panel))
        XCTAssertFalse(panel.isVisible)
    }
}
