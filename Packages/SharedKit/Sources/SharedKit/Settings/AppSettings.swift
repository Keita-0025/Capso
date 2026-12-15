import Foundation
import CoreGraphics

// MARK: - Enums

public enum ScreenshotFormat: String, CaseIterable, Sendable {
    case png
    case jpeg
}

public enum ScreenshotClipboardFormat: String, CaseIterable, Sendable {
    case png
    case jpeg
    case tiff
}

public enum ScreenshotClipboardContent: String, CaseIterable, Sendable {
    case image
    case filePath
}

/// The still-image format screenshots are written in.
public enum ScreenshotOutputFormat: String, CaseIterable, Sendable {
    case png
    case jpeg
    case heic

    public static let qualityPercentRange: ClosedRange<Int> = 30...100

    public init?(_ fileFormat: FileFormat) {
        switch fileFormat {
        case .png:
            self = .png
        case .jpeg:
            self = .jpeg
        case .heic:
            self = .heic
        case .mp4, .gif, .mov:
            return nil
        }
    }

    public var fileFormat: FileFormat {
        switch self {
        case .png:
            return .png
        case .jpeg:
            return .jpeg
        case .heic:
            return .heic
        }
    }

    public var isLossy: Bool {
        self != .png
    }

    public var mimeType: String {
        fileFormat.contentType.preferredMIMEType ?? "image/png"
    }

    /// False when this Mac has no encoder for the format, as on Intel models lacking HEVC.
    public var isAvailable: Bool {
        ImageIOEncoder.writableTypeIdentifiers.contains(fileFormat.contentType.identifier)
    }
}

/// How screenshots are encoded: the format, plus the compression quality lossy formats use.
public struct ScreenshotOutputOptions: Equatable, Sendable {
    public let format: ScreenshotOutputFormat
    public let quality: Double

    public init(format: ScreenshotOutputFormat, quality: Double) {
        self.format = format
        self.quality = quality
    }
}

/// Superseded by `ScreenshotOutputFormat` plus a quality percentage; retained to migrate
/// defaults written by 1.0.1 and earlier and kept in sync for downgrade compatibility.
public enum ScreenshotOutputPreset: String, CaseIterable, Sendable {
    case losslessPNG
    case standardJPEG
    case compactJPEG

    public var fileFormat: FileFormat {
        switch self {
        case .losslessPNG:
            return .png
        case .standardJPEG, .compactJPEG:
            return .jpeg
        }
    }

    public var jpegQuality: Double? {
        switch self {
        case .losslessPNG:
            return nil
        case .standardJPEG:
            return 0.85
        case .compactJPEG:
            return 0.70
        }
    }

    var outputFormat: ScreenshotOutputFormat {
        switch self {
        case .losslessPNG:
            return .png
        case .standardJPEG, .compactJPEG:
            return .jpeg
        }
    }

    var qualityPercent: Int {
        switch self {
        case .losslessPNG, .standardJPEG:
            return 85
        case .compactJPEG:
            return 70
        }
    }
}

public enum QuickAccessPosition: String, CaseIterable, Sendable {
    case bottomLeft
    case centerScreen
    case bottomRight
}

/// Accent light color used for screenshot selection / flash / cursor glow and
/// recording borders.
public enum CaptureGlowTheme: String, CaseIterable, Identifiable, Sendable {
    case white
    case obsidian
    case purple
    case deepBlue
    case yellow
    case red
    case cyan
    case green
    case pink
    case rainbow

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .white: return String(localized: "White")
        case .obsidian: return String(localized: "Glossy Black")
        case .purple: return String(localized: "Purple")
        case .deepBlue: return String(localized: "Deep Blue")
        case .yellow: return String(localized: "Yellow")
        case .red: return String(localized: "Red")
        case .cyan: return String(localized: "Cyan")
        case .green: return String(localized: "Green")
        case .pink: return String(localized: "Pink")
        case .rainbow: return String(localized: "Rainbow")
        }
    }
}

public enum ExportQuality: String, CaseIterable, Sendable {
    case maximum
    case social
    case web
}

// MARK: - AppSettings

/// Holds every user-configurable setting with sensible defaults.
/// Backed by `UserDefaults` so all settings are persisted automatically.
/// Pass a custom `UserDefaults` suite (e.g. `UserDefaults(suiteName: "test")`) in tests
/// to avoid polluting real user preferences.
public final class AppSettings: @unchecked Sendable {
    private let defaults: UserDefaults

    // MARK: General

