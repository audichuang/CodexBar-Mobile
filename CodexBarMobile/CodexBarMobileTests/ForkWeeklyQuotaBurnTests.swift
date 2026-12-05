import CodexBarSync
import Foundation
import Testing
@testable import CodexBarMobile

/// Fork: weekly quota burn buckets (ForkWeeklyQuotaBurnView).
@MainActor
struct ForkWeeklyQuotaBurnTests {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Taipei")!
        return c
    }()

    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 5) -> Date {
        self.calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func entry(_ date: Date, _ used: Double, reset: Date? = nil) -> SyncUtilizationEntry {
        SyncUtilizationEntry(capturedAt: date, usedPercent: used, resetsAt: reset)
    }

    @Test
    func `hourly deltas sum into three hour local slots`() {
        let reset = self.at(21, day: 6)
        let entries = [
            self.entry(self.at(8, 58), 40, reset: reset),
            self.entry(self.at(9, 58), 45, reset: reset),
            self.entry(self.at(10, 58), 50, reset: reset),
            self.entry(self.at(11, 58), 56, reset: reset),
        ]
        let buckets = ForkWeeklyQuotaBurnView.buckets(
            entries: entries, bucketHours: 3, now: self.at(12, 30), calendar: self.calendar, count: 2)
        #expect(buckets.map(\.start) == [self.at(9), self.at(12)])
        #expect(buckets[0].used == 16)
        #expect(buckets[0].measuredFrom == self.at(8, 58))
        #expect(buckets[1].used == 0)
        #expect(buckets[1].measuredFrom == nil)
    }

    @Test
    func `jitter drop counts zero and reset counts from zero`() {
        let oldReset = self.at(13)
        let newReset = self.at(13, day: 12)
        let entries = [
            self.entry(self.at(10, 58), 50, reset: oldReset),
            self.entry(self.at(11, 58), 49, reset: oldReset.addingTimeInterval(-60)),
            self.entry(self.at(13, 58), 4, reset: newReset),
        ]
        let buckets = ForkWeeklyQuotaBurnView.buckets(
            entries: entries, bucketHours: 1, now: self.at(13, 59), calendar: self.calendar, count: 3)
        #expect(buckets.map(\.used) == [0, 0, 4])
        // 13:00 slot is measured from the 11:58 sample: the Mac missed the 12:xx one.
        #expect(buckets[2].measuredFrom == self.at(11, 58))
    }

    @Test
    func `missing resetsAt falls back to a percent drop`() {
        let entries = [self.entry(self.at(10, 58), 80), self.entry(self.at(11, 58), 3)]
        let buckets = ForkWeeklyQuotaBurnView.buckets(
            entries: entries, bucketHours: 1, now: self.at(11, 59), calendar: self.calendar, count: 1)
        #expect(buckets.map(\.used) == [3])
    }
}
