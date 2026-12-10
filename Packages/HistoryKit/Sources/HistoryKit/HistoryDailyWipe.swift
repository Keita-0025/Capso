// Packages/HistoryKit/Sources/HistoryKit/HistoryDailyWipe.swift
import Foundation

/// When the whole history is wiped each day: at 4:00, or as soon as the app
/// is running again if it was quit or the Mac was asleep at 4:00.
public enum HistoryDailyWipe {
    public static let hour = 4

    /// The most recent 4:00 at or before `now`.
    public static func lastBoundary(atOrBefore now: Date, calendar: Calendar = .current) -> Date {
        let todayBoundary = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: now) ?? now
        if todayBoundary <= now { return todayBoundary }
        return calendar.date(byAdding: .day, value: -1, to: todayBoundary) ?? todayBoundary
    }

    /// The next 4:00 after `now`.
    public static func nextBoundary(after now: Date, calendar: Calendar = .current) -> Date {
        let last = lastBoundary(atOrBefore: now, calendar: calendar)
        return calendar.date(byAdding: .day, value: 1, to: last) ?? now.addingTimeInterval(86_400)
    }

    /// Whether a 4:00 has passed since the last wipe.
    public static func isDue(lastWipe: Date, now: Date, calendar: Calendar = .current) -> Bool {
        lastWipe < lastBoundary(atOrBefore: now, calendar: calendar)
    }
}
