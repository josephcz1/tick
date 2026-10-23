import Foundation

/// Study time as the window shows it: every total worked out from ``sessions`` on read,
/// with the store's clock and calendar, as the sidebar's counts are.
///
/// Every session counts, the other Mac's included, and the running ones up to ``now``, so
/// a view that reads these again as the clock moves shows them growing. See
/// ``StudyTime`` for the rules.
extension TaskStore {
    /// The time studied inside `period`, every class together.
    public func studyTime(in period: StudyPeriod) -> TimeInterval {
        StudyTime.total(of: sessions.values, in: period, now: now, calendar: calendar)
    }

    /// The time studied inside `period` in one page's class: what the page's header shows
    /// for its week.
    public func studyTime(ofPage tag: String, in period: StudyPeriod) -> TimeInterval {
        StudyTime.total(of: sessions.values.lazy.filter { $0.pageTag == tag }, in: period, now: now, calendar: calendar)
    }

    /// Today, this week, this month and all time.
    public func studyTotals() -> StudyTotals {
        StudyTime.totals(of: sessions.values, now: now, calendar: calendar)
    }

    /// The time each class took inside `period`, largest first.
    public func studyTimeByClass(in period: StudyPeriod) -> [ClassTime] {
        StudyTime.byClass(of: sessions.values, in: period, now: now, calendar: calendar)
    }

    /// The sessions with time in the day holding `day`, newest first.
    public func studySessions(on day: Date) -> [StudySession] {
        StudyTime.sessions(of: sessions.values, on: day, now: now, calendar: calendar)
    }

    /// The week's lines and calendar columns for the week holding `date`.
    ///
    /// Worked out once and kept until a session changes, the calendar does, or, for a week
    /// with a session running, the running session's length reaches its next whole
    /// second: every time it shows, its minute and the blocks' ends, changes only then, so
    /// every part of a pass reads the same week and none reads a stale one.
    public func studyWeek(containing date: Date) -> StudyWeek {
        let sessions = self.sessions
        let now = self.now
        let calendar = self.calendar
        let monday = StudyTime.interval(of: .weekOfYear, containing: date, in: StudyTime.mondayFirst(calendar)).start
        let second = (now.timeIntervalSince(runningSession?.startedAt ?? .distantPast)).rounded(.down)
        if let memo = studyWeekCache[monday], memo.calendar == calendar, !memo.isLive || memo.second == second {
            return memo.week
        }
        let week = StudyWeek(of: sessions.values, containing: date, now: now, calendar: calendar)
        studyWeekBuilds += 1
        if studyWeekCache.count >= 4 { studyWeekCache = [:] }
        studyWeekCache[monday] = StudyWeekMemo(week: week, calendar: calendar, second: second,
                                               isLive: week.blocks.contains { $0.session.isRunning })
        return week
    }

    /// The classes Start offers: every page the sidebar lists, the ones timed most recently
    /// first, so the class being worked through is always near the top.
    ///
    /// ``StudyClasses/recent`` holds up to `limit` pages with sessions, newest start first,
    /// the other Mac's sessions included; ``StudyClasses/others`` the rest, in the sidebar's
    /// order, so it never shuffles. A tag with sessions but no page is not offered.
    public func studyClasses(recent limit: Int = 3) -> StudyClasses {
        let pages = sidebarPages()
        var latest: [String: Date] = [:]
        for session in sessions.values {
            guard let tag = session.pageTag else { continue }
            latest[tag] = max(latest[tag] ?? session.startedAt, session.startedAt)
        }
        let recent = pages.filter { latest[$0.tag] != nil }
            .sorted { lhs, rhs in
                let (left, right) = (latest[lhs.tag] ?? .distantPast, latest[rhs.tag] ?? .distantPast)
                return left == right ? lhs.tag < rhs.tag : left > right
            }
            .prefix(max(0, limit))
        let recentTags = Set(recent.map(\.tag))
        return StudyClasses(recent: Array(recent), others: pages.filter { !recentTags.contains($0.tag) })
    }
}

/// The classes the timer's Start offers, as ``TaskStore/studyClasses(recent:)`` orders
/// them: recent pages first, then all the others. No class is offered beside them.
public struct StudyClasses: Hashable, Sendable {
    /// The pages timed most recently, newest first.
    public var recent: [SidebarPage]

    /// Every other page, in the sidebar's order.
    public var others: [SidebarPage]

    public init(recent: [SidebarPage], others: [SidebarPage]) {
        self.recent = recent
        self.others = others
    }
}

/// A week ``TaskStore/studyWeek(containing:)`` worked out, and what it was worked out for.
struct StudyWeekMemo {
    var week: StudyWeek
    var calendar: Calendar
    /// The whole seconds of this Mac's running session at the time, or since the distant past.
    var second: TimeInterval
    /// `true` when a block of it was running, so it changes with the clock.
    var isLive: Bool
}
