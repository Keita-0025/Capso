// App/Sources/History/HistoryCoordinator.swift
import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import Observation
import CaptureKit
import ExportKit
import HistoryKit
import SharedKit

@MainActor
@Observable
final class HistoryCoordinator {
    private enum HistorySaveError: Error {
        case pngEncodingFailed
    }

    let settings: AppSettings
    private let store: HistoryStore?
    private(set) var entries: [HistoryEntry] = []
    private(set) var totalSize: Int64 = 0
    var currentFilter: HistoryFilter = .all
    /// Opens a recording from history in the video editor, then calls the
    /// second argument once that editor's window closes.
    var onEditRecording: ((HistoryRecordingSource, @escaping @MainActor () -> Void) -> Void)?
    /// Called just before presenting the history window so mutually exclusive
    /// windows (such as Settings) can be dismissed before activation.
    var onWillShowWindow: (() -> Void)?

    var isCaptureBusy: () -> Bool = { false }
    private var historyWindow: HistoryWindow?
    private var annotationWindow: AnnotationEditorWindow?
    private let dragFileStore = QuickAccessDragFileStore()
    private var dragFileURLs: [UUID: URL] = [:]
    private var dragPreparationTasks: [UUID: Task<Void, Never>] = [:]
    /// Captures still being written to history, and those among them that
    /// were deleted before the write finished.
    private var insertsInFlight: [UUID: Task<Void, Never>] = [:]
    private var deleteWhenInserted: Set<UUID> = []
    /// The capture each open editor or running save still needs, under a
    /// token per holder. The daily wipe leaves these for the next day.
    private var captureHolds: [UUID: UUID] = [:]

    init(settings: AppSettings, store: HistoryStore? = nil) {
        self.settings = settings
        self.store = store ?? (try? HistoryStore())
    }

    // MARK: - Window

    func showWindow() {
        onWillShowWindow?()
        if let historyWindow {
            historyWindow.show()
            return
        }
        let window = HistoryWindow(coordinator: self)
        self.historyWindow = window
        window.show()
    }

    func hideWindow() {
        historyWindow?.hide()
    }

    func toggleWindow() {
        if historyWindow?.isVisible == true {
            historyWindow?.hide()
        } else {
            showWindow()
        }
    }

#if DEBUG
    var isWindowVisibleForTesting: Bool {
        historyWindow?.isVisibleForTesting == true
    }
#endif

    // MARK: - Data Loading

    func loadEntries() {
        guard let store else { return }
        do {
            entries = try store.fetchAll(filter: currentFilter)
            totalSize = try store.totalFileSize()
        } catch {
            print("Failed to load history: \(error)")
        }
        refreshTextIndex(store: store)
    }

    /// Text read from each capture, for searching history by what it shows.
    let textIndex = HistoryTextIndex()

    private func refreshTextIndex(store: HistoryStore) {
        // Without the full list, keep the index as it is rather than
        // dropping text for captures outside the current tab.
        guard let all = try? store.fetchAll(filter: .all) else { return }
        textIndex.update(entries: all, storageDirectory: store.storageDirectory) { [weak self] entry in
            guard let self else { return nil }
            switch entry.captureMode {
            case .recording, .gif:
                return self.thumbnailURL(for: entry)
            case .area, .fullscreen, .window, .pdfPage:
                return self.fullImageURL(for: entry)
            }
        }
    }

    func setFilter(_ filter: HistoryFilter) {
        currentFilter = filter
        loadEntries()
    }

    // MARK: - Save Capture to History

