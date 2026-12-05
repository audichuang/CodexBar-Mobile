import Charts
import CodexBarSync
import SwiftUI

/// Fork: how much of the weekly quota each 1 h / 3 h slot consumed, from the hourly
/// weekly samples the Mac already syncs. The upstream utilization chart only shows the
/// peak percent per reset window, which does not answer "how fast am I burning it".
struct ForkWeeklyQuotaBurnView: View {
    let series: [SyncUtilizationSeries]
    let tintColor: Color

    @State private var bucketHours = 3
    @State private var selectedIndex: Int?

    static let bucketCount = 24
    private static let hourChoices = [1, 3]

    struct Bucket: Equatable {
        let start: Date
        let end: Date
        /// Percent points of the weekly quota used inside this slot.
        var used: Double = 0
        /// Earliest sample the usage is measured from; before `start` when the Mac
        /// missed samples, so the slot may hold usage from earlier hours.
        var measuredFrom: Date?
    }

    /// Splits weekly samples into fixed clock slots ending with the slot that holds `now`.
    /// A forward jump of `resetsAt` (or, without it, a drop in percent) is a weekly reset,
    /// so the new percent counts from zero; any other drop is sampling jitter and counts 0.
    static func buckets(
        entries: [SyncUtilizationEntry],
        bucketHours: Int,
        now: Date,
        calendar: Calendar = .current,
        count: Int = Self.bucketCount) -> [Bucket]
    {
        guard bucketHours > 0, count > 0 else { return [] }
        func slotStart(_ date: Date) -> Date {
            let day = calendar.startOfDay(for: date)
            let hour = calendar.component(.hour, from: date)
            return calendar.date(byAdding: .hour, value: hour - hour % bucketHours, to: day) ?? day
        }

        var result: [Bucket] = []
        var start = slotStart(now)
        for _ in 0..<count {
            let end = calendar.date(byAdding: .hour, value: bucketHours, to: start) ?? start
            result.insert(Bucket(start: start, end: end), at: 0)
            guard let previous = calendar.date(byAdding: .hour, value: -bucketHours, to: start) else { break }
            start = slotStart(previous)
        }
        guard let first = result.first?.start else { return result }

        let samples = entries
            .filter { $0.capturedAt.timeIntervalSince1970.isFinite && (0...100).contains($0.usedPercent) }
            .sorted { $0.capturedAt < $1.capturedAt }
        for (prev, cur) in zip(samples, samples.dropFirst()) where cur.capturedAt >= first {
            guard let index = result.firstIndex(where: { $0.start <= cur.capturedAt && cur.capturedAt < $0.end })
            else { continue }
            let isReset: Bool = if let p = prev.resetsAt, let c = cur.resetsAt {
                c.timeIntervalSince(p) > 3600
            } else {
                cur.usedPercent < prev.usedPercent
            }
            result[index].used += isReset ? cur.usedPercent : max(0, cur.usedPercent - prev.usedPercent)
            result[index].measuredFrom = min(result[index].measuredFrom ?? prev.capturedAt, prev.capturedAt)
        }
        return result
    }

    var body: some View {
        if let weekly = self.series.first(where: { $0.name == "weekly" }), weekly.entries.count > 1 {
            TimelineView(.periodic(from: .now, by: 300)) { context in
                self.card(Self.buckets(entries: weekly.entries, bucketHours: self.bucketHours, now: context.date))
            }
        }
    }

    private func card(_ buckets: [Bucket]) -> some View {
        let maxUsed = buckets.map(\.used).max() ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            Text("Weekly Quota Burn")
                .font(.headline)

            Picker("", selection: self.$bucketHours) {
                ForEach(Self.hourChoices, id: \.self) { hours in
                    Text(Self.hoursLabel(hours)).tag(hours)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: self.bucketHours) { _, _ in self.selectedIndex = nil }

            Chart {
                ForEach(Array(buckets.enumerated()), id: \.offset) { index, bucket in
                    BarMark(x: .value("I", index), y: .value("Used", bucket.used), width: .fixed(10))
                        .foregroundStyle(self.isSpanningGap(bucket) ? self.tintColor.opacity(0.4) : self.tintColor)
                        .cornerRadius(4)
                }
                if let si = self.selectedIndex, buckets.indices.contains(si) {
                    RuleMark(x: .value("S", si))
                        .foregroundStyle(Color.secondary.opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            // Floor of 5 points keeps a quiet day from blowing 1% up to full height.
            .chartYScale(domain: 0...max(5, maxUsed))
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = value.as(Double.self) { Text(verbatim: "\(Int(v))%") }
                    }
                }
            }
            .chartXScale(domain: -0.5...(Double(buckets.count) - 0.5))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: self.bucketHours == 1 ? 4 : 3)) { value in
                    AxisValueLabel {
                        if let i = value.as(Int.self), buckets.indices.contains(i) {
                            Text(Self.axisLabel(buckets[i].start, bucketHours: self.bucketHours))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            .chartXSelection(value: self.$selectedIndex)
            .frame(height: 140)

            self.detailLine(buckets)
                .frame(height: 16)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private func isSpanningGap(_ bucket: Bucket) -> Bool {
        // Hourly samples land a few minutes late, so allow half an hour before calling it a gap.
        guard let from = bucket.measuredFrom else { return false }
        return bucket.start.timeIntervalSince(from) > 1800
    }

    private func detailLine(_ buckets: [Bucket]) -> some View {
        HStack {
            if let si = self.selectedIndex, buckets.indices.contains(si) {
                let bucket = buckets[si]
                Text(Self.rangeLabel(from: bucket.measuredFrom ?? bucket.start, to: bucket.end))
                if bucket.measuredFrom == nil {
                    Text("(no data)").foregroundStyle(.tertiary)
                }
                Spacer()
                Text(verbatim: String(format: "+%.0f%%", bucket.used)).fontWeight(.medium)
            } else {
                let measured = buckets.filter { $0.measuredFrom != nil }
                let avg = measured.map(\.used).reduce(0, +) / Double(max(measured.count, 1))
                if let first = buckets.first, let last = buckets.last {
                    Text(Self.rangeLabel(from: first.start, to: last.end))
                }
                Spacer()
                Text(String(format: String(localized: "Avg") + " +%.1f%%", avg)).fontWeight(.medium)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private static func hoursLabel(_ hours: Int) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .short
        formatter.allowedUnits = [.hour]
        return formatter.string(from: TimeInterval(hours * 3600)) ?? "\(hours)h"
    }

    private static func axisLabel(_ date: Date, bucketHours: Int) -> String {
        date.formatted(bucketHours == 1
            ? .dateTime.hour()
            : .dateTime.month(.defaultDigits).day().hour(.defaultDigits(amPM: .omitted)))
    }

    private static func rangeLabel(from: Date, to: Date) -> String {
        let dated = Date.FormatStyle.dateTime.month(.defaultDigits).day().hour().minute()
        let end = Calendar.current.isDate(from, inSameDayAs: to)
            ? to.formatted(date: .omitted, time: .shortened)
            : to.formatted(dated)
        return "\(from.formatted(dated)) – \(end)"
    }
}