    public var playShutterSound: Bool {
        get { defaults.object(forKey: "playShutterSound") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "playShutterSound") }
    }

    public var showMenuBarIcon: Bool {
        get { defaults.object(forKey: "showMenuBarIcon") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showMenuBarIcon") }
    }

    public var diagnosticLoggingEnabled: Bool {
        get { defaults.object(forKey: "diagnosticLoggingEnabled") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "diagnosticLoggingEnabled") }
    }

    // MARK: Appearance / Glow Theme

    /// Light & border color used during screenshot selection, flash, cursor, and Quick Access frame.
    public var screenshotGlowTheme: CaptureGlowTheme {
        get {
            guard let raw = defaults.string(forKey: "screenshotGlowTheme"),
                  let value = CaptureGlowTheme(rawValue: raw) else { return .white }
            return value
        }
        set {
            defaults.set(newValue.rawValue, forKey: "screenshotGlowTheme")
            NotificationCenter.default.post(name: .captureGlowThemeChanged, object: nil)
        }
    }

    /// Light & border color used around the recorded area and floating controls while recording.
    public var recordingGlowTheme: CaptureGlowTheme {
        get {
            guard let raw = defaults.string(forKey: "recordingGlowTheme"),
                  let value = CaptureGlowTheme(rawValue: raw) else { return .rainbow }
            return value
        }
        set {
            defaults.set(newValue.rawValue, forKey: "recordingGlowTheme")
            NotificationCenter.default.post(name: .captureGlowThemeChanged, object: nil)
        }
    }

    // MARK: Export

    public var screenshotFormat: ScreenshotFormat {
        get {
            guard let raw = defaults.string(forKey: "screenshotFormat"),
                  let value = ScreenshotFormat(rawValue: raw) else { return .png }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: "screenshotFormat") }
    }

    public var screenshotOutputFormat: ScreenshotOutputFormat {
        get {
            Self.resolvedOutputFormat(
                stored: defaults.string(forKey: "screenshotOutputFormat"),
                legacy: legacyOutputPreset,
                isAvailable: { $0.isAvailable }
            )
        }
        set {
            let qualityPercent = screenshotOutputQualityPercent
            if defaults.object(forKey: "screenshotOutputQualityPercent") == nil {
                defaults.set(qualityPercent, forKey: "screenshotOutputQualityPercent")
            }
            defaults.set(newValue.rawValue, forKey: "screenshotOutputFormat")
            writeLegacyOutputPreset(format: newValue, qualityPercent: qualityPercent)
            screenshotFormat = newValue == .png ? .png : .jpeg
        }
    }

    public var screenshotOutputQualityPercent: Int {
        get {
            guard let stored = defaults.object(forKey: "screenshotOutputQualityPercent") as? Int else {
                return legacyOutputPreset?.qualityPercent ?? Self.defaultOutputQualityPercent
            }
            return Self.clampedQualityPercent(stored)
        }
        set {
            let qualityPercent = Self.clampedQualityPercent(newValue)
            defaults.set(qualityPercent, forKey: "screenshotOutputQualityPercent")
            writeLegacyOutputPreset(
                format: screenshotOutputFormat,
                qualityPercent: qualityPercent
            )
        }
    }

    public var screenshotOutputOptions: ScreenshotOutputOptions {
        ScreenshotOutputOptions(
            format: screenshotOutputFormat,
            quality: Double(screenshotOutputQualityPercent) / 100
        )
    }

    /// Never returns a format this Mac cannot encode, so the setting can't silently
    /// produce bytes that disagree with the file's extension.
    static func resolvedOutputFormat(
        stored: String?,
        legacy: ScreenshotOutputPreset?,
        isAvailable: (ScreenshotOutputFormat) -> Bool
    ) -> ScreenshotOutputFormat {
        if let stored {
            guard let value = ScreenshotOutputFormat(rawValue: stored), isAvailable(value) else {
                return .png
            }
            return value
        }
        let migrated = legacy?.outputFormat ?? .png
        return isAvailable(migrated) ? migrated : .png
    }

    private static let defaultOutputQualityPercent = 85

    private static func clampedQualityPercent(_ value: Int) -> Int {
        min(
            max(value, ScreenshotOutputFormat.qualityPercentRange.lowerBound),
            ScreenshotOutputFormat.qualityPercentRange.upperBound
        )
    }

    private static func downgradeOutputPreset(
        format: ScreenshotOutputFormat,
        qualityPercent: Int
    ) -> ScreenshotOutputPreset {
        guard format != .png else { return .losslessPNG }
        return qualityPercent < standardJPEGDowngradeQualityThreshold
            ? .compactJPEG
            : .standardJPEG
    }

    /// The midpoint between the two lossy presets supported by 1.0.1 and earlier.
    private static let standardJPEGDowngradeQualityThreshold = (
        ScreenshotOutputPreset.compactJPEG.qualityPercent
            + ScreenshotOutputPreset.standardJPEG.qualityPercent
            + 1
    ) / 2

    private func writeLegacyOutputPreset(
        format: ScreenshotOutputFormat,
        qualityPercent: Int
    ) {
        defaults.set(
            Self.downgradeOutputPreset(format: format, qualityPercent: qualityPercent).rawValue,
            forKey: "screenshotOutputPreset"
        )
    }

    /// Defaults written by 1.0.1 and earlier, also maintained as a downgrade projection.
    private var legacyOutputPreset: ScreenshotOutputPreset? {
        if let raw = defaults.string(forKey: "screenshotOutputPreset"),
           let preset = ScreenshotOutputPreset(rawValue: raw) {
            return preset
        }
        return screenshotFormat == .jpeg ? .standardJPEG : nil
    }

    public var exportQuality: ExportQuality {
        get {
            guard let raw = defaults.string(forKey: "exportQuality"),
                  let value = ExportQuality(rawValue: raw) else { return .maximum }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: "exportQuality") }
    }

    public var exportLocation: URL {
        if let custom = defaults.url(forKey: "exportLocation") {
            return custom
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first!
    }

    public func setExportLocation(_ url: URL) {
        defaults.set(url, forKey: "exportLocation")
    }

    // MARK: Quick Access

    public var quickAccessPosition: QuickAccessPosition {
        get {
            guard let raw = defaults.string(forKey: "quickAccessPosition"),
                  let value = QuickAccessPosition(rawValue: raw) else { return .bottomLeft }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: "quickAccessPosition") }
    }

    /// Close the preview once its file has been dropped into another app. Default `true`.
    public var quickAccessCloseAfterDrag: Bool {
        get { defaults.object(forKey: "quickAccessCloseAfterDrag") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "quickAccessCloseAfterDrag") }
    }

    public var quickAccessAutoClose: Bool {
        get { defaults.object(forKey: "quickAccessAutoClose") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "quickAccessAutoClose") }
    }

    public var quickAccessAutoCloseInterval: Int {
        get { defaults.object(forKey: "quickAccessAutoCloseInterval") as? Int ?? 5 }
        set { defaults.set(newValue, forKey: "quickAccessAutoCloseInterval") }
    }

    /// Show the ambient rising smoke veil around the Quick Access tray frame. Default `true`.
    public var quickAccessTraySmokeEnabled: Bool {
        get { defaults.object(forKey: "quickAccessTraySmokeEnabled") as? Bool ?? true }
        set {
            guard quickAccessTraySmokeEnabled != newValue else { return }
            defaults.set(newValue, forKey: "quickAccessTraySmokeEnabled")
            NotificationCenter.default.post(name: .quickAccessEffectsChanged, object: self)
        }
    }

    /// Show the luminous Light Smoke burst when Quick Access previews disappear. Default `true`.
    public var quickAccessDismissEffectEnabled: Bool {
        get { defaults.object(forKey: "quickAccessDismissEffectEnabled") as? Bool ?? true }
        set {
            guard quickAccessDismissEffectEnabled != newValue else { return }
            defaults.set(newValue, forKey: "quickAccessDismissEffectEnabled")
            NotificationCenter.default.post(name: .quickAccessEffectsChanged, object: self)
        }
    }

    // MARK: Recording

    public var showCursor: Bool {
        get { defaults.object(forKey: "showCursor") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showCursor") }
    }

    public var showCountdown: Bool {
        get { defaults.object(forKey: "showCountdown") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showCountdown") }
    }

    /// Whether Record Area last showed window selection, so it opens there again.
    public var recordingSelectsWindow: Bool {
        get { defaults.bool(forKey: "recordingSelectsWindow") }
        set { defaults.set(newValue, forKey: "recordingSelectsWindow") }
    }

    /// Whether the microphone was enabled in the recording toolbar the last
    /// time the user changed it. Restored the next time the toolbar opens so
    /// long recordings don't silently start without audio. Default `false`.
    public var recordingMicEnabled: Bool {
        get { defaults.object(forKey: "recordingMicEnabled") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "recordingMicEnabled") }
    }

    /// `AVCaptureDevice.uniqueID` of the microphone last picked in the
    /// recording toolbar, or `nil` when none was picked.
    public var recordingMicDeviceID: String? {
        get { defaults.string(forKey: "recordingMicDeviceID") }
        set { defaults.set(newValue, forKey: "recordingMicDeviceID") }
    }

    /// Warn during a recording when the microphone picks up nothing. Default `true`.
    public var warnAboutMutedMicrophone: Bool {
        get { defaults.object(forKey: "warnAboutMutedMicrophone") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "warnAboutMutedMicrophone") }
    }

    /// Warn before recording when the disk is almost full. Default `true`.
    public var warnAboutLowDiskSpace: Bool {
        get { defaults.object(forKey: "warnAboutLowDiskSpace") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "warnAboutLowDiskSpace") }
    }

    /// When `true`, the recording editor opens after every recording stops.
    /// When `false` (default), the quick-preview flow is used instead.
    public var openEditorAfterRecording: Bool {
        get { defaults.object(forKey: "openEditorAfterRecording") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "openEditorAfterRecording") }
    }

    /// When `true`, the finished recording is exported to the selected MP4/GIF
    /// format and placed on the pasteboard as a file URL.
    public var recordingAutoCopy: Bool {
        get { defaults.object(forKey: "recordingAutoCopy") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "recordingAutoCopy") }
    }

    /// When `true`, the full-screen recording hotkey starts capturing right
    /// away instead of showing the setup toolbar first.
    public var recordingSkipToolbar: Bool {
        get { defaults.object(forKey: "recordingSkipToolbar") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "recordingSkipToolbar") }
    }

    /// When `true`, every finished recording is also written to
    /// `exportLocation` as soon as it stops, so it exists as a regular file
    /// without pressing Save. Default is `false`.
    public var recordingAutoSave: Bool {
        get { defaults.object(forKey: "recordingAutoSave") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "recordingAutoSave") }
    }

    // MARK: Screenshots

    public var screenshotShowPreview: Bool {
        get { defaults.object(forKey: "screenshotShowPreview") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "screenshotShowPreview") }
    }

    public var screenshotAutoCopy: Bool {
        get { defaults.object(forKey: "screenshotAutoCopy") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "screenshotAutoCopy") }
    }

    public var screenshotClipboardFormat: ScreenshotClipboardFormat {
        get {
            guard let raw = defaults.string(forKey: "screenshotClipboardFormat"),
                  let value = ScreenshotClipboardFormat(rawValue: raw) else { return .png }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: "screenshotClipboardFormat") }
    }

    public var screenshotClipboardContent: ScreenshotClipboardContent {
        get {
            guard let raw = defaults.string(forKey: "screenshotClipboardContent"),
                  let value = ScreenshotClipboardContent(rawValue: raw) else { return .image }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: "screenshotClipboardContent") }
    }

    public var screenshotAutoSave: Bool {
        get { defaults.object(forKey: "screenshotAutoSave") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "screenshotAutoSave") }
    }

    public var screenshotMonthlyFolders: Bool {
        get { defaults.object(forKey: "screenshotMonthlyFolders") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "screenshotMonthlyFolders") }
    }

    public var screenshotFilenameTemplate: String {
        get {
            let raw = defaults.string(forKey: "screenshotFilenameTemplate") ?? FileNaming.defaultScreenshotTemplate
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == FileNaming.legacyScreenshotTemplate {
                return FileNaming.defaultScreenshotTemplate
            }
            return trimmed
        }
        set { defaults.set(newValue, forKey: "screenshotFilenameTemplate") }
    }

    public var screenshotShowsCursor: Bool {
        get { defaults.object(forKey: "screenshotShowsCursor") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "screenshotShowsCursor") }
    }

    /// The editor's last Beautify style, persisted across sessions in AnnotationEditor.
    public var beautifyStyle: Data? {
        get { defaults.data(forKey: "beautifyStyle") }
        set { defaults.set(newValue, forKey: "beautifyStyle") }
    }

    /// Extra key that, with Shift, grows a 1:1 selection from the click center.
    /// Shift itself is not stored and cannot be changed.
    public var squareCenterLockShortcut: SquareCenterLockShortcut {
        get {
            SquareCenterLockShortcut(
                storedKeyCode: defaults.object(forKey: "squareCenterLockKeyCode") as? Int,
                storedDisplayCharacter: defaults.string(forKey: "squareCenterLockDisplayCharacter")
            )
        }
        set {
            defaults.set(Int(newValue.keyCode), forKey: "squareCenterLockKeyCode")
            defaults.set(newValue.displayCharacter, forKey: "squareCenterLockDisplayCharacter")
        }
    }

    // MARK: History

    public var historyEnabled: Bool {
        get { defaults.object(forKey: "historyEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "historyEnabled") }
    }

    /// When history was last wiped by the daily 4:00 clear, or nil before the first one.
    public var historyLastDailyWipe: Date? {
        get { defaults.object(forKey: "historyLastDailyWipe") as? Date }
        set { defaults.set(newValue, forKey: "historyLastDailyWipe") }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }
}

// MARK: - Live setting notifications

public extension Notification.Name {
    /// Posted when `screenshotGlowTheme` or `recordingGlowTheme` changes so
    /// live overlays, trays, and borders can update immediately.
    static let captureGlowThemeChanged = Notification.Name("captureGlowThemeChanged")
    /// Posted when Quick Access visual effect toggles (`quickAccessTraySmokeEnabled`,
    /// `quickAccessDismissEffectEnabled`) change so live trays can update immediately.
    static let quickAccessEffectsChanged = Notification.Name("quickAccessEffectsChanged")
}
