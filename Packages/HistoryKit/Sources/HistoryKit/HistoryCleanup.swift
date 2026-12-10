// Packages/HistoryKit/Sources/HistoryKit/HistoryCleanup.swift
import Foundation

/// Retention policy for history entries.
public enum HistoryRetention: String, CaseIterable, Sendable {
    case oneWeek
    case twoWeeks
    case oneMonth
    case unlimited

    public var label: String {
        switch self {
        case .oneWeek: "1 Week"
        case .twoWeeks: "2 Weeks"
        case .oneMonth: "1 Month"
        case .unlimited: "Unlimited"
        }
    }

    /// Number of days to keep entries, or nil for unlimited.
    public var days: Int? {
        switch self {
        case .oneWeek: 7
        case .twoWeeks: 14
        case .oneMonth: 30
        case .unlimited: nil
        }
    }
}

/// Enforces retention policy by deleting expired entries and their files.
public enum HistoryCleanup {
    /// Delete entries older than the retention period.
    /// Returns the number of entries removed.
    @discardableResult
    public static func enforce(store: HistoryStore, retention: HistoryRetention) throws -> Int {
        guard let days = retention.days else { return 0 }

        let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
        let expired = try store.deleteOlderThan(cutoff)

        let fm = FileManager.default
        for entry in expired {
            let entryDir = store.entriesDirectory.appendingPathComponent(entry.id.uuidString, isDirectory: true)
            try? fm.removeItem(at: entryDir)
        }

        return expired.count
    }

    /// Delete every history entry created before `cutoff`, except `kept`,
    /// with its files, then every collection from before `cutoff` left empty.
    /// An entry that fails to delete doesn't stop the rest; the first failure
    /// is thrown at the end.
    public static func clearAll(store: HistoryStore, before cutoff: Date, keeping kept: Set<UUID>) throws {
        let fm = FileManager.default
        var firstError: Error?
        for entry in try store.fetchAllIncludingCollectionPages()
        where entry.createdAt < cutoff && !kept.contains(entry.id) {
            do {
                try store.delete(id: entry.id)
            } catch {
                firstError = firstError ?? error
                continue
            }
            let entryDir = store.entriesDirectory.appendingPathComponent(entry.id.uuidString, isDirectory: true)
            try? fm.removeItem(at: entryDir)
        }
        try store.deleteEmptyCollections(createdBefore: cutoff)
        if let firstError { throw firstError }
    }
}
