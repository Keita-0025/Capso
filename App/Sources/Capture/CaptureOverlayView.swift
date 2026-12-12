// App/Sources/Capture/CaptureOverlayView.swift
import AppKit
import CaptureKit
import SharedKit

// MARK: - Notification extensions

extension Notification.Name {
    static let openPreferencesTab = Notification.Name("openPreferencesTab")
    static let openScreenshotSettings = Notification.Name("openScreenshotSettings")
    /// Posted by PreferencesWindow when the window is already open and the
    /// caller wants the visible Preferences UI to switch to a specific tab.
    /// Only PreferencesView observes this — NOT AppDelegate (which would cause
    /// infinite recursion through show(tab:) → post → observer → show(tab:)).
    static let preferencesSwitchTab = Notification.Name("preferencesSwitchTab")
}

enum CaptureOverlayMode {
    case area
    case windowSelection([WindowInfo])
}

@MainActor
final class CaptureOverlayView: NSView {
    var onSelectionComplete: ((CGRect) -> Void)?
    var onWindowSelected: ((CGWindowID) -> Void)?
    var onCancel: (() -> Void)?
    var onSpaceToggle: (() -> Void)?

    private let settings: AppSettings

    private var mode: CaptureOverlayMode = .area
    private var isDragging = false
    private var dragStart: NSPoint = .zero
    private var dragEnd: NSPoint = .zero
    /// Whether Shift is currently held, locking the area drag to a 1:1 square.
    private var squareLock = false
    /// Whether the configurable extra key (default C) is held. Center lock is
    /// `squareLock && centerLockKeyHeld`.
    private var centerLockKeyHeld = false
    /// Last raw (unconstrained) pointer location during an area drag, so a live
    /// Shift toggle can recompute the constrained corner.
    private var lastRawEnd: NSPoint = .zero
    private var currentMouseLocation: NSPoint?
    private var isPointerOverPanel = false
    /// The light that stands in for the hidden system pointer.
    private let glowCursor = GlowCursor()
    /// Where this pass of `draw` put the pointer light; nil hides it.
    private var glowPointThisDraw: NSPoint?

    // Window selection state (used by Record Window mode)
    private var hoveredWindowID: CGWindowID?
    private var hoveredWindowFrame: CGRect = .zero
    private var hoveredWindowName: String = ""
    private var availableWindows: [WindowInfo] = []

    // Tap-vs-drag detection so a plain tap dismisses the area capture overlay.
    private var pressPoint: NSPoint = .zero
    private var dragExceededThreshold = false
    private static let tapDragThreshold: CGFloat = 3

    private var cursorHidden = false

    /// Pre-captured frozen screenshot. When set, drawn as the background
    /// instead of being transparent, preserving dropdown menus/popups.
    var frozenBackground: CGImage?

    // Overlay appearance
    private let windowHighlightColor = NSColor.systemBlue.withAlphaComponent(0.3)
    private let windowBorderColor = NSColor.systemBlue
    private let dimensionBgColor = NSColor.black.withAlphaComponent(0.7)
    private let dimensionTextColor = NSColor.white

