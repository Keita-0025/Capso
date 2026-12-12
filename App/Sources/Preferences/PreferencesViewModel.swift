// App/Sources/Preferences/PreferencesViewModel.swift
import Foundation
import Observation
import SharedKit

@MainActor
@Observable
final class PreferencesViewModel {
    private let settings: AppSettings
    private let permissionManager: PermissionManager

    private(set) var screenRecordingGranted: Bool = false
    private(set) var accessibilityGranted: Bool = false
    private(set) var inputMonitoringGranted: Bool = false
    private(set) var microphoneGranted: Bool = false

    private static let filenamePreviewDate: Date = {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = .current
        components.year = 2026
        components.month = 6
        components.day = 7
        components.hour = 16
        components.minute = 11
        components.second = 23
        return components.date ?? Date(timeIntervalSince1970: 0)
    }()

    init(settings: AppSettings, permissionManager: PermissionManager) {
        self.settings = settings
        self.permissionManager = permissionManager
    }

    // MARK: General

    var playShutterSound: Bool {
        get {
            access(keyPath: \.playShutterSound)
            return settings.playShutterSound
        }
        set {
            withMutation(keyPath: \.playShutterSound) {
                settings.playShutterSound = newValue
            }
        }
    }

    var showMenuBarIcon: Bool {
        get {
            access(keyPath: \.showMenuBarIcon)
            return settings.showMenuBarIcon
        }
        set {
            withMutation(keyPath: \.showMenuBarIcon) {
                settings.showMenuBarIcon = newValue
            }
            NotificationCenter.default.post(name: .menuBarVisibilityChanged, object: nil)
        }
    }

    var diagnosticLoggingEnabled: Bool {
        get {
            access(keyPath: \.diagnosticLoggingEnabled)
            return settings.diagnosticLoggingEnabled
        }
        set {
            withMutation(keyPath: \.diagnosticLoggingEnabled) {
                settings.diagnosticLoggingEnabled = newValue
            }
        }
    }

    // MARK: Screenshots

    var screenshotGlowTheme: CaptureGlowTheme {
        get {
            access(keyPath: \.screenshotGlowTheme)
            return settings.screenshotGlowTheme
        }
        set {
            withMutation(keyPath: \.screenshotGlowTheme) {
                settings.screenshotGlowTheme = newValue
            }
        }
    }

    var recordingGlowTheme: CaptureGlowTheme {
        get {
            access(keyPath: \.recordingGlowTheme)
            return settings.recordingGlowTheme
        }
        set {
            withMutation(keyPath: \.recordingGlowTheme) {
                settings.recordingGlowTheme = newValue
            }
        }
    }

    var screenshotShowPreview: Bool {
        get {
            access(keyPath: \.screenshotShowPreview)
            return settings.screenshotShowPreview
        }
        set {
            withMutation(keyPath: \.screenshotShowPreview) {
                settings.screenshotShowPreview = newValue
            }
        }
    }

    var screenshotAutoCopy: Bool {
        get {
            access(keyPath: \.screenshotAutoCopy)
            return settings.screenshotAutoCopy
        }
        set {
            withMutation(keyPath: \.screenshotAutoCopy) {
                settings.screenshotAutoCopy = newValue
            }
        }
    }

    var screenshotClipboardFormat: ScreenshotClipboardFormat {
        get {
            access(keyPath: \.screenshotClipboardFormat)
            return settings.screenshotClipboardFormat
        }
        set {
            withMutation(keyPath: \.screenshotClipboardFormat) {
                settings.screenshotClipboardFormat = newValue
            }
        }
    }

    var screenshotClipboardContent: ScreenshotClipboardContent {
        get {
            access(keyPath: \.screenshotClipboardContent)
            return settings.screenshotClipboardContent
        }
        set {
            withMutation(keyPath: \.screenshotClipboardContent) {
                settings.screenshotClipboardContent = newValue
            }
        }
    }

    var screenshotAutoSave: Bool {
        get {
            access(keyPath: \.screenshotAutoSave)
            return settings.screenshotAutoSave
        }
        set {
            withMutation(keyPath: \.screenshotAutoSave) {
                settings.screenshotAutoSave = newValue
            }
        }
    }

