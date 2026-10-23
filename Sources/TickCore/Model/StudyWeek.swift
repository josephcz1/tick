import Foundation

/// The week's picture, as a line per day and as the Details' calendar columns: Monday to
/// Sunday, each day a strip from 6 AM to midnight with a block for every stretch of study
/// on it, and the day's total.
///
/// The axis widens to the hour of the week's earliest start and latest end when one falls
/// outside 6 AM to midnight, never past a whole day: a session at 1 AM starts its day's
/// strip at 1 AM, and one from 11:30 PM to 12:40 AM runs its day's strip on past midnight,
/// sitting whole on the day it began. A session longer than its strip continues on the
/// next day's.
///
/// Pure: worked out from the sessions on read, with the injected clock and calendar, so a
/// running session's block grows with the clock.
public struct StudyWeek: Hashable, Sendable {
    /// One line of the picture: a calendar day, the stretch of time its strip spans, and the
    /// study on it.
    public struct Day: Hashable, Sendable {
        /// Midnight to midnight: 23 or 25 hours across a DST change.
        public var interval: DateInterval

        /// What the day's strip spans: from the axis's first hour that day to its last,
        /// past midnight into the next.
        public var strip: DateInterval

        /// The blocks on the strip, earliest first.
        public var blocks: [Block]

        /// The time the day's blocks hold, the running one up to now: the day's total.
        public var total: TimeInterval {
            blocks.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
        }
    }

    /// The part of one session on one day's strip: all of it, or, for a session longer than
    /// its strip, the part on each. A session started this very second is a block with no
    /// length yet, which grows with the clock.
    public struct Block: Hashable, Sendable {
        /// The whole session, for its class, its times and its length.
        public var session: StudySession

        /// Where the block starts and ends: the session's start and end, clipped to its strip.
        public var start: Date
        public var end: Date

        /// The same two instants as hours on the clock from the day's midnight, past 24
        /// after it, where the axis places them: 23.5 is 11:30 PM and 24.5 half past
        /// midnight. Clock hours, so 3 AM sits at 27 on the days DST starts and ends as on
        /// any other; a block inside the hour the clocks go back is never drawn ending
        /// before it starts.
        public var startHour: Double
        public var endHour: Double

        /// Where the block sits among the blocks of its day it overlaps, as when both Macs
        /// time at once: row `row`, from the top, of the `rows` its cluster splits the
        /// strip's height into. A block that overlaps none is row 0 of 1, the whole strip.
        public var row = 0
        public var rows = 1
    }

    /// The hours of the day the axis runs between by default: 6 AM to midnight. Joseph:
    /// "try 6am to 12am".
    public static let defaultHours = 6...24

    /// Monday to Sunday.
    public var days: [Day]

    /// The hours the axis spans, from a day's midnight: ``defaultHours``, widened to the
    /// whole hours of the week's earliest start and latest end, never past 24 hours.
    public var hours: ClosedRange<Int>

    /// Every block, every day, in day order.
    public var blocks: [Block] { days.flatMap(\.blocks) }

    /// The week's total: every day's.
    public var total: TimeInterval { days.reduce(0) { $0 + $1.total } }

    /// The week holding `date`, with every session's time on its strips.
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
        let late = TimeInterval(max(0, Self.defaultHours.upperBound - 24)) * 3_600
        // A day's strips can reach a little before the week and well past it.
        let reach = DateInterval(start: (intervals.first?.start ?? week.start),
                                 end: (intervals.last?.end ?? week.end).addingTimeInterval(late + 24 * 3_600))
        let candidates = sessions.filter { session in
            session.startedAt < reach.end && session.end(now: now) > reach.start.addingTimeInterval(-late)
                && !session.hasConflictingTimes
        }

        // The axis: each session's start and end in hours from the midnight of the day it
        // belongs to, the one its start falls on, or, were the default to run past
        // midnight, the evening before for a start in the small hours.
        var lower = Self.defaultHours.lowerBound
        var upper = Self.defaultHours.upperBound
        for session in candidates {
            let home = StudyTime.interval(of: .day, containing: session.startedAt.addingTimeInterval(-late), in: calendar)
            guard let index = intervals.firstIndex(where: { $0.start == home.start }) else { continue }
            let start = Self.hour(of: session.startedAt, from: intervals[index].start, calendar: calendar)
            let end = Self.hour(of: session.end(now: now), from: intervals[index].start, calendar: calendar)
            lower = min(lower, Int(start.rounded(.down)))
            upper = max(upper, Int(end.rounded(.up)))
        }
        upper = min(upper, lower + 24)
        hours = lower...upper

        days = intervals.map { day in
            let strip = DateInterval(start: Self.date(hour: lower, from: day.start, calendar: calendar),
                                     end: Self.date(hour: upper, from: day.start, calendar: calendar))
            var blocks: [Block] = []
            for session in candidates {
                let end = session.end(now: now)
                // In the strip, or a session started this second at its very start.
                guard session.startedAt < strip.end, end > strip.start || (end == session.startedAt && session.startedAt == strip.start)
                else { continue }
                let blockStart = max(session.startedAt, strip.start)
                let blockEnd = max(blockStart, min(end, strip.end))
                let startHour = Self.hour(of: blockStart, from: day.start, calendar: calendar)
                let endHour = max(startHour, Self.hour(of: blockEnd, from: day.start, calendar: calendar))
                blocks.append(Block(session: session, start: blockStart, end: blockEnd, startHour: startHour, endHour: endHour))
            }
            blocks.sort { a, b in a.start != b.start ? a.start < b.start : a.session.id.uuidString < b.session.id.uuidString }
            for (index, row) in Self.rows(of: blocks.map { ($0.start, $0.end) }).enumerated() {
                blocks[index].row = row.row
                blocks[index].rows = row.rows
            }
            return Day(interval: day, strip: strip, blocks: blocks)
        }
    }

    /// The day `session` sits on, by its start: index into ``days``, or `nil` when it starts
    /// on no strip of this week.
    public func dayIndex(of session: StudySession) -> Int? {
        days.firstIndex { $0.strip.contains(session.startedAt) && session.startedAt < $0.strip.end }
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
    static func hour(of date: Date, from midnight: Date, calendar: Calendar) -> Double {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: midnight), to: calendar.startOfDay(for: date)).day ?? 0
        let clock = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        let seconds = Double(clock.second ?? 0) + Double(clock.nanosecond ?? 0) / 1_000_000_000
        return Double(days * 24) + Double(clock.hour ?? 0) + Double(clock.minute ?? 0) / 60 + seconds / 3_600
    }

    /// The instant `hour` on the clock from `midnight`: past 24, on the days after it.
    static func date(hour: Int, from midnight: Date, calendar: Calendar) -> Date {
        let day = calendar.date(byAdding: .day, value: hour / 24, to: midnight) ?? midnight
        return calendar.date(bySettingHour: hour % 24, minute: 0, second: 0, of: day, matchingPolicy: .nextTime,
                             repeatedTimePolicy: .first, direction: .forward) ?? day.addingTimeInterval(TimeInterval(hour % 24) * 3_600)
    }
}
