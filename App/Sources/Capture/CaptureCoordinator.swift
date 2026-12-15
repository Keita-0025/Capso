// App/Sources/Capture/CaptureCoordinator.swift
import AppKit
import CoreImage
import Observation
import AnnotationKit
import CaptureKit
import SharedKit

@MainActor
@Observable
final class CaptureCoordinator {
    private let settings: AppSettings
    private var overlayWindows: [CaptureOverlayWindow] = []
    private var isSelectionFlowStarting = false
    private var pendingSelectionWorkItem: DispatchWorkItem?
    /// Stack of active preview windows:
    /// - `[0]` is the OLDEST preview, anchored at the bottom-left primary slot
    /// - `[N]` is the NEWEST preview, sitting at the top of the visual stack
    private var quickAccessWindows: [QuickAccessWindow] = []
    private var quickAccessPreviewWindow: QuickAccessPreviewWindow?
    private weak var previewedQuickAccessWindow: QuickAccessWindow?
    /// Prevents a click on the already-previewed card from immediately reopening
    /// the preview after the local mouseDown monitor dismissed it.
    private var suppressedPreviewClickTarget: ObjectIdentifier?
    private var suppressedClickMonitors: [Any] = []
    var activeQuickAccessPreviewWindowForTesting: QuickAccessPreviewWindow? { quickAccessPreviewWindow }
    private(set) var annotationWindow: AnnotationEditorWindow?
    /// Opaque freeze-screen windows (one per display) that replace the live desktop
    private var freezeWindows: [NSWindow] = []
    private var scrollCaptureController: ScrollCaptureController?
    private var scrollCaptureOverlay: ScrollCaptureOverlay?
    private var toastWindow: ToastWindow?

    private var capturesInFlight = 0

    var keepsHistoryOpen: Bool {
        capturesInFlight > 0 || isCaptureSelectionActive || !freezeWindows.isEmpty || scrollCaptureOverlay != nil
            || scrollCaptureController != nil || hasQuickAccess || quickAccessPreviewWindow?.isVisible == true
    }

    var isCaptureSelectionActive: Bool {
        isSelectionFlowStarting || !overlayWindows.isEmpty
    }

    var lastCaptureResult: CaptureResult?
    var recordingCoordinator: RecordingCoordinator?
    var historyCoordinator: HistoryCoordinator?

    private var pendingSourceApplication: SourceApplication?

    private struct SourceApplication: Sendable {
        let name: String?
        let bundleIdentifier: String?
    }

    init(settings: AppSettings) {
        self.settings = settings
    }

    private func rememberSourceApplication() {
        pendingSourceApplication = currentSourceApplication()
    }

    private func currentSourceApplication() -> SourceApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        if app.bundleIdentifier == Bundle.main.bundleIdentifier {
            return nil
        }

