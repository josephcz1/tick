import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// A month of varied study for the Study view's tests and evidence: four classes and some
/// time with none, a session across midnight, a class whose page was deleted,
/// and, when asked, one running now.
///
/// "Now" is Thursday 24 September 2026, 9:40 PM, in the fixtures' calendar, so the week
/// graphic has four days of this week to draw.
@MainActor
enum StudyFixtures {
    static let now = AppFixtures.date(2026, 9, 24, 21, 40)

    static let pages: [(tag: String, title: String)] = [
        ("history", "World History"), ("calc", "Calculus"), ("chem", "Organic Chemistry"), ("spanish", "Spanish"),
    ]

    /// This week, by hand: Monday to Thursday afternoons and evenings, Tuesday's last
    /// session running past midnight into Wednesday.
    static let thisWeek: [(day: Int, hour: Int, minute: Int, minutes: Double, tag: String?)] = [
        (21, 16, 0, 50, "calc"), (21, 17, 10, 80, "history"), (21, 20, 30, 45, "chem"),
        (22, 9, 15, 35, "spanish"), (22, 15, 30, 70, "calc"), (22, 23, 30, 70, "history"),
        (23, 13, 0, 40, nil), (23, 18, 0, 90, "chem"), (23, 20, 15, 55, "calc"),
        (24, 10, 0, 45, "spanish"), (24, 14, 20, 65, "history"),
    ]

    /// A store on ``now`` with the pages, a few tasks, and a month of sessions; with
    /// `running`, the timer has run History since 9 PM.
    static func store(running: Bool = true) -> (store: TaskStore, undo: UndoManager) {
        // Made a second apart, so their tags take their colours in this order on every run:
        // tags first seen at one instant are coloured in the order of their tasks' random ids.
        let tasks = [
            AppFixtures.task("read chapter 5 #history", dueAt: AppFixtures.date(2026, 9, 24), sortKey: 1000),
            AppFixtures.task("problem set 4 #calc", dueAt: AppFixtures.date(2026, 9, 25), sortKey: 2000),
            AppFixtures.task("call mom", dueAt: AppFixtures.date(2026, 9, 24), sortKey: 3000),
        ].enumerated().map { index, task in
            var made = task
            made.createdAt = task.createdAt.addingTimeInterval(TimeInterval(index))
            return made
        }
        let (store, undo) = AppFixtures.store(tasks: tasks)
        for page in pages { store.createPage(tag: page.tag, title: page.title) }
        for session in month() { store.upsertSession(session) }
        store.clock = FixedClock(now: now.addingTimeInterval(-40 * 60), calendar: AppFixtures.calendar)
        store.lastSeenAt = store.now
        if running {
            XCTAssertNotNil(store.startTimer(page: "history"))
        }
        store.clock = FixedClock(now: now, calendar: AppFixtures.calendar)
        store.lastSeenAt = now
        undo.removeAllActions()
        return (store, undo)
    }

    /// Sessions the other Mac timed while this one did, which the plan allows and counts:
    /// on Wednesday a Calculus session inside an Organic Chemistry one and a Spanish one
    /// across both, three at once; on Thursday an Organic Chemistry one overlapping the
    /// session running here. Added to `store` as if they had synced in.
    @discardableResult
    static func addOverlaps(to store: TaskStore) -> [StudySession] {
        let overlaps = [
            (AppFixtures.date(2026, 9, 23, 18, 20), 40.0, "calc"),
            (AppFixtures.date(2026, 9, 23, 18, 45), 75.0, "spanish"),
            (AppFixtures.date(2026, 9, 24, 20, 50), 30.0, "chem"),
        ].map { start, minutes, tag in
            StudySession(pageTag: tag, startedAt: start, endedAt: start + minutes * 60,
                         createdAt: start, updatedAt: start, timedHere: false)
        }
        for session in overlaps { store.upsertSession(session) }
        return overlaps
    }

    /// Every session of the month, ended: this week's by hand, and the four weeks before it
    /// on a pattern that varies by day, with Saturdays off and a class whose page is gone.
    static func month() -> [StudySession] {
        var sessions: [StudySession] = []
        func add(_ start: Date, _ minutes: Double, _ tag: String?) {
            sessions.append(StudySession(pageTag: tag, startedAt: start, endedAt: start + minutes * 60,
                                         createdAt: start, updatedAt: start, timedHere: true))
        }
        for entry in thisWeek {
            add(AppFixtures.date(2026, 9, entry.day, entry.hour, entry.minute), entry.minutes, entry.tag)
        }
        let tags: [String?] = ["history", "calc", "chem", "spanish", nil, "history", "calc"]
        let starts: [(Int, Int)] = [(14, 0), (16, 30), (19, 15), (21, 0)]
        for back in 1...28 {
            let day = AppFixtures.calendar.date(byAdding: .day, value: -back, to: AppFixtures.date(2026, 9, 21)) ?? StudyFixtures.now
            let weekday = AppFixtures.calendar.component(.weekday, from: day)
            if weekday == 7 { continue }
            let count = 2 + back % 3
            for index in 0..<count {
                let (hour, minute) = starts[(index + back) % starts.count]
                guard let start = AppFixtures.calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) else { continue }
                let tag = back > 24 && index == 0 ? "econ" : tags[(back + index * 3) % tags.count]
                add(start, Double(30 + (back * 17 + index * 23) % 80), tag)
            }
        }
        return sessions
    }
}
