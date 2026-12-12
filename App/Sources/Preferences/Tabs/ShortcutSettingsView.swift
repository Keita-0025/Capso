// App/Sources/Preferences/Tabs/ShortcutSettingsView.swift
import SwiftUI
import AppKit
import KeyboardShortcuts
import SharedKit

enum CardLockShortcutMigration {
    private static let previousDefault = KeyboardShortcuts.Shortcut(.m, modifiers: [.command])
    private static let currentDefault = KeyboardShortcuts.Shortcut(
        .eight,
        modifiers: [.command, .control, .option, .shift]
    )

    static func shortcutToMigrate(
        currentShortcut: KeyboardShortcuts.Shortcut?,
        legacyShortcut: KeyboardShortcuts.Shortcut?
    ) -> KeyboardShortcuts.Shortcut? {
        let currentIsDefault = currentShortcut == nil || currentShortcut == currentDefault
        guard currentIsDefault,
              let legacyShortcut,
              legacyShortcut != previousDefault else { return nil }
        return legacyShortcut
    }
}

extension KeyboardShortcuts.Name {
    static let captureArea = Self("captureArea", initial: .init(.one, modifiers: [.option, .shift]))
    static let captureFullscreen = Self("captureFullscreen", initial: .init(.two, modifiers: [.option, .shift]))
    /// Keep the existing storage key so current users retain their recording shortcut.
    static let recordScreen = Self("recordScreen", initial: .init(.five, modifiers: [.option, .shift]))
    /// Opt-in to avoid adding another default global shortcut.
    static let recordFullscreen = Self("recordFullscreen")
    static let captureScrolling = Self("captureScrolling", initial: .init(.six, modifiers: [.option, .shift]))
    static let screenshotHistory = Self("screenshotHistory", initial: .init(.nine, modifiers: [.option, .shift]))
    /// Throws away the newest capture card: its saved file goes to the
    /// Trash and its history entry is removed. Unbound by default.
    static let deleteLatestCapture = Self("deleteLatestCapture")
    /// Keep this old shortcut name for migration; never register it as a hotkey.
    static let legacyToggleCardLockCommandM = Self("toggleCardLockCommandM")
    /// Locks the capture cards so none closes by itself, or unlocks them.
    /// Hyper-8 is the default because a Karabiner layer sends it for Left Command-M;
    /// a direct Command-M binding never sees that remapped key.
    static let toggleCardLock = Self(
        "toggleCardLock",
        initial: .init(.eight, modifiers: [.command, .control, .option, .shift])
    )

    static let allCapso: [Self] = [
        .captureArea, .captureFullscreen, .captureScrolling,
        .recordScreen, .recordFullscreen,
        .screenshotHistory, .deleteLatestCapture, .toggleCardLock,
    ]
}

struct ShortcutSettingsView: View {
    @Bindable var viewModel: PreferencesViewModel
    private struct ContextualShortcut: Identifiable {
        let id: String
        let scope: LocalizedStringKey
        let action: LocalizedStringKey
        let shortcuts: [String]
    }

    private let contextualShortcuts: [ContextualShortcut] = [
        ContextualShortcut(id: "quick-access-annotate", scope: "Quick Access", action: "Annotate", shortcuts: ["⌘E"]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Shortcuts")
                .font(.system(size: 20, weight: .bold))

            // Info banner
            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.blue)
                Text("Click a customizable shortcut to record a new combination. Press Esc to cancel or Delete to remove. Contextual shortcuts are fixed and work only while that panel is active.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.blue.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.blue.opacity(0.2), lineWidth: 0.5)
            )

            SystemScreenshotShortcutsCard()

            SettingGroup(title: "Customizable Shortcuts") {
                SettingCard {
                    shortcutRow("Capture Area", name: .captureArea)
                    shortcutRow("Capture Fullscreen", name: .captureFullscreen, showDivider: true)
                    shortcutRow("Scrolling Capture", name: .captureScrolling, showDivider: true)
                    shortcutRow("Record Area", name: .recordScreen, showDivider: true)
                    shortcutRow("Record Full Screen", name: .recordFullscreen, showDivider: true)
                    shortcutRow("Screenshot History", name: .screenshotHistory, showDivider: true)
                    shortcutRow(
                        "Delete Latest Capture",
                        name: .deleteLatestCapture,
                        showDivider: true,
                        help: "Move the newest capture card's file to the Trash and remove it from history"
                    )
                    shortcutRow(
                        "Lock Capture Cards",
                        name: .toggleCardLock,
                        showDivider: true,
                        help: "Keep the capture cards from closing on their own; press again to unlock"
                    )
                }
            }

            SettingGroup(title: "Contextual Shortcuts") {
                SettingCard {
                    centerLockRow
                    ForEach(Array(contextualShortcuts.enumerated()), id: \.element.id) { _, item in
                        contextualShortcutRow(item, showDivider: true)
                    }
                }
            }
        }
    }

    private var centerLockRow: some View {
        SettingRow(
            label: "Center 1:1 from click",
            sublabel: "Selection",
            showDivider: false
        ) {
            HStack(spacing: 6) {
                ShortcutKeycap(text: "⇧")
                Text("+")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                SquareCenterLockKeyRecorder(shortcut: $viewModel.squareCenterLockShortcut)
            }
        }
        .help("Hold Shift for 1:1, then this extra key to grow from the click as the center. Shift cannot be changed.")
    }

    @ViewBuilder
    private func shortcutRow(
        _ label: LocalizedStringKey,
        name: KeyboardShortcuts.Name,
        showDivider: Bool = false,
        help: LocalizedStringKey? = nil
    ) -> some View {
        let row = SettingRow(label: label, showDivider: showDivider) {
            KeyboardShortcuts.Recorder(for: name)
                .controlSize(.small)
        }

        if let help {
            row.help(help)
        } else {
            row
        }
    }

    private func contextualShortcutRow(_ item: ContextualShortcut, showDivider: Bool = false) -> some View {
        SettingRow(label: item.action, sublabel: item.scope, showDivider: showDivider) {
            HStack(spacing: 6) {
                ForEach(Array(item.shortcuts.enumerated()), id: \.offset) { _, shortcut in
                    ShortcutKeycap(text: shortcut)
                }
            }
        }
    }
}