        let name = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let bundleIdentifier = app.bundleIdentifier
        guard !(name?.isEmpty ?? true) || bundleIdentifier != nil else { return nil }
        return SourceApplication(name: name, bundleIdentifier: bundleIdentifier)
    }

    private func captureResultWithPendingSource(_ result: CaptureResult) -> CaptureResult {
        defer { pendingSourceApplication = nil }
        guard let source = pendingSourceApplication,
              result.appName == nil || result.appBundleIdentifier == nil else {
            return result
        }

        return CaptureResult(
            image: result.image,
            mode: result.mode,
            captureRect: result.captureRect,
            windowName: result.windowName,
            appName: result.appName ?? source.name,
            appBundleIdentifier: result.appBundleIdentifier ?? source.bundleIdentifier,
            timestamp: result.timestamp,
            displayID: result.displayID
        )
    }

    func captureArea() {
        guard !isCaptureSelectionActive else { return }
        isSelectionFlowStarting = true
        rememberSourceApplication()
        // Always freeze the screen first, then show the selection overlay on top
        // of the frozen backdrop so open menus/popovers remain captured.
        scheduleSelectionStart { [weak self] in
            self?.showFrozenOverlay()
        }
    }

    private func scheduleSelectionStart(_ action: @escaping () -> Void) {
        pendingSelectionWorkItem?.cancel()
        let workItem = DispatchWorkItem(block: action)
        pendingSelectionWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: workItem)
    }

    func captureFullscreen() {
        rememberSourceApplication()
        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first { $0.frame.contains(mouseLocation) }
            ?? NSScreen.main
        let displayID = targetScreen?.displayID ?? CGMainDisplayID()

        if let image = withQuickAccessHidden({ Self.syncCaptureDisplay(displayID) }) {
            let fullScreenRect = CGRect(origin: .zero, size: targetScreen?.frame.size ?? .zero)
            let outputImage = targetScreen.flatMap {
                cursorCompositedIfNeeded(on: image, selectionRect: fullScreenRect, screen: $0)
            } ?? image
            let result = CaptureResult(
                image: outputImage,
                mode: .fullscreen,
                captureRect: CGDisplayBounds(displayID),
                displayID: displayID
            )
            handleCaptureResult(result)
            return
        }

        capturesInFlight += 1
        Task {
            defer { capturesInFlight -= 1 }
            do {
                let result = try await self.withQuickAccessHidden {
                    try await ScreenCaptureManager.captureFullscreen(
                        displayID: displayID,
                        showsCursor: self.settings.screenshotShowsCursor
                    )
                }
                handleCaptureResult(result)
            } catch {
                print("Fullscreen capture failed: \(error)")
            }
        }
    }

    func captureScrolling() {
        guard !isCaptureSelectionActive else { return }
        isSelectionFlowStarting = true
        rememberSourceApplication()
        scheduleSelectionStart { [weak self] in
            self?.showFrozenOverlay { rect, screen in
                self?.startScrollingCapture(rect: rect, screen: screen)
            }
        }
    }

    private func showOverlay(areaSelected: ((CGRect, NSScreen) -> Void)? = nil) {
        dismissOverlay()
        for screen in NSScreen.screens {
            let overlay = CaptureOverlayWindow(
                screen: screen,
                settings: settings,
                handlesGlobalKeyEvents: overlayWindows.isEmpty
            )
            overlay.onAreaSelected = { [weak self] rect, screen in
                self?.dismissOverlay()
                if let areaSelected {
                    areaSelected(rect, screen)
                } else {
                    self?.performAreaCapture(rect: rect, screen: screen)
                }
            }
            overlay.onCancelled = { [weak self] in
                self?.pendingSourceApplication = nil
                self?.dismissOverlay()
            }
            hideFromRecordingIfNeeded(overlay)
            overlay.activate(mode: .area)
            overlayWindows.append(overlay)
        }
    }

    private func showFrozenOverlay(areaSelected: ((CGRect, NSScreen) -> Void)? = nil) {
        dismissOverlay(notifyingCaptureEnd: false)

        let frozenScreens = captureFrozenScreens()
        NotificationCenter.default.post(name: .capsoCaptureDidFreezeDesktop, object: nil)
        guard !frozenScreens.isEmpty else {
            showOverlay(areaSelected: areaSelected)
            return
        }

        showFreezeWindows(frozenScreens)

        for (screen, frozenImage) in frozenScreens {
            let overlay = CaptureOverlayWindow(
                screen: screen,
                settings: settings,
                handlesGlobalKeyEvents: overlayWindows.isEmpty
            )
            overlay.onAreaSelected = { [weak self] rect, screen in
                guard let self else { return }
                self.dismissOverlay()
                if let areaSelected {
                    areaSelected(rect, screen)
                } else if let result = self.frozenAreaResult(rect: rect, screen: screen, frozenImage: frozenImage) {
                    Self.flashSelection(rect, on: screen)
                    self.handleCaptureResult(result)
                }
            }
            overlay.onCancelled = { [weak self] in
                self?.pendingSourceApplication = nil
                self?.dismissOverlay()
            }
            hideFromRecordingIfNeeded(overlay)
            overlay.activate(mode: .area)
            overlayWindows.append(overlay)
        }
    }

    private func captureFrozenScreens() -> [(NSScreen, CGImage)] {
        withQuickAccessHidden {
            NSScreen.screens.compactMap { screen in
                guard let image = Self.syncCaptureDisplay(screen.displayID) else { return nil }
                return (screen, image)
            }
        }
    }

    /// Quick Access previews show the preceding capture and must be absent
    /// from any new screenshot. Hide only visible cards for the sampling
    /// interval, then restore them immediately.
    func withQuickAccessHidden<T>(_ operation: () throws -> T) rethrows -> T {
        SelectionFlash.dismissAll()
        quickAccessPreviewWindow?.closeImmediately()
        CaptureCardStack.shared.hideTrays()
        defer { CaptureCardStack.shared.unhideTrays() }
        let visibleWindows = quickAccessWindows.filter(\.isVisible)
        guard !visibleWindows.isEmpty else {
            CATransaction.flush()
            return try operation()
        }
        hideQuickAccessWindowsImmediately(visibleWindows)
        CATransaction.flush()
        Thread.sleep(forTimeInterval: 1.0 / 60.0)
        defer { visibleWindows.forEach { $0.orderFrontRegardless() } }
        return try operation()
    }

    func withQuickAccessHidden<T>(_ operation: @MainActor () async throws -> T) async rethrows -> T {
        capturesInFlight += 1
        defer { capturesInFlight -= 1 }
        SelectionFlash.dismissAll()
        quickAccessPreviewWindow?.closeImmediately()
        CaptureCardStack.shared.hideTrays()
        defer { CaptureCardStack.shared.unhideTrays() }
        let visibleWindows = quickAccessWindows.filter(\.isVisible)
        guard !visibleWindows.isEmpty else {
            CATransaction.flush()
            return try await operation()
        }
        hideQuickAccessWindowsImmediately(visibleWindows)
        CATransaction.flush()
        try? await Task.sleep(for: .milliseconds(20))
        defer {
            visibleWindows
                .filter { window in quickAccessWindows.contains { $0 === window } }
                .forEach { $0.orderFrontRegardless() }
        }
        return try await operation()
    }

    private func hideQuickAccessWindowsImmediately(_ windows: [QuickAccessWindow]) {
        windows.forEach { window in
            let animationBehavior = window.animationBehavior
            window.animationBehavior = .none
            window.orderOut(nil)
            window.animationBehavior = animationBehavior
        }
    }

    /// A screenshot taken while recording keeps its own windows (frozen
    /// desktop, selection, card) out of the video.
    private func hideFromRecordingIfNeeded(_ window: NSWindow) {
        if recordingCoordinator?.isRecordingInProgress == true {
            window.sharingType = .none
        }
    }

    /// ESC during a recording is caught globally to discard it. While a
    /// screenshot is being taken, it cancels that screenshot instead, and
    /// on a focused screenshot card it closes the card. Returns true when
    /// ESC was used here.
    func handleEscapeDuringRecording() -> Bool {
        if isSelectionFlowStarting || !overlayWindows.isEmpty {
            pendingSourceApplication = nil
            dismissOverlay()
            return true
        }
        if let card = NSApp.keyWindow as? QuickAccessWindow,
           quickAccessWindows.contains(where: { $0 === card }) {
            card.onClose?()
            return true
        }
        return false
    }

    private func showFreezeWindows(_ frozenScreens: [(NSScreen, CGImage)]) {
        for (screen, frozenImage) in frozenScreens {
            let freezeWin = NSWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            freezeWin.level = .screenSaver - 1
            freezeWin.isOpaque = true
            freezeWin.hasShadow = false
            freezeWin.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            freezeWin.hidesOnDeactivate = false

            let imageView = NSImageView(frame: NSRect(origin: .zero, size: screen.frame.size))
            imageView.image = NSImage(cgImage: frozenImage, size: screen.frame.size)
            imageView.imageScaling = .scaleAxesIndependently
            freezeWin.contentView = imageView
            hideFromRecordingIfNeeded(freezeWin)
            freezeWin.orderFrontRegardless()
            freezeWindows.append(freezeWin)
        }
    }

    private func dismissOverlay(notifyingCaptureEnd: Bool = true) {
        pendingSelectionWorkItem?.cancel()
        pendingSelectionWorkItem = nil
        isSelectionFlowStarting = false
        dismissSelectionOverlays()
        dismissFreezeWindows()
        if notifyingCaptureEnd {
            NotificationCenter.default.post(name: .capsoCaptureDidEnd, object: nil)
        }
    }

    private func dismissSelectionOverlays() {
        for window in overlayWindows {
            window.deactivate()
        }
        overlayWindows.removeAll()
    }

    private func dismissFreezeWindows() {
        freezeWindows.forEach { $0.orderOut(nil) }
        freezeWindows.removeAll()
    }

    // MARK: - Scrolling Capture

    private var scrollCaptureRect: CGRect = .zero
    private var scrollCaptureDisplayID: CGDirectDisplayID = 0

    private func startScrollingCapture(rect: CGRect, screen: NSScreen) {
        let screenFrame = screen.frame
        let clampedSelection = ScrollCaptureGeometry.clampedScreenLocalSelection(
            selectionRect: rect,
            screenFrame: screenFrame,
            visibleFrame: screen.visibleFrame
        )
        guard !clampedSelection.isNull,
              clampedSelection.width >= 2,
              clampedSelection.height >= 2 else {
            return
        }

        scrollCaptureRect = ScrollCaptureGeometry.topLeftCaptureRect(
            screenLocalSelection: clampedSelection,
            screenHeight: screenFrame.height
        )
        scrollCaptureDisplayID = screen.displayID

        let overlay = ScrollCaptureOverlay()
        self.scrollCaptureOverlay = overlay

        overlay.onStart = { [weak self] in
            self?.beginScrollingCaptureLoop()
        }
        overlay.onDone = { [weak self] in
            self?.finishScrollingCapture()
        }
        overlay.onCancel = { [weak self] in
            self?.cancelScrollingCapture()
        }

        overlay.show(selectionRect: clampedSelection, screen: screen)
    }

    private func beginScrollingCaptureLoop() {
        let captureRect = scrollCaptureRect
        let displayID = scrollCaptureDisplayID

        let config = ScrollCaptureConfig(
            captureRect: captureRect,
            displayID: displayID,
            mode: .manual
        )
        let controller = ScrollCaptureController(config: config)
        self.scrollCaptureController = controller

        scrollCaptureOverlay?.setCapturing(true)

        controller.start(
            onProgress: { [weak self] progress in
                Task { @MainActor in
                    if let mergedImage = controller.currentMergedImage {
                        self?.scrollCaptureOverlay?.updatePreview(
                            image: mergedImage,
                            height: progress.currentHeight,
                            frameCount: progress.frameCount
                        )
                    }
                }
            },
            onComplete: { [weak self] image in
                Task { @MainActor in
                    self?.scrollCaptureOverlay?.close()
                    self?.scrollCaptureOverlay = nil
                    self?.scrollCaptureController = nil

                    if let image {
                        let result = CaptureResult(
                            image: image,
                            mode: .scrolling,
                            captureRect: captureRect,
                            displayID: displayID
                        )
                        self?.handleCaptureResult(result)
                    }
                }
            }
        )
    }

    private func finishScrollingCapture() {
        scrollCaptureController?.stop()
    }

    private func cancelScrollingCapture() {
        scrollCaptureController?.stop()
        scrollCaptureOverlay?.close()
        scrollCaptureOverlay = nil
        scrollCaptureController = nil
    }

    /// Runs light round the chosen area. `rect` is in the overlay's
    /// coordinates for `screen` (bottom-left origin).
    private static func flashSelection(_ rect: CGRect, on screen: NSScreen) {
        SelectionFlash.show(around: rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY))
    }

    private func performAreaCapture(rect: CGRect, screen: NSScreen) {
        capturesInFlight += 1
        Task {
            defer { capturesInFlight -= 1 }
            do {
                let screenFrame = screen.frame
                let screenRect = CGRect(
                    x: rect.origin.x,
                    y: screenFrame.height - rect.origin.y - rect.height,
                    width: rect.width,
                    height: rect.height
                )
                let displayID = screen.displayID
                let result = try await self.withQuickAccessHidden {
                    try await ScreenCaptureManager.captureArea(
                        rect: screenRect,
                        displayID: displayID,
                        showsCursor: self.settings.screenshotShowsCursor
                    )
                }
                Self.flashSelection(rect, on: screen)
                handleCaptureResult(result)
            } catch {
                print("Area capture failed: \(error)")
            }
        }
    }

    private func frozenAreaResult(
        rect: CGRect,
        screen: NSScreen,
        frozenImage: CGImage
    ) -> CaptureResult? {
        let cropRect = CaptureDisplayGeometry.frozenImageCropRect(
            screenLocalRect: rect,
            screenSize: screen.frame.size,
            imageSize: CGSize(width: frozenImage.width, height: frozenImage.height)
        )
        guard !cropRect.isEmpty,
              let cropped = frozenImage.cropping(to: cropRect) else {
            return nil
        }

        let captureRect = CGRect(
            x: rect.origin.x,
            y: screen.frame.height - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
        let image = cursorCompositedIfNeeded(
            on: cropped,
            selectionRect: rect,
            screen: screen
        ) ?? cropped

        return CaptureResult(
            image: image,
            mode: .area,
            captureRect: captureRect,
            displayID: screen.displayID
        )
    }

    private func cursorCompositedIfNeeded(
        on image: CGImage,
        selectionRect: CGRect,
        screen: NSScreen
    ) -> CGImage? {
        guard settings.screenshotShowsCursor else { return image }

        let mouseLocation = NSEvent.mouseLocation
        guard screen.frame.contains(mouseLocation) else { return image }

        let screenLocalMouse = CGPoint(
            x: mouseLocation.x - screen.frame.minX,
            y: mouseLocation.y - screen.frame.minY
        )
        guard selectionRect.contains(screenLocalMouse) else { return image }

        return Self.compositeCursor(
            on: image,
            cursorLocation: screenLocalMouse,
            selectionRect: selectionRect
        )
    }

    private static func compositeCursor(
        on image: CGImage,
        cursorLocation: CGPoint,
        selectionRect: CGRect
    ) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0, selectionRect.width > 0, selectionRect.height > 0 else {
            return nil
        }

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let canvasRect = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(image, in: canvasRect)

        let cursor = NSCursor.arrow
        var cursorImageRect = NSRect(origin: .zero, size: cursor.image.size)
        guard let cursorImage = cursor.image.cgImage(
            forProposedRect: &cursorImageRect,
            context: nil,
            hints: nil
        ) else {
            return context.makeImage()
        }

        let scaleX = CGFloat(width) / selectionRect.width
        let scaleY = CGFloat(height) / selectionRect.height
        let cursorSize = cursor.image.size
        let cursorWidth = cursorSize.width * scaleX
        let cursorHeight = cursorSize.height * scaleY
        let pointX = (cursorLocation.x - selectionRect.minX) * scaleX
        let pointY = (cursorLocation.y - selectionRect.minY) * scaleY
        let hotSpot = cursor.hotSpot
        let drawRect = CGRect(
            x: pointX - hotSpot.x * scaleX,
            y: pointY - (cursorSize.height - hotSpot.y) * scaleY,
            width: cursorWidth,
            height: cursorHeight
        )

        context.draw(cursorImage, in: drawRect)
        return context.makeImage()
    }

    private func handleCaptureResult(_ capturedResult: CaptureResult) {
        let result = captureResultWithPendingSource(capturedResult)
        lastCaptureResult = result

        if settings.playShutterSound {
            Self.shutterSound?.stop()
            Self.shutterSound?.play()
        }

        let entryID = UUID()
        var copiedImage = false
        let savedFileURL = applyDefaultPostCaptureActions(result, entryID: entryID) {
            copiedImage = true
        }
        if settings.screenshotShowPreview {
            showQuickAccess(
                for: result,
                entryID: entryID,
                preferredFileURL: savedFileURL,
                includeInClipboard: copiedImage
            )
        }

        historyCoordinator?.saveCapture(result: result, entryID: entryID)
    }

    private static let shutterSound: NSSound? = {
        let shutterPath = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        if FileManager.default.fileExists(atPath: shutterPath),
           let sound = NSSound(contentsOf: URL(fileURLWithPath: shutterPath), byReference: true) {
            return sound
        }
        return NSSound(named: "Pop")
    }()

    @discardableResult
    func showQuickAccess(
        for result: CaptureResult,
        entryID: UUID,
        preferredFileURL: URL? = nil,
        pasteboard: NSPasteboard = .general,
        animationSourceFrame: NSRect? = nil,
        includeInClipboard: Bool = false
    ) -> QuickAccessWindow {
        let captureScreen = NSScreen.screens.first { $0.displayID == result.displayID }
        let window = QuickAccessWindow(
            result: result,
            settings: settings,
            screen: captureScreen
        )
        hideFromRecordingIfNeeded(window)

        window.onAnnotate = { [weak self, weak window] in
            guard let self, let window else { return }
            let anchor = window.targetScreen
            self.dismissQuickAccessWindow(window)
            self.openAnnotationEditor(result, anchorScreen: anchor)
        }
        window.onPreview = { [weak self, weak window] in
            guard let self, let window else { return }
            self.openQuickAccessPreview(result, sourceWindow: window)
        }
        window.onDeleteCapture = { [weak self, weak window] in
            guard let self, let window else { return }
            if let preferredFileURL, !CaptureTrash.moveToTrash(preferredFileURL) {
                CaptureTrash.signalFailure()
                return
            }
            self.dismissQuickAccessWindow(window)
            self.historyCoordinator?.deleteCapture(id: entryID)
        }
        window.onClose = { [weak self, weak window] in
            guard let self, let window else { return }
            self.dismissQuickAccessWindow(window)
        }

        window.captureFileURLProvider = { [weak self] in
            if let preferredFileURL,
               FileManager.default.isReadableFile(atPath: preferredFileURL.path) {
                return preferredFileURL
            }
            guard let self else { return nil }
            return try? QuickAccessDragFileStore().fileURL(
                for: result.image,
                id: entryID,
                output: self.settings.screenshotOutputOptions,
                date: result.timestamp,
                sourceAppName: result.appName,
                sourceWindowTitle: result.windowName,
                template: self.settings.screenshotFilenameTemplate
            )
        }

        window.onEvicted = { [weak self, weak window] in
            guard let self, let window else { return }
            self.quickAccessWindows.removeAll { $0 === window }
        }

        quickAccessWindows.append(window)
        CaptureCardStack.shared.add(window)
        window.show(from: animationSourceFrame)
        if includeInClipboard {
            let clipboardDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("com.lifeisgoodlabs.Capso/QuickAccessClipboardFiles", isDirectory: true)
            let clipboardFileStore = QuickAccessDragFileStore(directory: clipboardDirectory)
            window.clipboardItem = CaptureCardClipboardItem(
                pasteboard: pasteboard,
                fileURL: { [settings] in
                    try clipboardFileStore.fileURL(
                        for: result.image, id: entryID, date: result.timestamp,
                        sourceAppName: result.appName, sourceWindowTitle: result.windowName,
                        template: settings.screenshotFilenameTemplate
                    )
                },
                copyImage: { [weak self] in
                    self?.copyScreenshotToClipboard(result, entryID: entryID, pasteboard: pasteboard) ?? false
                },
                shouldCloseAfterPaste: { [settings] in settings.quickAccessCloseAfterDrag },
                onConfirmedPaste: { [weak self, weak window] in
                    guard let self, let window else { return }
                    self.dismissQuickAccessWindow(window)
                }
            )
            CaptureCardStack.shared.publishClipboard(pasteboard)
        }
        return window
    }

    var hasQuickAccess: Bool { !quickAccessWindows.isEmpty }

    func closeAllQuickAccess() {
        quickAccessPreviewWindow?.dismiss()
        let windows = quickAccessWindows
        quickAccessWindows = []
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let dismissEffectEnabled = settings.quickAccessDismissEffectEnabled
        let step: TimeInterval = reduceMotion ? 0 : CaptureCardStack.cascadeDismissStep
        let ordered = Array(windows.reversed().enumerated())
        var smokeBurstsByScreen: [CGDirectDisplayID: [QuickAccessLightSmoke.CardBurst]] = [:]
        if dismissEffectEnabled {
            for (offset, window) in ordered where window.isVisible && window.alphaValue > 0 {
                let frame = window.stackFrame.isEmpty ? window.frame : window.stackFrame
                smokeBurstsByScreen[window.stackScreen.displayID, default: []].append(
                    QuickAccessLightSmoke.CardBurst(
                        rect: CaptureCardStack.photoRect(of: frame),
                        delay: TimeInterval(offset) * step
                    )
                )
            }
            if !reduceMotion {
                for bursts in smokeBurstsByScreen.values where !bursts.isEmpty {
                    QuickAccessLightSmoke.show(cards: bursts, dismissedCount: bursts.count, settings: settings)
                }
            }
        }
        for (offset, window) in ordered {
            let screenCount = max(1, smokeBurstsByScreen[window.stackScreen.displayID]?.count ?? 1)
            window.setNextDismissalBatch(count: screenCount, emitOwnSmoke: false)
            window.setNextCloseDelay(TimeInterval(offset) * step)
            CaptureCardStack.shared.remove(window)
            window.close()
        }
    }

    private func openQuickAccessPreview(_ result: CaptureResult, sourceWindow: QuickAccessWindow) {
        let sourceID = ObjectIdentifier(sourceWindow)
        if suppressedPreviewClickTarget == sourceID {
            clearSuppressedPreviewClick()
            return
        }
        if let existing = quickAccessPreviewWindow, previewedQuickAccessWindow === sourceWindow {
            existing.dismiss()
            return
        }

        clearSuppressedPreviewClick()
        quickAccessPreviewWindow?.closeImmediately()
        let previewWindow = QuickAccessPreviewWindow(image: result.image, anchorScreen: sourceWindow.targetScreen)
        previewWindow.returnRectProvider = { [weak sourceWindow] in
            guard let sourceWindow, sourceWindow.isVisible else { return nil }
            return CaptureCardStack.photoRect(of: sourceWindow.frame)
        }
        previewWindow.onDismissedByLocalClick = { [weak self, weak sourceWindow] clickedWindow in
            guard let self, let sourceWindow, clickedWindow === sourceWindow else { return }
            self.suppressNextPreviewClick(for: ObjectIdentifier(sourceWindow))
        }
        previewWindow.onClose = { [weak self, weak previewWindow, weak sourceWindow] in
            sourceWindow?.setPreviewActive(false)
            guard let self, self.quickAccessPreviewWindow === previewWindow else { return }
            self.quickAccessPreviewWindow = nil
            self.previewedQuickAccessWindow = nil
        }
        quickAccessPreviewWindow = previewWindow
        previewedQuickAccessWindow = sourceWindow
        sourceWindow.setPreviewActive(true)
        previewWindow.show(from: CaptureCardStack.photoRect(of: sourceWindow.frame))
    }

    private func suppressNextPreviewClick(for windowID: ObjectIdentifier) {
        clearSuppressedPreviewClick()
        suppressedPreviewClickTarget = windowID
        let scheduleClear: @MainActor () -> Void = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.suppressedPreviewClickTarget == windowID else { return }
                self.clearSuppressedPreviewClick()
            }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
            scheduleClear()
            return event
        }
        if let local {
            suppressedClickMonitors.append(local)
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { _ in
            Task { @MainActor in
                scheduleClear()
            }
        }
        if let global {
            suppressedClickMonitors.append(global)
        }
    }

    private func clearSuppressedPreviewClick() {
        suppressedPreviewClickTarget = nil
        for monitor in suppressedClickMonitors {
            NSEvent.removeMonitor(monitor)
        }
        suppressedClickMonitors.removeAll()
    }

    private func dismissQuickAccessWindow(_ window: QuickAccessWindow) {
        if previewedQuickAccessWindow === window {
            quickAccessPreviewWindow?.dismiss()
        }
        guard let idx = quickAccessWindows.firstIndex(where: { $0 === window }) else {
            return
        }
        quickAccessWindows.remove(at: idx)
        window.close()
        CaptureCardStack.shared.remove(window)
    }

    private func openAnnotationEditor(
        _ result: CaptureResult,
        anchorScreen: NSScreen? = nil
    ) {
        let screen = anchorScreen ?? screenFor(result: result)

        annotationWindow = AnnotationEditorWindow(
            image: result.image,
            anchorScreen: screen,
            sourceAppName: result.appName,
            sourceWindowTitle: result.windowName,
            captureDate: result.timestamp,
            screenshotOutput: settings.screenshotOutputOptions,
            screenshotFilenameTemplate: settings.screenshotFilenameTemplate,
            onSave: { [weak self] (rendered: CGImage) -> Bool in
                guard let self else { return false }
                self.saveRenderedImage(
                    rendered,
                    sourceAppName: result.appName,
                    sourceWindowTitle: result.windowName,
                    date: result.timestamp
                )
                self.annotationWindow = nil
                return true
            },
            onCopy: { [weak self] (rendered: CGImage) in
                self?.copyRenderedImage(rendered)
                self?.annotationWindow = nil
            },
            onClose: { [weak self] in
                self?.annotationWindow = nil
            }
        )
        annotationWindow?.show()
    }

    private func screenFor(result: CaptureResult) -> NSScreen? {
        NSScreen.screens.first { $0.displayID == result.displayID } ?? NSScreen.main
    }

    private func copyRenderedScreenshotToClipboard(_ image: CGImage) {
        let temporaryFileStore = QuickAccessDragFileStore()
        ScreenshotClipboard.copy(
            image,
            content: settings.screenshotClipboardContent,
            imageFormat: settings.screenshotClipboardFormat
        ) {
            try temporaryFileStore.fileURL(
                for: image,
                id: UUID(),
                output: self.settings.screenshotOutputOptions,
                template: self.settings.screenshotFilenameTemplate
            )
        }
    }

    @discardableResult
    func copyScreenshotToClipboard(
        _ result: CaptureResult,
        entryID: UUID,
        preferredFileURL: URL? = nil,
        pasteboard: NSPasteboard = .general
    ) -> Bool {
        let temporaryFileStore = QuickAccessDragFileStore()
        return ScreenshotClipboard.copy(
            result.image,
            content: settings.screenshotClipboardContent,
            imageFormat: settings.screenshotClipboardFormat,
            pasteboard: pasteboard
        ) {
            if let preferredFileURL,
               FileManager.default.isReadableFile(atPath: preferredFileURL.path) {
                return preferredFileURL
            }
            return try temporaryFileStore.fileURL(
                for: result.image,
                id: entryID,
                output: self.settings.screenshotOutputOptions,
                date: result.timestamp,
                sourceAppName: result.appName,
                sourceWindowTitle: result.windowName,
                template: self.settings.screenshotFilenameTemplate
            )
        }
    }

    @discardableResult
    func applyDefaultPostCaptureActions(
        _ result: CaptureResult,
        entryID: UUID,
        pasteboard: NSPasteboard = .general,
        onCopy: () -> Void = {}
    ) -> URL? {
        if settings.screenshotAutoCopy, settings.screenshotClipboardContent == .image,
           copyScreenshotToClipboard(
                result,
                entryID: entryID,
                pasteboard: pasteboard
           ) {
            onCopy()
        }
        let savedFileURL = settings.screenshotAutoSave
            ? saveImageToFile(result)
            : nil
        if settings.screenshotAutoCopy,
           settings.screenshotClipboardContent == .filePath {
            copyScreenshotToClipboard(
                result,
                entryID: entryID,
                preferredFileURL: savedFileURL,
                pasteboard: pasteboard
            )
        }
        return savedFileURL
    }

    @discardableResult
    private func saveImageToFile(_ result: CaptureResult) -> URL? {
        saveImageToFile(
            result.image,
            sourceAppName: result.appName,
            sourceWindowTitle: result.windowName,
            date: result.timestamp
        )
    }

    @discardableResult
    private func saveImageToFile(
        _ image: CGImage,
        sourceAppName: String? = nil,
        sourceWindowTitle: String? = nil,
        date: Date = Date()
    ) -> URL? {
        guard let encoded = screenshotData(from: image) else { return nil }
        let directory = settings.screenshotMonthlyFolders
            ? FileNaming.monthlyDirectory(in: settings.exportLocation)
            : settings.exportLocation
        let url = FileNaming.generateFileURL(
            in: directory,
            type: .screenshot,
            format: encoded.format.fileFormat,
            date: date,
            sourceAppName: sourceAppName,
            sourceWindowTitle: sourceWindowTitle,
            template: settings.screenshotFilenameTemplate
        )
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoded.data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    private func screenshotData(from image: CGImage) -> (data: Data, format: ScreenshotOutputFormat)? {
        let output = settings.screenshotOutputOptions
        guard let data = ImageEncoders.default.encode(
            image, format: output.format, quality: output.quality
        ) else { return nil }
        return (data, output.format)
    }

    private func saveRenderedImage(
        _ image: CGImage,
        sourceAppName: String? = nil,
        sourceWindowTitle: String? = nil,
        date: Date = Date()
    ) {
        saveImageToFile(
            image,
            sourceAppName: sourceAppName,
            sourceWindowTitle: sourceWindowTitle,
            date: date
        )
    }

    private func copyRenderedImage(_ image: CGImage) {
        copyRenderedScreenshotToClipboard(image)
    }

    private func showToast(
        _ message: String,
        icon: String = "checkmark.circle.fill",
        iconColor: NSColor = .systemGreen,
        screen: NSScreen? = nil
    ) {
        toastWindow?.close()
        toastWindow = ToastWindow(message: message, icon: icon, iconColor: iconColor, screen: screen)
        toastWindow?.show()
    }

    // MARK: - Synchronous Display Capture

    private typealias CGDisplayCreateImageFunc = @convention(c) (CGDirectDisplayID) -> Unmanaged<CGImage>?

    private static let cgDisplayCreateImage: CGDisplayCreateImageFunc? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let sym = dlsym(handle, "CGDisplayCreateImage") else {
            return nil
        }
        return unsafeBitCast(sym, to: CGDisplayCreateImageFunc.self)
    }()

    private static func syncCaptureDisplay(_ displayID: CGDirectDisplayID) -> CGImage? {
        cgDisplayCreateImage?(displayID)?.takeRetainedValue()
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return deviceDescription[key] as? CGDirectDisplayID ?? CGMainDisplayID()
    }
}
