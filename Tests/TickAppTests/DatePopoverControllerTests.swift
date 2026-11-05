import Foundation
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// The date popover without a Do | Due switch: each preset and the grid set the day to do
/// the task, the field reads the words as capture does (`friday` a day, `by friday` a
/// deadline), and No Date takes away both. Every change is one undo step and sends only
/// what changed. On the pinned Tuesday 22 September 2026.
@MainActor
final class DatePopoverControllerTests: XCTestCase {
    private var undo: UndoManager?

    private let thursday = AppFixtures.date(2026, 9, 24)
    private let friday = ResolvedDate(date: AppFixtures.date(2026, 9, 25), hasTime: false)

    private func makeController(_ task: TickTask) -> AppController {
        let made = AppFixtures.store(tasks: [task])
        // `TaskStore.undoManager` is weak, so the test has to hold the manager itself.
        undo = made.undo
        let controller = AppController(store: made.store)
        controller.store.selectedTaskID = task.id
        controller.store.focus = .browsing
        return controller
    }

    private func withDeadline(_ title: String, due: Date? = nil, deadline: ResolvedDate) -> TickTask {
        var task = AppFixtures.task(title, dueAt: due)
        task.deadlineAt = deadline.date
        task.deadlineHasTime = deadline.hasTime
        return task
    }

    // MARK: - Presets

    /// Today and Tomorrow come before Friday's deadline and leave it; This weekend and Next
    /// week are past it and take it along.
    func testEachPresetSetsTheDayToDoItKeepsAnyLaterDeadlineAndIsOneUndoStep() throws {
        let presets: [(DateShortcut, Date, ResolvedDate)] = [
            (.today, AppFixtures.date(2026, 9, 22), friday),
            (.tomorrow, AppFixtures.date(2026, 9, 23), friday),
            (.thisWeekend, AppFixtures.date(2026, 9, 26), ResolvedDate(date: AppFixtures.date(2026, 9, 26), hasTime: false)),
            (.nextWeek, AppFixtures.date(2026, 9, 28), ResolvedDate(date: AppFixtures.date(2026, 9, 28), hasTime: false)),
        ]
        for (preset, day, deadline) in presets {
            let task = withDeadline("essay", deadline: friday)
            let controller = makeController(task)
            XCTAssertTrue(controller.handle(.letter("d")))
            XCTAssertEqual(controller.datePopoverTaskID, task.id)

            controller.applyPopoverPreset(preset)
            let after = try XCTUnwrap(controller.store.task(id: task.id))
            XCTAssertEqual(after.dueAt, day, "\(preset) sets the day to do it")
            XCTAssertEqual(after.plannedFor, day, "\(preset) is a fresh choice, so the carry starts again")
            XCTAssertFalse(after.dueHasTime)
            XCTAssertEqual(after.deadline, deadline, "\(preset) keeps a later deadline, else takes it along")
            XCTAssertNil(controller.datePopoverTaskID, "choosing closes the popover")

            controller.perform(.undo)
            XCTAssertEqual(controller.store.task(id: task.id), task, "one Cmd-Z undoes \(preset)")
            XCTAssertFalse(controller.store.canUndo, "\(preset) was one undo step")
        }
    }

    func testADayInTheGridSetsTheDayAndKeepsALaterDeadline() throws {
        let task = withDeadline("essay", due: thursday, deadline: friday)
        let controller = makeController(task)
        controller.perform(.openDatePopover)
        XCTAssertEqual(controller.datePopoverDay?.date, thursday, "the grid fills the day to do it")

        controller.applyPopoverDay(ResolvedDate(date: AppFixtures.date(2026, 9, 23), hasTime: false))
        var after = try XCTUnwrap(controller.store.task(id: task.id))
        XCTAssertEqual(after.dueAt, AppFixtures.date(2026, 9, 23))
        XCTAssertEqual(after.deadline, friday, "a day before the deadline leaves it")
        controller.perform(.undo)
        XCTAssertEqual(controller.store.task(id: task.id), task)
        XCTAssertFalse(controller.store.canUndo)

        controller.perform(.openDatePopover)
        controller.applyPopoverDay(friday)
        after = try XCTUnwrap(controller.store.task(id: task.id))
        XCTAssertEqual(after.deadline, friday, "the deadline's own day leaves it too")
        controller.perform(.undo)
        XCTAssertEqual(controller.store.task(id: task.id), task)
    }

