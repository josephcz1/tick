import Foundation

/// The week graphic's layout: seven days, Monday to Sunday, each with a block for every
/// stretch of study inside it, over an hour axis fitted to the week.
///
/// Pure: worked out from the sessions on read, with the injected clock and calendar, so a
/// running session's block grows with the clock.
public struct StudyWeek: Hashable, Sendable {
    /// One column of the graphic: a calendar day and the study inside it.
    public struct Day: Hashable, Sendable {
        /// Midnight to midnight: 23 or 25 hours across a DST change.
        public var interval: DateInterval

        /// The blocks inside the day, earliest first.
        public var blocks: [Block]
    }

    /// The part of one session inside one day: a session across midnight is two blocks,
    /// one in each day's column, clipped at midnight. A session started this very second
    /// is a block with no length yet, which grows with the clock.
    public struct Block: Hashable, Sendable {
        /// The whole session, for its class, kind, start time and length.
        public var session: StudySession

        /// Where the block starts and ends: the session's start and end, clipped to its day.
        public var start: Date
        public var end: Date

        /// The same two instants as hours of the day on the clock, from 0 at midnight to 24
        /// at the next, which is where the graphic draws them.
        ///
        /// Clock hours, not hours since midnight, so a session at 3 AM sits at 3 on the
        /// days DST starts and ends as on any other. On the night the clocks go back, the
        /// hour that happens twice is drawn once, and a block inside it is never drawn
        /// ending before it starts.
        public var startHour: Double
        public var endHour: Double
    }

    /// Monday to Sunday.
    public var days: [Day]

    /// The hours the axis spans: the earliest start to the latest end of the week's blocks,
    /// rounded out to whole hours, so a week of evening study is not squeezed into the
    /// bottom of a 24-hour column. `nil` when the week holds no study.
    public var hours: Range<Int>?

    /// Every block, every day, in day order.
    public var blocks: [Block] { days.flatMap(\.blocks) }

    /// The week holding `date`, with every session's time inside it.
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

        var blocksByDay = Array(repeating: [Block](), count: intervals.count)
        for session in sessions where session.isIn(week, now: now) {
            let end = session.end(now: now)
            for (index, day) in intervals.enumerated() where session.isIn(day, now: now) {
                let blockStart = max(session.startedAt, day.start)
                let blockEnd = min(end, day.end)
                let startHour = Self.hour(of: blockStart, in: day, calendar: calendar)
                let endHour = max(startHour, Self.hour(of: blockEnd, in: day, calendar: calendar))
                blocksByDay[index].append(
                    Block(session: session, start: blockStart, end: blockEnd, startHour: startHour, endHour: endHour))
            }
        }

        days = zip(intervals, blocksByDay).map { day, blocks in
            Day(interval: day, blocks: blocks.sorted { a, b in
                a.start != b.start ? a.start < b.start : a.session.id.uuidString < b.session.id.uuidString
            })
        }
        let all = blocksByDay.joined()
        if let earliest = all.map(\.startHour).min(), let latest = all.map(\.endHour).max() {
            let lower = Int(earliest.rounded(.down))
            let upper = max(Int(latest.rounded(.up)), lower + 1)
            hours = lower..<upper
        } else {
            hours = nil
        }
    }

    /// `date` as hours of the day on the clock: 0 at midnight, 24 at the end of `day`.
    static func hour(of date: Date, in day: DateInterval, calendar: Calendar) -> Double {
        guard date < day.end else { return 24 }
        let clock = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        let seconds = Double(clock.second ?? 0) + Double(clock.nanosecond ?? 0) / 1_000_000_000
        return Double(clock.hour ?? 0) + Double(clock.minute ?? 0) / 60 + seconds / 3_600
    }
}
