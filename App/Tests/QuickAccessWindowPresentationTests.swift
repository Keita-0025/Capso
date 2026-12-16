import AppKit
import CaptureKit
import Metal
import SharedKit
import SwiftUI
import XCTest
@testable import Capso

@MainActor
final class QuickAccessWindowPresentationTests: XCTestCase {
    func testLargeCaptureUsesBoundedThumbnailAndPreservesOriginalImage() throws {
        let original = try makeImage(width: 4096, height: 2048)
        let (window, suiteName) = try makeWindow(autoClose: false, image: original)
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let view = try XCTUnwrap(window.contentView as? NSHostingView<QuickAccessView>).rootView
        let thumbnail = try XCTUnwrap(view.thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let scale = max(2, window.targetScreen.backingScaleFactor)
        XCTAssertLessThanOrEqual(thumbnail.width, Int(268 * scale))
        XCTAssertLessThanOrEqual(thumbnail.height, Int(142 * scale))
        XCTAssertEqual(view.captureImage.width, 4096)
        XCTAssertEqual(view.captureImage.height, 2048)
    }

    func testPanoramicAndPortraitThumbnailsCropBeforeDownsampling() throws {
        for (width, height) in [(4096, 64), (64, 4096)] {
            let original = try makeImage(width: width, height: height)
            let (window, suiteName) = try makeWindow(autoClose: false, image: original)
            defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
            let view = try XCTUnwrap(window.contentView as? NSHostingView<QuickAccessView>).rootView
            // The display texture must match the card, rather than stretching
            // a downsampled panorama's few remaining rows to fill its height.
            XCTAssertEqual(view.thumbnail.size.width / view.thumbnail.size.height, 268.0 / 142.0, accuracy: 0.04)
            XCTAssertEqual(view.captureImage.width, width)
            XCTAssertEqual(view.captureImage.height, height)
        }
    }

    func testWindowUsesNonactivatingCrossSpaceOverlayConfiguration() throws {
        let (window, defaultsSuiteName) = try makeWindow(autoClose: false)
        defer {
            window.orderOut(nil)
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
        }

        XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel))
        XCTAssertEqual(window.level, .floating)
        XCTAssertFalse(window.hidesOnDeactivate)
        XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    func testCardBorderStartsPileDragWhilePhotoRemainsSingleCardSurface() throws {
        let (window, defaultsSuiteName) = try makeWindow(autoClose: false)
        defer {
            window.orderOut(nil)
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
        }

        let contentView = try XCTUnwrap(window.contentView)
        let grip = try XCTUnwrap(contentView.subviews.compactMap { $0 as? PileGripView }.first)

        XCTAssertFalse(window.isMovableByWindowBackground)
        let borderPoint = CGPoint(x: 5, y: contentView.bounds.midY)
        let photoPoint = CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
        XCTAssertTrue(grip.isPileDragTarget(at: borderPoint))
        XCTAssertFalse(grip.isPileDragTarget(at: photoPoint))
        XCTAssertIdentical(grip.hitTest(borderPoint), grip)
        XCTAssertNil(grip.hitTest(photoPoint))
    }

    func testShowPresentsVisibleKeyWindow() throws {
        let (window, defaultsSuiteName) = try makeWindow(autoClose: false)
        defer {
            window.orderOut(nil)
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
        }

        window.show()
        settleRunLoop(for: 0.4)

        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(window.isKeyWindow)
        settleRunLoop(for: 0.3)
        XCTAssertTrue(window.isVisible)
    }

    func testAutoCloseCallbackFiresOnlyAfterConfiguredInterval() throws {
        let (window, defaultsSuiteName) = try makeWindow(autoClose: true, interval: 1)
        defer {
            window.orderOut(nil)
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
        }
        var closeCount = 0
        window.onClose = { closeCount += 1 }

        window.show()
        settleRunLoop(for: 0.4)

        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(closeCount, 0)

        settleRunLoop(for: 0.8)

        XCTAssertEqual(closeCount, 1)
    }