    /// A timed deadline keeps its time on the day it moves to.
    func testADayPastATimedDeadlineMovesItAndKeepsItsTime() throws {
        let threePM = ResolvedDate(date: AppFixtures.date(2026, 9, 25, 15, 0), hasTime: true)
        let task = withDeadline("essay", due: thursday, deadline: threePM)
        let controller = makeController(task)
        controller.perform(.openDatePopover)
        controller.applyPopoverDay(ResolvedDate(date: AppFixtures.date(2026, 10, 2), hasTime: false))
        let after = try XCTUnwrap(controller.store.task(id: task.id))
        XCTAssertEqual(after.dueAt, AppFixtures.date(2026, 10, 2))
        XCTAssertEqual(after.deadline, ResolvedDate(date: AppFixtures.date(2026, 10, 2, 15, 0), hasTime: true))
        controller.perform(.undo)
        XCTAssertEqual(controller.store.task(id: task.id), task, "one undo step")
        XCTAssertFalse(controller.store.canUndo)
    }

    /// The bug as it was met: a task missed its deadline, was given a later day in the
    /// popover, and stayed at the top of Today reading `was due Mon` in red, as if nothing
    /// had changed. A day past the deadline now takes the deadline with it.
    func testALaterDayOnAMissedDeadlineMovesTheDeadlineAndTheTaskLeavesToday() throws {
        let monday = ResolvedDate(date: AppFixtures.date(2026, 9, 21), hasTime: false)
        let task = withDeadline("read the reachbot papers", deadline: monday)
        let controller = makeController(task)
        XCTAssertEqual(controller.store.todayRows().map(\.id), [task.id], "missed, it sits in Today")

        controller.perform(.openDatePopover)
        controller.applyPopoverDay(ResolvedDate(date: AppFixtures.date(2026, 10, 1), hasTime: false))
        let after = try XCTUnwrap(controller.store.task(id: task.id))
        XCTAssertEqual(after.dueAt, AppFixtures.date(2026, 10, 1))
        XCTAssertEqual(after.deadline, ResolvedDate(date: AppFixtures.date(2026, 10, 1), hasTime: false),
                       "the deadline moves to the day")
        XCTAssertTrue(controller.store.todayRows().isEmpty, "so it leaves Today until Thursday")
        let row = DateColumn.presentation(for: after, carriedDays: 0, now: controller.store.now,
                                          calendar: controller.store.calendar)
        XCTAssertNotEqual(row.emphasis, .pastDue, "and no longer reads in red")
        XCTAssertNil(row.badge)

        XCTAssertEqual(undo?.undoActionName, "Change Date")
        controller.perform(.undo)
        XCTAssertEqual(controller.store.task(id: task.id), task, "one Cmd-Z brings both back")
        XCTAssertFalse(controller.store.canUndo)
    }

    // MARK: - The field

    func testTheFieldsByFridaySetsADeadlineAndFridayADay() throws {
        let task = AppFixtures.task("essay", dueAt: thursday)
        let controller = makeController(task)

        controller.perform(.openDatePopover)
        controller.applyPopoverPhrase(try XCTUnwrap(controller.popoverPhrase(for: "by friday")))
        var after = try XCTUnwrap(controller.store.task(id: task.id))
        XCTAssertEqual(after.deadline, friday, "by friday is a deadline")
        XCTAssertEqual(after.dueAt, thursday, "and leaves the day to do it")
        XCTAssertNil(controller.datePopoverTaskID)
        controller.perform(.undo)
        XCTAssertEqual(controller.store.task(id: task.id), task, "one undo step")
        XCTAssertFalse(controller.store.canUndo)

        // Undone, its deadline no longer shows it in Today, so the selection moved off it.
        controller.store.selectedTaskID = task.id
        controller.perform(.openDatePopover)
        controller.applyPopoverPhrase(try XCTUnwrap(controller.popoverPhrase(for: "friday")))
        after = try XCTUnwrap(controller.store.task(id: task.id))
        XCTAssertEqual(after.dueAt, friday.date, "friday is the day to do it")
        XCTAssertNil(after.deadline, "and names no deadline")
        controller.perform(.undo)
        XCTAssertEqual(controller.store.task(id: task.id), task, "one undo step")
        XCTAssertFalse(controller.store.canUndo)
    }

