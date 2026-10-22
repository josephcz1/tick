import Foundation

extension StudySession {
    /// When the session ends: its end, or `now` while it runs, so a running session grows
    /// with the clock. Never before its start, so a clock behind the start reads as no time.
    public func end(now: Date) -> Date {
        max(startedAt, endedAt ?? now)
    }

    /// The session's length: its end less its start, and for a running one `now` less its
    /// start. Never less than zero.
    public func length(now: Date) -> TimeInterval {
        end(now: now).timeIntervalSince(startedAt)
    }

    /// How much of the session lies inside `interval`, so a session across midnight gives
    /// each day the part it spent in it.
    public func time(in interval: DateInterval, now: Date) -> TimeInterval {
        let start = max(startedAt, interval.start)
        let end = min(end(now: now), interval.end)
        return max(0, end.timeIntervalSince(start))
    }

    /// `true` when the session has time inside `interval`, or is running and started inside
    /// it, so a session started this very second is already listed and drawn.
    public func isIn(_ interval: DateInterval, now: Date) -> Bool {
        time(in: interval, now: now) > 0
            || (isRunning && startedAt >= interval.start && startedAt < interval.end)
    }
}

/// A stretch of calendar time study is totalled over.
///
/// Days, weeks and months are worked out by the calendar in its timezone, the Mac's
/// current one in the app, so a day is 23 or 25 hours long across a DST change and moves
/// with a timezone hop.
public enum StudyPeriod: Hashable, Sendable {
    /// The calendar day holding this instant, midnight to midnight.
    case day(containing: Date)

    /// The week holding this instant, Monday to Sunday whatever the calendar's first
    /// weekday, as the week graphic draws it.
    case week(containing: Date)

    /// The calendar month holding this instant.
    case month(containing: Date)

    /// Every session there is.
    case allTime

    /// The period as an interval, or `nil` for ``allTime``, which has no bounds.
    public func interval(in calendar: Calendar) -> DateInterval? {
        switch self {
        case .day(let date): StudyTime.interval(of: .day, containing: date, in: calendar)
        case .week(let date): StudyTime.interval(of: .weekOfYear, containing: date, in: StudyTime.mondayFirst(calendar))
        case .month(let date): StudyTime.interval(of: .month, containing: date, in: calendar)
        case .allTime: nil
        }
    }
}

/// The time a class took: a page's tag, or `nil` for unfiled time.
public struct ClassTime: Hashable, Sendable {
    public var pageTag: String?
    public var time: TimeInterval

    public init(pageTag: String?, time: TimeInterval) {
        self.pageTag = pageTag
        self.time = time
    }
}

/// Homework against Study.
public struct KindTime: Hashable, Sendable {
    public var homework: TimeInterval
    public var study: TimeInterval

    public init(homework: TimeInterval = 0, study: TimeInterval = 0) {
        self.homework = homework
        self.study = study
    }

    public subscript(kind: StudySession.Kind) -> TimeInterval {
        get {
            switch kind {
            case .homework: homework
            case .study: study
            }
        }
        set {
            switch kind {
            case .homework: homework = newValue
            case .study: study = newValue
            }
        }
    }
}

/// The Study view's four totals at one instant.
public struct StudyTotals: Hashable, Sendable {
    public var today: TimeInterval
    public var week: TimeInterval
    public var month: TimeInterval
    public var allTime: TimeInterval

    public init(today: TimeInterval, week: TimeInterval, month: TimeInterval, allTime: TimeInterval) {
        self.today = today
        self.week = week
        self.month = month
        self.allTime = allTime
    }
}

/// The day maths: every total of study time, worked out from the sessions on read with the
/// injected clock and calendar, and the one way a time is written.
///
/// Every total is the sum, over sessions, of each one's time inside the period, so a
/// session across midnight counts on both days, a running session counts up to `now`, and
/// a break, which is no session, counts for nothing.
/// Each is one walk of the sessions with a few comparisons per session; only the calendar
/// bounds of the period are worked out by the calendar, once.
public enum StudyTime {
    /// The time `sessions` spent inside `period`.
    public static func total(
        of sessions: some Sequence<StudySession>, in period: StudyPeriod, now: Date, calendar: Calendar
    ) -> TimeInterval {
        total(of: sessions, in: period.interval(in: calendar), now: now)
    }

    /// The time `sessions` spent inside `interval`, or in all when `nil`.
    public static func total(of sessions: some Sequence<StudySession>, in interval: DateInterval?, now: Date) -> TimeInterval {
        var total: TimeInterval = 0
        for session in sessions {
            total += time(of: session, in: interval, now: now)
        }
        return total
    }

    /// Today, this week, this month and all time, at `now`.
    public static func totals(of sessions: some Sequence<StudySession>, now: Date, calendar: Calendar) -> StudyTotals {
        let today = StudyPeriod.day(containing: now).interval(in: calendar)
        let week = StudyPeriod.week(containing: now).interval(in: calendar)
        let month = StudyPeriod.month(containing: now).interval(in: calendar)
        var totals = StudyTotals(today: 0, week: 0, month: 0, allTime: 0)
        for session in sessions {
            totals.today += time(of: session, in: today, now: now)
            totals.week += time(of: session, in: week, now: now)
            totals.month += time(of: session, in: month, now: now)
            totals.allTime += session.length(now: now)
        }
        return totals
    }

