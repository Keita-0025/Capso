import AppKit
import CaptureKit
import HistoryKit
import SharedKit
import XCTest
@testable import Capso

@MainActor
final class ScreenshotClipboardContentTests: XCTestCase {
    func testSixthMixedCaptureEvictsOldestRecordingButKeepsItInHistory() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "capso-overflow-\(UUID())", directoryHint: .isDirectory)
        let store = try HistoryStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = makeSettings()
        settings.historyEnabled = true
        settings.quickAccessAutoClose = false
        settings.quickAccessCloseAfterDrag = false
        settings.screenshotClipboardContent = .image
        let history = HistoryCoordinator(settings: settings, store: store)
        let capture = CaptureCoordinator(settings: settings)
        let pasteboard = makePasteboard()
        var recordings: [RecordingPreviewWindow] = []
        defer {
            capture.closeAllQuickAccess()
            recordings.forEach { $0.close() }
        }
        var oldestID: UUID?
        var oldestURL: URL?
        for index in 0..<6 {
            if index.isMultiple(of: 2) {
                let file = directory.appending(path: "clip-\(index).mp4")
                try Data([UInt8(index)]).write(to: file)
                let id = history.saveRecording(url: file, mode: .recording)
                if index == 0 {
                    oldestID = id
                    oldestURL = file
                }
                let window = RecordingPreviewWindow(
                    thumbnail: nil, duration: "0:01", state: RecordingPreviewState(), settings: settings
                )
                recordings.append(window)
                XCTAssertTrue(RecordingClipboard.copy(fileURL: file, pasteboard: pasteboard))
                window.clipboardItem = CaptureCardClipboardItem(
                    pasteboard: pasteboard, fileURL: { file },
                    shouldCloseAfterPaste: { false }, onConfirmedPaste: {}
                )
                CaptureCardStack.shared.add(window)
                CaptureCardStack.shared.publishClipboard(pasteboard)
            } else {
                let result = try makeCaptureResult()
                let id = history.saveCapture(result: result)
                XCTAssertTrue(capture.copyScreenshotToClipboard(result, entryID: id, pasteboard: pasteboard))
                capture.showQuickAccess(
                    for: result, entryID: id, autoUpload: false, pasteboard: pasteboard, includeInClipboard: true
                )
            }
        }

        XCTAssertFalse(CaptureCardStack.shared.contains(try XCTUnwrap(recordings.first)))
        XCTAssertTrue(recordings.dropFirst().allSatisfy { CaptureCardStack.shared.contains($0) })
        let files = try XCTUnwrap(pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])
        XCTAssertEqual(files.map(\.pathExtension), ["png", "mp4", "png", "mp4", "png"])
        XCTAssertFalse(files.contains(try XCTUnwrap(oldestURL)))
        XCTAssertTrue(files.allSatisfy { FileManager.default.isReadableFile(atPath: $0.path) })
        for file in files where file.pathExtension == "png" {
            try? FileManager.default.removeItem(at: file)
        }

        let deadline = ContinuousClock.now + .seconds(3)
        while try store.fetchAll().count < 6, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let entries = try store.fetchAll()
        XCTAssertEqual(entries.count, 6)
        let evicted = try XCTUnwrap(entries.first { $0.id == oldestID })
        XCTAssertNotNil(history.fullImageURL(for: evicted))
    }

    func testQuickAccessCopiesBothQueuedScreenshotsAsFiles() throws {
        let settings = makeSettings()
        settings.quickAccessAutoClose = false
        settings.quickAccessCloseAfterDrag = false
        settings.screenshotClipboardContent = .image
        let coordinator = CaptureCoordinator(settings: settings)
        let pasteboard = makePasteboard()
        let result = try makeCaptureResult()
        defer { coordinator.closeAllQuickAccess() }

        for _ in 0..<2 {
            let id = UUID()
            XCTAssertTrue(coordinator.copyScreenshotToClipboard(result, entryID: id, pasteboard: pasteboard))
            coordinator.showQuickAccess(
                for: result, entryID: id, autoUpload: false,
                pasteboard: pasteboard, includeInClipboard: true
            )
        }

        let files = try XCTUnwrap(pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])
        XCTAssertEqual(files.count, 2)
        XCTAssertEqual(Set(files.map(\.lastPathComponent)).count, 2)
        for file in files {
            XCTAssertTrue(FileManager.default.isReadableFile(atPath: file.path))
            XCTAssertEqual(file.pathExtension, "png")
            try? FileManager.default.removeItem(at: file)
        }
    }

    func testQuickAccessCopiesScreenshotAndRecordingInEitherCaptureOrder() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "capso-mixed-clipboard-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recordingURL = directory.appending(path: "recording.mp4")
        try Data([1, 2, 3]).write(to: recordingURL)

        for recordingFirst in [true, false] {
            let settings = makeSettings()
            settings.quickAccessAutoClose = false
            settings.quickAccessCloseAfterDrag = false
            settings.screenshotClipboardContent = .image
            let coordinator = CaptureCoordinator(settings: settings)
            let pasteboard = makePasteboard()
            let recording = RecordingPreviewWindow(
                thumbnail: nil, duration: "0:01", state: RecordingPreviewState(), settings: settings
            )
            defer {
                coordinator.closeAllQuickAccess()
                recording.close()
            }

            func copyRecording() {
                XCTAssertTrue(RecordingClipboard.copy(fileURL: recordingURL, pasteboard: pasteboard))
                recording.clipboardItem = CaptureCardClipboardItem(
                    pasteboard: pasteboard, fileURL: { recordingURL },
                    shouldCloseAfterPaste: { false }, onConfirmedPaste: {}
                )
                CaptureCardStack.shared.add(recording)
                CaptureCardStack.shared.publishClipboard(pasteboard)
            }

            if recordingFirst { copyRecording() }
            let result = try makeCaptureResult()
            let id = UUID()
            XCTAssertTrue(coordinator.copyScreenshotToClipboard(result, entryID: id, pasteboard: pasteboard))
            coordinator.showQuickAccess(
                for: result, entryID: id, autoUpload: false, pasteboard: pasteboard, includeInClipboard: true
            )
            if !recordingFirst { copyRecording() }

            let files = try XCTUnwrap(pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])
            XCTAssertEqual(files.map(\.pathExtension), recordingFirst ? ["mp4", "png"] : ["png", "mp4"])
            for file in files where file.pathExtension == "png" {
                XCTAssertTrue(FileManager.default.isReadableFile(atPath: file.path))
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func testQuickAccessSaveFailureKeepsPreviewAvailableForRetry() throws {
        let settings = makeSettings()
        settings.quickAccessAutoClose = false
        let exportRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("capso-save-retry-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: exportRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: exportRoot) }
        let blockedDirectory = exportRoot.appendingPathComponent("blocked")
        try Data([1]).write(to: blockedDirectory)
        settings.setExportLocation(blockedDirectory)
        let coordinator = CaptureCoordinator(settings: settings)
        let window = coordinator.showQuickAccess(
            for: try makeCaptureResult(), entryID: UUID(), autoUpload: false,
            pasteboard: makePasteboard()
        )
        defer { window.orderOut(nil) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))

        window.onSave?()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(window.ignoresMouseEvents)

        settings.setExportLocation(exportRoot)
        window.onSave?()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertFalse(window.isVisible)
        let files = try FileManager.default.contentsOfDirectory(at: exportRoot, includingPropertiesForKeys: nil)
        XCTAssertTrue(files.contains { $0.pathExtension == "png" })
    }

    func testFilePathContentCopiesReadableManagedFileWithoutPreview() throws {
        let settings = makeSettings()
        settings.screenshotClipboardContent = .filePath
        settings.screenshotOutputFormat = .png
        let coordinator = CaptureCoordinator(settings: settings)
        let pasteboard = makePasteboard()

        XCTAssertTrue(coordinator.copyScreenshotToClipboard(
            try makeCaptureResult(),
            entryID: UUID(),
            pasteboard: pasteboard
        ))

        let path = try XCTUnwrap(pasteboard.string(forType: .string))
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertTrue(path.hasPrefix("/"))
        XCTAssertEqual((path as NSString).pathExtension, "png")
        XCTAssertTrue(FileManager.default.isReadableFile(atPath: path))
    }

    func testFilePathContentPrefersSuccessfulAutoSaveOutput() throws {
        let settings = makeSettings()
        settings.screenshotClipboardContent = .filePath
        let coordinator = CaptureCoordinator(settings: settings)
        let pasteboard = makePasteboard()
        let savedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("capso-autosave-\(UUID().uuidString)")
            .appendingPathExtension("png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: savedURL)
        defer { try? FileManager.default.removeItem(at: savedURL) }

        XCTAssertTrue(coordinator.copyScreenshotToClipboard(
            try makeCaptureResult(),
            entryID: UUID(),
            preferredFileURL: savedURL,
            pasteboard: pasteboard
        ))

        XCTAssertEqual(pasteboard.string(forType: .string), savedURL.path)
    }

    func testDefaultPostCaptureCopiesFilePathWhenPreviewIsDisabled() throws {
        let settings = makeSettings()
        settings.screenshotShowPreview = false
        settings.screenshotAutoCopy = true
        settings.screenshotAutoSave = false
        settings.screenshotClipboardContent = .filePath
        let coordinator = CaptureCoordinator(settings: settings)
        let pasteboard = makePasteboard()

        coordinator.applyDefaultPostCaptureActions(
            try makeCaptureResult(),
            entryID: UUID(),
            pasteboard: pasteboard
        )

        let path = try XCTUnwrap(pasteboard.string(forType: .string))
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertTrue(FileManager.default.isReadableFile(atPath: path))
    }

    func testDefaultPostCaptureCopiesAutoSaveOutputPathWithoutDuplicateTemporaryFile() throws {
        let settings = makeSettings()
        let exportDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScreenshotClipboardAutoSaveTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: exportDirectory) }
        settings.setExportLocation(exportDirectory)
        settings.screenshotShowPreview = false
        settings.screenshotAutoCopy = true
        settings.screenshotAutoSave = true
        settings.screenshotClipboardContent = .filePath
        let coordinator = CaptureCoordinator(settings: settings)
        let pasteboard = makePasteboard()

        coordinator.applyDefaultPostCaptureActions(
            try makeCaptureResult(),
            entryID: UUID(),
            pasteboard: pasteboard
        )

        let copiedPath = try XCTUnwrap(pasteboard.string(forType: .string))
        defer {
            if !copiedPath.hasPrefix(exportDirectory.path) {
                try? FileManager.default.removeItem(atPath: copiedPath)
            }
        }
        let savedFiles = try FileManager.default.contentsOfDirectory(
            at: exportDirectory,
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(savedFiles.count, 1)
        XCTAssertEqual(
            URL(fileURLWithPath: copiedPath).resolvingSymlinksInPath(),
            savedFiles[0].resolvingSymlinksInPath()
        )
        XCTAssertTrue(FileManager.default.isReadableFile(atPath: copiedPath))
    }

    func testQuickAccessCopyReusesAutoSaveOutputPath() throws {
        let settings = makeSettings()
        let exportDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScreenshotClipboardQuickAccessTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: exportDirectory) }
        settings.setExportLocation(exportDirectory)
        settings.screenshotAutoCopy = false
        settings.screenshotAutoSave = true
        settings.screenshotClipboardContent = .filePath
        let coordinator = CaptureCoordinator(settings: settings)
        let pasteboard = makePasteboard()
        let result = try makeCaptureResult()
        let entryID = UUID()

        let savedFileURL = try XCTUnwrap(coordinator.applyDefaultPostCaptureActions(
            result,
            entryID: entryID,
            pasteboard: pasteboard
        ))
        let window = coordinator.showQuickAccess(
            for: result,
            entryID: entryID,
            autoUpload: false,
            preferredFileURL: savedFileURL,
            pasteboard: pasteboard
        )
        window.onCopy?()

        XCTAssertEqual(
            URL(fileURLWithPath: try XCTUnwrap(pasteboard.string(forType: .string)))
                .resolvingSymlinksInPath(),
            savedFileURL.resolvingSymlinksInPath()
        )
    }

    func testQuickAccessSaveReplacesManagedTemporaryPathWithSavedPath() throws {
        let settings = makeSettings()
        let exportDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScreenshotClipboardQuickAccessSaveTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: exportDirectory) }
        settings.setExportLocation(exportDirectory)
        settings.screenshotAutoCopy = true
        settings.screenshotAutoSave = false
        settings.screenshotClipboardContent = .filePath
        let coordinator = CaptureCoordinator(settings: settings)
        let pasteboard = makePasteboard()
        let result = try makeCaptureResult()
        let entryID = UUID()

        coordinator.applyDefaultPostCaptureActions(
            result,
            entryID: entryID,
            pasteboard: pasteboard
        )
        let temporaryPath = try XCTUnwrap(pasteboard.string(forType: .string))
        defer { try? FileManager.default.removeItem(atPath: temporaryPath) }

        let window = coordinator.showQuickAccess(
            for: result,
            entryID: entryID,
            autoUpload: false,
            pasteboard: pasteboard
        )
        window.onSave?()

        let savedPath = try XCTUnwrap(pasteboard.string(forType: .string))
        let savedFiles = try FileManager.default.contentsOfDirectory(
            at: exportDirectory,
            includingPropertiesForKeys: nil
        )
        XCTAssertNotEqual(
            URL(fileURLWithPath: savedPath).resolvingSymlinksInPath(),
            URL(fileURLWithPath: temporaryPath).resolvingSymlinksInPath()
        )
        XCTAssertEqual(savedFiles.count, 1)
        XCTAssertEqual(
            URL(fileURLWithPath: savedPath).resolvingSymlinksInPath(),
            savedFiles[0].resolvingSymlinksInPath()
        )
        XCTAssertTrue(FileManager.default.isReadableFile(atPath: savedPath))
    }

    func testHistoryScreenshotCopyUsesExistingReadableFilePath() throws {
        let settings = makeSettings()
        settings.screenshotClipboardContent = .filePath
        let coordinator = HistoryCoordinator(settings: settings)
        let pasteboard = makePasteboard()
        let sourceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("capso-history-\(UUID().uuidString)")
            .appendingPathExtension("png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: sourceURL)
        defer { try? FileManager.default.removeItem(at: sourceURL) }

        XCTAssertTrue(coordinator.copyScreenshotToClipboard(
            try makeCaptureResult().image,
            preferredFileURL: sourceURL,
            pasteboard: pasteboard
        ))

        XCTAssertEqual(pasteboard.string(forType: .string), sourceURL.path)
    }

    func testPasteShortcutDismissesStackedCapturesWhilePreservingClipboardAndHistory() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "capso-paste-dismiss-\(UUID())", directoryHint: .isDirectory)
        let store = try HistoryStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = makeSettings()
        settings.historyEnabled = true
        settings.quickAccessAutoClose = false
        settings.quickAccessCloseAfterDrag = true
        settings.screenshotClipboardContent = .image
        let history = HistoryCoordinator(settings: settings, store: store)
        let coordinator = CaptureCoordinator(settings: settings)
        let pasteboard = makePasteboard()

        let recordingURL = directory.appending(path: "clip.mp4")
        try Data([1, 2, 3, 4]).write(to: recordingURL)
        let recordingID = history.saveRecording(url: recordingURL, mode: .recording)
        let recordingWindow = RecordingPreviewWindow(
            thumbnail: nil, duration: "0:01", state: RecordingPreviewState(), settings: settings
        )
        recordingWindow.onClose = { [weak recordingWindow] in recordingWindow?.close() }

        defer {
            coordinator.closeAllQuickAccess()
            recordingWindow.close()
        }

        // Capture 1: screenshot
        let shot1 = try makeCaptureResult()
        let shot1ID = history.saveCapture(result: shot1)
        XCTAssertTrue(coordinator.copyScreenshotToClipboard(shot1, entryID: shot1ID, pasteboard: pasteboard))
        let shot1Window = coordinator.showQuickAccess(
            for: shot1, entryID: shot1ID, autoUpload: false, pasteboard: pasteboard, includeInClipboard: true
        )

        // Capture 2: recording
        XCTAssertTrue(RecordingClipboard.copy(fileURL: recordingURL, pasteboard: pasteboard))
        recordingWindow.clipboardItem = CaptureCardClipboardItem(
            pasteboard: pasteboard,
            fileURL: { recordingURL },
            shouldCloseAfterPaste: { settings.quickAccessCloseAfterDrag },
            onConfirmedPaste: { [weak recordingWindow] in
                guard let recordingWindow, CaptureCardStack.shared.contains(recordingWindow) else { return }
                recordingWindow.onClose?()
            }
        )
        CaptureCardStack.shared.add(recordingWindow)
        CaptureCardStack.shared.publishClipboard(pasteboard)

        // Capture 3: screenshot
        let shot2 = try makeCaptureResult()
        let shot2ID = history.saveCapture(result: shot2)
        XCTAssertTrue(coordinator.copyScreenshotToClipboard(shot2, entryID: shot2ID, pasteboard: pasteboard))
        let shot2Window = coordinator.showQuickAccess(
            for: shot2, entryID: shot2ID, autoUpload: false, pasteboard: pasteboard, includeInClipboard: true
        )

        let filesBeforePaste = try XCTUnwrap(pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])
        XCTAssertEqual(filesBeforePaste.map(\.pathExtension), ["png", "mp4", "png"])
        let changeCountBeforePaste = pasteboard.changeCount
        defer {
            for file in filesBeforePaste where file.pathExtension == "png" {
                try? FileManager.default.removeItem(at: file)
            }
        }

        let pasteEvent = try makeKeyEvent(characters: "v", keyCode: 9, modifiers: [.command])
        XCTAssertTrue(CaptureCardStack.shared.handlePasteShortcut(pasteEvent))

        XCTAssertFalse(CaptureCardStack.shared.contains(shot1Window))
        XCTAssertFalse(CaptureCardStack.shared.contains(recordingWindow))
        XCTAssertFalse(CaptureCardStack.shared.contains(shot2Window))
        XCTAssertFalse(coordinator.hasQuickAccess)

        // Clipboard remains intact so the receiving app finishes reading every pasted file.
        XCTAssertEqual(pasteboard.changeCount, changeCountBeforePaste)
        let filesAfterPaste = try XCTUnwrap(pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])
        XCTAssertEqual(filesAfterPaste, filesBeforePaste)

        // All 3 captures stay in History.
        let deadline = ContinuousClock.now + .seconds(3)
        while try store.fetchAll().count < 3, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let historyIDs = Set(try store.fetchAll().map(\.id))
        XCTAssertEqual(historyIDs, [shot1ID, recordingID, shot2ID])
    }

    func testPasteShortcutDismissesOnlyCardsIncludedOnClipboard() throws {
        let settings = makeSettings()
        settings.quickAccessAutoClose = false
        settings.quickAccessCloseAfterDrag = true
        settings.screenshotClipboardContent = .image
        let coordinator = CaptureCoordinator(settings: settings)
        let pasteboard = makePasteboard()
        defer { coordinator.closeAllQuickAccess() }

        let copiedResult = try makeCaptureResult()
        let copiedID = UUID()
        XCTAssertTrue(coordinator.copyScreenshotToClipboard(copiedResult, entryID: copiedID, pasteboard: pasteboard))
        let copiedWindow = coordinator.showQuickAccess(
            for: copiedResult, entryID: copiedID, autoUpload: false, pasteboard: pasteboard, includeInClipboard: true
        )

        let uncopiedWindow = coordinator.showQuickAccess(
            for: try makeCaptureResult(), entryID: UUID(), autoUpload: false, pasteboard: pasteboard, includeInClipboard: false
        )

        let pasteEvent = try makeKeyEvent(characters: "v", keyCode: 9, modifiers: [.command])
        XCTAssertTrue(CaptureCardStack.shared.handlePasteShortcut(pasteEvent))

        XCTAssertFalse(CaptureCardStack.shared.contains(copiedWindow))
        XCTAssertTrue(CaptureCardStack.shared.contains(uncopiedWindow))
    }

    func testPasteShortcutDoesNotDismissWhenClipboardWasOverwritten() throws {
        let settings = makeSettings()
        settings.quickAccessAutoClose = false
        settings.quickAccessCloseAfterDrag = true
        settings.screenshotClipboardContent = .image
        let coordinator = CaptureCoordinator(settings: settings)
        let pasteboard = makePasteboard()
        defer { coordinator.closeAllQuickAccess() }

        let result = try makeCaptureResult()
        let id = UUID()
        XCTAssertTrue(coordinator.copyScreenshotToClipboard(result, entryID: id, pasteboard: pasteboard))
        let window = coordinator.showQuickAccess(
            for: result, entryID: id, autoUpload: false, pasteboard: pasteboard, includeInClipboard: true
        )

        pasteboard.clearContents()
        pasteboard.setString("copied text later", forType: .string)

        let pasteEvent = try makeKeyEvent(characters: "v", keyCode: 9, modifiers: [.command])
        XCTAssertFalse(CaptureCardStack.shared.handlePasteShortcut(pasteEvent))
        XCTAssertTrue(CaptureCardStack.shared.contains(window))
    }

    func testPasteShortcutDismissesLockedCardsAndResetsLockWhenEmpty() async throws {
        CaptureCardStack.shared.dismissAll()
        let settings = makeSettings()
        settings.quickAccessAutoClose = false
        settings.quickAccessCloseAfterDrag = true
        settings.screenshotClipboardContent = .image
        let coordinator = CaptureCoordinator(settings: settings)
        let pasteboard = makePasteboard()
        defer {
            if CaptureCardStack.shared.isLocked { CaptureCardStack.shared.toggleLock() }
            coordinator.closeAllQuickAccess()
        }

        var windows: [QuickAccessWindow] = []
        for _ in 0..<4 {
            let result = try makeCaptureResult()
            let id = UUID()
            XCTAssertTrue(coordinator.copyScreenshotToClipboard(result, entryID: id, pasteboard: pasteboard))
            windows.append(coordinator.showQuickAccess(
                for: result, entryID: id, autoUpload: false, pasteboard: pasteboard, includeInClipboard: true
            ))
        }
        let filesBefore = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]) ?? []
        defer { filesBefore.forEach { try? FileManager.default.removeItem(at: $0) } }

        CaptureCardStack.shared.toggleLock()
        XCTAssertTrue(CaptureCardStack.shared.isLocked)

        // When close-after-drag is disabled, locked paste follows that setting and keeps cards.
        settings.quickAccessCloseAfterDrag = false
        let pasteEvent = try makeKeyEvent(characters: "v", keyCode: 9, modifiers: [.command])
        XCTAssertFalse(CaptureCardStack.shared.handlePasteShortcut(pasteEvent))
        XCTAssertTrue(windows.allSatisfy { CaptureCardStack.shared.contains($0) })
        XCTAssertTrue(CaptureCardStack.shared.isLocked)

        // When close-after-drag is enabled, ⌘V dismisses all 4 locked cards and resets the lock.
        settings.quickAccessCloseAfterDrag = true
        XCTAssertTrue(CaptureCardStack.shared.handlePasteShortcut(pasteEvent))
        XCTAssertTrue(windows.allSatisfy { !CaptureCardStack.shared.contains($0) })

        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertFalse(CaptureCardStack.shared.isLocked)
    }

    func testIsPasteShortcutMatchesOnlyPlainCommandV() throws {
        XCTAssertTrue(CaptureCardStack.isPasteShortcut(try makeKeyEvent(characters: "v", keyCode: 9, modifiers: [.command])))
        XCTAssertTrue(CaptureCardStack.isPasteShortcut(try makeKeyEvent(characters: "ひ", keyCode: 9, modifiers: [.command])))
        XCTAssertTrue(CaptureCardStack.isPasteShortcut(try makeKeyEvent(characters: "", keyCode: 9, modifiers: [.command])))
        XCTAssertFalse(CaptureCardStack.isPasteShortcut(try makeKeyEvent(characters: ".", keyCode: 9, modifiers: [.command])))
        XCTAssertFalse(CaptureCardStack.isPasteShortcut(try makeKeyEvent(characters: "v", keyCode: 9, modifiers: [.command, .shift])))
        XCTAssertFalse(CaptureCardStack.isPasteShortcut(try makeKeyEvent(characters: "c", keyCode: 8, modifiers: [.command])))
        XCTAssertFalse(CaptureCardStack.isPasteShortcut(try makeKeyEvent(characters: "v", keyCode: 9, modifiers: [])))
        XCTAssertFalse(CaptureCardStack.isPasteShortcut(try makeKeyEvent(characters: "v", keyCode: 9, modifiers: [.command], isARepeat: true)))
    }

    func testRapidDoubleDeleteShortcutDismissesAllCardsToHistoryWithoutTrashing() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "capso-rapid-dismiss-all-\(UUID())", directoryHint: .isDirectory)
        let store = try HistoryStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = makeSettings()
        settings.historyEnabled = true
        settings.quickAccessAutoClose = false
        settings.quickAccessCloseAfterDrag = false
        let history = HistoryCoordinator(settings: settings, store: store)
        let coordinator = CaptureCoordinator(settings: settings)
        coordinator.historyCoordinator = history
        let pasteboard = makePasteboard()

        let recordingURL = directory.appending(path: "clip.mp4")
        try Data([1, 2, 3, 4]).write(to: recordingURL)
        let recordingID = history.saveRecording(url: recordingURL, mode: .recording)
        let recordingWindow = RecordingPreviewWindow(
            thumbnail: nil, duration: "0:01", state: RecordingPreviewState(), settings: settings
        )
        var recordingTrashed = false
        recordingWindow.onClose = { [weak recordingWindow] in recordingWindow?.close() }
        recordingWindow.onDeleteCapture = { recordingTrashed = true }

        defer {
            CaptureCardStack.shared.cancelPendingDelete()
            coordinator.closeAllQuickAccess()
            recordingWindow.close()
        }

        let shot1 = try makeCaptureResult()
        let shot1ID = history.saveCapture(result: shot1)
        let shot1Window = coordinator.showQuickAccess(
            for: shot1, entryID: shot1ID, autoUpload: false, pasteboard: pasteboard
        )

        CaptureCardStack.shared.add(recordingWindow)

        let shot2 = try makeCaptureResult()
        let shot2ID = history.saveCapture(result: shot2)
        let shot2Window = coordinator.showQuickAccess(
            for: shot2, entryID: shot2ID, autoUpload: false, pasteboard: pasteboard
        )

        // Rapid double-press within the threshold dismisses all cards to History.
        XCTAssertTrue(CaptureCardStack.shared.handleDeleteShortcut(doubleTapInterval: 0.2))
        XCTAssertTrue(CaptureCardStack.shared.handleDeleteShortcut(doubleTapInterval: 0.2))

        XCTAssertFalse(CaptureCardStack.shared.contains(shot1Window))
        XCTAssertFalse(CaptureCardStack.shared.contains(recordingWindow))
        XCTAssertFalse(CaptureCardStack.shared.contains(shot2Window))
        XCTAssertFalse(coordinator.hasQuickAccess)
        XCTAssertFalse(recordingTrashed)

        // Wait past the single-delete timeout to confirm the pending Trash action was cancelled.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(recordingTrashed)

        let deadline = ContinuousClock.now + .seconds(3)
        while try store.fetchAll().count < 3, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let historyIDs = Set(try store.fetchAll().map(\.id))
        XCTAssertEqual(historyIDs, [shot1ID, recordingID, shot2ID])
    }

    func testSpacedDeleteShortcutsDeleteOnlyOneCardPerPress() async throws {
        let settings = makeSettings()
        settings.quickAccessAutoClose = false
        settings.quickAccessCloseAfterDrag = false
        let coordinator = CaptureCoordinator(settings: settings)
        let pasteboard = makePasteboard()
        defer {
            CaptureCardStack.shared.cancelPendingDelete()
            coordinator.closeAllQuickAccess()
        }

        var windows: [QuickAccessWindow] = []
        for _ in 0..<3 {
            let window = coordinator.showQuickAccess(
                for: try makeCaptureResult(), entryID: UUID(), autoUpload: false, pasteboard: pasteboard
            )
            windows.append(window)
        }

        // Two deliberate spaced presses delete only 2 cards, leaving the oldest card intact.
        XCTAssertTrue(CaptureCardStack.shared.handleDeleteShortcut(doubleTapInterval: 0.08))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(CaptureCardStack.shared.contains(windows[2]))
        XCTAssertTrue(CaptureCardStack.shared.contains(windows[1]))
        XCTAssertTrue(CaptureCardStack.shared.contains(windows[0]))

        XCTAssertTrue(CaptureCardStack.shared.handleDeleteShortcut(doubleTapInterval: 0.08))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(CaptureCardStack.shared.contains(windows[1]))
        XCTAssertTrue(CaptureCardStack.shared.contains(windows[0]))
    }

    func testRapidDoubleDeleteShortcutDismissesEvenWhenLocked() throws {
        let settings = makeSettings()
        settings.quickAccessAutoClose = false
        settings.quickAccessCloseAfterDrag = false
        let coordinator = CaptureCoordinator(settings: settings)
        let pasteboard = makePasteboard()
        defer {
            CaptureCardStack.shared.cancelPendingDelete()
            if CaptureCardStack.shared.isLocked { CaptureCardStack.shared.toggleLock() }
            coordinator.closeAllQuickAccess()
        }

        let w1 = coordinator.showQuickAccess(for: try makeCaptureResult(), entryID: UUID(), autoUpload: false, pasteboard: pasteboard)
        let w2 = coordinator.showQuickAccess(for: try makeCaptureResult(), entryID: UUID(), autoUpload: false, pasteboard: pasteboard)
        CaptureCardStack.shared.toggleLock()
        XCTAssertTrue(CaptureCardStack.shared.isLocked)

        XCTAssertTrue(CaptureCardStack.shared.handleDeleteShortcut(doubleTapInterval: 0.2))
        XCTAssertTrue(CaptureCardStack.shared.handleDeleteShortcut(doubleTapInterval: 0.2))

        XCTAssertFalse(CaptureCardStack.shared.contains(w1))
        XCTAssertFalse(CaptureCardStack.shared.contains(w2))
    }

    func testPasteDismissalSurvivesClipGuardTransientRewriteAndVoiceDictationRestore() throws {
        let settings = makeSettings()
        settings.quickAccessAutoClose = false
        settings.quickAccessCloseAfterDrag = true
        settings.screenshotClipboardContent = .image
        let coordinator = CaptureCoordinator(settings: settings)
        let pasteboard = makePasteboard()
        let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        defer { coordinator.closeAllQuickAccess() }

        var windows: [QuickAccessWindow] = []
        for _ in 0..<2 {
            let result = try makeCaptureResult()
            let id = UUID()
            XCTAssertTrue(coordinator.copyScreenshotToClipboard(result, entryID: id, pasteboard: pasteboard))
            windows.append(coordinator.showQuickAccess(
                for: result, entryID: id, autoUpload: false, pasteboard: pasteboard, includeInClipboard: true
            ))
        }
        let filesBefore = try XCTUnwrap(pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])
        defer { filesBefore.forEach { try? FileManager.default.removeItem(at: $0) } }

        // Simulate ClipGuard rewriting the clipboard 10ms later to add TransientType.
        let snapshot: [[(NSPasteboard.PasteboardType, Data)]] = (pasteboard.pasteboardItems ?? []).compactMap { item in
            let pairs = item.types.filter { $0 != transientType }.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            }
            return pairs.isEmpty ? nil : pairs
        }
        func writeSnapshot(_ snap: [[(NSPasteboard.PasteboardType, Data)]]) {
            let items = snap.map { pairs -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in pairs { item.setData(data, forType: type) }
                return item
            }
            items.first?.setData(Data(), forType: transientType)
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.writeObjects(items))
        }
        let initialChangeCount = pasteboard.changeCount
        writeSnapshot(snapshot)
        XCTAssertGreaterThan(pasteboard.changeCount, initialChangeCount)

        // Simulate a voice-dictation app temporarily borrowing the clipboard.
        pasteboard.clearContents()
        pasteboard.setString("dictated voice text", forType: .string)
        let pasteEvent = try makeKeyEvent(characters: "v", keyCode: 9, modifiers: [.command])
        XCTAssertFalse(CaptureCardStack.shared.handlePasteShortcut(pasteEvent))
        XCTAssertTrue(windows.allSatisfy { CaptureCardStack.shared.contains($0) })

        // Simulate ClipGuard restoring Capso's snapshot 1.5s later; user then pastes.
        writeSnapshot(snapshot)
        XCTAssertTrue(CaptureCardStack.shared.handlePasteShortcut(pasteEvent))
        XCTAssertTrue(windows.allSatisfy { !CaptureCardStack.shared.contains($0) })
    }

    private func makeKeyEvent(
        characters: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        isARepeat: Bool = false
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: isARepeat,
            keyCode: keyCode
        ))
    }

    private func makeSettings() -> AppSettings {
        let suite = "ScreenshotClipboardContentTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return AppSettings(defaults: defaults)
    }

    private func makePasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(
            name: NSPasteboard.Name("ScreenshotClipboardContentTests.\(UUID().uuidString)")
        )
        pasteboard.clearContents()
        return pasteboard
    }

    private func makeCaptureResult() throws -> CaptureResult {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 8,
            height: 6,
            bitsPerComponent: 8,
            bytesPerRow: 32,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.1, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
        return CaptureResult(
            image: try XCTUnwrap(context.makeImage()),
            mode: .area,
            captureRect: CGRect(x: 0, y: 0, width: 8, height: 6),
            windowName: "Terminal",
            appName: "Agent",
            timestamp: Date(timeIntervalSince1970: 1_800),
            displayID: 1
        )
    }
}
