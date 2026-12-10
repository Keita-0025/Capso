import AppKit

/// Tells its owner when ⌘V goes down in any app, before that app sees the
/// key. Every key press passes through unchanged.
@MainActor
final class QuickAccessPasteCompletionObserver {
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var onPaste: (@MainActor () -> Void)?

    init() {}

    /// Starts calling `onPaste` for each ⌘V; a second call only replaces it.
    /// Returns false, without asking for permission, when Accessibility has
    /// not already been granted, the tap cannot be made, or user input has
    /// switched it off.
    @discardableResult
    func start(onPaste: @escaping @MainActor () -> Void) -> Bool {
        if let tap {
            self.onPaste = onPaste
            return CGEvent.tapIsEnabled(tap: tap)
        }
        guard AXIsProcessTrusted(), let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
            callback: { _, type, event, refcon in
                // The tap's source is on the main run loop, and the key press
                // is held here until `onPaste` returns.
                if let refcon {
                    MainActor.assumeIsolated {
                        Unmanaged<QuickAccessPasteCompletionObserver>.fromOpaque(refcon)
                            .takeUnretainedValue().handle(type, event)
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        tapSource = source
        self.onPaste = onPaste
        return true
    }

    func stop() {
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        tap = nil
        tapSource = nil
        onPaste = nil
    }

    isolated deinit {
        stop()
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout:
            // A slow `onPaste` lets macOS switch the tap off; turn it back
            // on. A tap switched off by user input stays off.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .keyDown where Self.isPaste(event):
            onPaste?()
        default:
            break
        }
    }

    /// ⌘V, ⇧⌘V or ⌥⇧⌘V, matched by the character the layout gives the key,
    /// not by a key code. A held key's repeats are not new pastes.
    static func isPaste(_ event: CGEvent) -> Bool {
        let flags = event.flags
        guard event.type == .keyDown, flags.contains(.maskCommand), !flags.contains(.maskControl),
              event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
              let key = NSEvent(cgEvent: event) else { return false }
        return [key.characters, key.charactersIgnoringModifiers].contains { $0?.lowercased() == "v" }
    }
}