    init(
        frame: NSRect,
        settings: AppSettings
    ) {
        self.settings = settings
        super.init(frame: frame)
        glowCursor.attach(to: self)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func resetSelection() {
        isDragging = false
        dragStart = .zero
        dragEnd = .zero
        hoveredWindowID = nil
        currentMouseLocation = nil
        centerLockKeyHeld = false
        dragExceededThreshold = false
        needsDisplay = true
    }

    /// Prepare the overlay after the window is on-screen and key so the
    /// cursor/reticle are initialized from the current mouse position instead
    /// of waiting for the first mouse-moved event.
    func prepareForPresentation() {
        syncCurrentMouseLocation()

        // Only hide cursor in area mode — we draw our own pointer light.
        // In window selection mode, keep the normal cursor visible so
        // the user can see where they're pointing.
        if case .area = mode {
            if !cursorHidden {
                NSCursor.hide()
                cursorHidden = true
            }
        } else {
            restoreCursorIfNeeded()
        }

        window?.invalidateCursorRects(for: self)
        needsDisplay = true
        displayIfNeeded()
    }

    /// Restore cursor if hidden — safe to call multiple times
    func restoreCursorIfNeeded() {
        if cursorHidden {
            NSCursor.unhide()
            cursorHidden = false
        }
    }

    /// The reticle is drawn underneath panels above the overlay (like the
    /// recording mode rail), so show the system cursor while over them.
    func setPointerOverPanel(_ isOver: Bool) {
        isPointerOverPanel = isOver
        guard case .area = mode, !isDragging else { return }
        if isOver {
            restoreCursorIfNeeded()
            currentMouseLocation = nil
            needsDisplay = true
        } else if !cursorHidden {
            NSCursor.hide()
            cursorHidden = true
        }
    }

    private func restoreCursor() {
        restoreCursorIfNeeded()
    }

    /// Seed the reticle from the current pointer location so area capture
    /// starts with the crosshair under the cursor even before the first
    /// mouse-moved event arrives.
    private func syncCurrentMouseLocation() {
        guard let window else {
            currentMouseLocation = nil
            return
        }

        let screenLocation = NSEvent.mouseLocation
        guard let screenFrame = window.screen?.frame,
              screenFrame.contains(screenLocation) else {
            currentMouseLocation = nil
            return
        }

        let windowPoint = window.convertPoint(fromScreen: screenLocation)
        currentMouseLocation = convert(windowPoint, from: nil)
    }

    func setMode(_ mode: CaptureOverlayMode) {
        self.mode = mode
        switch mode {
        case .windowSelection(let windows):
            self.availableWindows = windows
        case .area:
            self.availableWindows = []
        }
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        glowPointThisDraw = nil
        switch mode {
        case .area:
            drawAreaMode(in: context)
        case .windowSelection:
            drawWindowSelectionMode(in: context)
        }
        glowCursor.move(to: glowPointThisDraw)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            glowCursor.stop()
        } else {
            glowCursor.refreshTheme()
            glowCursor.layout()
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        glowCursor.layout()
    }

    private func drawAreaMode(in context: CGContext) {
        if isDragging {
            drawSelectionBox(self.selectionRect, in: context)
        }
        glowPointThisDraw = currentMouseLocation
    }

    private func drawSelectionBox(_ rect: CGRect, in context: CGContext) {
        let palette = CaptureGlowPalette(theme: settings.screenshotGlowTheme)

        // Subtle themed fill inside the selection rectangle.
        context.saveGState()
        context.setFillColor(palette.selectionFillNSColor.cgColor)
        context.fill(rect)
        context.restoreGState()

        // Inner hairline to help the frame read on bright or dark backgrounds.
        context.saveGState()
        context.setStrokeColor(palette.selectionInnerStrokeNSColor.cgColor)
        context.setLineWidth(1.0)
        context.stroke(rect.insetBy(dx: 1, dy: 1))
        context.restoreGState()

        // Contrast under-stroke (dark halo for light themes, metallic silver rim for glossy black).
        context.saveGState()
        context.setShadow(
            offset: .zero,
            blur: palette.isDarkCore ? 7 : 6,
            color: palette.shadeShadowNSColor.withAlphaComponent(palette.isDarkCore ? 0.85 : 0.45).cgColor
        )
        context.setStrokeColor(palette.shadeNSColor.cgColor)
        context.setLineWidth(palette.isDarkCore ? 3.2 : 2.6)
        context.stroke(rect)
        context.restoreGState()

        // Themed selection border with glow.
        context.saveGState()
        if palette.isRainbow,
           let gradient = CGGradient(
               colorsSpace: CGColorSpaceCreateDeviceRGB(),
               colors: palette.ringCGColors as CFArray,
               locations: nil
           ) {
            context.setShadow(
                offset: .zero,
                blur: 8,
                color: palette.glowNSColor.withAlphaComponent(0.75).cgColor
            )
            context.addRect(rect)
            context.setLineWidth(2.0)
            context.replacePathWithStrokedPath()
            context.clip()
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: rect.minX, y: rect.maxY),
                end: CGPoint(x: rect.maxX, y: rect.minY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        } else {
            context.setShadow(
                offset: .zero,
                blur: 10,
                color: palette.glowNSColor.withAlphaComponent(palette.isDarkCore ? 0.9 : 0.8).cgColor
            )
            context.setStrokeColor(palette.coreNSColor.withAlphaComponent(0.96).cgColor)
            context.setLineWidth(palette.isDarkCore ? 2.0 : 1.6)
            context.stroke(rect)
        }
        context.restoreGState()
    }

    private func drawWindowSelectionMode(in context: CGContext) {
        if hoveredWindowID != nil {
            highlightWindow(
                frame: hoveredWindowFrame,
                name: hoveredWindowName,
                showLabel: true,
                in: context
            )
        }
    }

    private func highlightWindow(
        frame: CGRect,
        name: String,
        showLabel: Bool,
        in context: CGContext
    ) {
        let viewRect = screenRectToViewRect(frame)
        let cornerRadius: CGFloat = 10
        let roundedPath = CGPath(
            roundedRect: viewRect,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )

        let palette = CaptureGlowPalette(theme: settings.screenshotGlowTheme)
        let borderColor = settings.screenshotGlowTheme == .white ? windowBorderColor : palette.coreNSColor
        let fillColor = settings.screenshotGlowTheme == .white
            ? windowHighlightColor
            : (palette.isDarkCore
                ? palette.coreNSColor.withAlphaComponent(0.24)
                : palette.glowNSColor.withAlphaComponent(0.24))

        if palette.isRainbow,
           let gradient = CGGradient(
               colorsSpace: CGColorSpaceCreateDeviceRGB(),
               colors: palette.ringCGColors as CFArray,
               locations: nil
           ) {
            context.saveGState()
            context.addPath(roundedPath)
            context.setLineWidth(3.0)
            context.replacePathWithStrokedPath()
            context.clip()
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: viewRect.minX, y: viewRect.maxY),
                end: CGPoint(x: viewRect.maxX, y: viewRect.minY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
            context.restoreGState()
        } else {
            context.saveGState()
            if palette.isDarkCore {
                context.setShadow(
                    offset: .zero,
                    blur: 8,
                    color: palette.glowNSColor.withAlphaComponent(0.85).cgColor
                )
            }
            context.setStrokeColor(borderColor.cgColor)
            context.setLineWidth(3.0)
            context.addPath(roundedPath)
            context.strokePath()
            context.restoreGState()
        }

        context.setFillColor(fillColor.cgColor)
        context.addPath(roundedPath)
        context.fillPath()

        if showLabel {
            drawWindowLabel(name: name, for: viewRect, in: context)
        }
    }

    private func displayName(for window: WindowInfo) -> String {
        if window.appName.isEmpty || window.title == window.appName {
            return window.title
        }
        return "\(window.appName) — \(window.title)"
    }

    private func drawWindowLabel(name: String, for rect: CGRect, in context: CGContext) {
        let font = NSFont.safeSystemFont(ofSize: 13, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: dimensionTextColor
        ]
        let size = (name as NSString).size(withAttributes: attributes)
        let padding: CGFloat = 8
        let labelWidth = size.width + padding * 2
        let labelHeight = size.height + padding

        let visibleRect = visibleScreenRectInViewCoordinates()
        let minLabelX = visibleRect.minX + 8
        let maxLabelX = max(minLabelX, visibleRect.maxX - labelWidth - 8)
        let labelX = min(max(rect.midX - labelWidth / 2, minLabelX), maxLabelX)

        let minLabelY = visibleRect.minY + 8
        let maxLabelY = max(minLabelY, visibleRect.maxY - labelHeight - 8)
        let preferredAboveY = rect.maxY + 8
        let preferredBelowY = rect.minY - labelHeight - 8
        let labelY: CGFloat
        if preferredAboveY <= maxLabelY {
            labelY = preferredAboveY
        } else if preferredBelowY >= minLabelY {
            labelY = preferredBelowY
        } else {
            labelY = min(max(preferredAboveY, minLabelY), maxLabelY)
        }

        let bgRect = CGRect(x: labelX, y: labelY, width: labelWidth, height: labelHeight)
        context.setFillColor(dimensionBgColor.cgColor)
        let path = CGPath(roundedRect: bgRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        context.addPath(path)
        context.fillPath()

        let textPoint = NSPoint(x: labelX + padding, y: labelY + (labelHeight - size.height) / 2)
        (name as NSString).draw(at: textPoint, withAttributes: attributes)
    }

    private func visibleScreenRectInViewCoordinates() -> CGRect {
        guard let screen = window?.screen else { return bounds }
        let screenFrame = screen.frame
        let visibleFrame = screen.visibleFrame
        return CGRect(
            x: visibleFrame.minX - screenFrame.minX,
            y: visibleFrame.minY - screenFrame.minY,
            width: visibleFrame.width,
            height: visibleFrame.height
        )
    }

    /// Convert ScreenCaptureKit global top-left coordinates to view-local
    /// bottom-left coordinates for the overlay's display.
    private func screenRectToViewRect(_ screenRect: CGRect) -> CGRect {
        guard let screen = window?.screen else { return screenRect }
        let displayBounds = CGDisplayBounds(screen.displayID)
        let localTopLeftY = screenRect.origin.y - displayBounds.origin.y
        let viewY = displayBounds.height - localTopLeftY - screenRect.height
        return CGRect(
            x: screenRect.origin.x - displayBounds.origin.x,
            y: viewY,
            width: screenRect.width,
            height: screenRect.height
        )
    }

    /// The live selection built from the drag anchors. Internal so interaction
    /// tests can assert mid-drag state.
    var selectionRect: CGRect {
        if isCenterLocked {
            return CaptureSelectionGeometry.rect(
                from: dragStart,
                to: lastRawEnd,
                in: bounds,
                minSize: .zero,
                aspectRatio: 1,
                centered: true
            )
        }
        let x = min(dragStart.x, dragEnd.x)
        let y = min(dragStart.y, dragEnd.y)
        let w = abs(dragEnd.x - dragStart.x)
        let h = abs(dragEnd.y - dragStart.y)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private var isCenterLocked: Bool {
        squareLock && centerLockKeyHeld
    }

    // MARK: - Window Hit Testing

    /// Find which window contains the given screen-coordinate point.
    private func windowUnderCursor(at screenPoint: CGPoint) -> WindowInfo? {
        for window in availableWindows {
            if window.frame.contains(screenPoint) {
                return window
            }
        }
        return nil
    }

    /// Convert view-local bottom-left coordinates to ScreenCaptureKit global
    /// top-left coordinates.
    private func viewPointToScreenPoint(_ viewPoint: NSPoint) -> CGPoint {
        guard let screen = window?.screen else { return viewPoint }
        let displayBounds = CGDisplayBounds(screen.displayID)
        let screenX = viewPoint.x + displayBounds.origin.x
        let screenY = displayBounds.origin.y + displayBounds.height - viewPoint.y
        return CGPoint(x: screenX, y: screenY)
    }

    // MARK: - Mouse Events

    override func mouseDown(with event: NSEvent) {
        switch mode {
        case .area:
            let loc = convert(event.locationInWindow, from: nil)
            lastRawEnd = loc
            squareLock = event.modifierFlags.contains(.shift)
            centerLockKeyHeld = isCenterLockKeyPressed(alongside: event)

            pressPoint = loc
            dragExceededThreshold = false

            isDragging = true
            dragStart = loc
            dragEnd = dragStart
            needsDisplay = true

        case .windowSelection:
            if let windowID = hoveredWindowID {
                restoreCursor()
                onWindowSelected?(windowID)
            }
        }
    }

    /// Apply 1:1 square constraint when Shift is held, clamped to view bounds.
    private func constrainedDragEnd(rawEnd: NSPoint) -> NSPoint {
        guard let ratio = CaptureSelectionGeometry.selectionAspectRatio(
            presetRatio: nil,
            squareLock: squareLock
        ) else {
            return rawEnd
        }

        let dx = rawEnd.x - dragStart.x
        let dy = rawEnd.y - dragStart.y

        var endX: CGFloat
        var endY: CGFloat

        if abs(dx) >= abs(dy) {
            let constrainedH = abs(dx) / ratio
            endX = dragStart.x + dx
            endY = dragStart.y + (dy >= 0 ? constrainedH : -constrainedH)
        } else {
            let constrainedW = abs(dy) * ratio
            endX = dragStart.x + (dx >= 0 ? constrainedW : -constrainedW)
            endY = dragStart.y + dy
        }

        let minX: CGFloat = 0
        let minY: CGFloat = 0
        let maxX = bounds.width
        let maxY = bounds.height

        if endX < minX {
            let clampedWidth = dragStart.x - minX
            let clampedHeight = clampedWidth / ratio
            endX = minX
            endY = dragStart.y + (endY >= dragStart.y ? clampedHeight : -clampedHeight)
        } else if endX > maxX {
            let clampedWidth = maxX - dragStart.x
            let clampedHeight = clampedWidth / ratio
            endX = maxX
            endY = dragStart.y + (endY >= dragStart.y ? clampedHeight : -clampedHeight)
        }

        if endY < minY {
            let clampedHeight = dragStart.y - minY
            let clampedWidth = clampedHeight * ratio
            endY = minY
            endX = dragStart.x + (endX >= dragStart.x ? clampedWidth : -clampedWidth)
        } else if endY > maxY {
            let clampedHeight = maxY - dragStart.y
            let clampedWidth = clampedHeight * ratio
            endY = maxY
            endX = dragStart.x + (endX >= dragStart.x ? clampedWidth : -clampedWidth)
        }

        return NSPoint(x: endX, y: endY)
    }

    override func mouseDragged(with event: NSEvent) {
        guard case .area = mode else { return }
        let rawEnd = convert(event.locationInWindow, from: nil)
        if !dragExceededThreshold,
           hypot(rawEnd.x - pressPoint.x, rawEnd.y - pressPoint.y) > Self.tapDragThreshold {
            dragExceededThreshold = true
        }
        lastRawEnd = rawEnd
        squareLock = event.modifierFlags.contains(.shift)
        dragEnd = constrainedDragEnd(rawEnd: rawEnd)
        currentMouseLocation = reticlePoint

        if !cursorHidden {
            NSCursor.hide()
            cursorHidden = true
        }

        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard case .area = mode else { return }
        let rawEnd = convert(event.locationInWindow, from: nil)
        squareLock = event.modifierFlags.contains(.shift)
        dragEnd = constrainedDragEnd(rawEnd: rawEnd)
        isDragging = false

        let rect = selectionRect
        let isTap = !dragExceededThreshold
            && hypot(rawEnd.x - pressPoint.x, rawEnd.y - pressPoint.y) <= Self.tapDragThreshold
        if rect.width <= 5 || rect.height <= 5 {
            if isTap {
                cancelOverlay()
                needsDisplay = true
                return
            }
        }
        if rect.width > 5 && rect.height > 5 {
            restoreCursorIfNeeded()
            onSelectionComplete?(rect)
        }
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        currentMouseLocation = isPointerOverPanel ? nil : convert(event.locationInWindow, from: nil)

        switch mode {
        case .area:
            break
        case .windowSelection:
            if let currentMouseLocation {
                let screenPoint = viewPointToScreenPoint(currentMouseLocation)
                if let window = windowUnderCursor(at: screenPoint) {
                    hoveredWindowID = window.id
                    hoveredWindowFrame = window.frame
                    hoveredWindowName = displayName(for: window)
                } else {
                    hoveredWindowID = nil
                }
            } else {
                hoveredWindowID = nil
            }
        }

        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        switch mode {
        case .area:
            if isDragging {
                cancelCurrentSelection()
            } else {
                cancelOverlay()
            }

        case .windowSelection:
            cancelOverlay()
        }
    }

    override func keyDown(with event: NSEvent) {
        if handleCenterLockKeyEvent(event) {
            return
        }
        if event.keyCode == 53 { // ESC
            cancelOverlay()
        } else if event.keyCode == 49 { // Space
            requestSpaceToggle()
        }
    }

    override func keyUp(with event: NSEvent) {
        if handleCenterLockKeyEvent(event) {
            return
        }
        super.keyUp(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        handleFlagsChanged(event)
        super.flagsChanged(with: event)
    }

    /// Toggling Shift mid-drag re-runs the constraint against the last pointer
    /// location so the 1:1 square lock engages/releases live.
    private func updateSquareLockDuringDrag(with event: NSEvent) {
        guard case .area = mode, isDragging else { return }
        let shiftNow = event.modifierFlags.contains(.shift)
        guard shiftNow != squareLock else { return }
        squareLock = shiftNow
        recomputeConstrainedSelection()
    }

    @discardableResult
    func handleCenterLockKeyEvent(_ event: NSEvent) -> Bool {
        let shortcut = settings.squareCenterLockShortcut
        guard event.keyCode == shortcut.keyCode, !event.isARepeat else { return false }

        if event.type == .keyUp {
            centerLockKeyHeld = false
        } else if event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            centerLockKeyHeld = true
        } else {
            return false
        }

        recomputeConstrainedSelection()
        return true
    }

    private func isCenterLockKeyPressed(alongside event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .option, .control]).isEmpty
            && settings.squareCenterLockShortcut.isHardwareKeyPressed
    }

    private func recomputeConstrainedSelection() {
        guard case .area = mode, isDragging else { return }
        dragEnd = constrainedDragEnd(rawEnd: lastRawEnd)
        currentMouseLocation = reticlePoint
        needsDisplay = true
    }

    private var reticlePoint: NSPoint {
        guard isCenterLocked else { return dragEnd }
        let rect = selectionRect
        return NSPoint(
            x: lastRawEnd.x >= dragStart.x ? rect.maxX : rect.minX,
            y: lastRawEnd.y >= dragStart.y ? rect.maxY : rect.minY
        )
    }

    func handleFlagsChanged(_ event: NSEvent) {
        updateSquareLockDuringDrag(with: event)
    }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func requestSpaceToggle() {
        guard !isDragging, onSpaceToggle != nil else { return }
        onSpaceToggle?()
    }

    private func cancelCurrentSelection() {
        isDragging = false
        let currentLocation = currentMouseLocation ?? .zero
        dragStart = currentLocation
        dragEnd = currentLocation
        needsDisplay = true
    }

    private func cancelOverlay() {
        restoreCursorIfNeeded()
        onCancel?()
    }
}
