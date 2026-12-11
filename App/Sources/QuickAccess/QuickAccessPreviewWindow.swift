// App/Sources/QuickAccess/QuickAccessPreviewWindow.swift
import AppKit
import QuartzCore
import SharedKit

/// Borderless, luminous centered preview popped out from a Quick Access card on
/// single click. Clicking anywhere outside the preview image (or pressing Esc)
/// smoothly folds it back to its card in the corner.
@MainActor
final class QuickAccessPreviewWindow: NSPanel {
    private static let cornerRadius: CGFloat = 14
    private static let glowMargin: CGFloat = 24
    private static let openDuration: CFTimeInterval = 0.28
    private static let closeDuration: CFTimeInterval = 0.22
    private static let openTiming = CAMediaTimingFunction(controlPoints: 0.22, 0.85, 0.2, 1)
    private static let closeTiming = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)

    override var canBecomeKey: Bool { true }

    var onClose: (() -> Void)?
    /// Called right before dismissing due to a click on an in-app window outside the preview.
    var onDismissedByLocalClick: ((NSWindow?) -> Void)?
    /// Supplies the card's current photo rect (in screen coordinates) so the
    /// preview can return to it when dismissed.
    var returnRectProvider: (() -> CGRect?)?

    /// The centered target frame of the preview window (including glow margin).
    let targetWindowFrame: NSRect
    /// The centered target frame of the image itself (excluding glow margin).
    var targetImageFrame: NSRect {
        targetWindowFrame.insetBy(dx: Self.glowMargin, dy: Self.glowMargin)
    }

    private let previewContentView: QuickAccessPreviewContentView
    private var globalClickMonitor: Any?
    private var localEventMonitor: Any?
    private weak var openTrail: NSWindow?
    private var isDismissing = false
    private var didNotifyClose = false

    init(image: CGImage, anchorScreen: NSScreen?) {
        let screen = anchorScreen ?? NSScreen.main ?? NSScreen.screens.first!
        let imageRect = Self.centeredImageFrame(for: image, on: screen)
        let windowRect = imageRect.insetBy(dx: -Self.glowMargin, dy: -Self.glowMargin)
        self.targetWindowFrame = windowRect

        let nsImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        let contentView = QuickAccessPreviewContentView(
            frame: NSRect(origin: .zero, size: windowRect.size),
            image: nsImage,
            glowMargin: Self.glowMargin,
            cornerRadius: Self.cornerRadius,
            backingScale: screen.backingScaleFactor
        )
        self.previewContentView = contentView

        super.init(
            contentRect: windowRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.hidesOnDeactivate = false
        self.isReleasedWhenClosed = false
        self.isRestorable = false
        self.animationBehavior = .none
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.contentView = contentView
    }

    func show(from sourcePhotoRect: CGRect? = nil) {
        isDismissing = false
        didNotifyClose = false
        installDismissMonitors()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard !reduceMotion else {
            setFrame(targetWindowFrame, display: true)
            alphaValue = 1
            orderFrontRegardless()
            makeKey()
            return
        }

        let startWindowFrame: NSRect
        if let sourcePhotoRect, !sourcePhotoRect.isEmpty {
            startWindowFrame = sourcePhotoRect.insetBy(dx: -Self.glowMargin, dy: -Self.glowMargin)
        } else {
            let insetX = min(80, targetImageFrame.width * 0.14)
            let insetY = min(60, targetImageFrame.height * 0.14)
            startWindowFrame = targetWindowFrame.insetBy(dx: insetX, dy: insetY)
        }

        setFrame(startWindowFrame, display: false)
        alphaValue = sourcePhotoRect != nil ? 0.9 : 0
        orderFrontRegardless()
        makeKey()

        if let sourcePhotoRect, !sourcePhotoRect.isEmpty {
            openTrail = SelectionFlash.trail(
                from: CGPoint(x: sourcePhotoRect.midX, y: sourcePhotoRect.midY),
                to: CGPoint(x: targetImageFrame.midX, y: targetImageFrame.midY),
                duration: Self.openDuration,
                timing: Self.openTiming,
                under: self
            )
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Self.openDuration
            ctx.timingFunction = Self.openTiming
            self.animator().setFrame(self.targetWindowFrame, display: true)
            self.animator().alphaValue = 1
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isDismissing else { return }
                self.previewContentView.flashBorder()
            }
        })
    }

    /// Smoothly collapses the preview back to its source card (or fades out in place).
    func dismiss(to targetPhotoRect: CGRect? = nil) {
        guard !isDismissing else { return }
        isDismissing = true
        removeDismissMonitors()
        SelectionFlash.cancel(openTrail)
        openTrail = nil
        ignoresMouseEvents = true
        notifyCloseIfNeeded()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard isVisible, alphaValue > 0, !reduceMotion else {
            super.close()
            return
        }

        let destinationPhotoRect = targetPhotoRect ?? returnRectProvider?()
        let endFrame: NSRect
        if let destinationPhotoRect, !destinationPhotoRect.isEmpty {
            endFrame = destinationPhotoRect.insetBy(dx: -Self.glowMargin, dy: -Self.glowMargin)
        } else {
            let insetX = min(60, frame.width * 0.1)
            let insetY = min(45, frame.height * 0.1)
            endFrame = frame.insetBy(dx: insetX, dy: insetY)
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Self.closeDuration
            ctx.timingFunction = Self.closeTiming
            self.animator().setFrame(endFrame, display: true)
            self.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                self?.orderOut(nil)
                self?.superClose()
            }
        })
    }

    /// Closes immediately with no animation (for example, before starting a new capture).
    func closeImmediately() {
        isDismissing = true
        removeDismissMonitors()
        SelectionFlash.cancel(openTrail)
        openTrail = nil
        notifyCloseIfNeeded()
        orderOut(nil)
        super.close()
    }

    override func close() {
        dismiss()
    }

    private func superClose() {
        super.close()
    }

    private func notifyCloseIfNeeded() {
        guard !didNotifyClose else { return }
        didNotifyClose = true
        onClose?()
    }

    /// The screen-space rectangle occupied by the displayed image (excluding glow padding).
    var currentImageScreenFrame: NSRect {
        frame.insetBy(dx: Self.glowMargin, dy: Self.glowMargin)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        let mouseMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseMask) { [weak self] _ in
            Task { @MainActor in
                self?.dismiss()
            }
        }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [mouseMask, .keyDown]) { [weak self] event in
            guard let self, !self.isDismissing else { return event }
            if event.type == .keyDown {
                // Escape (53) or Space (49) dismisses the preview without beeping.
                if event.keyCode == 53 || event.keyCode == 49 {
                    if event.keyCode == 53 {
                        EscapeKeyPressSwallower.shared.swallowRemainder(of: event)
                    }
                    self.dismiss()
                    return nil
                }
                return event
            }

            let clickLocation = NSEvent.mouseLocation
            if !self.currentImageScreenFrame.contains(clickLocation) {
                self.onDismissedByLocalClick?(event.window)
                self.dismiss()
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    private static func centeredImageFrame(for image: CGImage, on screen: NSScreen) -> NSRect {
        let visible = screen.visibleFrame
        let pixelSize = CGSize(width: image.width, height: image.height)
        let maxFitted = QuickAccessPreviewGeometry.contentSize(
            imagePixelSize: pixelSize,
            availableSize: visible.size,
            maxViewportFraction: 0.78
        )
        let backingScale = max(1, screen.backingScaleFactor)
        let nativePoints = CGSize(
            width: pixelSize.width / backingScale,
            height: pixelSize.height / backingScale
        )

        // Show large captures at up to 78% of the viewport, and keep smaller
        // captures crisp while preserving their exact aspect ratio.
        var width = maxFitted.width
        var height = maxFitted.height
        if nativePoints.width > 0, nativePoints.height > 0,
           nativePoints.width < maxFitted.width, nativePoints.height < maxFitted.height {
            let longEdge = max(nativePoints.width, nativePoints.height)
            let floorScale = longEdge < 260 ? (260 / longEdge) : 1
            let upscale = min(max(1.0, floorScale), 2.0)
            let maxScale = min(maxFitted.width / nativePoints.width, maxFitted.height / nativePoints.height)
            let scale = min(upscale, maxScale)
            width = max(1, (nativePoints.width * scale).rounded())
            height = max(1, (nativePoints.height * scale).rounded())
        }

        return NSRect(
            x: (visible.midX - width / 2).rounded(),
            y: (visible.midY - height / 2).rounded(),
            width: width,
            height: height
        )
    }
}

// MARK: - Preview content view (image + luminous white frame)

@MainActor
private final class QuickAccessPreviewContentView: NSView {
    private let glowMargin: CGFloat
    private let cornerRadius: CGFloat
    private let backingScale: CGFloat

    private let shadowLayer = CALayer()
    private let imageView: NSImageView
    private let borderShade = CAShapeLayer()
    private let borderLine = CAShapeLayer()

    init(
        frame: NSRect,
        image: NSImage,
        glowMargin: CGFloat,
        cornerRadius: CGFloat,
        backingScale: CGFloat
    ) {
        self.glowMargin = glowMargin
        self.cornerRadius = cornerRadius
        self.backingScale = backingScale

        let imageRect = frame.insetBy(dx: glowMargin, dy: glowMargin)
        imageView = NSImageView(frame: imageRect)
        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.wantsLayer = true
        imageView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.92).cgColor
        imageView.layer?.cornerRadius = cornerRadius
        imageView.layer?.cornerCurve = .continuous
        imageView.layer?.masksToBounds = true

        super.init(frame: frame)
        wantsLayer = true
        guard let root = layer else { return }
        root.backgroundColor = NSColor.clear.cgColor

        // Deep soft drop shadow behind the card.
        shadowLayer.backgroundColor = NSColor.black.cgColor
        shadowLayer.cornerRadius = cornerRadius
        shadowLayer.cornerCurve = .continuous
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOpacity = 0.45
        shadowLayer.shadowRadius = 18
        shadowLayer.shadowOffset = CGSize(width: 0, height: -6)
        root.addSublayer(shadowLayer)

        addSubview(imageView)

        // Capso's signature soft white luminous edge over a subtle dark pass.
        borderShade.fillColor = nil
        borderShade.strokeColor = NSColor.black.withAlphaComponent(0.45).cgColor
        borderShade.lineWidth = 3.5
        borderShade.shadowColor = NSColor.black.cgColor
        borderShade.shadowOpacity = 0.55
        borderShade.shadowRadius = 4
        borderShade.shadowOffset = .zero
        borderShade.contentsScale = backingScale

        borderLine.fillColor = nil
        borderLine.strokeColor = NSColor.white.cgColor
        borderLine.lineWidth = 2.0
        borderLine.shadowColor = NSColor.white.cgColor
        borderLine.shadowOpacity = 1
        borderLine.shadowRadius = 10
        borderLine.shadowOffset = .zero
        borderLine.opacity = 0.92
        borderLine.contentsScale = backingScale

        root.addSublayer(borderShade)
        root.addSublayer(borderLine)
        updateLayerFrames()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        updateLayerFrames()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateLayerFrames()
    }

    private func updateLayerFrames() {
        let imageRect = bounds.insetBy(dx: glowMargin, dy: glowMargin)
        guard imageRect.width > 0, imageRect.height > 0 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageView.frame = imageRect
        shadowLayer.frame = imageRect
        let radius = min(cornerRadius, imageRect.width / 2, imageRect.height / 2)
        let borderRect = imageRect.insetBy(dx: -1, dy: -1)
        let borderPath = CGPath(
            roundedRect: borderRect,
            cornerWidth: min(radius + 1, borderRect.width / 2, borderRect.height / 2),
            cornerHeight: min(radius + 1, borderRect.width / 2, borderRect.height / 2),
            transform: nil
        )
        borderShade.path = borderPath
        borderLine.path = borderPath
        CATransaction.commit()
    }

    func flashBorder() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let keyTimes: [NSNumber] = [0, 0.15, 1]
        let bloom = CAKeyframeAnimation(keyPath: "shadowRadius")
        bloom.values = [10, 22, 10]
        let width = CAKeyframeAnimation(keyPath: "lineWidth")
        width.values = [2.0, 3.6, 2.0]
        let opacity = CAKeyframeAnimation(keyPath: "opacity")
        opacity.values = [0.92, 1.0, 0.92]
        for anim in [bloom, width, opacity] {
            anim.keyTimes = keyTimes
            anim.duration = 0.5
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        }
        borderLine.add(bloom, forKey: "landBloom")
        borderLine.add(width, forKey: "landWidth")
        borderLine.add(opacity, forKey: "landOpacity")
    }
}
