import Foundation

/// The week's picture, as a line per day and as the Details' calendar columns: Monday to
/// Sunday, each day a strip from 6 AM to midnight with a block for every session that
/// starts that day, and the day's total.
///
/// The strips never move: a session that starts before 6 AM or runs past midnight is
/// clipped at the strip's edge and says so (``Block/startsEarlier``, ``Block/endsLater``),
/// while its day's total, its callout and Details count all of it. So one late night, or a
/// stopwatch left running, never squashes the week or shifts its hours as it runs.
///
/// Pure: worked out from the sessions on read, with the injected clock and calendar, so a
/// running session's block grows with the clock.
public struct StudyWeek: Hashable, Sendable {
    /// One line of the picture: a calendar day, the stretch of time its strip spans, and the
    /// study on it.
    public struct Day: Hashable, Sendable {
        /// Midnight to midnight: 23 or 25 hours across a DST change.
        public var interval: DateInterval

        /// What the day's strip spans: 6 AM to midnight, the hours ``StudyWeek/hours`` names.
        public var strip: DateInterval

        /// A block for every session that starts on the day, earliest first.
        public var blocks: [Block]

        /// `true` when `date` falls on the day: from its midnight up to, not at, the next.
        public func holds(_ date: Date) -> Bool {
            interval.start <= date && date < interval.end
        }

        /// The whole length of every session that starts on the day, the running one up to
        /// now, inside the strip or not: the day's total.
        public var total: TimeInterval {
            blocks.reduce(0) { $0 + $1.length }
        }
    }

    /// One session on the strip of the day it starts: the part of it inside the strip, and
    /// whether it reaches past either edge. A session started this very second is a block
    /// with no length yet, which grows with the clock.
    public struct Block: Hashable, Sendable {
        /// The whole session, for its class, its times and its length.
        public var session: StudySession

        /// Where the block starts and ends: the session's start and end, clipped to its
        /// day's strip. A session wholly before 6 AM is a block of no length at the strip's
        /// start.
        public var start: Date
        public var end: Date

        /// The same two instants as hours on the clock from the day's midnight, where the
        /// axis places them: 23.5 is 11:30 PM. Clock hours, so 9 AM sits at 9 on the days
        /// DST starts and ends as on any other, and never past ``StudyWeek/hours``.
        public var startHour: Double
        public var endHour: Double

        /// `true` when the session started before the strip does, before 6 AM.
        public var startsEarlier: Bool

        /// `true` when the session ends after the strip does, past midnight.
        public var endsLater: Bool

        /// The whole session's length, the running one up to now, clipped or not.
        public var length: TimeInterval

        /// Where the block sits among the blocks of its day it overlaps, as when both Macs
        /// time at once: row `row`, from the top, of the `rows` its cluster stacks into. A
        /// block that overlaps none is row 0 of 1, the whole strip.
        public var row = 0
        public var rows = 1
    }

    /// The hours of the day every strip spans: 6 AM to midnight. Joseph: "try 6am to 12am".
    public static let hours = 6...24

    /// The hours every strip spans: ``hours``, the same every week.
    public var hours: ClosedRange<Int> { Self.hours }

    /// Monday to Sunday.
    public var days: [Day]

    /// Every block, every day, in day order.
    public var blocks: [Block] { days.flatMap(\.blocks) }

    /// The week's total: every day's, so every session that starts in the week, whole.
    public var total: TimeInterval { days.reduce(0) { $0 + $1.total } }

