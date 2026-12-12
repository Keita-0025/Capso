// App/Sources/QuickAccess/QuickAccessWindow.swift
import AppKit
import SwiftUI
import CaptureKit
import SharedKit
import ShareKit

@MainActor
final class QuickAccessWindow: NSPanel, StackedCaptureCard {
    private static let cornerRadius: CGFloat = 14
    private static let dismissalEdgeInset: CGFloat = 8
    private static let cardSize = CGSize(width: 288, height: 166)

    override var canBecomeKey: Bool { true }

    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onSaveAs: (() -> Void)?
    var onAnnotate: (() -> Void)?
    var onOCR: (() -> Void)?
    var onTranslate: (() -> Void)?
    var onPin: (() -> Void)?
    var onPreview: (() -> Void)?
    var onClose: (() -> Void)?
    var onDismissedUnused: (() -> Void)?
    var onDeleteCapture: (() -> Void)?
    var clipboardItem: CaptureCardClipboardItem?
    /// Supplies a file for dragging this screenshot even when it was not
    /// automatically copied to the clipboard.
    var captureFileURLProvider: (() -> URL?)?
    var captureFileURL: URL? { captureFileURLProvider?() ?? (try? clipboardItem?.fileURL()) }
    var quickAccessSettings: AppSettings { settings }
    var onEvicted: (() -> Void)?

    func setNextCloseDelay(_ delay: TimeInterval) {
        nextCloseDelay = max(0, delay)
    }

    func setNextDismissalBatch(count: Int, emitOwnSmoke: Bool) {
        nextDismissalBatchCount = max(1, count)
        nextDismissalEmitsOwnSmoke = emitOwnSmoke
    }

    func dismissFromStack(after delay: TimeInterval) {
        setNextCloseDelay(delay)
        if let onClose {
            onClose()
        } else {
            close()
        }
    }

    func evictFromStack() {
        onEvicted?()
        slideOffLeftAndClose()
    }
    /// A screenshot is deleted at once.
    var isDeletingCapture: Bool { false }
    /// Called with the public URL string when a cloud upload succeeds.
    var onUploadSucceeded: ((String) -> Void)?

    private var autoDismissTimer: Timer?
    private var isHovering = false
    private var isTrayHovered = false
    private var isPreviewActive = false
    private var alphaValueBeforeDrag: CGFloat?

    private var shouldPauseAutoDismiss: Bool {
        isHovering || isTrayHovered || isPreviewActive || alphaValueBeforeDrag != nil || CaptureCardStack.shared.isLocked
    }
    private var transitionWindow: QuickAccessTransitionWindow?
    private(set) var stackFrame: CGRect = .zero
    private var closeAnimationID = UUID()
    private var nextCloseDelay: TimeInterval = 0
    private var nextDismissalBatchCount = 1
    private var nextDismissalEmitsOwnSmoke = true
    private var isClosing = false
    private var anchoredPosition: QuickAccessPosition
    private let settings: AppSettings
    private let transitionImage: NSImage
    /// The screen this preview is anchored to (where the capture originated).
    let targetScreen: NSScreen
    var stackScreen: NSScreen { targetScreen }

