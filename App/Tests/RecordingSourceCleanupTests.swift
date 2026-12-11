import AppKit
import HistoryKit
import SharedKit
import XCTest
@testable import Capso

@MainActor
final class RecordingSourceCleanupTests: XCTestCase {
    func testClosedCardDeletesTempCaptureOnlyAfterHistoryHasItsCopy() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "capso-source-cleanup-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = makeSettings()
        settings.historyEnabled = true
        let store = try HistoryStore(directory: directory.appending(path: "history", directoryHint: .isDirectory))
        let history = HistoryCoordinator(settings: settings, store: store)
        let recording = RecordingCoordinator(settings: settings)
        recording.historyCoordinator = history
        let source = directory.appending(path: "capso_recording_\(UUID()).mov")
        let contents = Data(repeating: 7, count: 64 * 1024)
        try contents.write(to: source)

        let entryID = history.saveRecording(url: source, mode: .recording)
        await recording.deleteSourceWhenUnused(source, entryID: entryID)

        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        let entry = try XCTUnwrap(try store.fetchAll().first { $0.id == entryID })
        let copy = try XCTUnwrap(history.fullImageURL(for: entry))
        XCTAssertEqual(try Data(contentsOf: copy), contents)
    }

    func testCardReportsDismissalOnceWhenPushedOutOfTheStack() {
        let settings = makeSettings()
        settings.quickAccessAutoClose = false
        let makeCard = {
            RecordingPreviewWindow(
                thumbnail: nil, duration: "0:01", state: RecordingPreviewState(), settings: settings
            )
        }
        let card = makeCard()
        var dismissals = 0
        card.onDismissed = { dismissals += 1 }
        CaptureCardStack.shared.add(card)
        let newer = (0..<5).map { _ in makeCard() }
        defer { newer.forEach { $0.close() } }

        newer.forEach { CaptureCardStack.shared.add($0) }
        card.close()

        XCTAssertFalse(CaptureCardStack.shared.contains(card))
        XCTAssertEqual(dismissals, 1)
    }

    private func makeSettings() -> AppSettings {
        let suite = "RecordingSourceCleanupTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return AppSettings(defaults: defaults)
    }
}