    /// The line under the field says the deadline `Return` would leave when a typed day
    /// moves it, by the store's own rule, and `Return` does what it said.
    func testTheLineUnderTheFieldSaysTheDeadlineATypedDayMoves() throws {
        let saturday = AppFixtures.date(2026, 9, 26)
        let threePM = ResolvedDate(date: AppFixtures.date(2026, 9, 25, 15, 0), hasTime: true)
        let cases: [(ResolvedDate, String, String, ResolvedDate)] = [
            (friday, "saturday", "Do Sat · due Sat", ResolvedDate(date: saturday, hasTime: false)),
            (friday, "thursday", "Do Thu", friday),
            (friday, "friday", "Do Fri", friday),
            (friday, "by saturday", "Due Sat", ResolvedDate(date: saturday, hasTime: false)),
            (threePM, "saturday", "Do Sat · due Sat at 3 PM",
             ResolvedDate(date: AppFixtures.date(2026, 9, 26, 15, 0), hasTime: true)),
        ]
        for (deadline, words, sentence, after) in cases {
            let task = withDeadline("essay", deadline: deadline)
            let controller = makeController(task)
            controller.perform(.openDatePopover)
            let phrase = try XCTUnwrap(controller.popoverPhrase(for: words), words)
            // The formatter puts a narrow no-break space before AM and PM.
            XCTAssertEqual(controller.popoverSentence(for: phrase).replacingOccurrences(of: "\u{202F}", with: " "),
                           sentence, words)
            controller.applyPopoverPhrase(phrase)
            XCTAssertEqual(controller.store.task(id: task.id)?.deadline, after, words)
        }

        let controller = makeController(AppFixtures.task("essay"))
        controller.perform(.openDatePopover)
        let phrase = try XCTUnwrap(controller.popoverPhrase(for: "saturday"))
        XCTAssertEqual(controller.popoverSentence(for: phrase), "Do Sat", "no deadline to move")
    }

    func testTheFieldReadsDueAndBeforeAsCaptureDoes() throws {
        let cases: [(String, Date)] = [
            ("due friday", AppFixtures.date(2026, 9, 25)),
            ("before friday", AppFixtures.date(2026, 9, 24)),
        ]
        for (words, deadline) in cases {
            let task = AppFixtures.task("essay")
            let controller = makeController(task)
            controller.perform(.openDatePopover)
            let phrase = try XCTUnwrap(controller.popoverPhrase(for: words))
            XCTAssertTrue(phrase.isDeadline, words)
            controller.applyPopoverPhrase(phrase)
            let after = try XCTUnwrap(controller.store.task(id: task.id))
            XCTAssertEqual(after.deadlineAt, deadline, words)
            XCTAssertNil(after.dueAt, words)
        }
        let controller = makeController(AppFixtures.task("essay"))
        XCTAssertNil(controller.popoverPhrase(for: "chapter 5"), "no date words, nothing to set")
    }

    // MARK: - No Date

    func testNoDateClearsTheDayAndTheDeadlineInOneUndoStep() throws {
        let task = withDeadline("essay", due: thursday, deadline: friday)
        let controller = makeController(task)
        controller.perform(.openDatePopover)
        controller.clearPopoverDates()
        let after = try XCTUnwrap(controller.store.task(id: task.id))
        XCTAssertNil(after.dueAt)
        XCTAssertNil(after.plannedFor)
        XCTAssertNil(after.deadlineAt)
        XCTAssertTrue(after.isUndated)
        XCTAssertNil(controller.datePopoverTaskID)
        XCTAssertEqual(undo?.undoActionName, "Clear Date")

        controller.perform(.undo)
        XCTAssertEqual(controller.store.task(id: task.id), task, "one Cmd-Z brings both back")
        XCTAssertFalse(controller.store.canUndo, "No Date was one undo step")
    }