    init(
        result: CaptureResult,
        settings: AppSettings,
        screen: NSScreen?,
        shareCoordinator: ShareCoordinator?,
        autoUpload: Bool
    ) {
        self.settings = settings
        self.anchoredPosition = settings.quickAccessPosition
        self.targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first!
        // Keep a Retina-sized display texture; actions still receive the original capture.
        let displayScale = max(2, targetScreen.backingScaleFactor)
        // Match the view's centered aspect-fill crop before downsampling, so
        // panoramic and portrait captures do not get enlarged from a thin strip.
        let imageWidth = CGFloat(result.image.width)
        let imageHeight = CGFloat(result.image.height)
        let cropWidth = min(imageWidth, imageHeight * 268 / 142)
        let cropHeight = min(imageHeight, imageWidth * 142 / 268)
        let cropped = result.image.cropping(to: CGRect(
            x: (imageWidth - cropWidth) / 2,
            y: (imageHeight - cropHeight) / 2,
            width: cropWidth,
            height: cropHeight
        )) ?? result.image
        let thumbnail = ImageUtilities.scaled(
            cropped,
            maxWidth: Int(268 * displayScale),
            maxHeight: Int(142 * displayScale)
        ) ?? result.image
        self.transitionImage = NSImage(cgImage: thumbnail, size: NSSize(
            width: thumbnail.width,
            height: thumbnail.height
        ))

        let contentRect = QuickAccessStackGeometry.frame(
            position: settings.quickAccessPosition,
            screenFrame: targetScreen.frame,
            visibleFrame: targetScreen.visibleFrame,
            windowSize: Self.cardSize,
            stackIndex: 0,
            stackCount: 1
        )

        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.level = .floating
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        // Dragging the exposed card border gathers the entire stack. The
        // thumbnail remains a separate drag source for one screenshot.
        self.isMovableByWindowBackground = false
        self.animationBehavior = .utilityWindow
        self.hidesOnDeactivate = false

        let nsImage = transitionImage

        let dimensions = "\(result.image.width)×\(result.image.height)"
        let targetDisplay = Self.targetLanguageDisplay(settings: settings)

        let view = QuickAccessView(
            thumbnail: nsImage,
            captureImage: result.image,
            dimensions: dimensions,
            capturedAt: result.timestamp,
            sourceAppName: result.appName,
            sourceWindowTitle: result.windowName,
            screenshotOutput: settings.screenshotOutputOptions,
            screenshotFilenameTemplate: settings.screenshotFilenameTemplate,
            targetLanguageDisplay: targetDisplay,
            shareCoordinator: shareCoordinator,
            autoUpload: autoUpload,
            onUploadSucceeded: { [weak self] url in self?.onUploadSucceeded?(url) },
            onCopy:      { [weak self] in self?.onCopy?() },
            onSave:      { [weak self] in self?.onSave?() },
            onSaveAs:    { [weak self] in self?.onSaveAs?() },
            onAnnotate:  { [weak self] in self?.onAnnotate?() },
            onOCR:       { [weak self] in self?.onOCR?() },
            onTranslate: { [weak self] in self?.onTranslate?() },
            onPin:       { [weak self] in self?.onPin?() },
            onPreview:   { [weak self] in self?.onPreview?() },
            onDragStarted: { [weak self] in self?.hideDuringExternalDrag() },
            onDragEnded:   { [weak self] dropped in self?.finishExternalDrag(dropped: dropped) },
            onHoverChanged: { [weak self] hovering in self?.hoverChanged(hovering) },
            onClose:     { [weak self] in self?.onClose?() }
        )

        let hostingView = NSHostingView(rootView: view)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.layer?.cornerRadius = Self.cornerRadius
        hostingView.layer?.cornerCurve = .continuous
        hostingView.layer?.masksToBounds = true

        self.contentView = hostingView
        self.contentView?.wantsLayer = true
        self.contentView?.layer?.backgroundColor = NSColor.clear.cgColor
        if let contentView = self.contentView {
            let bounds = contentView.bounds
            let pileGrip = PileGripView(
                frame: bounds,
                displayID: targetScreen.displayID,
                excludedRect: CaptureCardStack.photoRect(of: CGRect(origin: .zero, size: bounds.size))
                    .insetBy(dx: CardTray.photoCutoutInsetX, dy: CardTray.photoCutoutInsetY)
            )
            pileGrip.autoresizingMask = [.width, .height]
            contentView.addSubview(pileGrip)
        }
    }

    private static func targetLanguageDisplay(settings: AppSettings) -> String? {
        let target = settings.translationTargetLanguage
        return Locale.current.localizedString(forIdentifier: target) ?? target
    }

