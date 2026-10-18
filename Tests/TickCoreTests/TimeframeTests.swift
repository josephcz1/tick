import Foundation
import XCTest
@testable import TickCore

/// Timeframes and ideas pages: the phrases a timeframe reads, seasons across year ends,
/// which rows of an ideas page are ideas, and Make it a Task.
///
/// Pinned to Tuesday 22 September 2026, 10:00 in Los Angeles, unless a test says otherwise.
@MainActor
final class TimeframeTests: XCTestCase {
    private let parser = TimeframeParser(calendar: Fixtures.calendar)

    private func timeframe(_ phrase: String, now: Date = Fixtures.now) -> Timeframe? {
        parser.parse(phrase, now: now)
    }

    private func frame(_ label: String, _ year: Int, _ month: Int, _ day: Int = 1) -> Timeframe {
        Timeframe(label: label, end: Fixtures.date(year, month, day))
    }

    // MARK: - Phrases

    func testSeasonsYearsMonthsAndBy() {
        XCTAssertEqual(timeframe("this fall"), frame("Fall 2026", 2026, 12), "late September is this fall")
        XCTAssertEqual(timeframe("fall"), frame("Fall 2026", 2026, 12))
        XCTAssertEqual(timeframe("autumn"), frame("Fall 2026", 2026, 12))
        XCTAssertEqual(timeframe("next fall"), frame("Fall 2027", 2027, 12))
        XCTAssertEqual(timeframe("this summer"), frame("Summer 2027", 2027, 9), "this summer is over, so the next one")
        XCTAssertEqual(timeframe("next summer"), frame("Summer 2027", 2027, 9), "next is the coming one when it has not begun")
        XCTAssertEqual(timeframe("spring 2027"), frame("Spring 2027", 2027, 6))
        XCTAssertEqual(timeframe("this year"), frame("2026", 2027, 1))
        XCTAssertEqual(timeframe("next year"), frame("2027", 2028, 1))
        XCTAssertEqual(timeframe("2028"), frame("2028", 2029, 1))
        XCTAssertEqual(timeframe("this month"), frame("September 2026", 2026, 10))
        XCTAssertEqual(timeframe("next month"), frame("October 2026", 2026, 11))
        XCTAssertEqual(timeframe("by december"), frame("By December", 2027, 1))
        XCTAssertEqual(timeframe("By Dec"), frame("By December", 2027, 1))
        XCTAssertEqual(timeframe("by march"), frame("By March 2027", 2027, 4), "a month already over this year is next year's")
        XCTAssertEqual(timeframe("by sept 2027"), frame("By September 2027", 2027, 10))
    }

    func testAnythingElseIsNoTimeframe() {
        for phrase in ["", "soon", "someday", "this", "next", "summerish", "fall fall", "this spring 2027", "by", "by blue", "123", "by december 27"] {
            XCTAssertNil(timeframe(phrase), phrase)
        }
    }

    func testWinterSpansTheTurnOfTheYear() {
        XCTAssertEqual(timeframe("winter"), frame("Winter 2026–27", 2027, 3))
        XCTAssertEqual(timeframe("this winter", now: Fixtures.date(2027, 1, 15)), frame("Winter 2026–27", 2027, 3),
                       "in January, this winter is the one that began in December")
        XCTAssertEqual(timeframe("next winter", now: Fixtures.date(2027, 1, 15)), frame("Winter 2027–28", 2028, 3))
        XCTAssertEqual(timeframe("winter 2027"), frame("Winter 2027–28", 2028, 3))
        XCTAssertEqual(timeframe("next winter", now: Fixtures.date(2026, 11, 20)), frame("Winter 2026–27", 2027, 3),
                       "in November next winter is the coming one")
        XCTAssertEqual(timeframe("next spring", now: Fixtures.date(2027, 1, 15)), frame("Spring 2027", 2027, 6))
        XCTAssertEqual(timeframe("this spring", now: Fixtures.date(2026, 12, 31, 23)), frame("Spring 2027", 2027, 6))
        XCTAssertEqual(timeframe("this year", now: Fixtures.date(2026, 12, 31, 23, 59)), frame("2026", 2027, 1))
    }

