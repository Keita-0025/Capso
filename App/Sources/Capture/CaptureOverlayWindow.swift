// App/Sources/Capture/CaptureOverlayWindow.swift
import AppKit
import CaptureKit
import SharedKit

enum CaptureOverlayShortcutAction: Equatable {
    case selectArea
    case selectWindow
    case selectFullScreen

    init?(keyCode: UInt16) {
        switch keyCode {
        case 0: self = .selectArea
        case 13: self = .selectWindow
        case 3: self = .selectFullScreen
        default: return nil
        }
    }

    init?(event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !event.isARepeat,
              modifiers.intersection([.command, .option, .control]).isEmpty else {
            return nil
        }
        self.init(keyCode: event.keyCode)
    }
}

@MainActor
final class CaptureOverlayWindow: NSPanel {
    var onAreaSelected: ((CGRect, NSScreen) -> Void)?
    var onWindowSelected: ((CGWindowID) -> Void)?
    var onCancelled: (() -> Void)?
    var onSpaceToggle: (() -> Void)?
    var onShortcutAction: ((CaptureOverlayShortcutAction) -> Void)?

    private let settings: AppSettings
    private let handlesGlobalKeyEvents: Bool
    private var overlayView: CaptureOverlayView!
    private var globalEscMonitor: Any?
    private var localEscMonitor: Any?
    private var localFlagsMonitor: Any?

    init(
        screen: NSScreen,
        settings: AppSettings,
        handlesGlobalKeyEvents: Bool
    ) {
        self.settings = settings
        self.handlesGlobalKeyEvents = handlesGlobalKeyEvents
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.level = .screenSaver
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.ignoresMouseEvents = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.isMovable = false
        self.acceptsMouseMovedEvents = true
        self.hidesOnDeactivate = false

        // Prevent this window from causing app activation changes
        let preventsActivationSel = NSSelectorFromString("_setPreventsActivation:")
        if responds(to: preventsActivationSel) {
            perform(preventsActivationSel, with: NSNumber(value: true))
        }

        overlayView = CaptureOverlayView(
            frame: NSRect(origin: .zero, size: screen.frame.size),
            settings: settings
        )
        overlayView.onSelectionComplete = { [weak self] rect in
            guard let self, let screen = self.screen else { return }
            self.onAreaSelected?(rect, screen)
        }
        overlayView.onWindowSelected = { [weak self] windowID in
            self?.onWindowSelected?(windowID)
        }
        overlayView.onCancel = { [weak self] in
            EscapeKeyPressSwallower.shared.swallowRemainder(of: NSApp.currentEvent)
            self?.onCancelled?()
        }
        overlayView.onSpaceToggle = { [weak self] in
            self?.onSpaceToggle?()
        }

        self.contentView = overlayView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func activate(mode: CaptureOverlayMode = .area) {
        overlayView.setMode(mode)
        overlayView.resetSelection()

        orderFrontRegardless()
        makeKey()
        makeFirstResponder(overlayView)

        overlayView.prepareForPresentation()
        installKeyMonitor()
    }

    func setFrozenBackground(_ image: CGImage) {
        overlayView.frozenBackground = image
        overlayView.needsDisplay = true
        overlayView.displayIfNeeded()
    }

    func setPointerOverPanel(_ isOver: Bool) {
        overlayView.setPointerOverPanel(isOver)
    }

    func deactivate() {
        overlayView.restoreCursorIfNeeded()
        removeKeyMonitor()
        orderOut(nil)
    }

    private func installKeyMonitor() {
        if handlesGlobalKeyEvents {
            globalEscMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                DispatchQueue.main.async {
                    self?.handleGlobalKeyEvent(event)
                }
            }
        }
        localEscMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .keyUp],
            handler: makeLocalKeyMonitorHandler()
        )
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.overlayView.handleFlagsChanged(event)
            return event
        }
    }

    func handleGlobalKeyEvent(_ event: NSEvent) {
        guard handlesGlobalKeyEvents else { return }
        switch event.keyCode {
        case 53:
            onCancelled?()
        case 49:
            overlayView.requestSpaceToggle()
        default:
            if let action = CaptureOverlayShortcutAction(event: event) {
                onShortcutAction?(action)
            }
        }
    }

    func makeLocalKeyMonitorHandler() -> (NSEvent) -> NSEvent? {
        { [weak self] event in
            guard let self else { return event }
            return self.handleLocalKeyEvent(event)
        }
    }

    func handleLocalKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard event.windowNumber == windowNumber else { return event }
        if overlayView.handleCenterLockKeyEvent(event) {
            return nil
        }
        guard event.type == .keyDown else { return event }
        switch event.keyCode {
        case 53:
            EscapeKeyPressSwallower.shared.swallowRemainder(of: event)
            onCancelled?()
            return nil
        case 49:
            overlayView.requestSpaceToggle()
            return nil
        default:
            guard let action = CaptureOverlayShortcutAction(event: event),
                  onShortcutAction != nil else {
                return event
            }
            onShortcutAction?(action)
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let globalEscMonitor {
            NSEvent.removeMonitor(globalEscMonitor)
            self.globalEscMonitor = nil
        }
        if let localEscMonitor {
            NSEvent.removeMonitor(localEscMonitor)
            self.localEscMonitor = nil
        }
        if let localFlagsMonitor {
            NSEvent.removeMonitor(localFlagsMonitor)
            self.localFlagsMonitor = nil
        }
    }
}