    func testLockedCapturePilePausesAutoCloseUntilUnlocked() throws {
        let (window, defaultsSuiteName) = try makeWindow(autoClose: true, interval: 1)
        let stack = CaptureCardStack.shared
        defer {
            if stack.isLocked { stack.toggleLock() }
            stack.remove(window)
            window.orderOut(nil)
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
        }
        var closeCount = 0
        window.onClose = { closeCount += 1 }

        stack.add(window)
        window.show()
        stack.toggleLock()
        XCTAssertTrue(stack.isLocked)

        settleRunLoop(for: 1.2)

        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(closeCount, 0)

        stack.toggleLock()
        settleRunLoop(for: 1.2)

        XCTAssertFalse(stack.isLocked)
        XCTAssertEqual(closeCount, 1)
    }

    func testEvictionDuringEntranceStaysHiddenAndDoesNotRestartAutoClose() throws {
        let (window, defaultsSuiteName) = try makeWindow(autoClose: true, interval: 1)
        defer {
            window.orderOut(nil)
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
        }
        var closeCount = 0
        window.onClose = { closeCount += 1 }

        window.show(from: NSRect(x: 100, y: 100, width: 640, height: 480))
        window.slideOffLeftAndClose()
        settleRunLoop(for: 0.8)

        XCTAssertFalse(window.isVisible)
        settleRunLoop(for: 1.2)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(closeCount, 0)
    }

    func testRapidCapturesKeepOnlyFiveVisibleAndDismissiblePreviews() throws {
        let suiteName = "QuickAccessWindowPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = false
        let coordinator = CaptureCoordinator(settings: settings)
        let result = CaptureResult(
            image: try makeImage(),
            mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 640, height: 480)
        )
        var windows: [QuickAccessWindow] = []
        defer {
            windows.forEach { $0.orderOut(nil) }
            defaults.removePersistentDomain(forName: suiteName)
        }

        for _ in 0..<6 {
            windows.append(coordinator.showQuickAccess(
                for: result,
                entryID: UUID(),
                animationSourceFrame: result.captureRect
            ))
        }
        settleRunLoop(for: 0.8)

        XCTAssertFalse(windows[0].isVisible)
        XCTAssertEqual(windows.filter(\.isVisible).count, 5)