    var screenshotOutputFormat: ScreenshotOutputFormat {
        get {
            access(keyPath: \.screenshotOutputFormat)
            return settings.screenshotOutputFormat
        }
        set {
            withMutation(keyPath: \.screenshotOutputFormat) {
                settings.screenshotOutputFormat = newValue
            }
        }
    }

    var screenshotOutputQualityPercent: Int {
        get {
            access(keyPath: \.screenshotOutputQualityPercent)
            return settings.screenshotOutputQualityPercent
        }
        set {
            withMutation(keyPath: \.screenshotOutputQualityPercent) {
                settings.screenshotOutputQualityPercent = newValue
            }
        }
    }

    var screenshotMonthlyFolders: Bool {
        get {
            access(keyPath: \.screenshotMonthlyFolders)
            return settings.screenshotMonthlyFolders
        }
        set {
            withMutation(keyPath: \.screenshotMonthlyFolders) {
                settings.screenshotMonthlyFolders = newValue
            }
        }
    }

    var screenshotShowsCursor: Bool {
        get {
            access(keyPath: \.screenshotShowsCursor)
            return settings.screenshotShowsCursor
        }
        set {
            withMutation(keyPath: \.screenshotShowsCursor) {
                settings.screenshotShowsCursor = newValue
            }
        }
    }

    var squareCenterLockShortcut: SquareCenterLockShortcut {
        get {
            access(keyPath: \.squareCenterLockShortcut)
            return settings.squareCenterLockShortcut
        }
        set {
            withMutation(keyPath: \.squareCenterLockShortcut) {
                settings.squareCenterLockShortcut = newValue
            }
        }
    }

    // MARK: Recording

    var showCursor: Bool {
        get {
            access(keyPath: \.showCursor)
            return settings.showCursor
        }
        set {
            withMutation(keyPath: \.showCursor) {
                settings.showCursor = newValue
            }
        }
    }

    var showCountdown: Bool {
        get {
            access(keyPath: \.showCountdown)
            return settings.showCountdown
        }
        set {
            withMutation(keyPath: \.showCountdown) {
                settings.showCountdown = newValue
            }
        }
    }

    var openEditorAfterRecording: Bool {
        get {
            access(keyPath: \.openEditorAfterRecording)
            return settings.openEditorAfterRecording
        }
        set {
            withMutation(keyPath: \.openEditorAfterRecording) {
                settings.openEditorAfterRecording = newValue
            }
        }
    }

    var recordingAutoCopy: Bool {
        get {
            access(keyPath: \.recordingAutoCopy)
            return settings.recordingAutoCopy
        }
        set {
            withMutation(keyPath: \.recordingAutoCopy) {
                settings.recordingAutoCopy = newValue
            }
        }
    }

    var recordingSkipToolbar: Bool {
        get {
            access(keyPath: \.recordingSkipToolbar)
            return settings.recordingSkipToolbar
        }
        set {
            withMutation(keyPath: \.recordingSkipToolbar) {
                settings.recordingSkipToolbar = newValue
            }
        }
    }

    var recordingAutoSave: Bool {
        get {
            access(keyPath: \.recordingAutoSave)
            return settings.recordingAutoSave
        }
        set {
            withMutation(keyPath: \.recordingAutoSave) {
                settings.recordingAutoSave = newValue
            }
        }
    }

    // MARK: Quick Access

    var quickAccessPosition: QuickAccessPosition {
        get {
            access(keyPath: \.quickAccessPosition)
            return settings.quickAccessPosition
        }
        set {
            withMutation(keyPath: \.quickAccessPosition) {
                settings.quickAccessPosition = newValue
            }
        }
    }

    var quickAccessCloseAfterDrag: Bool {
        get {
            access(keyPath: \.quickAccessCloseAfterDrag)
            return settings.quickAccessCloseAfterDrag
        }
        set {
            withMutation(keyPath: \.quickAccessCloseAfterDrag) {
                settings.quickAccessCloseAfterDrag = newValue
            }
        }
    }