    private func hideDuringExternalDrag() {
        guard !isClosing, alphaValueBeforeDrag == nil else { return }
        stopAutoDismissTimer()
        if isTrayHovered {
            isTrayHovered = false
            resetTrayHoverTransform()
        }
        alphaValueBeforeDrag = alphaValue
        alphaValue = 0
        ignoresMouseEvents = true
    }

    func beginPileDrag() {
        hideDuringExternalDrag()
    }

    func endPileDrag(dropped: Bool) {
        finishExternalDrag(dropped: dropped)
    }

    func setTrayHovered(_ hovering: Bool) {
        guard !isClosing else { return }
        guard isTrayHovered != hovering else { return }
        isTrayHovered = hovering
        updateAutoDismissForPauseState()
        animateTrayHoverTransform(hovered: hovering)
    }

    func setPreviewActive(_ active: Bool) {
        guard !isClosing else { return }
        guard isPreviewActive != active else { return }
        isPreviewActive = active
        updateAutoDismissForPauseState()
    }

    private func finishExternalDrag(dropped: Bool) {
        guard !isClosing else { return }
        if dropped && settings.quickAccessCloseAfterDrag {
            onClose?()
        } else {
            showAfterExternalDrag()
        }
    }

    /// Auto-close waits while the pointer is over the preview, then starts over.
    private func hoverChanged(_ hovering: Bool) {
        isHovering = hovering
        guard !isClosing, alphaValueBeforeDrag == nil else { return }
        updateAutoDismissForPauseState()
    }

    private func updateAutoDismissForPauseState() {
        guard !isClosing else { return }
        if shouldPauseAutoDismiss {
            stopAutoDismissTimer()
        } else {
            scheduleAutoDismissTimerIfNeeded()
        }
    }

    private func animateTrayHoverTransform(hovered: Bool) {
        guard let layer = contentView?.layer,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let bounds = layer.bounds
        let target: CATransform3D
        if hovered {
            let scale: CGFloat = 1.02
            var t = CGAffineTransform(translationX: bounds.midX, y: bounds.midY)
            t = t.scaledBy(x: scale, y: scale)
            t = t.translatedBy(x: -bounds.midX, y: -bounds.midY)
            target = CATransform3DMakeAffineTransform(t)
        } else {
            target = CATransform3DIdentity
        }
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = layer.presentation()?.transform ?? layer.transform
        animation.toValue = target
        animation.duration = hovered ? 0.18 : 0.22
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.transform = target
        layer.add(animation, forKey: "trayHover")
    }

    private func resetTrayHoverTransform() {
        guard let layer = contentView?.layer else { return }
        layer.removeAnimation(forKey: "trayHover")
        layer.transform = CATransform3DIdentity
    }

    private func showAfterExternalDrag() {
        guard !isClosing else { return }
        alphaValue = alphaValueBeforeDrag ?? 1
        alphaValueBeforeDrag = nil
        ignoresMouseEvents = false
        updateAutoDismissForPauseState()
    }

