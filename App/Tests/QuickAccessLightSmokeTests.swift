import AppKit
import CaptureKit
import SharedKit
import XCTest
@testable import Capso

@MainActor
final class QuickAccessLightSmokeTests: XCTestCase {
    override func tearDown() async throws {
        CaptureCardStack.shared.dismissAll()
        QuickAccessLightSmoke.resetTestingState()
        try await super.tearDown()
    }

    func testProfileScalesMonotonicallyFromOneToTwoToThreePlusCards() {
        let single = QuickAccessLightSmoke.Profile.forDismissedCount(1)
        let pair = QuickAccessLightSmoke.Profile.forDismissedCount(2)
        let triple = QuickAccessLightSmoke.Profile.forDismissedCount(3)
        let quint = QuickAccessLightSmoke.Profile.forDismissedCount(5)
        let capped = QuickAccessLightSmoke.Profile.forDismissedCount(9)

        // 1 card: delicate wisp without secondary outer aura or stack plume.
        XCTAssertEqual(single.outerDuration, 0)
        XCTAssertFalse(single.hasStackPlume)

        // 2 cards: fuller than 1 card with outer aura and shared stack veil.
        XCTAssertGreaterThan(pair.innerExpandX, single.innerExpandX)
        XCTAssertGreaterThan(pair.wispCountPerCard, single.wispCountPerCard)
        XCTAssertGreaterThan(pair.wispDuration, single.wispDuration)
        XCTAssertGreaterThan(pair.outerDuration, 0)
        XCTAssertTrue(pair.hasStackPlume)

        // 3+ cards: noticeably grander batch Light Smoke than 2 cards.
        XCTAssertGreaterThan(triple.innerExpandX, pair.innerExpandX)
        XCTAssertGreaterThan(triple.outerExpandX, pair.outerExpandX)
        XCTAssertGreaterThan(triple.wispCountPerCard, pair.wispCountPerCard)
        XCTAssertGreaterThan(triple.stackPlumeExpandX, pair.stackPlumeExpandX)
        XCTAssertGreaterThan(triple.stackPlumeWispCount, pair.stackPlumeWispCount)
        XCTAssertGreaterThan(triple.stackPlumeDuration, pair.stackPlumeDuration)

        // 5 cards scales slightly further than 3, then caps cleanly for larger counts.
        XCTAssertGreaterThan(quint.innerExpandX, triple.innerExpandX)
        XCTAssertEqual(capped.innerExpandX, quint.innerExpandX)
        XCTAssertEqual(capped.stackPlumeWispCount, quint.stackPlumeWispCount)
    }

