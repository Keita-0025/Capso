import CoreGraphics
import HistoryKit
import SharedKit
import SQLite3
import XCTest
@testable import Capso

final class HistoryDailyWipeCoordinatorTests: XCTestCase {
    private let lastWipe = Date().addingTimeInterval(-2 * 24 * 60 * 60)
    private let now = Date()
    private var twoDaysLater: Date { now.addingTimeInterval(2 * 24 * 60 * 60) }
    private var beforeFour: Date { HistoryDailyWipe.lastBoundary(atOrBefore: now).addingTimeInterval(-60) }
    private var afterFour: Date { HistoryDailyWipe.lastBoundary(atOrBefore: now).addingTimeInterval(60) }

    private func makeImage(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try XCTUnwrap(context.makeImage())
    }

    @MainActor
    func testWipeLeavesARecordingOpenInTheEditorUntilItCloses() throws {
        let fixture = try Fixture(test: self, lastWipe: lastWipe)
        let recording = try fixture.addCapture(.recording, file: "recording.mp4", app: "Recorder", at: beforeFour)
        _ = try fixture.addCapture(.area, file: "capture.png", app: "Safari", at: beforeFour)
        var opened: HistoryRecordingSource?
        var closeEditor: (@MainActor () -> Void)?
        fixture.coordinator.onEditRecording = { opened = $0; closeEditor = $1 }
        fixture.coordinator.editEntry(recording)
        let videoURL = try XCTUnwrap(opened?.videoURL)

        fixture.coordinator.wipeIfDue(now: now)

        XCTAssertEqual(try fixture.remainingIDs(), [recording.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: videoURL.path))
        XCTAssertEqual(fixture.settings.historyLastDailyWipe, now)

        try XCTUnwrap(closeEditor)()
        fixture.coordinator.wipeIfDue(now: twoDaysLater)

        XCTAssertEqual(try fixture.remainingIDs(), [])
    }

    @MainActor
    func testWipeDuringASaveKeepsTheCaptureAndTheEdit() async throws {
        let fixture = try Fixture(test: self, lastWipe: lastWipe)
        let capture = try fixture.addCapture(.area, file: "capture.png", app: "Safari", at: beforeFour)

        XCTAssertTrue(fixture.coordinator.replaceImage(for: capture, with: try makeImage(width: 3, height: 2)))
        fixture.coordinator.wipeIfDue(now: now)

        for _ in 0..<100 where fixture.coordinator.entries.first?.imageWidth != 3 {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(fixture.coordinator.entries.map(\.id), [capture.id])
        XCTAssertEqual(fixture.coordinator.loadFullImage(for: capture)?.width, 3)

        fixture.coordinator.wipeIfDue(now: twoDaysLater)

        XCTAssertEqual(try fixture.remainingIDs(), [])
    }

    @MainActor
    func testSavingAnEditOverACaptureThatIsGoneFails() throws {
        let fixture = try Fixture(test: self, lastWipe: lastWipe)
        let capture = try fixture.addCapture(.area, file: "capture.png", app: "Safari", at: beforeFour)
        try FileManager.default.removeItem(at: fixture.directory(of: capture))

        XCTAssertFalse(fixture.coordinator.replaceImage(for: capture, with: try makeImage(width: 3, height: 2)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory(of: capture).path))
    }

    @MainActor
    func testWipeThatLeavesCapturesBehindIsNotRecordedAsDone() throws {
        let fixture = try Fixture(test: self, lastWipe: lastWipe)
        let blocked = try fixture.addCapture(.area, file: "capture.png", app: "Blocked", at: beforeFour.addingTimeInterval(-60))
        _ = try fixture.addCapture(.area, file: "capture.png", app: "Newer", at: beforeFour)
        _ = try fixture.addCapture(.area, file: "capture.png", app: "Older", at: beforeFour.addingTimeInterval(-120))
        fixture.setDeletionBlocked(true, forApp: "Blocked")

        fixture.coordinator.wipeIfDue(now: now)

        XCTAssertEqual(try fixture.remainingIDs(), [blocked.id])
        XCTAssertEqual(fixture.settings.historyLastDailyWipe, lastWipe)

        let today = try fixture.addCapture(.area, file: "capture.png", app: "Safari", at: afterFour)
        fixture.setDeletionBlocked(false, forApp: "Blocked")
        fixture.coordinator.wipeIfDue(now: now)

        XCTAssertEqual(try fixture.remainingIDs(), [today.id])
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

    func addCapture(_ mode: HistoryCaptureMode, file: String, app: String, at createdAt: Date) throws -> HistoryEntry {
        let entry = HistoryEntry(
            createdAt: createdAt,
            captureMode: mode,
            imageWidth: 1,
            imageHeight: 1,
            sourceAppName: app,
            thumbnailFileName: "thumbnail.jpg",
            fullImageFileName: file,
            fileSize: 1
        )
        let entryDir = directory(of: entry)
        try FileManager.default.createDirectory(at: entryDir, withIntermediateDirectories: true)
        try Data([0]).write(to: entryDir.appendingPathComponent(file))
        try Data([0]).write(to: entryDir.appendingPathComponent(entry.thumbnailFileName))
        try store.insert(entry)
        return entry
    }

    func directory(of entry: HistoryEntry) -> URL {
        store.entriesDirectory.appendingPathComponent(entry.id.uuidString, isDirectory: true)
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