        windows.forEach { $0.onClose?() }
        settleRunLoop(for: 0.8)
        XCTAssertTrue(windows.allSatisfy { !$0.isVisible })
    }

    func testCloseAllDuringEntranceStaysClosed() throws {
        let suiteName = "QuickAccessWindowPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = false
        let coordinator = CaptureCoordinator(settings: settings)
        defer {
            coordinator.closeAllQuickAccess()
            settleRunLoop(for: 0.4)
            defaults.removePersistentDomain(forName: suiteName)
        }
        let result = CaptureResult(
            image: try makeImage(), mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 640, height: 480)
        )
        let window = coordinator.showQuickAccess(
            for: result, entryID: UUID(),
            animationSourceFrame: result.captureRect
        )

        coordinator.closeAllQuickAccess()
        settleRunLoop(for: 0.8)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(coordinator.hasQuickAccess)
    }

    func testDragEndingAfterCloseDoesNotRestorePanelOrRestartAutoDismiss() throws {
        let (window, suiteName) = try makeWindow(autoClose: true, interval: 1)
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        window.show()
        settleRunLoop(for: 0.6)
        var closeCount = 0
        window.onClose = { closeCount += 1 }
        let hostingView = try XCTUnwrap(window.contentView as? NSHostingView<QuickAccessView>)
        hostingView.rootView.onDragStarted()
        window.close()
        hostingView.rootView.onDragEnded(false)
        hostingView.rootView.onDragEnded(true)
        settleRunLoop(for: 1.2)

        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(window.alphaValue, 0)
        XCTAssertTrue(window.ignoresMouseEvents)
        XCTAssertEqual(closeCount, 0)
    }

    func testDroppedFileOutlivesTheCardThatClosesAfterTheDrop() throws {
        let fileURL = try dragFileURLAfterCardCloses { dragSource, _ in
            dragSource.onDragStarted()
            dragSource.onDragEnded(true)
        }
        defer { try? FileManager.default.removeItem(at: fileURL) }

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: fileURL.path),
            "The receiving app reads the dropped file after the drag ends"
        )
    }

    func testUndroppedFileIsRemovedWhenTheCardCloses() throws {
        let fileURL = try dragFileURLAfterCardCloses { dragSource, window in
            dragSource.onDragStarted()
            dragSource.onDragEnded(false)
            window.onClose?()
        }
        defer { try? FileManager.default.removeItem(at: fileURL) }

        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testClosingDuringEntranceDoesNotReappearAtAnimationCompletion() throws {
        let (window, suiteName) = try makeWindow(autoClose: false)
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        window.show(from: NSRect(x: 100, y: 100, width: 800, height: 600))
        window.close()
        settleRunLoop(for: 0.7)
        XCTAssertFalse(window.isVisible)
    }

    func testCloseDropsDownwardWithoutLeavingTargetScreen() throws {
        for position in QuickAccessPosition.allCases {
            let (window, suiteName) = try makeWindow(autoClose: false, position: position)
            defer {
                window.orderOut(nil)
                UserDefaults.standard.removePersistentDomain(forName: suiteName)
            }

            window.show()
            settleRunLoop(for: 0.6)
            let startFrame = window.frame
            let screenFrame = window.targetScreen.frame
            let contentLayer = try XCTUnwrap(window.contentView?.layer)

            window.close()
            settleRunLoop(for: 0.5)

            XCTAssertFalse(window.isVisible)
            XCTAssertGreaterThanOrEqual(window.frame.minX, screenFrame.minX)
            XCTAssertLessThanOrEqual(window.frame.maxX, screenFrame.maxX)
            XCTAssertGreaterThanOrEqual(window.frame.minY, screenFrame.minY)
            XCTAssertLessThanOrEqual(window.frame.maxY, screenFrame.maxY)
            XCTAssertLessThan(window.frame.minY, startFrame.minY)
            XCTAssertLessThan(window.frame.maxY, startFrame.maxY)
            XCTAssertLessThan(contentLayer.transform.m22, 1)
            XCTAssertEqual(window.frame.minX, startFrame.minX)
        }
    }

    func testCloseReturnsDraggedCardEntirelyToTargetScreen() throws {
        for position in QuickAccessPosition.allCases {
            let (window, suiteName) = try makeWindow(autoClose: false, position: position)
            defer {
                window.orderOut(nil)
                UserDefaults.standard.removePersistentDomain(forName: suiteName)
            }

            window.show()
            settleRunLoop(for: 0.6)
            let screenFrame = window.targetScreen.frame
            let draggedFrame = NSRect(
                x: screenFrame.maxX - window.frame.width / 2,
                y: screenFrame.maxY - window.frame.height / 2,
                width: window.frame.width,
                height: window.frame.height
            )
            window.setFrame(draggedFrame, display: false)

            window.close()
            settleRunLoop(for: 0.5)

            XCTAssertGreaterThanOrEqual(window.frame.minX, screenFrame.minX)
            XCTAssertLessThanOrEqual(window.frame.maxX, screenFrame.maxX)
            XCTAssertGreaterThanOrEqual(window.frame.minY, screenFrame.minY)
            XCTAssertLessThanOrEqual(window.frame.maxY, screenFrame.maxY)
        }
    }

    func testCaptureTemporarilyHidesAndRestoresQuickAccessCard() throws {
        let suiteName = "CaptureQuickAccessVisibilityTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = false
        let coordinator = CaptureCoordinator(settings: settings)
        let preview = coordinator.showQuickAccess(
            for: CaptureResult(
                image: try makeImage(),
                mode: .area,
                captureRect: CGRect(x: 0, y: 0, width: 8, height: 6)
            ),
            entryID: UUID()
        )
        defer {
            coordinator.closeAllQuickAccess()
            defaults.removePersistentDomain(forName: suiteName)
        }
        settleRunLoop(for: 0.5)
        XCTAssertTrue(preview.isVisible)

        let wasVisibleDuringCapture = coordinator.withQuickAccessHidden {
            preview.isVisible
        }

        XCTAssertFalse(wasVisibleDuringCapture)
        XCTAssertTrue(preview.isVisible, "The preview should return after capture sampling")
    }

    func testAsyncCaptureDoesNotRestoreQuickAccessCardClosedDuringCapture() async throws {
        let suiteName = "CaptureQuickAccessVisibilityTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = false
        let coordinator = CaptureCoordinator(settings: settings)
        let preview = coordinator.showQuickAccess(
            for: CaptureResult(
                image: try makeImage(),
                mode: .area,
                captureRect: CGRect(x: 0, y: 0, width: 8, height: 6)
            ),
            entryID: UUID()
        )
        defer {
            coordinator.closeAllQuickAccess()
            defaults.removePersistentDomain(forName: suiteName)
        }
        settleRunLoop(for: 0.5)
        XCTAssertTrue(preview.isVisible)

        try await coordinator.withQuickAccessHidden {
            await Task.yield()
            preview.onClose?()
        }

        XCTAssertFalse(coordinator.hasQuickAccess)
        XCTAssertFalse(preview.isVisible, "A card closed during async capture must not be restored")
    }

    func testTrayHitAreaCoversOuterFrameAndGapsWithHoverLiftHeadroom() throws {
        let suiteName = "QuickAccessWindowPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = false
        let coordinator = CaptureCoordinator(settings: settings)
        defer {
            coordinator.closeAllQuickAccess()
            settleRunLoop(for: 0.4)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let result = CaptureResult(
            image: try makeImage(),
            mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 640, height: 480)
        )
        let first = coordinator.showQuickAccess(for: result, entryID: UUID())
        let second = coordinator.showQuickAccess(for: result, entryID: UUID())
        settleRunLoop(for: 0.6)

        let tray = try XCTUnwrap(CaptureCardStack.shared.tray(on: first.targetScreen))
        let firstPhoto = CaptureCardStack.photoRect(of: first.stackFrame)
        let secondPhoto = CaptureCardStack.photoRect(of: second.stackFrame)

        XCTAssertFalse(tray.containsTrayHitPoint(CGPoint(x: firstPhoto.midX, y: firstPhoto.midY)))
        XCTAssertFalse(tray.containsTrayHitPoint(CGPoint(x: secondPhoto.midX, y: secondPhoto.midY)))
        // 2pt hover lift headroom above a photo stays outside the tray grab zone.
        XCTAssertFalse(tray.containsTrayHitPoint(CGPoint(x: firstPhoto.midX, y: firstPhoto.maxY + 2)))

        let gapPoint = CGPoint(x: firstPhoto.midX, y: (firstPhoto.maxY + secondPhoto.minY) / 2)
        XCTAssertTrue(tray.containsTrayHitPoint(gapPoint))
        XCTAssertTrue(tray.containsTrayHitPoint(CGPoint(x: tray.rect.minX - 6, y: tray.rect.midY)))
        XCTAssertFalse(tray.containsTrayHitPoint(CGPoint(x: tray.rect.minX - 60, y: tray.rect.midY)))
    }

    func testTrayHoverPausesAutoCloseAndLightsUpTray() throws {
        let suiteName = "QuickAccessWindowPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = true
        settings.quickAccessAutoCloseInterval = 1
        let coordinator = CaptureCoordinator(settings: settings)
        defer {
            coordinator.closeAllQuickAccess()
            settleRunLoop(for: 0.4)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let result = CaptureResult(
            image: try makeImage(),
            mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 640, height: 480)
        )
        let card = coordinator.showQuickAccess(for: result, entryID: UUID())
        settleRunLoop(for: 0.5)

        let tray = try XCTUnwrap(CaptureCardStack.shared.tray(on: card.targetScreen))
        let dummyGrip = NSView()
        let gripID = ObjectIdentifier(dummyGrip)
        CaptureCardStack.shared.setGripHovered(true, source: gripID, on: card.targetScreen.displayID)
        XCTAssertTrue(tray.isHovering)

        settleRunLoop(for: 1.2)
        XCTAssertTrue(card.isVisible, "Auto-close must wait while hovering the tray frame")

        CaptureCardStack.shared.setGripHovered(false, source: gripID, on: card.targetScreen.displayID)
        XCTAssertFalse(tray.isHovering)
        settleRunLoop(for: 1.4)
        XCTAssertFalse(coordinator.hasQuickAccess)
    }

    func testSingleClickOpensBorderlessCenteredPreviewAndDismissRestoresCard() throws {
        let suiteName = "QuickAccessWindowPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = true
        settings.quickAccessAutoCloseInterval = 1
        let coordinator = CaptureCoordinator(settings: settings)
        defer {
            coordinator.closeAllQuickAccess()
            settleRunLoop(for: 0.4)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let result = CaptureResult(
            image: try makeImage(width: 800, height: 600),
            mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 800, height: 600)
        )
        let card = coordinator.showQuickAccess(for: result, entryID: UUID())
        settleRunLoop(for: 0.5)

        let dragSource = try XCTUnwrap(dragSourceView(in: card))
        let onClick = try XCTUnwrap(dragSource.onClick, "Single click should trigger preview")
        onClick()
        settleRunLoop(for: 0.4)

        let preview = try XCTUnwrap(coordinator.activeQuickAccessPreviewWindowForTesting)
        XCTAssertTrue(preview.isVisible)
        XCTAssertTrue(preview.styleMask.contains(.borderless))
        XCTAssertFalse(preview.styleMask.contains(.titled))

        settleRunLoop(for: 1.2)
        XCTAssertTrue(card.isVisible)
        XCTAssertTrue(preview.isVisible)

        preview.dismiss()
        settleRunLoop(for: 0.4)
        XCTAssertNil(coordinator.activeQuickAccessPreviewWindowForTesting)
        XCTAssertTrue(card.isVisible)
    }

    func testCaptureHidesActiveQuickAccessPreviewImmediately() throws {
        let suiteName = "QuickAccessWindowPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = false
        let coordinator = CaptureCoordinator(settings: settings)
        defer {
            coordinator.closeAllQuickAccess()
            settleRunLoop(for: 0.4)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let result = CaptureResult(
            image: try makeImage(width: 640, height: 480),
            mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 640, height: 480)
        )
        let card = coordinator.showQuickAccess(for: result, entryID: UUID())
        settleRunLoop(for: 0.5)
        card.onPreview?()
        settleRunLoop(for: 0.4)
        XCTAssertNotNil(coordinator.activeQuickAccessPreviewWindowForTesting)

        let previewStillOpenDuringCapture = coordinator.withQuickAccessHidden {
            coordinator.activeQuickAccessPreviewWindowForTesting != nil
        }
        XCTAssertFalse(previewStillOpenDuringCapture)
    }

    func testPreviewPreservesAspectRatioForPanoramicCapture() throws {
        let screen = try XCTUnwrap(NSScreen.main)
        let panoramic = try makeImage(width: 400, height: 40)
        let preview = QuickAccessPreviewWindow(image: panoramic, anchorScreen: screen)
        defer { preview.closeImmediately() }

        let imageSize = preview.targetImageFrame.size
        XCTAssertEqual(imageSize.width / imageSize.height, 10.0, accuracy: 0.2)
    }

    func testLockingCardPileActivatesWhiteLightningAndUnlockStopsIt() throws {
        let suiteName = "QuickAccessWindowPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = false
        let coordinator = CaptureCoordinator(settings: settings)
        defer {
            if CaptureCardStack.shared.isLocked {
                CaptureCardStack.shared.toggleLock()
            }
            coordinator.closeAllQuickAccess()
            settleRunLoop(for: 0.4)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let result = CaptureResult(
            image: try makeImage(),
            mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 640, height: 480)
        )
        let card = coordinator.showQuickAccess(for: result, entryID: UUID())
        settleRunLoop(for: 0.5)

        let tray = try XCTUnwrap(CaptureCardStack.shared.tray(on: card.targetScreen))
        XCTAssertFalse(tray.isLocked)
        XCTAssertFalse(tray.isLightningActiveForTesting)

        CaptureCardStack.shared.toggleLock()
        XCTAssertTrue(tray.isLocked)
        XCTAssertTrue(tray.isLightningActiveForTesting)

        CaptureCardStack.shared.toggleLock()
        XCTAssertFalse(tray.isLocked)
        XCTAssertFalse(tray.isLightningActiveForTesting)
    }

    func testTraySmokeActivatesWithCardAndPausesOnHideAndClose() throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw XCTSkip("Metal device unavailable in this environment")
        }
        let suiteName = "QuickAccessWindowPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = false
        let coordinator = CaptureCoordinator(settings: settings)
        defer {
            coordinator.closeAllQuickAccess()
            settleRunLoop(for: 0.4)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let result = CaptureResult(
            image: try makeImage(),
            mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 640, height: 480)
        )
        let card = coordinator.showQuickAccess(for: result, entryID: UUID())
        settleRunLoop(for: 0.5)

        let tray = try XCTUnwrap(CaptureCardStack.shared.tray(on: card.targetScreen))
        XCTAssertTrue(tray.isSmokeActiveForTesting)

        tray.hide()
        XCTAssertFalse(tray.isSmokeActiveForTesting)

        tray.unhide()
        XCTAssertTrue(tray.isSmokeActiveForTesting)

        coordinator.closeAllQuickAccess()
        settleRunLoop(for: 0.5)
        XCTAssertFalse(tray.isSmokeActiveForTesting)
    }

    func testTraySmokeRespectsSettingAndUpdatesLiveOnToggle() throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw XCTSkip("Metal device unavailable in this environment")
        }
        let suiteName = "QuickAccessWindowPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = false
        settings.quickAccessTraySmokeEnabled = false
        let coordinator = CaptureCoordinator(settings: settings)
        defer {
            coordinator.closeAllQuickAccess()
            settleRunLoop(for: 0.4)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let result = CaptureResult(
            image: try makeImage(),
            mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 640, height: 480)
        )
        let card = coordinator.showQuickAccess(for: result, entryID: UUID())
        settleRunLoop(for: 0.5)

        let tray = try XCTUnwrap(CaptureCardStack.shared.tray(on: card.targetScreen))
        XCTAssertFalse(tray.isSmokeActiveForTesting)

        tray.hide()
        tray.unhide()
        XCTAssertFalse(tray.isSmokeActiveForTesting)

        settings.quickAccessTraySmokeEnabled = true
        settleRunLoop(for: 0.05)
        XCTAssertTrue(tray.isSmokeActiveForTesting)

        settings.quickAccessTraySmokeEnabled = false
        settleRunLoop(for: 0.05)
        XCTAssertFalse(tray.isSmokeActiveForTesting)
    }

    func testTraySmokeAnimatesAndExpandsToSurroundMultiCardStack() throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw XCTSkip("Metal device unavailable in this environment")
        }
        let suiteName = "QuickAccessWindowPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = false
        let coordinator = CaptureCoordinator(settings: settings)
        defer {
            coordinator.closeAllQuickAccess()
            settleRunLoop(for: 0.4)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let result = CaptureResult(
            image: try makeImage(),
            mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 640, height: 480)
        )

        let first = coordinator.showQuickAccess(for: result, entryID: UUID())
        settleRunLoop(for: 0.65)
        let tray = try XCTUnwrap(CaptureCardStack.shared.tray(on: first.targetScreen))
        XCTAssertTrue(tray.isSmokeActiveForTesting)
        XCTAssertTrue(tray.isSmokeAnimatingForTesting)
        let singleCardSmokeFrame = try XCTUnwrap(tray.smokeLayerFrameForTesting)

        _ = coordinator.showQuickAccess(for: result, entryID: UUID())
        _ = coordinator.showQuickAccess(for: result, entryID: UUID())
        settleRunLoop(for: 0.75)

        XCTAssertTrue(tray.isSmokeAnimatingForTesting)
        let multiCardSmokeFrame = try XCTUnwrap(tray.smokeLayerFrameForTesting)
        let localTrayRect = tray.rect.offsetBy(dx: -tray.screenFrame.minX, dy: -tray.screenFrame.minY)
        let expectedFrame = localTrayRect
            .insetBy(dx: -CardTraySmokeLayer.bleedMargin, dy: -CardTraySmokeLayer.bleedMargin)
            .integral

        XCTAssertGreaterThan(multiCardSmokeFrame.height, singleCardSmokeFrame.height + 100)
        XCTAssertEqual(multiCardSmokeFrame.minX, expectedFrame.minX, accuracy: 2)
        XCTAssertEqual(multiCardSmokeFrame.minY, expectedFrame.minY, accuracy: 2)
        XCTAssertEqual(multiCardSmokeFrame.width, expectedFrame.width, accuracy: 2)
        XCTAssertEqual(multiCardSmokeFrame.height, expectedFrame.height, accuracy: 2)
    }
    func testLockedPileClosesDroppedCardsOneByOneWhilePausingAutoCloseForRemainingCards() async throws {
        CaptureCardStack.shared.dismissAll()
        let suiteName = "QuickAccessWindowPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = true
        settings.quickAccessAutoCloseInterval = 1
        settings.quickAccessCloseAfterDrag = true
        let coordinator = CaptureCoordinator(settings: settings)
        defer {
            if CaptureCardStack.shared.isLocked {
                CaptureCardStack.shared.toggleLock()
            }
            coordinator.closeAllQuickAccess()
            settleRunLoop(for: 0.4)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let result = CaptureResult(
            image: try makeImage(),
            mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 640, height: 480)
        )
        let first = coordinator.showQuickAccess(for: result, entryID: UUID())
        let second = coordinator.showQuickAccess(for: result, entryID: UUID())
        settleRunLoop(for: 0.5)

        CaptureCardStack.shared.toggleLock()
        XCTAssertTrue(CaptureCardStack.shared.isLocked)

        let firstDrag = try XCTUnwrap(dragSourceView(in: first))
        let firstURL = firstDrag.fileURLProvider()
        defer { if let firstURL { try? FileManager.default.removeItem(at: firstURL) } }
        firstDrag.onDragStarted()
        firstDrag.onDragEnded(true)

        XCTAssertFalse(CaptureCardStack.shared.contains(first))
        XCTAssertTrue(CaptureCardStack.shared.contains(second))
        XCTAssertTrue(CaptureCardStack.shared.isLocked)

        // Remaining card stays locked against auto-close timeout.
        settleRunLoop(for: 1.2)
        XCTAssertTrue(CaptureCardStack.shared.contains(second))
        XCTAssertTrue(second.isVisible)

        let secondDrag = try XCTUnwrap(dragSourceView(in: second))
        let secondURL = secondDrag.fileURLProvider()
        defer { if let secondURL { try? FileManager.default.removeItem(at: secondURL) } }
        secondDrag.onDragStarted()
        secondDrag.onDragEnded(true)

        XCTAssertFalse(CaptureCardStack.shared.contains(second))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertFalse(CaptureCardStack.shared.isLocked)
    }

    func testLockedPileDropClosesScreenshotAndRecordingCardsAndResetsLock() async throws {
        CaptureCardStack.shared.dismissAll()
        let suiteName = "QuickAccessWindowPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = false
        settings.quickAccessCloseAfterDrag = true
        let coordinator = CaptureCoordinator(settings: settings)
        let recordingWindow = RecordingPreviewWindow(
            thumbnail: nil,
            duration: "0:01",
            state: RecordingPreviewState(),
            settings: settings
        )
        recordingWindow.onClose = { [weak recordingWindow] in recordingWindow?.close() }
        defer {
            if CaptureCardStack.shared.isLocked {
                CaptureCardStack.shared.toggleLock()
            }
            coordinator.closeAllQuickAccess()
            recordingWindow.close()
            settleRunLoop(for: 0.4)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let result = CaptureResult(
            image: try makeImage(),
            mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 640, height: 480)
        )
        let screenshotCard = coordinator.showQuickAccess(for: result, entryID: UUID())
        CaptureCardStack.shared.add(recordingWindow)
        recordingWindow.show()
        settleRunLoop(for: 0.5)

        CaptureCardStack.shared.toggleLock()
        XCTAssertTrue(CaptureCardStack.shared.isLocked)

        screenshotCard.beginPileDrag()
        recordingWindow.beginPileDrag()
        screenshotCard.endPileDrag(dropped: true)
        recordingWindow.endPileDrag(dropped: true)

        XCTAssertFalse(CaptureCardStack.shared.contains(screenshotCard))
        XCTAssertFalse(CaptureCardStack.shared.contains(recordingWindow))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertFalse(CaptureCardStack.shared.isLocked)
    }

    private func makeWindow(
        autoClose: Bool,
        interval: Int = 5,
        position: QuickAccessPosition = .bottomRight,
        image: CGImage? = nil
    ) throws -> (QuickAccessWindow, String) {
        let suiteName = "QuickAccessWindowPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = autoClose
        settings.quickAccessAutoCloseInterval = interval
        settings.quickAccessPosition = position

        return (QuickAccessWindow(
            result: CaptureResult(
                image: try image ?? makeImage(),
                mode: .area,
                captureRect: CGRect(x: 0, y: 0, width: 8, height: 6)
            ),
            settings: settings,
            screen: try XCTUnwrap(NSScreen.main)
        ), suiteName)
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

    /// Shows a card the way the app does, so closing it releases the window and tears down its view.
    private func dragFileURLAfterCardCloses(
        _ interact: (DragSourceNSView, QuickAccessWindow) -> Void
    ) throws -> URL {
        let suiteName = "QuickAccessWindowPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        settings.quickAccessAutoClose = false
        let coordinator = CaptureCoordinator(settings: settings)
        let result = CaptureResult(
            image: try makeImage(),
            mode: .area,
            captureRect: CGRect(x: 100, y: 100, width: 640, height: 480)
        )
        weak var closedWindow: QuickAccessWindow?

        let fileURL = try autoreleasepool {
            let window = coordinator.showQuickAccess(for: result, entryID: UUID())
            closedWindow = window
            settleRunLoop(for: 0.8)
            let dragSource = try XCTUnwrap(dragSourceView(in: window))
            let fileURL = try XCTUnwrap(dragSource.fileURLProvider())
            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
            interact(dragSource, window)
            return fileURL
        }
        settleRunLoop(for: 1.2)

        XCTAssertFalse(coordinator.hasQuickAccess)
        XCTAssertNil(closedWindow)
        return fileURL
    }

    private func dragSourceView(in window: NSWindow) -> DragSourceNSView? {
        var pending = window.contentView.map { [$0] } ?? []
        while let view = pending.popLast() {
            if let dragSource = view as? DragSourceNSView { return dragSource }
            pending.append(contentsOf: view.subviews)
        }
        return nil
    }

    private func settleRunLoop(for interval: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(interval))
    }
}