    func testNoDateOnADeadlineOnlyTaskClearsItAndOnAnUndatedOneRecordsNothing() throws {
        let deadlineOnly = withDeadline("essay", deadline: friday)
        var controller = makeController(deadlineOnly)
        controller.perform(.openDatePopover)
        controller.clearPopoverDates()
        XCTAssertEqual(controller.store.task(id: deadlineOnly.id)?.isUndated, true)
        controller.perform(.undo)
        XCTAssertEqual(controller.store.task(id: deadlineOnly.id), deadlineOnly)

        let undated = AppFixtures.task("call mom")
        controller = makeController(undated)
        controller.perform(.openDatePopover)
        controller.clearPopoverDates()
        XCTAssertFalse(controller.store.canUndo, "nothing to take away records nothing")
        XCTAssertNil(controller.datePopoverTaskID, "but it still closes the popover")
    }

    // MARK: - Sync

    func testEachChangeSendsOnlyWhatChanged() async throws {
        let database = try TaskDatabase.inMemory()
        let store = TaskStore(clock: AppFixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        try await store.load()
        try await store.startSync(SyncReplica(device: SyncDeviceID(rawValue: "mac-a")))
        let controller = AppController(store: store)
        let added = store.add(title: "essay")
        store.selectedTaskID = added.id
        store.focus = .browsing
        try await store.flush()

        func sent(_ change: () throws -> Void) async throws -> Set<SyncField> {
            let before = try database.loadOutbox().count
            // A change before may have taken the row out of Today, and the selection with it.
            store.selectedTaskID = added.id
            controller.perform(.openDatePopover)
            try change()
            try await store.flush()
            return Set(try database.loadOutbox().dropFirst(before).compactMap(\.taskOp).compactMap { op -> SyncField? in
                if case .set(let field, _) = op.action { return field }
                return nil
            })
        }

        let day: Set<SyncField> = [.dueAt, .dueHasTime, .plannedFor]
        let deadline: Set<SyncField> = [.deadlineAt, .deadlineHasTime]
        let preset = try await sent { controller.applyPopoverPreset(.tomorrow) }
        XCTAssertTrue(preset.isSuperset(of: day) && preset.isSubset(of: day.union([.sortKey])), "\(preset)")
        let byFriday = try await sent { controller.applyPopoverPhrase(try XCTUnwrap(controller.popoverPhrase(for: "by friday"))) }
        XCTAssertEqual(byFriday, deadline)
        let both = try await sent { controller.clearPopoverDates() }
        XCTAssertEqual(both, day.union(deadline), "No Date sends the day and the deadline it took away")

        store.setDeadline(added.id, to: friday)
        try await store.flush()
        let deadlineOnly = try await sent { controller.clearPopoverDates() }
        XCTAssertEqual(deadlineOnly, deadline, "with no day, No Date sends only the deadline")
    }

    /// Each preset names the day it lands on, unless that would only repeat its name: no
    /// `Today ... Today` or `Tomorrow ... Tomorrow`, while `This Weekend` and `Next Week`
    /// say which day. On a Friday, This Weekend is tomorrow and says so; on a Sunday, Next
    /// Week is tomorrow.
    func testAPresetNamesItsDayOnlyWhenTheDayIsNotItsName() {
        let calendar = AppFixtures.calendar
        func details(on now: Date) -> [String] {
            let controller = makeController(AppFixtures.task("essay"))
            controller.store.clock = FixedClock(now: now, calendar: calendar)
            return [DateShortcut.today, .tomorrow, .thisWeekend, .nextWeek].map {
                InputDateFormatting.presetDetail(for: $0, on: controller.resolvedDate(for: $0), now: now, calendar: calendar) ?? ""
            }
        }
        XCTAssertEqual(details(on: AppFixtures.now), ["", "", "Sat", "Mon"], "on the pinned Tuesday")
        XCTAssertEqual(details(on: AppFixtures.date(2026, 9, 25, 10))[2], "Tomorrow", "This Weekend on a Friday")
        XCTAssertEqual(details(on: AppFixtures.date(2026, 9, 27, 10))[3], "Tomorrow", "Next Week on a Sunday")
        XCTAssertNil(InputDateFormatting.presetDetail(for: .today, on: nil, now: AppFixtures.now, calendar: calendar))
    }

    // MARK: - What the task has

    func testTheSentenceSaysWhatTheTaskHas() {
        let now = AppFixtures.now
        let calendar = AppFixtures.calendar
        func day(_ month: Int, _ day: Int, _ hour: Int? = nil) -> ResolvedDate {
            ResolvedDate(date: AppFixtures.date(2026, month, day, hour ?? 0), hasTime: hour != nil)
        }
        let cases: [(ResolvedDate?, ResolvedDate?, String)] = [
            (nil, nil, "No date"),
            (day(9, 22), nil, "Do today"),
            (day(9, 23), nil, "Do tomorrow"),
            (nil, day(9, 25), "Due Fri"),
            (day(9, 28), day(9, 25), "Do Mon · due Fri"),
            (day(9, 22), day(9, 23), "Do today · due tomorrow"),
            (nil, day(9, 19), "Was due Sat"),
            (nil, day(9, 21), "Was due yesterday"),
            (day(9, 25, 15), nil, "Do Fri at 3 PM"),
            (nil, day(9, 22, 17), "Due today at 5 PM"),
            (nil, day(9, 22, 9), "Was due today at 9 AM"),
        ]
        for (doDay, deadline, expected) in cases {
            // The formatter puts a narrow no-break space before AM and PM.
            let sentence = DateColumn.sentence(day: doDay, deadline: deadline, now: now, calendar: calendar)
                .replacingOccurrences(of: "\u{202F}", with: " ")
            XCTAssertEqual(sentence, expected)
        }
        let far = DateColumn.sentence(day: day(10, 15), deadline: nil, now: now, calendar: calendar)
        XCTAssertTrue(far.hasPrefix("Do ") && far.contains("15") && far.contains("Oct"), far)
    }

    // MARK: - Moving to another row

    /// SwiftUI can report the popover on one row dismissed after it has opened on the
    /// next, through a binding built while the first was open; that late report must not
    /// close the popover just opened. Found by the slice 3 evidence, whose frames came out
    /// empty after moving from one row's popover to another's.
    func testALateDismissalFromTheRowLeftBehindKeepsThePopoverJustOpened() {
        let first = AppFixtures.task("first", dueAt: thursday)
        let second = AppFixtures.task("second", dueAt: thursday, sortKey: 1)
        let made = AppFixtures.store(tasks: [first, second])
        undo = made.undo
        let controller = AppController(store: made.store)
        func presenter() -> RowPopoverPresenter {
            RowPopoverPresenter(targetID: controller.datePopoverTaskID,
                                open: { controller.requestDatePopover(for: $0) },
                                close: { controller.dismissDatePopover(on: $0) },
                                content: { AnyView(EmptyView()) })
        }

        controller.requestDatePopover(for: first.id)
        let leftBehind = presenter().isPresented(for: first.id)
        controller.requestDatePopover(for: second.id)
        leftBehind.wrappedValue = false
        XCTAssertEqual(controller.datePopoverTaskID, second.id, "the late report closed nothing")
        presenter().isPresented(for: second.id).wrappedValue = false
        XCTAssertNil(controller.datePopoverTaskID, "a dismissal on the row it is open on closes it")

        controller.requestNotes(for: first.id)
        controller.notesDraft = "first's notes"
        controller.closeNotes(on: second.id)
        XCTAssertEqual(controller.notesTaskID, first.id, "the notes box closes only on its own row")
        controller.closeNotes(on: first.id)
        XCTAssertNil(controller.notesTaskID)
        XCTAssertEqual(controller.store.task(id: first.id)?.notes, "first's notes", "and closing saves")
    }

    // MARK: - Menus

    func testTheRowMenuOffersClearDeadlineBesideNoDateAndNoSetDeadline() {
        let task = withDeadline("essay", due: thursday, deadline: friday)
        let controller = makeController(task)
        let menu = controller.rowMenu(for: task)
        XCTAssertEqual(menu.map { $0.map(\.title) }, [
            ["Complete", "Edit Title", "Notes…"],
            ["Today", "Tomorrow", "This Weekend", "Next Week", "No Date", "Clear Deadline", "Choose Date…"],
            ["Delete"],
        ])
        controller.perform(.clearDeadline, onRow: task.id)
        XCTAssertNil(controller.store.task(id: task.id)?.deadlineAt, "the mouse path to take away only a deadline")
        XCTAssertEqual(controller.store.task(id: task.id)?.dueAt, thursday)
    }
}
