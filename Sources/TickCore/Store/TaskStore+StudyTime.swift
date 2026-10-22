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

    /// Homework against Study inside `period`.
    public func studyTimeByKind(in period: StudyPeriod) -> KindTime {
        StudyTime.byKind(of: sessions.values, in: period, now: now, calendar: calendar)
    }

    /// The sessions with time in the day holding `day`, newest first.
    public func studySessions(on day: Date) -> [StudySession] {
        StudyTime.sessions(of: sessions.values, on: day, now: now, calendar: calendar)
    }

    /// The week graphic's layout for the week holding `date`.
    public func studyWeek(containing date: Date) -> StudyWeek {
        StudyWeek(of: sessions.values, containing: date, now: now, calendar: calendar)
    }
}