    /// The week holding `date`, with every session that starts in it on its day's strip.
    public init(of sessions: some Sequence<StudySession>, containing date: Date, now: Date, calendar: Calendar) {
        let week = StudyTime.interval(of: .weekOfYear, containing: date, in: StudyTime.mondayFirst(calendar))
        var intervals: [DateInterval] = []
        var dayStart = week.start
        while intervals.count < 7 {
            let day = StudyTime.interval(of: .day, containing: dayStart, in: calendar)
            // Unreachable for a real calendar; stops rather than loop on a day of no length.
            guard day.duration > 0 else { break }
            intervals.append(day)
            dayStart = day.end
        }
        let reach = DateInterval(start: intervals.first?.start ?? week.start, end: intervals.last?.end ?? week.end)
        var byDay = Array(repeating: [StudySession](), count: intervals.count)
        for session in sessions where !session.hasConflictingTimes && reach.contains(session.startedAt) && session.startedAt < reach.end {
            guard let index = intervals.firstIndex(where: { $0.contains(session.startedAt) && session.startedAt < $0.end }) else { continue }
            byDay[index].append(session)
        }

        days = intervals.enumerated().map { index, day in
            let strip = DateInterval(start: Self.date(hour: Self.hours.lowerBound, from: day.start, calendar: calendar),
                                     end: Self.date(hour: Self.hours.upperBound, from: day.start, calendar: calendar))
            var blocks: [Block] = byDay[index].map { session in
                let end = session.end(now: now)
                let blockStart = min(max(session.startedAt, strip.start), strip.end)
                let blockEnd = max(blockStart, min(end, strip.end))
                let startHour = Self.clamped(Self.hour(of: blockStart, from: day.start, calendar: calendar))
                let endHour = max(startHour, Self.clamped(Self.hour(of: blockEnd, from: day.start, calendar: calendar)))
                return Block(session: session, start: blockStart, end: blockEnd, startHour: startHour, endHour: endHour,
                             startsEarlier: session.startedAt < strip.start, endsLater: end > strip.end,
                             length: session.length(now: now))
            }
            blocks.sort { a, b in
                a.session.startedAt != b.session.startedAt ? a.session.startedAt < b.session.startedAt
                    : a.session.id.uuidString < b.session.id.uuidString
            }
            for (index, row) in Self.rows(of: blocks.map { ($0.start, $0.end) }).enumerated() {
                blocks[index].row = row.row
                blocks[index].rows = row.rows
            }
            return Day(interval: day, strip: strip, blocks: blocks)
        }
    }

    /// `hour` kept inside the strips' hours.
    private static func clamped(_ hour: Double) -> Double {
        min(max(hour, Double(Self.hours.lowerBound)), Double(Self.hours.upperBound))
    }

    /// The day `session` sits on, the day it starts: index into ``days``, or `nil` when it
    /// starts in another week.
    public func dayIndex(of session: StudySession) -> Int? {
        days.firstIndex { $0.holds(session.startedAt) }
    }

    /// The rows of one day's blocks, given earliest start first: each block takes the first
    /// row whose last block ended by its start, and every block of a cluster, a run of
    /// blocks each overlapping one before it, shares the cluster's number of rows.
    ///
    /// Two blocks overlap when each starts before the other ends; a block that ends as
    /// another starts does not. Two that start at the same instant always do, so a session
    /// started this very second, a block of no length yet, never sits on another.
    public static func rows(of blocks: [(start: Date, end: Date)]) -> [(row: Int, rows: Int)] {
        var result = Array(repeating: (row: 0, rows: 1), count: blocks.count)
        // The last block in each row of the cluster being laid out.
        var lastInRow: [(start: Date, end: Date)] = []
        var clusterStart = 0
        var clusterEnd = Date.distantPast
        var latestStart = Date.distantPast
        func closeCluster(before index: Int) {
            for member in clusterStart..<index { result[member].rows = lastInRow.count }
            lastInRow = []
            clusterStart = index
        }
        for (index, block) in blocks.enumerated() {
            if index > clusterStart, block.start >= clusterEnd, block.start != latestStart {
                closeCluster(before: index)
            }
            let row = lastInRow.firstIndex { $0.end <= block.start && $0.start < block.start } ?? lastInRow.count
            if row == lastInRow.count { lastInRow.append(block) } else { lastInRow[row] = block }
            result[index].row = row
            clusterEnd = index == clusterStart ? block.end : max(clusterEnd, block.end)
            latestStart = block.start
        }
        closeCluster(before: blocks.count)
        return result
    }

    /// `date` as hours on the clock from `midnight`: whole days past it count 24 each, so
    /// half past midnight the next day is 24.5.
    public static func hour(of date: Date, from midnight: Date, calendar: Calendar) -> Double {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: midnight), to: calendar.startOfDay(for: date)).day ?? 0
        let clock = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        let seconds = Double(clock.second ?? 0) + Double(clock.nanosecond ?? 0) / 1_000_000_000
        return Double(days * 24) + Double(clock.hour ?? 0) + Double(clock.minute ?? 0) / 60 + seconds / 3_600
    }

    /// The instant `hour` on the clock from `midnight`: past 24, on the days after it.
    public static func date(hour: Int, from midnight: Date, calendar: Calendar) -> Date {
        let day = calendar.date(byAdding: .day, value: hour / 24, to: midnight) ?? midnight
        return calendar.date(bySettingHour: hour % 24, minute: 0, second: 0, of: day, matchingPolicy: .nextTime,
                             repeatedTimePolicy: .first, direction: .forward) ?? day.addingTimeInterval(TimeInterval(hour % 24) * 3_600)
    }
}