    func testATimeframeIsSetFromAPhraseAndMovesNothing() {
        let task = Fixtures.task(title: "book flights #japan-trip", dueAt: Fixtures.date(2026, 9, 25), plannedFor: Fixtures.date(2026, 9, 25))
        let store = Fixtures.store(tasks: [task])
        XCTAssertTrue(store.setPageTimeframe("japan-trip", phrase: "next summer"))
        XCTAssertEqual(store.page("japan-trip")?.timeframe, frame("Summer 2027", 2027, 9))
        XCTAssertEqual(store.tasks, [task], "a timeframe moves nothing")
        XCTAssertFalse(store.setPageTimeframe("japan-trip", phrase: "whenever"))
        XCTAssertEqual(store.page("japan-trip")?.timeframe?.label, "Summer 2027")
    }

    func testATimeframeSaysEndedOnceItIsOver() {
        let byDecember = Timeframe(label: "By December", end: Fixtures.date(2027, 1, 1))
        XCTAssertEqual(byDecember.shownLabel(at: Fixtures.date(2026, 12, 31, 23, 59)), "By December")
        XCTAssertEqual(byDecember.shownLabel(at: Fixtures.date(2027, 1, 1)), "By December · ended")
    }

    // MARK: - Ideas pages

    func testAnIdeasPagesUndatedTasksAreIdeasAndOnlyThere() {
        let idea = Fixtures.task(title: "a podcast about maps #ideas #side")
        let dated = Fixtures.task(title: "pitch it #ideas", dueAt: Fixtures.date(2026, 9, 30), plannedFor: Fixtures.date(2026, 9, 30))
        var withDeadline = Fixtures.task(title: "apply #ideas")
        withDeadline.deadlineAt = Fixtures.date(2026, 10, 1)
        let store = Fixtures.store(tasks: [idea, dated, withDeadline])
        store.setPageKind("ideas", to: .ideas)
        store.destination = .page("ideas")
        XCTAssertTrue(store.isIdea(idea))
        XCTAssertFalse(store.isIdea(dated), "a dated task is a task")
        XCTAssertFalse(store.isIdea(withDeadline), "so is one with a deadline")
        store.destination = .page("side")
        XCTAssertFalse(store.isIdea(idea), "in another page it is a task")
        store.destination = .page("ideas")
        store.filterText = "podcast"
        XCTAssertFalse(store.isIdea(idea), "and in a search")
    }

    func testIdeasAreNotCountedAsOpenTasks() {
        let idea = Fixtures.task(title: "a podcast about maps #ideas #side")
        let dated = Fixtures.task(title: "pitch it #ideas", dueAt: Fixtures.date(2026, 9, 30), plannedFor: Fixtures.date(2026, 9, 30))
        var done = Fixtures.task(title: "a zine #ideas")
        done.completedAt = Fixtures.date(2026, 9, 1)
        let store = Fixtures.store(tasks: [idea, dated, done])
        store.setPageKind("ideas", to: .ideas)
        store.destination = .page("ideas")
        XCTAssertFalse(store.isIdea(done), "one ticked off stays done, so it can be reopened")
        XCTAssertEqual(store.openCountOnScreen, 1, "only the dated task is an open task")
        let counts = Dictionary(uniqueKeysWithValues: store.sidebarPages().map { ($0.tag, $0.openCount) })
        XCTAssertEqual(counts["ideas"], 1)
        XCTAssertEqual(counts["side"], 1, "in a list page the same task is an open task")

        store.setPageKind("ideas", to: .list)
        XCTAssertEqual(store.openCountOnScreen, 2)
        XCTAssertEqual(store.sidebarPages().first { $0.tag == "ideas" }?.openCount, 2)
    }

    func testMakeItATaskPlansTheIdeaForTodayInOneUndoStep() {
        let idea = Fixtures.task(title: "a podcast about maps #ideas")
        let store = Fixtures.store(tasks: [idea])
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        store.setPageKind("ideas", to: .ideas)
        store.destination = .page("ideas")
        store.makeItATask(idea.id)
        XCTAssertEqual(store.task(id: idea.id)?.dueAt, Fixtures.date(2026, 9, 22))
        XCTAssertFalse(store.isIdea(try XCTUnwrap(store.task(id: idea.id))), "it renders as a task now")
        XCTAssertEqual(store.todayGroup(of: try XCTUnwrap(store.task(id: idea.id))), .planned, "and is in Today")
        XCTAssertEqual(undo.undoActionName, "Make it a Task")
        store.undo()
        XCTAssertEqual(store.task(id: idea.id), idea)
    }
}
