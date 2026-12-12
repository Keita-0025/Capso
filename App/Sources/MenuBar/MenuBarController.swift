// App/Sources/MenuBar/MenuBarController.swift
import AppKit
import SharedKit
import KeyboardShortcuts

extension Notification.Name {
    /// Posted when `AppSettings.showMenuBarIcon` changes so the menu bar can show/hide live.
    static let menuBarVisibilityChanged = Notification.Name("menuBarVisibilityChanged")
}

@MainActor
final class MenuBarController: NSObject {
    private var statusItem: NSStatusItem?
    private let settings: AppSettings
    private let captureCoordinator: CaptureCoordinator
    private let recordingCoordinator: RecordingCoordinator
    private let historyCoordinator: HistoryCoordinator
    private let onShowPreferences: () -> Void

    init(
        settings: AppSettings,
        captureCoordinator: CaptureCoordinator,
        recordingCoordinator: RecordingCoordinator,
        historyCoordinator: HistoryCoordinator,
        onShowPreferences: @escaping () -> Void
    ) {
        self.settings = settings
        self.captureCoordinator = captureCoordinator
        self.recordingCoordinator = recordingCoordinator
        self.historyCoordinator = historyCoordinator
        self.onShowPreferences = onShowPreferences
        super.init()
        applyVisibility()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleVisibilityChange),
            name: .menuBarVisibilityChanged,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleVisibilityChange() {
        applyVisibility()
    }

    /// Installs or removes the status item based on `settings.showMenuBarIcon`.
    private func applyVisibility() {
        if settings.showMenuBarIcon {
            guard statusItem == nil else { return }
            setupStatusItem()
        } else {
            guard let item = statusItem else { return }
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem?.button {
            button.image = NSImage(named: "MenuBarIcon")
            button.image?.size = NSSize(width: 18, height: 18)
            button.image?.isTemplate = true
        }
        statusItem?.menu = buildMenu()
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self

        let captureArea = menuItem(String(localized: "Capture Area"), action: #selector(captureArea))
        captureArea.setShortcut(for: .captureArea)
        menu.addItem(captureArea)

        let captureFullscreen = menuItem(String(localized: "Capture Fullscreen"), action: #selector(captureFullscreen))
        captureFullscreen.setShortcut(for: .captureFullscreen)
        menu.addItem(captureFullscreen)

        let captureScrolling = menuItem(String(localized: "Scrolling Capture"), action: #selector(captureScrolling))
        captureScrolling.setShortcut(for: .captureScrolling)
        menu.addItem(captureScrolling)

        menu.addItem(.separator())

        let recordFullscreen = menuItem(String(localized: "Record Full Screen"), action: #selector(recordFullscreen))
        recordFullscreen.setShortcut(for: .recordFullscreen)
        menu.addItem(recordFullscreen)

        let recordArea = menuItem(String(localized: "Record Area"), action: #selector(recordArea))
        recordArea.setShortcut(for: .recordScreen)
        menu.addItem(recordArea)

        menu.addItem(.separator())

        let screenshotHistory = menuItem(String(localized: "Screenshot History..."), action: #selector(openHistory))
        screenshotHistory.setShortcut(for: .screenshotHistory)
        menu.addItem(screenshotHistory)

        menu.addItem(menuItem(String(localized: "Preferences..."), action: #selector(openPreferences), key: ",", modifiers: [.command]))
        menu.addItem(.separator())
        menu.addItem(menuItem(String(localized: "Quit Capso"), action: #selector(quitApp), key: "q", modifiers: [.command]))

        return menu
    }

    private func menuItem(_ title: String, action: Selector?, key: String = "", modifiers: NSEvent.ModifierFlags = []) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        return item
    }

    @objc private func captureArea() {
        captureCoordinator.captureArea()
    }

    @objc private func captureFullscreen() {
        captureCoordinator.captureFullscreen()
    }

    @objc private func captureScrolling() {
        captureCoordinator.captureScrolling()
    }

    @objc private func recordArea() {
        recordingCoordinator.startRecordingFlow()
    }

    @objc private func recordFullscreen() {
        recordingCoordinator.startFullScreenRecordingFlow()
    }

    @objc private func openHistory() {
        historyCoordinator.showWindow()
    }

    @objc private func openPreferences() {
        onShowPreferences()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

// MARK: - Update shortcut display when menu opens

extension MenuBarController: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        for item in menu.items {
            switch item.action {
            case #selector(captureArea): item.setShortcut(for: .captureArea)
            case #selector(captureFullscreen): item.setShortcut(for: .captureFullscreen)
            case #selector(captureScrolling): item.setShortcut(for: .captureScrolling)
            case #selector(recordArea): item.setShortcut(for: .recordScreen)
            case #selector(recordFullscreen): item.setShortcut(for: .recordFullscreen)
            case #selector(openHistory): item.setShortcut(for: .screenshotHistory)
            default: break
            }
        }
    }
}