private struct SquareCenterLockKeyRecorder: View {
    @Binding var shortcut: SquareCenterLockShortcut
    @State private var isRecording = false

    var body: some View {
        Button {
            isRecording.toggle()
        } label: {
            Text(isRecording ? "…" : shortcut.displayCharacter)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(isRecording ? Color.accentColor : Color.secondary)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(
                    Color.primary.opacity(isRecording ? 0.12 : 0.08),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(
                            isRecording ? Color.accentColor : Color.primary.opacity(0.10),
                            lineWidth: isRecording ? 1.5 : 0.5
                        )
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Extra key for centered 1:1")
        .accessibilityValue(shortcut.displayCharacter)
        .help("Click to record a different extra key")
        .background {
            if isRecording {
                CenterLockKeyCapture { event in
                    if event.keyCode == 53 {
                        isRecording = false
                        return
                    }
                    if let recorded = SquareCenterLockShortcut(event: event) {
                        shortcut = recorded
                        isRecording = false
                    }
                }
            }
        }
    }
}

/// Local key-down monitor used only while the extra-key recorder is listening.
private struct CenterLockKeyCapture: NSViewRepresentable {
    var onKeyDown: (NSEvent) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onKeyDown: onKeyDown)
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.install()
        return NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onKeyDown = onKeyDown
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    @MainActor
    final class Coordinator {
        var onKeyDown: (NSEvent) -> Void
        private var monitor: Any?

        init(onKeyDown: @escaping (NSEvent) -> Void) {
            self.onKeyDown = onKeyDown
        }

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.onKeyDown(event)
                return nil
            }
        }

        func uninstall() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}

private struct ShortcutKeycap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.primary.opacity(0.10), lineWidth: 0.5)
            )
    }
}

/// Helps hand ⇧⌘3 / ⇧⌘4 over from the macOS screenshot tool to Capso.
private struct SystemScreenshotShortcutsCard: View {
    @State private var systemShortcutsOn = SystemScreenshotShortcuts.areEnabled
    @State private var capsoUsesAny = Self.capsoUsesAnySystemKey

    private static let assignments: [(KeyboardShortcuts.Name, KeyboardShortcuts.Key)] = [
        (.captureFullscreen, .three), (.captureArea, .four),
    ]

    /// Once any Capso action uses one of these keys, the user has set them up themselves.
    private static var capsoUsesAnySystemKey: Bool {
        let systemKeys = assignments.map { KeyboardShortcuts.Shortcut($0.1, modifiers: [.command, .shift]) }
        return KeyboardShortcuts.Name.allCapso.contains { name in
            KeyboardShortcuts.getShortcut(for: name).map(systemKeys.contains) ?? false
        }
    }

    var body: some View {
        Group {
            if systemShortcutsOn {
                banner(
                    icon: "exclamationmark.triangle",
                    tint: .orange,
                    text: "macOS still uses ⇧⌘3 and ⇧⌘4 for its own screenshots. To use them for Capso, turn off the shortcuts under Keyboard Shortcuts → Screenshots."
                ) {
                    Button("Open Keyboard Settings") { NSWorkspace.shared.open(SystemScreenshotShortcuts.settingsURL) }
                }
            } else if !capsoUsesAny {
                banner(
                    icon: "keyboard",
                    tint: .blue,
                    text: "The macOS screenshot shortcuts are off. Capso can take them over: ⇧⌘3 Capture Fullscreen, ⇧⌘4 Capture Area."
                ) {
                    Button("Use ⇧⌘3 / ⇧⌘4") {
                        for (name, key) in Self.assignments {
                            KeyboardShortcuts.setShortcut(.init(key, modifiers: [.command, .shift]), for: name)
                        }
                        capsoUsesAny = true
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            systemShortcutsOn = SystemScreenshotShortcuts.areEnabled
            capsoUsesAny = Self.capsoUsesAnySystemKey
        }
    }

    private func banner(icon: String, tint: Color, text: LocalizedStringKey, @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 8) {
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                action()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(tint.opacity(0.2), lineWidth: 0.5))
    }
}