    var quickAccessAutoClose: Bool {
        get {
            access(keyPath: \.quickAccessAutoClose)
            return settings.quickAccessAutoClose
        }
        set {
            withMutation(keyPath: \.quickAccessAutoClose) {
                settings.quickAccessAutoClose = newValue
            }
        }
    }

    var quickAccessAutoCloseInterval: Int {
        get {
            access(keyPath: \.quickAccessAutoCloseInterval)
            return settings.quickAccessAutoCloseInterval
        }
        set {
            withMutation(keyPath: \.quickAccessAutoCloseInterval) {
                settings.quickAccessAutoCloseInterval = newValue
            }
        }
    }

    var quickAccessTraySmokeEnabled: Bool {
        get {
            access(keyPath: \.quickAccessTraySmokeEnabled)
            return settings.quickAccessTraySmokeEnabled
        }
        set {
            withMutation(keyPath: \.quickAccessTraySmokeEnabled) {
                settings.quickAccessTraySmokeEnabled = newValue
            }
        }
    }

    var quickAccessDismissEffectEnabled: Bool {
        get {
            access(keyPath: \.quickAccessDismissEffectEnabled)
            return settings.quickAccessDismissEffectEnabled
        }
        set {
            withMutation(keyPath: \.quickAccessDismissEffectEnabled) {
                settings.quickAccessDismissEffectEnabled = newValue
            }
        }
    }

    // MARK: Export

    var exportQuality: ExportQuality {
        get {
            access(keyPath: \.exportQuality)
            return settings.exportQuality
        }
        set {
            withMutation(keyPath: \.exportQuality) {
                settings.exportQuality = newValue
            }
        }
    }

    var exportLocation: URL {
        access(keyPath: \.exportLocation)
        return settings.exportLocation
    }

    func setExportLocation(_ url: URL) {
        withMutation(keyPath: \.exportLocation) {
            settings.setExportLocation(url)
        }
    }

    var screenshotFilenameTemplate: String {
        get {
            access(keyPath: \.screenshotFilenameTemplate)
            return settings.screenshotFilenameTemplate
        }
        set {
            withMutation(keyPath: \.screenshotFilenameTemplate) {
                settings.screenshotFilenameTemplate = newValue
            }
        }
    }

    func resetScreenshotFilenameTemplate() {
        screenshotFilenameTemplate = FileNaming.defaultScreenshotTemplate
    }

    var screenshotFilenamePreview: String {
        FileNaming.generateFileName(
            for: .screenshot,
            format: screenshotOutputFormat.fileFormat,
            date: Self.filenamePreviewDate,
            sourceAppName: "Safari",
            sourceWindowTitle: "Example Window",
            template: screenshotFilenameTemplate
        )
    }

    // MARK: Permissions

    func refreshPermissions() async {
        await permissionManager.refreshAll()
        updatePermissionSnapshot()
    }

    func requestPermission(_ kind: PermissionKind) async {
        switch kind {
        case .screenRecording:
            permissionManager.openSettings(for: kind)
        case .accessibility:
            permissionManager.requestAccessibilityPermission()
            permissionManager.openSettings(for: kind)
        case .inputMonitoring:
            _ = permissionManager.requestInputMonitoringPermission()
            permissionManager.openSettings(for: kind)
        case .microphone:
            await permissionManager.requestMicrophonePermission()
        }
        updatePermissionSnapshot()
    }

    func openPermissionSettings(_ kind: PermissionKind) {
        permissionManager.openSettings(for: kind)
    }

    private func updatePermissionSnapshot() {
        screenRecordingGranted = permissionManager.screenRecordingGranted
        accessibilityGranted = permissionManager.accessibilityGranted
        inputMonitoringGranted = permissionManager.inputMonitoringGranted
        microphoneGranted = permissionManager.microphoneGranted
    }

    // MARK: History

    var historyEnabled: Bool {
        get {
            access(keyPath: \.historyEnabled)
            return settings.historyEnabled
        }
        set {
            withMutation(keyPath: \.historyEnabled) {
                settings.historyEnabled = newValue
            }
        }
    }

    // MARK: Version

    var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}