    /// The time each class took inside `period`, largest first; classes with no time there
    /// are left out. Equal times go by tag, unfiled time last, so the order never shuffles.
    public static func byClass(
        of sessions: some Sequence<StudySession>, in period: StudyPeriod, now: Date, calendar: Calendar
    ) -> [ClassTime] {
        let interval = period.interval(in: calendar)
        var times: [String?: TimeInterval] = [:]
        for session in sessions {
            let time = time(of: session, in: interval, now: now)
            if time > 0 { times[session.pageTag, default: 0] += time }
        }
        return times.map { ClassTime(pageTag: $0.key, time: $0.value) }.sorted { a, b in
            if a.time != b.time { return a.time > b.time }
            switch (a.pageTag, b.pageTag) {
            case let (a?, b?): return a < b
            case (_?, nil): return true
            case (nil, _): return false
            }
        }
    }

    /// Homework against Study inside `period`.
    public static func byKind(
        of sessions: some Sequence<StudySession>, in period: StudyPeriod, now: Date, calendar: Calendar
    ) -> KindTime {
        let interval = period.interval(in: calendar)
        var times = KindTime()
        for session in sessions {
            times[session.kind] += time(of: session, in: interval, now: now)
        }
        return times
    }

    /// The sessions with time in the day holding `day`, one running that started in it, and
    /// one whose times conflict (``StudySession/hasConflictingTimes``) that started in it,
    /// newest first: a session across midnight is in both days. Equal starts go by id, so the
    /// order never shuffles.
    public static func sessions(
        of sessions: some Sequence<StudySession>, on day: Date, now: Date, calendar: Calendar
    ) -> [StudySession] {
        let interval = Self.interval(of: .day, containing: day, in: calendar)
        return sessions.filter { session in
            session.isIn(interval, now: now)
                || (session.hasConflictingTimes && session.startedAt >= interval.start && session.startedAt < interval.end)
        }.sorted(by: newestFirst)
    }

    /// Newest start first, then by id.
    static func newestFirst(_ a: StudySession, _ b: StudySession) -> Bool {
        if a.startedAt != b.startedAt { return a.startedAt > b.startedAt }
        return a.id.uuidString < b.id.uuidString
    }

    /// One session's time inside `interval`, or its whole length when `nil`.
    @inline(__always)
    static func time(of session: StudySession, in interval: DateInterval?, now: Date) -> TimeInterval {
        guard let interval else { return session.length(now: now) }
        return session.time(in: interval, now: now)
    }

    // MARK: - The calendar

    /// The calendar `component` holding `date`; an empty interval at `date` in the
    /// unreachable case that the calendar cannot say, so nothing is counted rather than
    /// a made-up period.
    static func interval(of component: Calendar.Component, containing date: Date, in calendar: Calendar) -> DateInterval {
        calendar.dateInterval(of: component, for: date) ?? DateInterval(start: date, duration: 0)
    }

    /// `calendar` with its weeks starting on Monday, whatever its locale says.
    static func mondayFirst(_ calendar: Calendar) -> Calendar {
        var calendar = calendar
        calendar.firstWeekday = 2
        return calendar
    }

    // MARK: - Writing a time

    /// A time as it shows: `1h 25m`, `2h` on the hour, `25m` under an hour, and `<1m` under
    /// a minute, so a session kept for being 30 seconds or more never reads `0m`.
    /// Only no time at all, or less, reads `0m`.
    ///
    /// Whole minutes are counted down, as a running clock counts: a time shows a minute once
    /// the minute is over, and never claims study that has not happened.
    public static func text(_ time: TimeInterval) -> String {
        guard time > 0 else { return "0m" }
        guard time >= 60 else { return "<1m" }
        // Capped far past any real time, so a corrupt end centuries away cannot trap.
        let minutes = Int(min(time / 60, 1e15).rounded(.down))
        let hours = minutes / 60
        let rest = minutes % 60
        guard hours > 0 else { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    /// A time as a running clock shows it, in the menu bar: `0:42` and `42:05` under an
    /// hour, `1:05:42` from an hour on, so the seconds tick where totals count minutes.
    /// Whole seconds are counted down, and no time, or less, reads `0:00`.
    public static func clock(_ time: TimeInterval) -> String {
        // Capped far past any real time, so a corrupt start centuries away cannot trap.
        let seconds = Int(min(max(0, time), 1e15).rounded(.down))
        let hours = seconds / 3_600
        let minutes = seconds / 60 % 60
        let rest = seconds % 60
        let tail = (rest < 10 ? ":0" : ":") + String(rest)
        guard hours > 0 else { return String(minutes) + tail }
        return String(hours) + (minutes < 10 ? ":0" : ":") + String(minutes) + tail
    }
}
