import HistoryKit
import SharedKit
import SQLite3
import XCTest
@testable import Capso

final class HistoryDailyWipeCoordinatorTests: XCTestCase {
    private let lastWipe = Date().addingTimeInterval(-2 * 24 * 60 * 60)
    private let now = Date()

    @MainActor
    func testWipeLeavesARecordingOpenInTheEditor() throws {
        let fixture = try Fixture(test: self, lastWipe: lastWipe)
        let recording = try fixture.addCapture(.recording, file: "recording.mp4", app: "Recorder")
        _ = try fixture.addCapture(.area, file: "capture.png", app: "Safari")
        var opened: HistoryRecordingSource?
        fixture.coordinator.onEditRecording = { opened = $0 }
        fixture.coordinator.editEntry(recording)
        let videoURL = try XCTUnwrap(opened?.videoURL)

        fixture.coordinator.wipeIfDue(now: now)

        XCTAssertEqual(try fixture.remainingIDs(), [recording.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: videoURL.path))
        XCTAssertEqual(fixture.settings.historyLastDailyWipe, now)
    }

    @MainActor
    func testWipeThatLeavesCapturesBehindIsNotRecordedAsDone() throws {
        let fixture = try Fixture(test: self, lastWipe: lastWipe)
        let blocked = try fixture.addCapture(.area, file: "capture.png", app: "Blocked", age: 2)
        _ = try fixture.addCapture(.area, file: "capture.png", app: "Newer", age: 1)
        _ = try fixture.addCapture(.area, file: "capture.png", app: "Older", age: 3)
        fixture.setDeletionBlocked(true, forApp: "Blocked")

        fixture.coordinator.wipeIfDue(now: now)

        XCTAssertEqual(try fixture.remainingIDs(), [blocked.id])
        XCTAssertEqual(fixture.settings.historyLastDailyWipe, lastWipe)

        fixture.setDeletionBlocked(false, forApp: "Blocked")
        fixture.coordinator.wipeIfDue(now: now)

        XCTAssertEqual(try fixture.remainingIDs(), [])
        XCTAssertEqual(fixture.settings.historyLastDailyWipe, now)
    }
}

@MainActor
private struct Fixture {
    let store: HistoryStore
    let settings: AppSettings
    let coordinator: HistoryCoordinator

    init(test: XCTestCase, lastWipe: Date) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suiteName = "HistoryDailyWipeCoordinatorTests.\(UUID().uuidString)"
        test.addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults().removePersistentDomain(forName: suiteName)
        }
        store = try HistoryStore(directory: dir)
        settings = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        settings.historyLastDailyWipe = lastWipe
        coordinator = HistoryCoordinator(settings: settings, store: store)
    }

    func addCapture(_ mode: HistoryCaptureMode, file: String, app: String, age: TimeInterval = 0) throws -> HistoryEntry {
        let entry = HistoryEntry(
            createdAt: Date().addingTimeInterval(-age * 60),
            captureMode: mode,
            imageWidth: 1,
            imageHeight: 1,
            sourceAppName: app,
            thumbnailFileName: "thumbnail.jpg",
            fullImageFileName: file,
            fileSize: 1
        )
        let entryDir = store.entriesDirectory.appendingPathComponent(entry.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: entryDir, withIntermediateDirectories: true)
        try Data([0]).write(to: entryDir.appendingPathComponent(file))
        try Data([0]).write(to: entryDir.appendingPathComponent(entry.thumbnailFileName))
        try store.insert(entry)
        return entry
    }

    func remainingIDs() throws -> Set<UUID> {
        Set(try store.fetchAllIncludingCollectionPages().map(\.id))
    }

    /// Makes deleting captures from `app` fail, as a locked or damaged database would.
    func setDeletionBlocked(_ blocked: Bool, forApp app: String) {
        var db: OpaquePointer?
        let path = store.storageDirectory.appendingPathComponent("history.sqlite").path
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        let sql = blocked
            ? """
              CREATE TRIGGER block_delete BEFORE DELETE ON \(HistoryEntry.databaseTableName)
              WHEN old.sourceAppName = '\(app)' BEGIN SELECT RAISE(ABORT, 'blocked'); END
              """
            : "DROP TRIGGER block_delete"
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }
}