@MainActor
final class HistoryWindowShortcutToggleTests: XCTestCase {
    func testToggleShowsHidesAndShowsTheSameHistoryWindow() throws {
        let suiteName = "HistoryWindowShortcutToggleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let coordinator = HistoryCoordinator(settings: AppSettings(defaults: defaults))
        defer {
            if coordinator.isWindowVisibleForTesting {
                coordinator.toggleWindow()
            }
            defaults.removePersistentDomain(forName: suiteName)
        }

        coordinator.toggleWindow()
        XCTAssertTrue(coordinator.isWindowVisibleForTesting)

        coordinator.toggleWindow()
        XCTAssertFalse(coordinator.isWindowVisibleForTesting)

        coordinator.toggleWindow()
        XCTAssertTrue(coordinator.isWindowVisibleForTesting)
    }

    func testHistoryAndPreferencesAreMutuallyExclusive() throws {
        let suiteName = "HistoryPreferencesExclusivityTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let settings = AppSettings(defaults: defaults)
        let historyCoordinator = HistoryCoordinator(settings: settings)
        let preferencesWindow = PreferencesWindow(
            settings: settings,
            permissionManager: PermissionManager()
        )
        AppDelegate.bindHistoryAndPreferencesExclusivity(
            historyCoordinator: historyCoordinator,
            preferencesWindow: preferencesWindow
        )
        defer {
            historyCoordinator.hideWindow()
            preferencesWindow.hide()
            defaults.removePersistentDomain(forName: suiteName)
        }

        // Open History via shortcut toggle -> only History is visible.
        historyCoordinator.toggleWindow()
        XCTAssertTrue(historyCoordinator.isWindowVisibleForTesting)
        XCTAssertFalse(preferencesWindow.isVisibleForTesting)

        // Open Preferences -> History is hidden so both never stack or resurface together.
        preferencesWindow.show()
        XCTAssertFalse(historyCoordinator.isWindowVisibleForTesting)
        XCTAssertTrue(preferencesWindow.isVisibleForTesting)

        // Reopen existing History via shortcut toggle -> Preferences is hidden.
        historyCoordinator.toggleWindow()
        XCTAssertTrue(historyCoordinator.isWindowVisibleForTesting)
        XCTAssertFalse(preferencesWindow.isVisibleForTesting)

        // Open Preferences to a specific tab -> History is hidden again.
        preferencesWindow.show(tab: .shortcuts)
        XCTAssertFalse(historyCoordinator.isWindowVisibleForTesting)
        XCTAssertTrue(preferencesWindow.isVisibleForTesting)

        // Open History via showWindow() (menu bar / automation URL) -> Preferences is hidden.
        historyCoordinator.showWindow()
        XCTAssertTrue(historyCoordinator.isWindowVisibleForTesting)
        XCTAssertFalse(preferencesWindow.isVisibleForTesting)

        // Toggling History off leaves both hidden.
        historyCoordinator.toggleWindow()
        XCTAssertFalse(historyCoordinator.isWindowVisibleForTesting)
        XCTAssertFalse(preferencesWindow.isVisibleForTesting)
    }
}
