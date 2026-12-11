// Packages/HistoryKit/Tests/HistoryKitTests/HistoryCleanupTests.swift
import Foundation
import Testing
@testable import HistoryKit

@Suite("HistoryCleanup.clearAll")
struct HistoryCleanupTests {
    private let cutoff = Date()
    private var before: Date { cutoff.addingTimeInterval(-60) }
    private var after: Date { cutoff.addingTimeInterval(60) }

    @Test func clearsWhatCameBeforeTheCutoffExceptTheKeptCapturesAndTheirCollections() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(directory: dir)

        let keptCollection = HistoryCollection(title: "Kept", createdAt: before)
        let emptiedCollection = HistoryCollection(title: "Emptied", createdAt: before)
        let newCollection = HistoryCollection(title: "Importing", createdAt: after)
        for collection in [keptCollection, emptiedCollection, newCollection] {
            try store.createCollection(collection)
        }
        let keptPage = page()
        let otherPage = page()
        let emptiedPage = page()
        let screenshot = capture(at: before)
        let newScreenshot = capture(at: after)
        try store.insertEntryAndAddToCollection(keptPage, collectionID: keptCollection.id)
        try store.insertEntryAndAddToCollection(otherPage, collectionID: keptCollection.id)
        try store.insertEntryAndAddToCollection(emptiedPage, collectionID: emptiedCollection.id)
        try store.insert(screenshot)
        try store.insert(newScreenshot)
        for entry in [keptPage, otherPage, emptiedPage, screenshot, newScreenshot] {
            let entryDir = directory(of: entry, in: store)
            try FileManager.default.createDirectory(at: entryDir, withIntermediateDirectories: true)
            try Data([0]).write(to: entryDir.appendingPathComponent(entry.fullImageFileName))
        }

        try HistoryCleanup.clearAll(store: store, before: cutoff, keeping: [keptPage.id])

        #expect(Set(try store.fetchAllIncludingCollectionPages().map(\.id)) == [keptPage.id, newScreenshot.id])
        #expect(Set(try store.fetchCollectionSummaries().map(\.id)) == [keptCollection.id, newCollection.id])
        #expect(try store.fetchCollectionEntries(collectionID: keptCollection.id).map(\.id) == [keptPage.id])
        for entry in [keptPage, newScreenshot] {
            #expect(FileManager.default.fileExists(atPath: directory(of: entry, in: store).path))
        }
        for entry in [otherPage, emptiedPage, screenshot] {
            #expect(!FileManager.default.fileExists(atPath: directory(of: entry, in: store).path))
        }
    }

    private func page() -> HistoryEntry {
        HistoryEntry(createdAt: before, captureMode: .pdfPage, imageWidth: 1, imageHeight: 1, thumbnailFileName: "t.jpg", fullImageFileName: "capture.png", fileSize: 1)
    }

    private func capture(at createdAt: Date) -> HistoryEntry {
        HistoryEntry(createdAt: createdAt, captureMode: .area, imageWidth: 1, imageHeight: 1, thumbnailFileName: "t.jpg", fullImageFileName: "capture.png", fileSize: 1)
    }

    private func directory(of entry: HistoryEntry, in store: HistoryStore) -> URL {
        store.entriesDirectory.appendingPathComponent(entry.id.uuidString, isDirectory: true)
    }
}
