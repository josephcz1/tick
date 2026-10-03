import XCTest
@testable import TickCore

/// The tag bar and the "By tag" layout: which tag is shown, what the bar counts, and how
/// the list groups when it is laid out by tag.
@MainActor
final class TagGroupingTests: XCTestCase {
    private let today = Fixtures.date(2026, 9, 22)
    private let tomorrow = Fixtures.date(2026, 9, 23)
    private let nextWeek = Fixtures.date(2026, 9, 25)

    // MARK: - Shown tag

    func testShownTagNarrowsTheListToThatTagOnly() {
        let math = Fixtures.task(title: "math pset #pset", dueAt: today)
        let psets = Fixtures.task(title: "two psets #psets", dueAt: today)
        let email = Fixtures.task(title: "email TA #email", dueAt: tomorrow)
        let store = Fixtures.store(tasks: [math, psets, email])

        store.shownTag = "pset"

        XCTAssertEqual(store.orderedTaskIDs(), [math.id], "#pset does not also show #psets")
        XCTAssertTrue(store.isNarrowed)
        store.shownTag = nil
        XCTAssertEqual(Set(store.orderedTaskIDs()), [math.id, psets.id, email.id])
        XCTAssertFalse(store.isNarrowed)
    }

    func testShownTagCombinesWithACmdFSearch() {
        let math = Fixtures.task(title: "math pset #pset", dueAt: today)
        let stats = Fixtures.task(title: "stats pset #pset", dueAt: today)
        let mathEmail = Fixtures.task(title: "math email #email", dueAt: today)
        let store = Fixtures.store(tasks: [math, stats, mathEmail])

        store.shownTag = "pset"
        store.filterText = "math"

        XCTAssertEqual(store.orderedTaskIDs(), [math.id])
    }

    // MARK: - Tag counts

    func testTagCountsAreAlphabeticalAndCountOnlyWhatIsLeftToDo() {
        let doneToday = Fixtures.task(title: "read #reading", dueAt: today, completedAt: Fixtures.now)
        let doneLastWeek = Fixtures.task(title: "old #archive", dueAt: today, completedAt: Fixtures.date(2026, 9, 15))
        let store = Fixtures.store(tasks: [
            Fixtures.task(title: "math pset #pset", dueAt: today),
            Fixtures.task(title: "stats pset #pset #Urgent", dueAt: tomorrow),
            Fixtures.task(title: "email TA #email", dueAt: nil),
            doneToday,
            doneLastWeek,
        ])

        XCTAssertEqual(store.tagCounts(), [
            TagCount(tag: "email", openCount: 1),
            TagCount(tag: "pset", openCount: 2),
            // Ticked off today: still on screen, so still offered, but nothing left to do.
            TagCount(tag: "reading", openCount: 0),
            TagCount(tag: "urgent", openCount: 1),
        ], "Done's tags are not offered")
        XCTAssertEqual(store.openCount, 3)
    }

    func testTagCountsIgnoreFiltersAndKeepTheShownTag() {
        let store = Fixtures.store(tasks: [
            Fixtures.task(title: "math pset #pset", dueAt: today),
            Fixtures.task(title: "email TA #email", dueAt: today),
        ])
        store.filterText = "math"
        store.shownTag = "gone"

        XCTAssertEqual(store.tagCounts().map(\.tag), ["email", "gone", "pset"])
    }

    // MARK: - Grouped by tag

    func testGroupingByTagPutsEachTaskUnderItsFirstTagThenUntaggedThenDone() {
        let email = Fixtures.task(title: "email Dieter #email #lab", dueAt: today)
        let math = Fixtures.task(title: "math pset #pset", dueAt: tomorrow)
        let lab = Fixtures.task(title: "lab report #lab", dueAt: nextWeek)
        let mom = Fixtures.task(title: "call mom", dueAt: today)
        let old = Fixtures.task(title: "old #pset", dueAt: today, completedAt: Fixtures.date(2026, 9, 20))
        let store = Fixtures.store(tasks: [math, mom, old, lab, email])
        store.grouping = .tag

        let groups = store.groupedTasks()

        XCTAssertEqual(groups.map(\.group), [.tag("email"), .tag("lab"), .tag("pset"), .untagged, .section(.done)])
        XCTAssertEqual(groups.map { $0.tasks.map(\.id) }, [[email.id], [lab.id], [math.id], [mom.id], [old.id]],
                       "a task is under one group only, so no row is on screen twice")
        XCTAssertEqual(store.group(of: email), .tag("email"))
        XCTAssertEqual(store.group(of: old), .section(.done))
        XCTAssertEqual(store.orderedTaskIDs(), [email.id, lab.id, math.id, mom.id, old.id])
    }

