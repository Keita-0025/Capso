// App/Sources/Recording/EscapeHotKey.swift
import AppKit
import Carbon.HIToolbox

private let escapeHotKeySignature: OSType = 0x4370_4573 // "CpEs"

/// A global Escape key for the time it is registered.
///
/// It is a Carbon hot key, like the app's other shortcuts, so it works without
/// Accessibility or Input Monitoring permission. While registered, Escape goes
/// to Capso only.
@MainActor
final class EscapeHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let onPress: @MainActor () -> Void

    init(onPress: @escaping @MainActor () -> Void) {
        self.onPress = onPress
    }

    func register() {
        guard hotKeyRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let error = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                // Other hot keys (the app's shortcuts) belong to other handlers.
                guard error == noErr, hotKeyID.signature == escapeHotKeySignature else {
                    return OSStatus(eventNotHandledErr)
                }
                let hotKey = Unmanaged<EscapeHotKey>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in hotKey.onPress() }
                return noErr
            },
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &handlerRef
        )
        guard status == noErr else { return }
        RegisterEventHotKey(
            UInt32(kVK_Escape),
            0,
            EventHotKeyID(signature: escapeHotKeySignature, id: 1),
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
    }
}

/// Decides whether an Escape press during recording should discard it.
/// Within `instantDiscardWindow` seconds of recording start, a single press
/// discards immediately (accidental start). After that, two presses within
/// `doublePressInterval` seconds are required so a stray Esc won't discard.
struct RecordingEscapeDiscardPolicy {
    let instantDiscardWindow: TimeInterval
    let doublePressInterval: TimeInterval

    private var recordingStartTime: TimeInterval?
    private var lastEscapeTime: TimeInterval?

    init(
        instantDiscardWindow: TimeInterval = 2.0,
        doublePressInterval: TimeInterval = 0.6
    ) {
        self.instantDiscardWindow = instantDiscardWindow
        self.doublePressInterval = doublePressInterval
    }

    mutating func reset(recordingStartTime: TimeInterval) {
        self.recordingStartTime = recordingStartTime
        self.lastEscapeTime = nil
    }

    /// Returns `true` when the recording should be discarded.
    mutating func handleEscape(at now: TimeInterval) -> Bool {
        if let start = recordingStartTime, now - start <= instantDiscardWindow {
            lastEscapeTime = nil
            return true
        }
        if let previous = lastEscapeTime, now - previous <= doublePressInterval {
            lastEscapeTime = nil
            return true
        }
        lastEscapeTime = now
        return false
    }
}

