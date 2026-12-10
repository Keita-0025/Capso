// Packages/HistoryKit/Tests/HistoryKitTests/HistoryDailyWipeTests.swift
import Foundation
import Testing
@testable import HistoryKit

@Suite("HistoryDailyWipe")
struct HistoryDailyWipeTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test func lastBoundaryBeforeFourIsYesterday() {
        #expect(HistoryDailyWipe.lastBoundary(atOrBefore: date(10, 3, 59), calendar: calendar) == date(9, 4))
        #expect(HistoryDailyWipe.lastBoundary(atOrBefore: date(10, 4), calendar: calendar) == date(10, 4))
        #expect(HistoryDailyWipe.lastBoundary(atOrBefore: date(10, 23), calendar: calendar) == date(10, 4))
    }

    @Test func nextBoundary() {
        #expect(HistoryDailyWipe.nextBoundary(after: date(10, 3), calendar: calendar) == date(10, 4))
        #expect(HistoryDailyWipe.nextBoundary(after: date(10, 4), calendar: calendar) == date(11, 4))
    }

    @Test func dueOnlyOnceFourHasPassedSinceLastWipe() {
        #expect(!HistoryDailyWipe.isDue(lastWipe: date(10, 5), now: date(11, 3, 59), calendar: calendar))
        #expect(HistoryDailyWipe.isDue(lastWipe: date(10, 5), now: date(11, 4), calendar: calendar))
        // Asleep or quit over 4:00: caught up later that day.
        #expect(HistoryDailyWipe.isDue(lastWipe: date(10, 3), now: date(10, 9), calendar: calendar))
        #expect(!HistoryDailyWipe.isDue(lastWipe: date(10, 4), now: date(10, 9), calendar: calendar))
    }
}