    func testSingleCardCloseTriggersSubtleLightSmoke() throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            throw XCTSkip("Reduce Motion is enabled")
        }
        QuickAccessLightSmoke.resetTestingState()
        let (window, suiteName) = try makeCardWindow()
        defer {
            window.orderOut(nil)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        window.show()
        settleRunLoop(for: 0.5)
        XCTAssertTrue(window.isVisible)

        window.close()
        settleRunLoop(for: 0.05)

        XCTAssertEqual(
            QuickAccessLightSmoke.lastTriggeredProfileForTesting,
            QuickAccessLightSmoke.Profile.forDismissedCount(1)
        )
        XCTAssertEqual(QuickAccessLightSmoke.lastTriggeredCardCountForTesting, 1)
        XCTAssertGreaterThanOrEqual(QuickAccessLightSmoke.activeWindowCountForTesting, 1)

        // Hiding trays before a capture must clear lingering Light Smoke immediately.
        CaptureCardStack.shared.hideTrays()
        defer { CaptureCardStack.shared.unhideTrays() }
        XCTAssertEqual(QuickAccessLightSmoke.activeWindowCountForTesting, 0)
    }

    func testBatchDismissAllTriggersGrandCountScaledLightSmoke() throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            throw XCTSkip("Reduce Motion is enabled")
        }
        QuickAccessLightSmoke.resetTestingState()
        let suiteName = "QuickAccessLightSmokeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = false
        let coordinator = CaptureCoordinator(settings: settings)
        defer {
            coordinator.closeAllQuickAccess()
            settleRunLoop(for: 0.3)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let result = CaptureResult(
            image: try makeImage(),
            mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 320, height: 200)
        )
        for _ in 0..<3 {
            _ = coordinator.showQuickAccess(for: result, entryID: UUID(), autoUpload: false)
        }
        settleRunLoop(for: 0.55)

        XCTAssertTrue(CaptureCardStack.shared.dismissAll())
        settleRunLoop(for: 0.05)

        XCTAssertEqual(
            QuickAccessLightSmoke.lastTriggeredProfileForTesting,
            QuickAccessLightSmoke.Profile.forDismissedCount(3)
        )
        XCTAssertEqual(QuickAccessLightSmoke.lastTriggeredCardCountForTesting, 3)
        XCTAssertEqual(QuickAccessLightSmoke.activeWindowCountForTesting, 1)
    }

    func testTwoCardBatchDismissTriggersMediumLightSmoke() throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            throw XCTSkip("Reduce Motion is enabled")
        }
        QuickAccessLightSmoke.resetTestingState()
        let suiteName = "QuickAccessLightSmokeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = false
        let coordinator = CaptureCoordinator(settings: settings)
        defer {
            coordinator.closeAllQuickAccess()
            settleRunLoop(for: 0.3)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let result = CaptureResult(
            image: try makeImage(),
            mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 320, height: 200)
        )
        for _ in 0..<2 {
            _ = coordinator.showQuickAccess(for: result, entryID: UUID(), autoUpload: false)
        }
        settleRunLoop(for: 0.55)

        XCTAssertTrue(CaptureCardStack.shared.dismissAll())
        settleRunLoop(for: 0.05)

        XCTAssertEqual(
            QuickAccessLightSmoke.lastTriggeredProfileForTesting,
            QuickAccessLightSmoke.Profile.forDismissedCount(2)
        )
        XCTAssertEqual(QuickAccessLightSmoke.lastTriggeredCardCountForTesting, 2)
        XCTAssertEqual(QuickAccessLightSmoke.activeWindowCountForTesting, 1)
    }

    func testSingleCardCloseSkipsLightSmokeWhenDismissEffectDisabled() throws {
        QuickAccessLightSmoke.resetTestingState()
        let (window, suiteName) = try makeCardWindow(dismissEffectEnabled: false)
        defer {
            window.orderOut(nil)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        window.show()
        settleRunLoop(for: 0.5)
        XCTAssertTrue(window.isVisible)

        window.close()
        settleRunLoop(for: 0.05)

        XCTAssertNil(QuickAccessLightSmoke.lastTriggeredProfileForTesting)
        XCTAssertEqual(QuickAccessLightSmoke.lastTriggeredCardCountForTesting, 0)
        XCTAssertEqual(QuickAccessLightSmoke.activeWindowCountForTesting, 0)
    }

    func testBatchDismissAllSkipsLightSmokeWhenDismissEffectDisabled() throws {
        QuickAccessLightSmoke.resetTestingState()
        let suiteName = "QuickAccessLightSmokeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = false
        settings.quickAccessDismissEffectEnabled = false
        let coordinator = CaptureCoordinator(settings: settings)
        defer {
            coordinator.closeAllQuickAccess()
            settleRunLoop(for: 0.35)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let result = CaptureResult(
            image: try makeImage(),
            mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 320, height: 200)
        )
        for _ in 0..<2 {
            _ = coordinator.showQuickAccess(for: result, entryID: UUID(), autoUpload: false)
        }
        settleRunLoop(for: 0.55)

        XCTAssertTrue(CaptureCardStack.shared.dismissAll())
        settleRunLoop(for: 0.05)

        XCTAssertNil(QuickAccessLightSmoke.lastTriggeredProfileForTesting)
        XCTAssertEqual(QuickAccessLightSmoke.lastTriggeredCardCountForTesting, 0)
        XCTAssertEqual(QuickAccessLightSmoke.activeWindowCountForTesting, 0)
    }

    private func makeCardWindow(dismissEffectEnabled: Bool = true) throws -> (QuickAccessWindow, String) {
        let suiteName = "QuickAccessLightSmokeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = false
        settings.quickAccessDismissEffectEnabled = dismissEffectEnabled
        let result = CaptureResult(
            image: try makeImage(),
            mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 320, height: 200)
        )
        let window = QuickAccessWindow(
            result: result,
            settings: settings,
            screen: NSScreen.main,
            shareCoordinator: nil,
            autoUpload: false
        )
        return (window, suiteName)
    }

    private func makeImage(width: Int = 64, height: Int = 40) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(NSColor.systemBlue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    private func settleRunLoop(for duration: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(duration))
    }
}
