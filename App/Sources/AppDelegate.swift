// App/Sources/AppDelegate.swift
import AppKit
import SharedKit
import OCRKit
import KeyboardShortcuts

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Static reference to the live AppDelegate. Use this instead of
    /// `NSApp.delegate as? AppDelegate`, which fails under SwiftUI's
    /// `@NSApplicationDelegateAdaptor` proxy wrapping.
    static private(set) var shared: AppDelegate?

    private var menuBarController: MenuBarController?
    let settings = AppSettings()
    let permissionManager = PermissionManager()
    private(set) var captureCoordinator: CaptureCoordinator?
    private(set) var recordingCoordinator: RecordingCoordinator?
    private(set) var historyCoordinator: HistoryCoordinator?
    private var preferencesWindow: PreferencesWindow?
    private var dockPresenceController: DockPresenceController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A hosted unit-test bundle only needs the AppKit run loop. Avoid
        // registering global shortcuts, touching real settings, or starting
        // coordinators in the separate test-host process.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }

        Self.shared = self
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleReopen(_:withReplyEvent:)),
            forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEReopenApplication)
        )
        DiagnosticLogger.installUncaughtExceptionHandler()

        // Show tooltips faster (default is ~2s, reduce to 0.3s)
        UserDefaults.standard.set(300, forKey: "NSInitialToolTipDelay")

        migrateShortcutsIfNeeded()
        captureCoordinator = CaptureCoordinator(settings: settings)
        recordingCoordinator = RecordingCoordinator(settings: settings)
        historyCoordinator = HistoryCoordinator(settings: settings)
        historyCoordinator!.isCaptureBusy = { [weak self] in
            self?.captureCoordinator?.keepsHistoryOpen == true ||
                self?.recordingCoordinator?.keepsHistoryOpen == true
        }
        captureCoordinator!.recordingCoordinator = recordingCoordinator
        captureCoordinator!.historyCoordinator = historyCoordinator
        recordingCoordinator!.historyCoordinator = historyCoordinator
        recordingCoordinator!.escapeInterceptor = { [weak self] in
            self?.captureCoordinator?.handleEscapeDuringRecording() ?? false
        }
        historyCoordinator!.onEditRecording = { [weak recordingCoordinator] source, onWillClose in
            recordingCoordinator?.openEditor(for: source, onWillClose: onWillClose)
        }
        recordingCoordinator!.recoverInterruptedRecording()
        preferencesWindow = PreferencesWindow(settings: settings, permissionManager: permissionManager)
        Self.bindHistoryAndPreferencesExclusivity(
            historyCoordinator: historyCoordinator!,
            preferencesWindow: preferencesWindow!
        )
        dockPresenceController = DockPresenceController()
        if settings.diagnosticLoggingEnabled {
            DiagnosticLogger.append(
                "App launched version=\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown") build=\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown")",
                category: "App"
            )
        }
        menuBarController = MenuBarController(
            settings: settings,
            captureCoordinator: captureCoordinator!,
            recordingCoordinator: recordingCoordinator!,
            historyCoordinator: historyCoordinator!,
            onShowPreferences: { [weak self] in self?.showPreferences() }
        )
        registerGlobalShortcuts()
        historyCoordinator?.startDailyWipe()

        NotificationCenter.default.addObserver(
            forName: .openScreenshotSettings,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let tabRaw = (notification.object as? PreferencesTab)?.rawValue
            MainActor.assumeIsolated {
                let tab = tabRaw.flatMap(PreferencesTab.init(rawValue:)) ?? .screenshots
                self?.showPreferences(tab: tab)
            }
        }
        NotificationCenter.default.addObserver(
            forName: .openPreferencesTab,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let tabRaw = (notification.object as? PreferencesTab)?.rawValue
            MainActor.assumeIsolated {
                let tab = tabRaw.flatMap(PreferencesTab.init(rawValue:)) ?? .general
                self?.showPreferences(tab: tab)
            }
        }
        Task {
            await permissionManager.checkScreenRecordingPermission()
        }
        // Load Vision's OCR models off the critical path so masking / history
        // text indexing doesn't stall on one-time model setup.
        if !OCRProcessFallback.shouldSkipPrewarm {
            Task.detached(priority: .utility) {
                await TextRecognizer.prewarm()
            }
        }
    }

    /// One-time migration: clear stale KeyboardShortcuts UserDefaults so new defaults apply.
    private func migrateShortcutsIfNeeded() {
        let migrationKey = "shortcutsMigratedToOptionShift"
        if !UserDefaults.standard.bool(forKey: migrationKey) {
            KeyboardShortcuts.reset(.captureArea, .captureFullscreen, .recordScreen)
            UserDefaults.standard.set(true, forKey: migrationKey)
        }

        if let legacyShortcut = KeyboardShortcuts.getShortcut(for: .legacyToggleCardLockCommandM) {
            let currentShortcut = KeyboardShortcuts.getShortcut(for: .toggleCardLock)
            if let shortcut = CardLockShortcutMigration.shortcutToMigrate(
                currentShortcut: currentShortcut,
                legacyShortcut: legacyShortcut
            ) {
                KeyboardShortcuts.setShortcut(shortcut, for: .toggleCardLock)
            }
            KeyboardShortcuts.setShortcut(nil, for: .legacyToggleCardLockCommandM)
        }
    }

    private func registerGlobalShortcuts() {
        KeyboardShortcuts.onKeyDown(for: .captureArea) { [weak self] in
            self?.captureCoordinator?.captureArea()
        }
        KeyboardShortcuts.onKeyDown(for: .captureFullscreen) { [weak self] in
            self?.captureCoordinator?.captureFullscreen()
        }
        KeyboardShortcuts.onKeyDown(for: .captureScrolling) { [weak self] in
            self?.captureCoordinator?.captureScrolling()
        }
        // Recording shortcuts toggle: pressing one again while recording stops it.
        KeyboardShortcuts.onKeyDown(for: .recordScreen) { [weak self] in
            guard let coordinator = self?.recordingCoordinator else { return }
            coordinator.toggleRecording { coordinator.startRecordingFlow() }
        }
        KeyboardShortcuts.onKeyDown(for: .recordFullscreen) { [weak self] in
            guard let coordinator = self?.recordingCoordinator else { return }
            coordinator.toggleRecording { coordinator.startFullScreenRecordingFlow() }
        }
        KeyboardShortcuts.onKeyDown(for: .screenshotHistory) { [weak self] in
            self?.historyCoordinator?.toggleWindow()
        }
        KeyboardShortcuts.onKeyDown(for: .deleteLatestCapture) {
            CaptureCardStack.shared.handleDeleteShortcut()
        }
        KeyboardShortcuts.onKeyDown(for: .toggleCardLock) {
            CaptureCardStack.shared.toggleLock()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Called when the user reopens the app while it's already running
    /// (Spotlight, Launchpad, Finder). Launch — including Launch at Login —
    /// stays silent. Reopen always shows Preferences, since the menu bar icon
    /// may be hidden by the user or crowded out behind the notch. Handled as a
    /// raw Apple Event because SwiftUI never forwards
    /// `applicationShouldHandleReopen` to the adaptor delegate.
    @objc private func handleReopen(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        showPreferences()
    }

    func showPreferences(tab: PreferencesTab? = nil) {
        preferencesWindow?.show(tab: tab)
    }

    static func bindHistoryAndPreferencesExclusivity(
        historyCoordinator: HistoryCoordinator,
        preferencesWindow: PreferencesWindow
    ) {
        historyCoordinator.onWillShowWindow = { [weak preferencesWindow] in
            preferencesWindow?.hide()
        }
        preferencesWindow.onWillShow = { [weak historyCoordinator] in
            historyCoordinator?.hideWindow()
        }
    }
}