    /// Save a capture result to history.
    @discardableResult
    func saveCapture(result: CaptureResult, entryID: UUID = UUID()) -> UUID {
        guard settings.historyEnabled, let store else { return entryID }

        let entryDir = store.entriesDirectory.appendingPathComponent(entryID.uuidString, isDirectory: true)
        let fm = FileManager.default

        insertsInFlight[entryID] = Task.detached(priority: .utility) {
            do {
                try fm.createDirectory(at: entryDir, withIntermediateDirectories: true)

                // Save full image
                let fullImageName = "capture.png"
                let fullImageURL = entryDir.appendingPathComponent(fullImageName)
                let rep = NSBitmapImageRep(cgImage: result.image)
                guard let pngData = rep.representation(using: .png, properties: [:]) else {
                    throw HistorySaveError.pngEncodingFailed
                }
                try pngData.write(to: fullImageURL)

                // Generate and save thumbnail
                let thumbName = "thumbnail.jpg"
                let thumbURL = entryDir.appendingPathComponent(thumbName)
                if let thumbData = ThumbnailGenerator.generateThumbnail(from: result.image) {
                    try thumbData.write(to: thumbURL)
                }

                let mode: HistoryCaptureMode = switch result.mode {
                case .area: .area
                case .fullscreen: .fullscreen
                case .window: .window
                case .scrolling: .area
                }

                let appName = result.appName
                    ?? NSWorkspace.shared.frontmostApplication?.localizedName

                let entry = HistoryEntry(
                    id: entryID,
                    captureMode: mode,
                    imageWidth: result.image.width,
                    imageHeight: result.image.height,
                    sourceAppName: appName,
                    sourceAppBundleID: result.appBundleIdentifier
                        ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                    sourceWindowTitle: result.windowName,
                    thumbnailFileName: thumbName,
                    fullImageFileName: fullImageName,
                    fileSize: Int64(pngData.count)
                )

                try store.insert(entry)

                await MainActor.run { self.finishPendingHistoryInsert(id: entryID) }
            } catch {
                print("Failed to save capture to history: \(error)")
                await MainActor.run { self.cancelPendingHistoryInsert(id: entryID) }
            }
        }
        return entryID
    }

    // MARK: - Save Recording to History

    @discardableResult
    func saveRecording(
        url: URL,
        mode: HistoryCaptureMode,
        entryID: UUID = UUID(),
        cursorTelemetryURL: URL? = nil,
        info: HistoryRecordingInfo? = nil
    ) -> UUID {
        guard settings.historyEnabled, let store else { return entryID }

        let entryDir = store.entriesDirectory.appendingPathComponent(entryID.uuidString, isDirectory: true)
        let fm = FileManager.default

        insertsInFlight[entryID] = Task.detached(priority: .utility) {
            do {
                try fm.createDirectory(at: entryDir, withIntermediateDirectories: true)

                let fileName = url.lastPathComponent
                let destURL = entryDir.appendingPathComponent(fileName)
                try fm.copyItem(at: url, to: destURL)

                let fileSize = (try? fm.attributesOfItem(atPath: destURL.path)[.size] as? Int64) ?? 0
                if let cursorTelemetryURL {
                    try? fm.copyItem(at: cursorTelemetryURL, to: entryDir.appendingPathComponent(HistoryRecordingSource.cursorFileName))
                }
                if let info, let data = try? JSONEncoder().encode(info) {
                    try? data.write(to: entryDir.appendingPathComponent(HistoryRecordingSource.infoFileName))
                }

                let thumbName = "thumbnail.jpg"
                let thumbURL = entryDir.appendingPathComponent(thumbName)
                if let thumbImage = await Self.extractFirstFrame(from: destURL),
                   let thumbData = ThumbnailGenerator.generateThumbnail(from: thumbImage) {
                    try thumbData.write(to: thumbURL)
                }

                let entry = HistoryEntry(
                    id: entryID,
                    captureMode: mode,
                    imageWidth: 0,
                    imageHeight: 0,
                    sourceAppName: NSWorkspace.shared.frontmostApplication?.localizedName,
                    sourceAppBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                    thumbnailFileName: thumbName,
                    fullImageFileName: fileName,
                    fileSize: fileSize
                )

                try store.insert(entry)
                await MainActor.run { self.finishPendingHistoryInsert(id: entryID) }
            } catch {
                await MainActor.run { self.cancelPendingHistoryInsert(id: entryID) }
            }
        }
        return entryID
    }