    func show(from sourceFrame: NSRect? = nil) {
        resetDismissalContentTransform()
        let finalFrame = frame
        isClosing = false
        closeAnimationID = UUID()
        ignoresMouseEvents = false
        alphaValueBeforeDrag = nil

        guard let sourceFrame, !sourceFrame.isEmpty,
              let cardImage = panelSnapshot() else {
            showPanel(from: finalFrame.insetBy(dx: min(120, finalFrame.width * 0.42), dy: min(80, finalFrame.height * 0.42)))
            return
        }

        // Animate one complete card surface. Fitting the card's aspect ratio
        // into the capture rect keeps the card and its thumbnail in a stable
        // proportion even when the captured image is extremely wide or tall.
        let sourceCardFrame = Self.aspectFitFrame(
            size: finalFrame.size,
            inside: sourceFrame
        )
        let transitionWindow = QuickAccessTransitionWindow(
            image: cardImage,
            frame: sourceCardFrame
        )
        self.transitionWindow = transitionWindow
        transitionWindow.show()
        // A streak of white light chases the card to the corner.
        transitionWindow.trail = SelectionFlash.trail(
            from: CGPoint(x: sourceCardFrame.midX, y: sourceCardFrame.midY),
            to: CGPoint(x: finalFrame.midX, y: finalFrame.midY),
            duration: QuickAccessTransitionWindow.flightDuration,
            timing: QuickAccessTransitionWindow.flightTiming,
            under: transitionWindow
        )
        // The pile's frame stretches to take the card as it arrives, and
        // the photo's own edge of light chases it in.
        CaptureCardStack.shared.lightUp(
            landing: self,
            at: finalFrame,
            from: sourceCardFrame,
            after: QuickAccessTransitionWindow.flightDuration,
            timing: QuickAccessTransitionWindow.flightTiming
        )

        transitionWindow.animate(to: finalFrame) { [weak self, weak transitionWindow] in
            guard let self, let transitionWindow,
                  self.transitionWindow === transitionWindow else { return }
            self.transitionWindow = nil
            transitionWindow.orderOut(nil)
            self.orderFrontRegardless()
            self.makeKey()
            self.alphaValue = 1
            self.scheduleAutoDismissTimerIfNeeded()
        }
    }

    private func showPanel(from startFrame: NSRect) {
        let finalFrame = frame
        setFrame(startFrame, display: false)
        alphaValue = 0
        orderFrontRegardless()
        makeKey()

        let timing = CAMediaTimingFunction(controlPoints: 0.22, 0.8, 0.2, 1)
        // The pile's frame stretches to take the card as it arrives.
        CaptureCardStack.shared.lightUp(landing: self, at: finalFrame, after: 0.42, timing: timing)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.42
            ctx.timingFunction = timing
            self.animator().setFrame(finalFrame, display: true)
            self.animator().alphaValue = 1
        }