    func testAShownTagGathersItsTasksUnderItEvenWhenItIsNotTheirFirstTag() {
        let email = Fixtures.task(title: "email Dieter #email #lab", dueAt: today)
        let lab = Fixtures.task(title: "lab report #lab", dueAt: nextWeek)
        let store = Fixtures.store(tasks: [email, lab])
        store.grouping = .tag
        store.shownTag = "lab"

        let groups = store.groupedTasks()

        XCTAssertEqual(groups.map(\.group), [.tag("lab")])
        XCTAssertEqual(groups.first?.tasks.map(\.id), [email.id, lab.id])
    }

    func testRowsInATagGroupKeepTheDayOrderAndFinishedRowsSink() {
        let someday = Fixtures.task(title: "someday #pset", dueAt: nil, sortKey: 1)
        let later = Fixtures.task(title: "next week #pset", dueAt: nextWeek, sortKey: 1)
        let todaySecond = Fixtures.task(title: "today second #pset", dueAt: today, sortKey: 2000)
        let todayFirst = Fixtures.task(title: "today first #pset", dueAt: Fixtures.date(2026, 9, 22, 18), sortKey: 1000)
        let tomorrowTask = Fixtures.task(title: "tomorrow #pset", dueAt: tomorrow, sortKey: 5)
        let tickedOff = Fixtures.task(title: "ticked #pset", dueAt: today, completedAt: Fixtures.now, sortKey: 1)
        let store = Fixtures.store(tasks: [someday, tickedOff, later, todaySecond, tomorrowTask, todayFirst])
        store.grouping = .tag

        XCTAssertEqual(store.groupedTasks().first?.tasks.map(\.id), [
            // Same day: the hand-made order, not the hour.
            todayFirst.id, todaySecond.id,
            tomorrowTask.id, later.id, someday.id,
            // Completed today sinks below every open row of the group.
            tickedOff.id,
        ])
    }

    func testGroupingByTagShowsNoEmptyTodayAndGroupingByDayStillDoes() {
        let store = Fixtures.store(tasks: [Fixtures.task(title: "math #pset", dueAt: tomorrow)])

        XCTAssertEqual(store.groupedTasks().map(\.group), [.section(.today), .section(.tomorrow)])
        store.grouping = .tag
        XCTAssertEqual(store.groupedTasks().map(\.group), [.tag("pset")])
    }

    func testRowsCannotBeReorderedWhileGroupedByTag() {
        let first = Fixtures.task(title: "first #pset", dueAt: today, sortKey: 1000)
        let second = Fixtures.task(title: "second #pset", dueAt: today, sortKey: 2000)
        let store = Fixtures.store(tasks: [first, second])
        store.grouping = .tag

        store.moveWithinSection(second.id, by: -1)
        store.move(second.id, toIndex: 0, in: .tomorrow)

        XCTAssertEqual(store.task(id: second.id), second, "neither the order nor the date changed")
        store.grouping = .day
        store.moveWithinSection(second.id, by: -1)
        XCTAssertEqual(store.orderedTaskIDs(), [second.id, first.id])
    }

    /// The store reads each title's tags once and remembers them, so every way a title
    /// changes has to be seen: an edit, its undo, a delete and a fresh load.
    func testTagsFollowEditsUndoDeleteAndReload() {
        let math = Fixtures.task(title: "math pset #pset", dueAt: today)
        let store = Fixtures.store(tasks: [math])
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        store.grouping = .tag

        store.editTitle(math.id, to: "math pset #chem")
        XCTAssertEqual(store.tagCounts().map(\.tag), ["chem"])
        XCTAssertEqual(store.groupedTasks().map(\.group), [.tag("chem")])

        store.undo()
        XCTAssertEqual(store.tagCounts().map(\.tag), ["pset"])
        XCTAssertEqual(store.groupedTasks().map(\.group), [.tag("pset")])

        store.delete(math.id)
        XCTAssertEqual(store.tagCounts(), [])

        store.replaceAll([Fixtures.task(id: math.id, title: "math #lab", dueAt: today)])
        XCTAssertEqual(store.tagCounts().map(\.tag), ["lab"])
    }

    // MARK: - Remembered

    func testGroupingIsRememberedBetweenLaunches() {
        let session = RememberedSession()
        let store = TaskStore(clock: Fixtures.clock, session: session)
        XCTAssertEqual(store.grouping, .day)

        store.grouping = .tag

        XCTAssertEqual(session.listGrouping, .tag)
        XCTAssertEqual(TaskStore(clock: Fixtures.clock, session: session).grouping, .tag)
    }

    func testUserDefaultsRemembersTheGrouping() throws {
        let suite = "tick.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = UserDefaultsSessionState(defaults: defaults)
        XCTAssertNil(session.listGrouping)

        session.listGrouping = .tag
        XCTAssertEqual(UserDefaultsSessionState(defaults: defaults).listGrouping, .tag)
        session.listGrouping = nil
        XCTAssertNil(defaults.object(forKey: "tick.listGrouping"))
    }
}