    /// Returns once the history write for `id` is over, so the file passed
    /// to `saveRecording` is no longer read.
    func waitForInsert(id: UUID) async {
        await insertsInFlight[id]?.value
    }

    private func finishPendingHistoryInsert(id: UUID) {
        insertsInFlight[id] = nil
        if deleteWhenInserted.remove(id) != nil {
            deleteEntries(ids: [id])
        } else {
            loadEntries()
        }
    }

    private func cancelPendingHistoryInsert(id: UUID) {
        insertsInFlight[id] = nil
        if deleteWhenInserted.remove(id) != nil, let store {
            // The write failed part way: drop whatever files it left.
            try? FileManager.default.removeItem(
                at: store.entriesDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
            )
        }
    }

    private static func extractFirstFrame(from videoURL: URL) async -> CGImage? {
        let asset = AVAsset(url: videoURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        do {
            let (image, _) = try await generator.image(at: .zero)
            return image
        } catch {
            return nil
        }
    }

    // MARK: - Actions

    func deleteEntry(_ entry: HistoryEntry) {
        guard let store else { return }
        do {
            try store.delete(id: entry.id)
            let entryDir = store.entriesDirectory.appendingPathComponent(entry.id.uuidString, isDirectory: true)
            try? FileManager.default.removeItem(at: entryDir)
            clearDragFileCache(for: entry)
            loadEntries()
        } catch {
            print("Failed to delete history entry: \(error)")
        }
    }

    /// Every capture in history, whatever tab is showing.
    func allEntryIDs() -> Set<UUID> {
        guard let store else { return [] }
        return Set(((try? store.fetchAll(filter: .all)) ?? []).map(\.id))
    }

    /// Deletes exactly these captures. Clearing takes its list when the
    /// button is pressed, so captures made during the undo time are kept.
    func deleteEntries(ids: Set<UUID>) {
        guard let store, !ids.isEmpty else { return }
        let targets = ((try? store.fetchAll(filter: .all)) ?? []).filter { ids.contains($0.id) }
        for entry in targets {
            do {
                try store.delete(id: entry.id)
            } catch {
                print("Failed to delete history entry: \(error)")
                continue
            }
            let entryDir = store.entriesDirectory.appendingPathComponent(entry.id.uuidString, isDirectory: true)
            try? FileManager.default.removeItem(at: entryDir)
            clearDragFileCache(for: entry)
        }
        loadEntries()
    }

    /// Deletes one capture, even one whose history write is still running:
    /// then it is deleted as soon as the write finishes.
    func deleteCapture(id: UUID) {
        if insertsInFlight[id] != nil {
            deleteWhenInserted.insert(id)
        } else {
            deleteEntries(ids: [id])
        }
    }

    /// Deletes every capture from before `cutoff` except those an editor or a
    /// save still needs. Returns false when the store failed to delete something.
    private func clearAll(before cutoff: Date) -> Bool {
        guard let store else { return true }
        var cleared = true
        do {
            try HistoryCleanup.clearAll(store: store, before: cutoff, keeping: Set(captureHolds.values))
        } catch {
            print("Failed to clear history: \(error)")
            cleared = false
        }
        textIndex.clear()
        clearDragFileCaches()
        loadEntries()
        return cleared
    }

    private func holdCapture(_ id: UUID) -> UUID {
        let token = UUID()
        captureHolds[token] = id
        return token
    }

    func fullImageURL(for entry: HistoryEntry) -> URL? {
        guard let store else { return nil }
        let url = store.entriesDirectory
            .appendingPathComponent(entry.id.uuidString, isDirectory: true)
            .appendingPathComponent(entry.fullImageFileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func thumbnailURL(for entry: HistoryEntry) -> URL? {
        guard let store else { return nil }
        let url = store.entriesDirectory
            .appendingPathComponent(entry.id.uuidString, isDirectory: true)
            .appendingPathComponent(entry.thumbnailFileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func loadFullImage(for entry: HistoryEntry) -> CGImage? {
        guard let url = fullImageURL(for: entry) else { return nil }
        return Self.loadCGImage(from: url)
    }

    func prepareDragFile(for entry: HistoryEntry) {
        guard isScreenshot(entry) else { return }
        if let cachedURL = dragFileURLs[entry.id] {
            if FileManager.default.isReadableFile(atPath: cachedURL.path) {
                return
            }
            dragFileURLs[entry.id] = nil
        }

        guard dragFileURLs[entry.id] == nil,
              dragPreparationTasks[entry.id] == nil,
              let fullURL = fullImageURL(for: entry) else { return }

        let id = entry.id
        let output = settings.screenshotOutputOptions
        let date = entry.createdAt
        let sourceAppName = entry.sourceAppName
        let sourceWindowTitle = entry.sourceWindowTitle
        let template = settings.screenshotFilenameTemplate

        dragPreparationTasks[id] = Task { [weak self] in
            let preparedURL = await Task.detached(priority: .utility) { () -> URL? in
                guard let image = Self.loadCGImage(from: fullURL) else { return nil }
                let store = QuickAccessDragFileStore()
                return try? store.fileURL(
                    for: image,
                    id: id,
                    output: output,
                    date: date,
                    sourceAppName: sourceAppName,
                    sourceWindowTitle: sourceWindowTitle,
                    template: template
                )
            }.value
            let wasCancelled = Task.isCancelled

            await MainActor.run {
                guard let self else {
                    if let preparedURL {
                        try? FileManager.default.removeItem(at: preparedURL)
                    }
                    return
                }

                self.dragPreparationTasks[id] = nil
                guard let preparedURL else { return }
                if wasCancelled || self.dragFileURLs[id] != nil {
                    try? FileManager.default.removeItem(at: preparedURL)
                    return
                }
                self.dragFileURLs[id] = preparedURL
            }
        }
    }

    /// The file a card hands over when it is dragged into another app.
    func dragURL(for entry: HistoryEntry) -> URL? {
        isScreenshot(entry) ? dragFileURL(for: entry) : fullImageURL(for: entry)
    }

    func dragFileURL(for entry: HistoryEntry) -> URL? {
        guard isScreenshot(entry) else { return nil }
        if let cachedURL = dragFileURLs[entry.id] {
            if FileManager.default.isReadableFile(atPath: cachedURL.path) {
                return cachedURL
            }
            dragFileURLs[entry.id] = nil
        }

        dragPreparationTasks[entry.id]?.cancel()
        dragPreparationTasks[entry.id] = nil

        guard let image = loadFullImage(for: entry) else { return nil }

        do {
            let fileURL = try dragFileStore.fileURL(
                for: image,
                id: entry.id,
                output: settings.screenshotOutputOptions,
                date: entry.createdAt,
                sourceAppName: entry.sourceAppName,
                sourceWindowTitle: entry.sourceWindowTitle,
                template: settings.screenshotFilenameTemplate
            )
            dragFileURLs[entry.id] = fileURL
            return fileURL
        } catch {
            return nil
        }
    }

    func editEntry(_ entry: HistoryEntry) {
        if !isScreenshot(entry) {
            guard let onEditRecording, let videoURL = fullImageURL(for: entry) else { return }
            let hold = holdCapture(entry.id)
            onEditRecording(HistoryRecordingSource(entry: entry, videoURL: videoURL)) { [weak self] in
                self?.captureHolds[hold] = nil
            }
            return
        }
        guard let image = loadFullImage(for: entry) else { return }

        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            ?? NSScreen.main

        annotationWindow?.close()
        annotationWindow = nil
        let hold = holdCapture(entry.id)
        let window = AnnotationEditorWindow(
            image: image,
            anchorScreen: screen,
            sourceAppName: entry.sourceAppName,
            sourceWindowTitle: entry.sourceWindowTitle,
            captureDate: entry.createdAt,
            screenshotOutput: settings.screenshotOutputOptions,
            screenshotFilenameTemplate: settings.screenshotFilenameTemplate,
            onSave: { [weak self] rendered in
                guard self?.replaceImage(for: entry, with: rendered) == true else {
                    NSSound.beep()
                    return false
                }
                self?.annotationWindow = nil
                return true
            },
            onCopy: { [weak self] rendered in
                self?.copyScreenshotToClipboard(rendered)
                self?.annotationWindow = nil
            },
            onClose: { [weak self] in
                self?.annotationWindow = nil
                self?.captureHolds[hold] = nil
            }
        )
        annotationWindow = window
        window.show()
    }

    /// Writes an edit over a capture in history. Returns false, writing
    /// nothing, when the capture is no longer there.
    func replaceImage(for entry: HistoryEntry, with image: CGImage) -> Bool {
        guard isScreenshot(entry),
              let store,
              let fullURL = fullImageURL(for: entry),
              let thumbnailURL = thumbnailURL(for: entry) else { return false }

        let hold = holdCapture(entry.id)
        Task {
            let saved = await Task.detached(priority: .utility) { () -> Bool in
                guard let pngData = ImageUtilities.pngData(from: image) else { return false }
                do {
                    try pngData.write(to: fullURL, options: [.atomic])
                    if let thumbnailData = ThumbnailGenerator.generateThumbnail(from: image) {
                        try thumbnailData.write(to: thumbnailURL, options: [.atomic])
                    }

                    let updated = HistoryEntry(
                        id: entry.id,
                        createdAt: entry.createdAt,
                        captureMode: entry.captureMode,
                        imageWidth: image.width,
                        imageHeight: image.height,
                        sourceAppName: entry.sourceAppName,
                        sourceAppBundleID: entry.sourceAppBundleID,
                        sourceWindowTitle: entry.sourceWindowTitle,
                        thumbnailFileName: entry.thumbnailFileName,
                        fullImageFileName: entry.fullImageFileName,
                        annotationFileName: entry.annotationFileName,
                        fileSize: Int64(pngData.count),
                        // The edited bitmap no longer matches any existing uploaded object.
                        cloudURL: nil
                    )
                    try store.update(updated)
                    return true
                } catch {
                    return false
                }
            }.value
            captureHolds[hold] = nil
            if saved {
                clearDragFileCache(for: entry)
                loadEntries()
            }
        }
        return true
    }

    private func isScreenshot(_ entry: HistoryEntry) -> Bool {
        switch entry.captureMode {
        case .area, .fullscreen, .window, .pdfPage:
            return true
        case .recording, .gif:
            return false
        }
    }

    nonisolated private static func loadCGImage(from url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private func clearDragFileCache(for entry: HistoryEntry) {
        clearDragFileCache(for: entry.id)
    }

    private func clearDragFileCache(for id: UUID) {
        dragPreparationTasks[id]?.cancel()
        dragPreparationTasks[id] = nil
        if let fileURL = dragFileURLs.removeValue(forKey: id) {
            try? FileManager.default.removeItem(at: fileURL)
        }
        try? dragFileStore.removeFile(for: id)
    }

    private func clearDragFileCaches() {
        for task in dragPreparationTasks.values {
            task.cancel()
        }
        dragPreparationTasks.removeAll()
        for fileURL in dragFileURLs.values {
            try? FileManager.default.removeItem(at: fileURL)
        }
        dragFileURLs.removeAll()
    }

    @discardableResult
    func copyScreenshotToClipboard(
        _ image: CGImage,
        preferredFileURL: URL? = nil,
        pasteboard: NSPasteboard = .general
    ) -> Bool {
        let temporaryFileStore = QuickAccessDragFileStore()
        return ScreenshotClipboard.copy(
            image,
            content: settings.screenshotClipboardContent,
            imageFormat: settings.screenshotClipboardFormat,
            pasteboard: pasteboard
        ) {
            if let preferredFileURL,
               FileManager.default.isReadableFile(atPath: preferredFileURL.path) {
                return preferredFileURL
            }
            return try temporaryFileStore.fileURL(
                for: image,
                id: UUID(),
                output: self.settings.screenshotOutputOptions,
                template: self.settings.screenshotFilenameTemplate
            )
        }
    }

    func copyToClipboard(_ entry: HistoryEntry) {
        guard let sourceURL = fullImageURL(for: entry) else { return }

        switch entry.captureMode {
        case .recording, .gif:
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([sourceURL as NSURL])

        case .area, .fullscreen, .window, .pdfPage:
            guard let image = Self.loadCGImage(from: sourceURL) else { return }
            copyScreenshotToClipboard(image, preferredFileURL: sourceURL)
        }
    }

    func saveToFile(_ entry: HistoryEntry) {
        guard let sourceURL = fullImageURL(for: entry) else { return }
        let fileFormat = preferredFileFormat(for: entry, sourceURL: sourceURL)
        let captureType = preferredCaptureType(for: entry)
        let sourceAppName: String? = switch captureType {
        case .screenshot:
            entry.sourceAppName
        case .recording:
            nil
        }
        let sourceWindowTitle: String? = switch captureType {
        case .screenshot:
            entry.sourceWindowTitle
        case .recording:
            nil
        }
        let filenameTemplate: String? = switch captureType {
        case .screenshot:
            settings.screenshotFilenameTemplate
        case .recording:
            nil
        }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = FileNaming.generateFileName(
            for: captureType,
            format: fileFormat,
            date: entry.createdAt,
            sourceAppName: sourceAppName,
            sourceWindowTitle: sourceWindowTitle,
            template: filenameTemplate
        )
        panel.allowedContentTypes = [fileFormat.contentType]
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let destURL = panel.url {
            let exportQuality = settings.exportQuality
            Task.detached(priority: .utility) {
                do {
                    try await Self.writeHistoryEntry(
                        from: sourceURL,
                        to: destURL,
                        as: fileFormat,
                        exportQuality: exportQuality
                    )
                } catch {
                    print("Failed to save history entry to file: \(error)")
                }
            }
        }
    }

    func showInFinder(_ entry: HistoryEntry) {
        guard let url = fullImageURL(for: entry) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func preferredCaptureType(for entry: HistoryEntry) -> CaptureType {
        switch entry.captureMode {
        case .recording, .gif:
            return .recording
        case .area, .fullscreen, .window, .pdfPage:
            return .screenshot
        }
    }

    private func preferredFileFormat(for entry: HistoryEntry, sourceURL: URL) -> FileFormat {
        switch entry.captureMode {
        case .gif:
            return .gif
        case .recording:
            return .mp4
        case .area, .fullscreen, .window, .pdfPage:
            return FileFormat(pathExtension: sourceURL.pathExtension) ?? .png
        }
    }

    private static func writeHistoryEntry(
        from sourceURL: URL,
        to destinationURL: URL,
        as fileFormat: FileFormat,
        exportQuality: ExportQuality
    ) async throws {
        switch fileFormat {
        case .gif:
            if FileFormat(pathExtension: sourceURL.pathExtension) == .gif {
                try copyItemReplacingExisting(from: sourceURL, to: destinationURL)
            } else {
                try await exportVideo(from: sourceURL, to: destinationURL, format: .gif, exportQuality: exportQuality)
            }
        case .mp4:
            if FileFormat(pathExtension: sourceURL.pathExtension) == .mp4 {
                try copyItemReplacingExisting(from: sourceURL, to: destinationURL)
            } else {
                try await exportVideo(from: sourceURL, to: destinationURL, format: .mp4, exportQuality: exportQuality)
            }
        case .png, .jpeg, .heic, .mov:
            try copyItemReplacingExisting(from: sourceURL, to: destinationURL)
        }
    }

    private static func exportVideo(
        from sourceURL: URL,
        to destinationURL: URL,
        format: ExportFormat,
        exportQuality: ExportQuality
    ) async throws {
        try removeExistingItemIfNeeded(at: destinationURL)
        _ = try await VideoExporter.export(
            source: sourceURL,
            options: ExportOptions(
                format: format,
                quality: exportQuality,
                destination: destinationURL,
                playbackRate: format == .mp4 ? ExportOptions.recordingPlaybackRate : 1
            )
        )
    }

    private static func copyItemReplacingExisting(from sourceURL: URL, to destinationURL: URL) throws {
        try removeExistingItemIfNeeded(at: destinationURL)
        try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
    }

    private static func removeExistingItemIfNeeded(at url: URL) throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    // MARK: - Daily Wipe

    private var dailyWipeTimer: Timer?
    private var wakeObserver: NSObjectProtocol?

    /// Wipes the whole history every day at 4:00. A 4:00 missed while the app
    /// was quit or the Mac was asleep is caught up on launch and on wake.
    func startDailyWipe() {
        wipeIfDue()
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.wipeIfDue() }
            }
        }
    }

    func wipeIfDue(now: Date = Date()) {
        if let lastWipe = settings.historyLastDailyWipe {
            // A wipe that failed stays due, so the next launch or wake tries
            // again on what was there at 4:00.
            if HistoryDailyWipe.isDue(lastWipe: lastWipe, now: now),
               clearAll(before: HistoryDailyWipe.lastBoundary(atOrBefore: now)) {
                settings.historyLastDailyWipe = now
            }
        } else {
            // First run with the daily wipe: start counting from now
            // rather than wiping at once.
            settings.historyLastDailyWipe = now
        }
        scheduleNextDailyWipe(after: now)
    }

    private func scheduleNextDailyWipe(after now: Date) {
        dailyWipeTimer?.invalidate()
        let fireDate = HistoryDailyWipe.nextBoundary(after: now)
        let timer = Timer(fire: fireDate, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.wipeIfDue() }
        }
        RunLoop.main.add(timer, forMode: .common)
        dailyWipeTimer = timer
    }

    func entryCount(for filter: HistoryFilter) -> Int {
        guard let store else { return 0 }
        return (try? store.count(filter: filter)) ?? 0
    }
}

/// How a recording was made, kept next to it in history so it can be edited again later.
struct HistoryRecordingInfo: Codable, Equatable {
    var showsCursor: Bool
    var recordingAreaWidth: Double
    var recordingAreaHeight: Double
}

/// A recording in history, with whatever the editor needs that was saved alongside it.
struct HistoryRecordingSource {
    static let cursorFileName = "cursor.json"
    static let infoFileName = "recording.json"

    let videoURL: URL
    let mode: HistoryCaptureMode
    let cursorTelemetryURL: URL?
    let info: HistoryRecordingInfo?

    init(entry: HistoryEntry, videoURL: URL) {
        let dir = videoURL.deletingLastPathComponent()
        let cursorURL = dir.appendingPathComponent(Self.cursorFileName)
        self.videoURL = videoURL
        self.mode = entry.captureMode
        self.cursorTelemetryURL = FileManager.default.fileExists(atPath: cursorURL.path) ? cursorURL : nil
        self.info = (try? Data(contentsOf: dir.appendingPathComponent(Self.infoFileName)))
            .flatMap { try? JSONDecoder().decode(HistoryRecordingInfo.self, from: $0) }
    }
}