        scheduleAutoDismissTimerIfNeeded()
    }

    private func panelSnapshot() -> NSImage? {
        guard let contentView else { return nil }
        contentView.layoutSubtreeIfNeeded()
        contentView.displayIfNeeded()
        guard let bitmap = contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds) else {
            return nil
        }
        bitmap.size = contentView.bounds.size
        contentView.cacheDisplay(in: contentView.bounds, to: bitmap)
        let image = NSImage(size: contentView.bounds.size)
        image.addRepresentation(bitmap)
        return image
    }

    private static func aspectFitFrame(size: CGSize, inside rect: NSRect) -> NSRect {
        guard size.width > 0, size.height > 0, rect.width > 0, rect.height > 0 else {
            return rect
        }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let fittedSize = CGSize(width: size.width * scale, height: size.height * scale)
        return NSRect(
            x: rect.midX - fittedSize.width / 2,
            y: rect.midY - fittedSize.height / 2,
            width: fittedSize.width,
            height: fittedSize.height
        )
    }

    func show() {
        show(from: nil)
    }

    override func close() {
        let delay = nextCloseDelay
        nextCloseDelay = 0
        let batchCount = nextDismissalBatchCount
        nextDismissalBatchCount = 1
        let emitOwnSmoke = nextDismissalEmitsOwnSmoke
        nextDismissalEmitsOwnSmoke = true
        guard !isClosing else { return }
        isClosing = true
        isTrayHovered = false
        isPreviewActive = false
        resetTrayHoverTransform()
        CaptureCardStack.shared.remove(self)
        ignoresMouseEvents = true
        alphaValueBeforeDrag = nil
        let animationID = UUID()
        closeAnimationID = animationID
        stopAutoDismissTimer()

        cancelEntranceTransition()

        let currentFrame = frame
        var endFrame = currentFrame
        let screenFrame = targetScreen.frame
        switch anchoredPosition {
        case .bottomLeft:
            let distance = min(120, currentFrame.width * 0.42)
            let availableDistance = max(0, currentFrame.minX - screenFrame.minX - Self.dismissalEdgeInset)
            endFrame.origin.x -= min(distance, availableDistance)
        case .bottomRight:
            let distance = min(120, currentFrame.width * 0.42)
            let availableDistance = max(0, screenFrame.maxX - Self.dismissalEdgeInset - currentFrame.maxX)
            endFrame.origin.x += min(distance, availableDistance)
        case .centerScreen:
            let distance = min(80, currentFrame.height * 0.42)
            let availableDistance = max(0, currentFrame.minY - screenFrame.minY - Self.dismissalEdgeInset)
            endFrame.origin.y -= min(distance, availableDistance)
        }
        endFrame = Self.frameFitted(endFrame, within: screenFrame)
        guard isVisible, alphaValue > 0 else {
            finishCloseAnimation()
            return
        }

        let runCloseAnimation: @MainActor () -> Void = { [weak self] in
            guard let self, self.closeAnimationID == animationID else { return }
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let dismissEffectEnabled = self.settings.quickAccessDismissEffectEnabled
            let profile = QuickAccessLightSmoke.Profile.forDismissedCount(batchCount)
            let duration: TimeInterval
            let timing: CAMediaTimingFunction
            if reduceMotion {
                duration = 0.18
                timing = CAMediaTimingFunction(controlPoints: 0.32, 0, 0.2, 1)
            } else if dismissEffectEnabled {
                duration = profile.cardDuration
                timing = CAMediaTimingFunction(controlPoints: 0.28, 0, 0.2, 1)
            } else {
                duration = 0.26
                timing = CAMediaTimingFunction(controlPoints: 0.32, 0, 0.2, 1)
            }
            if !reduceMotion && dismissEffectEnabled && emitOwnSmoke {
                let smokeFrame = self.stackFrame.isEmpty ? currentFrame : self.stackFrame
                QuickAccessLightSmoke.show(
                    cards: [.init(rect: CaptureCardStack.photoRect(of: smokeFrame), delay: 0)],
                    dismissedCount: batchCount,
                    settings: self.settings
                )
            }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = duration
                ctx.timingFunction = timing
                if !reduceMotion {
                    self.animateDismissalContent(for: self.anchoredPosition, duration: duration, timing: timing)
                    self.animator().setFrame(endFrame, display: false)
                }
                self.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                guard let self, self.closeAnimationID == animationID else { return }
                self.finishCloseAnimation()
            })
        }

        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                runCloseAnimation()
            }
        } else {
            runCloseAnimation()
        }
    }

    private func finishCloseAnimation() {
        super.close()
    }

    private static func frameFitted(_ frame: NSRect, within bounds: NSRect) -> NSRect {
        let size = NSSize(
            width: min(frame.width, bounds.width),
            height: min(frame.height, bounds.height)
        )
        return NSRect(
            x: min(max(frame.minX, bounds.minX), bounds.maxX - size.width),
            y: min(max(frame.minY, bounds.minY), bounds.maxY - size.height),
            width: size.width,
            height: size.height
        )
    }

    private func animateDismissalContent(
        for position: QuickAccessPosition,
        duration: TimeInterval,
        timing: CAMediaTimingFunction
    ) {
        guard let layer = contentView?.layer else { return }

        let bounds = layer.bounds
        let dx: CGFloat
        let dy: CGFloat
        switch position {
        case .bottomLeft:
            dx = -44
            dy = 0
        case .bottomRight:
            dx = 44
            dy = 0
        case .centerScreen:
            dx = 0
            dy = -28
        }

        // Uniform centered shrink paired with a gentle glide toward the anchored edge.
        let scale: CGFloat = 0.92
        var transform = CGAffineTransform(translationX: bounds.midX + dx, y: bounds.midY + dy)
        transform = transform.scaledBy(x: scale, y: scale)
        transform = transform.translatedBy(x: -bounds.midX, y: -bounds.midY)

        let finalTransform = CATransform3DMakeAffineTransform(transform)
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = layer.presentation()?.transform ?? layer.transform
        animation.toValue = finalTransform
        animation.duration = duration
        animation.timingFunction = timing
        layer.transform = finalTransform
        layer.add(animation, forKey: "quickAccessDismissal")
    }

    private func resetDismissalContentTransform() {
        guard let layer = contentView?.layer else { return }
        layer.removeAnimation(forKey: "quickAccessDismissal")
        layer.transform = CATransform3DIdentity
    }

    private func cancelEntranceTransition() {
        let transitionWindow = self.transitionWindow
        self.transitionWindow = nil
        transitionWindow?.orderOut(nil)
        SelectionFlash.cancel(transitionWindow?.trail)
    }

    /// Evict this preview off-screen to the left with a slide animation.
    func slideOffLeftAndClose() {
        guard !isClosing else { return }
        isClosing = true
        ignoresMouseEvents = true
        alphaValueBeforeDrag = nil
        let animationID = UUID()
        closeAnimationID = animationID
        stopAutoDismissTimer()
        cancelEntranceTransition()
        var target = frame
        target.origin.x = -(target.width + 40)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.38
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            self.animator().setFrame(target, display: true)
            self.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.closeAnimationID == animationID else { return }
            self.orderOut(nil)
        })
    }

    /// Reposition this window within a stack, centering the group when requested.
    func repositionForStack(index: Int, count: Int, animated: Bool = true) {
        guard !isClosing else { return }
        anchoredPosition = settings.quickAccessPosition
        let newFrame = QuickAccessStackGeometry.frame(
            position: anchoredPosition,
            screenFrame: targetScreen.frame,
            visibleFrame: targetScreen.visibleFrame,
            windowSize: Self.cardSize,
            stackIndex: index,
            stackCount: count
        )
        stackFrame = newFrame

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.animator().setFrame(newFrame, display: true)
            }
        } else {
            setFrame(newFrame, display: true)
        }
    }

    func restartAutoDismissIfRunning() {
        guard autoDismissTimer != nil else { return }
        scheduleAutoDismissTimerIfNeeded()
    }

    private func scheduleAutoDismissTimerIfNeeded() {
        stopAutoDismissTimer()
        guard !isClosing, !shouldPauseAutoDismiss, settings.quickAccessAutoClose else { return }

        autoDismissTimer = Timer.scheduledTimer(
            withTimeInterval: TimeInterval(settings.quickAccessAutoCloseInterval),
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isClosing, !self.shouldPauseAutoDismiss else { return }
                self.onClose?()
            }
        }
    }

    func lockChanged() {
        updateAutoDismissForPauseState()
    }

    private func stopAutoDismissTimer() {
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
    }
}

@MainActor
private final class QuickAccessTransitionWindow: NSPanel {
    private let imageView: NSImageView

    init(image: NSImage, frame: NSRect) {
        imageView = NSImageView(frame: NSRect(origin: .zero, size: frame.size))
        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.autoresizingMask = [.width, .height]
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 14
        imageView.layer?.cornerCurve = .continuous
        imageView.layer?.masksToBounds = true

        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        hidesOnDeactivate = false
        contentView = imageView
    }

    func show() {
        alphaValue = 1
        orderFrontRegardless()
    }

    /// The light streaming behind the card, taken off if the flight is cut short.
    weak var trail: NSWindow?

    static let flightDuration: CFTimeInterval = 0.48
    static let flightTiming = CAMediaTimingFunction(controlPoints: 0.22, 0.75, 0.2, 1)

    func animate(to targetFrame: NSRect, completion: @escaping () -> Void) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.flightDuration
            context.timingFunction = Self.flightTiming
            animator().setFrame(targetFrame, display: true)
        }, completionHandler: completion)
    }
}
