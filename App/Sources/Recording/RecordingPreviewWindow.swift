import AppKit
import SwiftUI
import SharedKit

@MainActor
final class RecordingPreviewWindow: NSPanel, StackedCaptureCard {
    var onClose: (() -> Void)?
    var onDeleteCapture: (() -> Void)?
    /// Called once the card starts to go, whatever closed it: its close
    /// button, auto-close, a drop, Delete, or newer cards pushing it out.
    var onDismissed: (() -> Void)?
    var clipboardItem: CaptureCardClipboardItem?
    private let captureFileURLProvider: () -> URL?
    var captureFileURL: URL? { captureFileURLProvider() ?? (try? clipboardItem?.fileURL()) }
    var quickAccessSettings: AppSettings { settings }

    private static let dismissalEdgeInset: CGFloat = 8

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
        close()
    }
    private(set) var stackFrame: CGRect = .zero
    var isDeletingCapture = false

    /// Reactive state shared with the card view.
    let state: RecordingPreviewState

    private var autoDismissTimer: Timer?
    private var closeAnimationID = UUID()
    private var nextCloseDelay: TimeInterval = 0
    private var nextDismissalBatchCount = 1
    private var nextDismissalEmitsOwnSmoke = true
    private var isClosing = false
    private var isTrayHovered = false
    private var alphaBeforePileDrag: CGFloat?
    private let settings: AppSettings
    let stackScreen: NSScreen

    private var shouldPauseAutoDismiss: Bool {
        state.isHovering || isTrayHovered || alphaBeforePileDrag != nil || CaptureCardStack.shared.isLocked
    }

    init(
        thumbnail: NSImage?,
        duration: String,
        state: RecordingPreviewState,
        settings: AppSettings,
        dragFileURL: @escaping () -> URL? = { nil }
    ) {
        self.state = state
        self.settings = settings
        self.captureFileURLProvider = dragFileURL

        // Same size as a screenshot card.
        let windowWidth: CGFloat = 288
        let windowHeight: CGFloat = 166

        let screen = NSScreen.main ?? NSScreen.screens.first!
        self.stackScreen = screen
        let contentRect = QuickAccessStackGeometry.frame(
            position: settings.quickAccessPosition,
            screenFrame: screen.frame,
            visibleFrame: screen.visibleFrame,
            windowSize: CGSize(width: windowWidth, height: windowHeight),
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
        self.collectionBehavior = [.canJoinAllSpaces, .transient]
        // Dragging the exposed card border gathers the entire stack. The
        // thumbnail remains a separate drag source for one recording.
        self.isMovableByWindowBackground = false
        self.animationBehavior = .utilityWindow
        self.hidesOnDeactivate = false

        let view = RecordingPreviewView(
            thumbnail: thumbnail,
            duration: duration,
            state: state,
            onClose: { [weak self] in self?.onClose?() },
            dragFileURL: dragFileURL,
            // Dropped into another app, the card goes like a screenshot's
            // does; the recording stays in the history.
            onDragEnded: { [weak self] dropped in
                guard let self, dropped, self.settings.quickAccessCloseAfterDrag else { return }
                self.onClose?()
            }
        )

        let hostingView = HoverTrackingHostingView(rootView: view)
        hostingView.wantsLayer = true
        hostingView.onHoverChanged = { [weak self] hovering in self?.hoverChanged(hovering) }
        self.contentView = hostingView
        let bounds = hostingView.bounds
        let pileGrip = PileGripView(
            frame: bounds,
            displayID: screen.displayID,
            excludedRect: CaptureCardStack.photoRect(of: CGRect(origin: .zero, size: bounds.size))
                .insetBy(dx: CardTray.photoCutoutInsetX, dy: CardTray.photoCutoutInsetY)
        )
        pileGrip.autoresizingMask = [.width, .height]
        hostingView.addSubview(pileGrip)
    }

    func show() {
        let finalFrame = frame
        var startFrame = finalFrame
        startFrame.origin.y -= 20
        setFrame(startFrame, display: false)
        alphaValue = 0

        makeKeyAndOrderFront(nil)

        // The pile's frame stretches to take the card as it arrives.
        CaptureCardStack.shared.lightUp(landing: self, at: finalFrame, after: 0.3)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.3
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.animator().setFrame(finalFrame, display: true)
            self.animator().alphaValue = 1
        }

        scheduleAutoDismiss()
    }

    private func scheduleAutoDismiss() {
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
        // A hover-exit can arrive while the panel fades out; a timer started
        // then would close whichever preview is current by that time.
        guard settings.quickAccessAutoClose, !isClosing, !shouldPauseAutoDismiss else { return }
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

    private func updateAutoDismissForPauseState() {
        guard !isClosing else { return }
        if shouldPauseAutoDismiss {
            autoDismissTimer?.invalidate()
            autoDismissTimer = nil
        } else {
            scheduleAutoDismiss()
        }
    }

    func repositionForStack(index: Int, count: Int, animated: Bool) {
        guard !isClosing else { return }
        let newFrame = QuickAccessStackGeometry.frame(
            position: settings.quickAccessPosition,
            screenFrame: stackScreen.frame,
            visibleFrame: stackScreen.visibleFrame,
            windowSize: frame.size,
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
        scheduleAutoDismiss()
    }

    func beginPileDrag() {
        guard !isClosing, alphaBeforePileDrag == nil else { return }
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
        if isTrayHovered {
            isTrayHovered = false
            resetTrayHoverTransform()
        }
        alphaBeforePileDrag = alphaValue
        alphaValue = 0
        ignoresMouseEvents = true
    }

    func endPileDrag(dropped: Bool) {
        guard let alpha = alphaBeforePileDrag else { return }
        alphaBeforePileDrag = nil
        if dropped, settings.quickAccessCloseAfterDrag {
            onClose?()
            return
        }
        alphaValue = alpha
        ignoresMouseEvents = false
        updateAutoDismissForPauseState()
    }

    func setTrayHovered(_ hovering: Bool) {
        guard !isClosing else { return }
        guard isTrayHovered != hovering else { return }
        isTrayHovered = hovering
        updateAutoDismissForPauseState()
        animateTrayHoverTransform(hovered: hovering)
    }

    func lockChanged() {
        updateAutoDismissForPauseState()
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

    /// Keep the preview up while the pointer is on it (to drag or click),
    /// and restart the full auto-close countdown once it leaves.
    private func hoverChanged(_ hovering: Bool) {
        state.isHovering = hovering
        updateAutoDismissForPauseState()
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
        resetTrayHoverTransform()
        CaptureCardStack.shared.remove(self)
        ignoresMouseEvents = true
        onDismissed?()
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
        let animationID = UUID()
        closeAnimationID = animationID

        guard isVisible, alphaValue > 0 else {
            super.close()
            return
        }

        let currentFrame = frame
        let position = settings.quickAccessPosition
        let endFrame = dismissalEndFrame(for: position)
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
                    self.animateDismissalContent(for: position, duration: duration, timing: timing)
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

    private func dismissalEndFrame(for position: QuickAccessPosition) -> NSRect {
        let currentFrame = frame
        var endFrame = currentFrame
        let screenFrame = stackScreen.frame
        switch position {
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
        let size = NSSize(
            width: min(endFrame.width, screenFrame.width),
            height: min(endFrame.height, screenFrame.height)
        )
        return NSRect(
            x: min(max(endFrame.minX, screenFrame.minX), screenFrame.maxX - size.width),
            y: min(max(endFrame.minY, screenFrame.minY), screenFrame.maxY - size.height),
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
        layer.add(animation, forKey: "recordingDismissal")
    }
}

/// Hosting view that reports pointer enter/exit even while Capso is not the
/// active app. SwiftUI's `onHover` only fires in the active app, and this
/// non-activating panel usually sits over another app's window.
private final class HoverTrackingHostingView<Content: View>: NSHostingView<Content> {
    var onHoverChanged: ((Bool) -> Void)?
    private var hoverTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChanged?(false)
    }
}
