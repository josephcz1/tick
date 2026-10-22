import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// The commands, run against a real `TaskStore` on a pinned clock.
///
/// These are as close to a UI test as this package gets without a window: every one of
/// them goes through the same ``AppController`` the menu bar and the key surface use.
@MainActor
final class AppControllerTests: XCTestCase {
    private var undo: UndoManager?

    /// A store, a controller, and one selected task.
    private func makeController(tasks: [TickTask] = []) -> AppController {
        let made = AppFixtures.store(tasks: tasks)
        // `TaskStore.undoManager` is weak, so the test has to hold the manager itself.
        undo = made.undo
        return AppController(store: made.store)
    }

    // MARK: - The rule that matters
    //
    // Typing T, M, W, N, X or D during an inline edit must insert that letter and change
    // nothing else.

    func testSingleLettersDuringAnInlineEditInsertTheLetterAndChangeNothingElse() {
        for letter in ["t", "m", "w", "n", "x", "d"] {
            guard let character = letter.first else { return XCTFail("bad fixture") }

            let controller = makeController(tasks: [AppFixtures.task("write the memo")])
            let store = controller.store
            guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
            store.selectedTaskID = task.id
            store.focus = .browsing
            controller.perform(.beginInlineEdit)
            XCTAssertEqual(store.focus, .editing(taskID: task.id))

            let tasksBefore = store.tasks
            let draftBefore = controller.inlineEditText

            // The key arrives at the app's key surface exactly as it would from AppKit.
            let consumed = controller.handle(.letter(character))

            XCTAssertFalse(consumed, "\(letter) was swallowed instead of being typed")
            // Not consumed means the field inserts it. Model that literally.
            controller.inlineEditText.append(character)

            XCTAssertEqual(store.tasks, tasksBefore, "\(letter) mutated the model")
            XCTAssertEqual(store.focus, .editing(taskID: task.id), "\(letter) moved focus")
            XCTAssertNil(controller.datePopoverTaskID, "\(letter) opened the date popover")
            XCTAssertFalse(store.canUndo, "\(letter) registered an undo entry")
            XCTAssertEqual(controller.inlineEditText, draftBefore + String(character))
        }
    }

    func testUppercaseSingleLettersDuringAnInlineEditAreAlsoInert() {
        for letter in ["T", "M", "W", "N", "X", "D"] {
            guard let character = letter.first else { return XCTFail("bad fixture") }

            let controller = makeController(tasks: [AppFixtures.task("write the memo")])
            let store = controller.store
            guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
            store.selectedTaskID = task.id
            store.focus = .browsing
            controller.perform(.beginInlineEdit)

            let tasksBefore = store.tasks
            XCTAssertFalse(controller.handle(.letter(character, .shift)), "\(letter)")
            XCTAssertEqual(store.tasks, tasksBefore, "\(letter) mutated the model")
        }
    }

    func testATitleTypedEntirelyFromCommandLettersSurvivesTheEdit() {
        let controller = makeController(tasks: [AppFixtures.task("old title")])
        let store = controller.store
        guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
        store.selectedTaskID = task.id
        store.focus = .browsing
        controller.perform(.beginInlineEdit)

        controller.inlineEditText = ""
        for character in "mixed wxdtn" where !controller.handle(.letter(character)) {
            controller.inlineEditText.append(character)
        }
        XCTAssertEqual(controller.inlineEditText, "mixed wxdtn")

        controller.perform(.commitInlineEdit)
        XCTAssertEqual(store.task(id: task.id)?.title, "mixed wxdtn")
        XCTAssertEqual(store.focus, .browsing)
    }

    func testTheSameLettersWorkAgainOnceTheEditEnds() {
        let controller = makeController(tasks: [AppFixtures.task("write the memo")])
        let store = controller.store
        guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
        store.selectedTaskID = task.id
        store.focus = .browsing
        controller.perform(.beginInlineEdit)
        controller.perform(.cancelInlineEdit)
        XCTAssertEqual(store.focus, .browsing)

        XCTAssertTrue(controller.handle(.letter("m")))
        XCTAssertEqual(store.task(id: task.id)?.dueAt, AppFixtures.date(2026, 9, 23))
    }

    // MARK: - Capture

    func testReturnAddsTheParsedTaskAndKeepsFocusInTheField() {
        let controller = makeController()
        controller.store.focus = .capturing
        controller.captureText = "call mom tomorrow at 6"

        XCTAssertTrue(controller.handle(KeyChord(.return)))

        XCTAssertEqual(controller.store.tasks.count, 1)
        XCTAssertEqual(controller.store.tasks.first?.title, "call mom")
        XCTAssertEqual(controller.store.tasks.first?.dueAt, AppFixtures.date(2026, 9, 23, 18, 0))
        XCTAssertEqual(controller.store.tasks.first?.dueHasTime, true)
        XCTAssertEqual(controller.captureText, "")
        XCTAssertEqual(controller.store.focus, .capturing)
    }

    func testOptionReturnAddsTheTextVerbatimWithNoParsing() {
        let controller = makeController()
        controller.store.focus = .capturing
        controller.captureText = "call mom tomorrow at 6"

        XCTAssertTrue(controller.handle(KeyChord(.return, .option)))

        XCTAssertEqual(controller.store.tasks.first?.title, "call mom tomorrow at 6")
        // Verbatim reads no words, so it names no date: it lands in the Inbox.
        XCTAssertNil(controller.store.tasks.first?.dueAt)
        XCTAssertNil(controller.store.tasks.first?.deadlineAt)
        XCTAssertEqual(controller.store.focus, .capturing)
    }

    /// Dates come only from the words, in every list: an undated capture typed with Today
    /// or Scheduled on screen gets no date and lands in the Inbox, not in Today, and is
    /// not selected out of sight; one with a tag lands only in its page.
    func testACaptureWithNoDateGetsNoDateInEveryList() throws {
        for destination in [Destination.today, .inbox, .scheduled] {
            let controller = makeController()
            let store = controller.store
            store.destination = destination
            store.focus = .capturing
            controller.captureText = "read chapter 5"

            XCTAssertTrue(controller.handle(KeyChord(.return)))

            let task = try XCTUnwrap(store.tasks.first)
            XCTAssertEqual(task.title, "read chapter 5")
            XCTAssertNil(task.dueAt, "\(destination)")
            XCTAssertNil(task.plannedFor, "\(destination)")
            XCTAssertNil(task.deadlineAt, "\(destination)")
            XCTAssertNil(store.todayGroup(of: task), "not in Today, from \(destination)")
            XCTAssertEqual(store.openInboxCount, 1, "in the Inbox, from \(destination)")
            XCTAssertEqual(store.selectedTaskID, destination == .inbox ? task.id : nil,
                           "selected only where the list shows it, from \(destination)")

            controller.captureText = "read Dune #reading"
            XCTAssertTrue(controller.handle(KeyChord(.return)))
            let dune = try XCTUnwrap(store.tasks.first { $0.title == "read Dune #reading" })
            XCTAssertNil(dune.dueAt)
            XCTAssertEqual(store.openInboxCount, 1, "a tagged capture is not the Inbox's, from \(destination)")
            store.destination = .page("reading")
            XCTAssertEqual(store.orderedTaskIDs(), [dune.id], "it is only in its page")
        }
    }

    /// The chip says where a capture goes before `Return`: the day or deadline its words
    /// name, else the page its tag files it into, else the Inbox; inside a page, the page.
    func testTheChipSaysWhereACaptureGoes() {
        let controller = makeController(tasks: [AppFixtures.task("essay #school")])
        let store = controller.store
        func chip(_ text: String) -> String {
            controller.captureText = text
            return controller.captureChipText(for: controller.capturePreview)
        }
        for destination in [Destination.today, .inbox, .scheduled] {
            store.destination = destination
            XCTAssertEqual(chip("call mom"), "Inbox", "\(destination)")
            XCTAssertEqual(chip("call mom today"), "Today", "\(destination)")
            XCTAssertEqual(chip("call mom friday"), "Fri", "\(destination)")
            XCTAssertEqual(chip("essay by friday"), "due Fri", "\(destination)")
            XCTAssertEqual(chip("read the syllabus #school"), "School", "\(destination)")
            XCTAssertEqual(chip("pset friday #school"), "Fri", "\(destination)")
        }
        store.destination = .page("school")
        XCTAssertEqual(chip("call mom"), "School")
        XCTAssertEqual(chip("call mom friday"), "School · Fri")
        XCTAssertEqual(chip("essay by friday"), "School · due Fri")
    }

    func testTheParsePreviewResolvesBeforeTheUserCommits() throws {
        let controller = makeController()
        controller.captureText = "ship the deck by friday 3pm"

        let preview = controller.capturePreview
        XCTAssertEqual(preview.title, "ship the deck")
        XCTAssertEqual(preview.deadline, ResolvedDate(date: AppFixtures.date(2026, 9, 25, 15, 0), hasTime: true))
        XCTAssertNil(preview.dueAt, "a deadline is not the day to do it")
        XCTAssertNotNil(preview.matchedRange)
        let day = InputDateFormatting.resolved(try XCTUnwrap(preview.deadline), now: controller.store.now,
                                               calendar: controller.store.calendar)
        XCTAssertEqual(controller.captureChipText(for: preview), "due \(day)")
        // Nothing was committed by previewing.
        XCTAssertTrue(controller.store.tasks.isEmpty)
    }

    func testTheParsePreviewIsEmptyForATitleThatMustNotBeButchered() {
        let controller = makeController()
        for input in ["read chapter 5", "buy 2 tickets", "section 3 review", "pay invoice 5"] {
            controller.captureText = input
            XCTAssertNil(controller.capturePreview.resolved, input)
            XCTAssertEqual(controller.capturePreview.title, input)
        }
    }

    func testEscapeClearsTheFieldAndHandsTheKeyboardToTheList() {
        let controller = makeController()
        controller.store.focus = .capturing
        controller.captureText = "half a thought"

        XCTAssertTrue(controller.handle(KeyChord(.escape)))

        XCTAssertEqual(controller.captureText, "")
        XCTAssertEqual(controller.store.focus, .browsing)
        XCTAssertTrue(controller.store.tasks.isEmpty)
    }

    func testABareLetterWhileBrowsingStartsACaptureWithThatLetter() {
        let controller = makeController()
        controller.store.focus = .browsing

        XCTAssertTrue(controller.handle(.letter("a")))

        XCTAssertEqual(controller.captureText, "a")
        XCTAssertEqual(controller.store.focus, .capturing)
    }

    func testAnEmptyCaptureCommitsNothing() {
        let controller = makeController()
        controller.store.focus = .capturing
        controller.captureText = "   "

        controller.perform(.commitCapture(verbatim: false))

        XCTAssertTrue(controller.store.tasks.isEmpty)
        XCTAssertFalse(controller.canPerform(.commitCapture(verbatim: false)))
    }

    // MARK: - Dates

    func testTheFourPresetsResolveAgainstTheInjectedClock() {
        let controller = makeController()
        XCTAssertEqual(controller.resolvedDate(for: .today), AppFixtures.date(2026, 9, 22))
        XCTAssertEqual(controller.resolvedDate(for: .tomorrow), AppFixtures.date(2026, 9, 23))
        // The coming Saturday and the coming Monday, strictly after today (a Tuesday).
        XCTAssertEqual(controller.resolvedDate(for: .thisWeekend), AppFixtures.date(2026, 9, 26))
        XCTAssertEqual(controller.resolvedDate(for: .nextWeek), AppFixtures.date(2026, 9, 28))
        XCTAssertNil(controller.resolvedDate(for: .clear))
    }

    func testEachDateLetterReschedulesTheSelectedRow() {
        let expected: [(DateShortcut, Date?)] = [
            (.today, AppFixtures.date(2026, 9, 22)),
            (.tomorrow, AppFixtures.date(2026, 9, 23)),
            (.thisWeekend, AppFixtures.date(2026, 9, 26)),
            (.nextWeek, AppFixtures.date(2026, 9, 28)),
            (.clear, nil),
        ]

        for (shortcut, date) in expected {
            let controller = makeController(tasks: [AppFixtures.task("thing", dueAt: AppFixtures.date(2026, 10, 15))])
            let store = controller.store
            guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
            store.selectedTaskID = task.id
            store.focus = .browsing

            XCTAssertTrue(controller.handle(.letter(shortcut.key)), "\(shortcut)")

            let updated = store.task(id: task.id)
            XCTAssertEqual(updated?.dueAt, date, "\(shortcut)")
            XCTAssertEqual(updated?.dueHasTime, false, "\(shortcut)")
            // Every reschedule path resets the carry counter by assigning plannedFor.
            XCTAssertEqual(updated?.plannedFor, date, "\(shortcut)")
            XCTAssertEqual(store.carriedDays(for: updated ?? task), 0, "\(shortcut)")
        }
    }

    func testTheNudgeArrowsMoveByOneDayAndOneWeek() {
        let controller = makeController(tasks: [AppFixtures.task("thing", dueAt: AppFixtures.date(2026, 9, 22))])
        let store = controller.store
        guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
        store.selectedTaskID = task.id
        store.focus = .browsing

        XCTAssertTrue(controller.handle(KeyChord(.rightArrow, .command)))
        XCTAssertEqual(store.task(id: task.id)?.dueAt, AppFixtures.date(2026, 9, 23))

        XCTAssertTrue(controller.handle(KeyChord(.rightArrow, [.command, .shift])))
        XCTAssertEqual(store.task(id: task.id)?.dueAt, AppFixtures.date(2026, 9, 30))

        XCTAssertTrue(controller.handle(KeyChord(.leftArrow, .command)))
        XCTAssertEqual(store.task(id: task.id)?.dueAt, AppFixtures.date(2026, 9, 29))
    }

    func testNudgeIsUnavailableOnATaskWithNoDate() {
        let controller = makeController(tasks: [AppFixtures.task("undated thing")])
        let store = controller.store
        guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
        store.selectedTaskID = task.id
        store.focus = .browsing

        XCTAssertFalse(controller.canPerform(.nudge(days: 1)))
    }

    func testDOpensTheDatePopoverOnTheSelectedRow() {
        let controller = makeController(tasks: [AppFixtures.task("thing")])
        let store = controller.store
        guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
        store.selectedTaskID = task.id
        store.focus = .browsing

        XCTAssertTrue(controller.handle(.letter("d")))
        XCTAssertEqual(controller.datePopoverTaskID, task.id)

        controller.applyPopoverDay(ResolvedDate(date: AppFixtures.date(2026, 12, 25, 9, 0), hasTime: true))
        XCTAssertEqual(store.task(id: task.id)?.dueAt, AppFixtures.date(2026, 12, 25, 9, 0))
        XCTAssertEqual(store.task(id: task.id)?.dueHasTime, true)
        XCTAssertNil(controller.datePopoverTaskID)
    }

    func testTheDateCellOpensThePopoverAndSelectsThatRow() {
        let controller = makeController(tasks: [AppFixtures.task("a"), AppFixtures.task("b", sortKey: 1)])
        let store = controller.store
        guard let second = store.tasks.last else { return XCTFail("missing fixture task") }

        controller.requestDatePopover(for: second.id)

        XCTAssertEqual(store.selectedTaskID, second.id)
        XCTAssertEqual(controller.datePopoverTaskID, second.id)
    }

    // MARK: - Selection and rows

    func testUpAndDownWalkTheListSkippingHeaders() {
        let controller = makeController(tasks: [
            AppFixtures.task("tomorrow", dueAt: AppFixtures.date(2026, 9, 23), sortKey: 0),
            AppFixtures.task("next week", dueAt: AppFixtures.date(2026, 10, 5), sortKey: 0),
            AppFixtures.task("next month", dueAt: AppFixtures.date(2026, 11, 20), sortKey: 0),
        ])
        let store = controller.store
        store.destination = .scheduled
        store.focus = .browsing
        let order = store.orderedTaskIDs()
        XCTAssertEqual(order.count, 3)

        controller.perform(.moveSelection(delta: 1))
        XCTAssertEqual(store.selectedTaskID, order[0])
        controller.perform(.moveSelection(delta: 1))
        XCTAssertEqual(store.selectedTaskID, order[1])
        controller.perform(.moveSelection(delta: 1))
        XCTAssertEqual(store.selectedTaskID, order[2])
        // The ends clamp rather than wrap.
        controller.perform(.moveSelection(delta: 1))
        XCTAssertEqual(store.selectedTaskID, order[2])
        controller.perform(.moveSelection(delta: -1))
        XCTAssertEqual(store.selectedTaskID, order[1])
    }

    func testSpaceTogglesCompletionAndTheRowStaysInItsSection() {
        let controller = makeController(tasks: [AppFixtures.task("thing", dueAt: AppFixtures.date(2026, 9, 22))])
        let store = controller.store
        guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
        store.selectedTaskID = task.id
        store.focus = .browsing

        XCTAssertTrue(controller.handle(KeyChord(.space)))
        XCTAssertEqual(store.task(id: task.id)?.isCompleted, true)
        // Completing does not move the row out of its date section until the boundary.
        XCTAssertEqual(store.section(of: XCTUnwrapped(store.task(id: task.id))), .today)

        XCTAssertTrue(controller.handle(KeyChord(.space)))
        XCTAssertEqual(store.task(id: task.id)?.isCompleted, false)
    }

    func testCommandDeleteRemovesTheRowAndUndoBringsItBack() {
        let controller = makeController(tasks: [AppFixtures.task("a"), AppFixtures.task("b", sortKey: 1)])
        let store = controller.store
        store.destination = .inbox
        guard let first = store.tasks.first else { return XCTFail("missing fixture task") }
        store.selectedTaskID = first.id
        store.focus = .browsing

        XCTAssertTrue(controller.handle(KeyChord(.delete, .command)))
        XCTAssertEqual(store.tasks.count, 1)
        // The cursor stays where the row was.
        XCTAssertEqual(store.selectedTaskID, store.tasks.first?.id)

        store.undo()
        XCTAssertEqual(store.tasks.count, 2)
    }

    func testClearDoneDeletesOnlyTheDoneOnScreenAsOneUndo() throws {
        var doneA = AppFixtures.task("done a", dueAt: AppFixtures.date(2026, 9, 20))
        doneA.completedAt = AppFixtures.date(2026, 9, 20, 12)
        var doneC = AppFixtures.task("done c", dueAt: AppFixtures.date(2026, 9, 21), sortKey: 2)
        doneC.completedAt = AppFixtures.date(2026, 9, 21, 12)
        // Undated: its history is the Inbox's Done, not Today's.
        var doneB = AppFixtures.task("done b", sortKey: 1)
        doneB.completedAt = AppFixtures.date(2026, 9, 21, 9)
        // Completed today: still dimmed in Today, not yet in Done, so it stays.
        var finishedToday = AppFixtures.task("finished today", dueAt: AppFixtures.date(2026, 9, 22))
        finishedToday.completedAt = AppFixtures.date(2026, 9, 22, 9)
        let open = AppFixtures.task("open", dueAt: AppFixtures.date(2026, 9, 22), sortKey: 1)
        let controller = makeController(tasks: [doneA, doneB, doneC, finishedToday, open])
        let store = controller.store
        store.selectedTaskID = doneA.id
        store.focus = .browsing
        XCTAssertEqual(Set(store.todayDoneRows().map(\.id)), [doneA.id, doneC.id])
        XCTAssertTrue(controller.canPerform(.clearDone))

        controller.perform(.clearDone)

        XCTAssertEqual(Set(store.tasks.map(\.id)), [doneB.id, finishedToday.id, open.id], "Today's Done only")
        XCTAssertNil(store.selectedTaskID, "the selection went with its row")
        XCTAssertFalse(controller.canPerform(.clearDone), "nothing left to clear in Today")

        controller.perform(.show(.inbox))
        XCTAssertTrue(controller.canPerform(.clearDone), "the Inbox's Done clears as well")
        controller.perform(.clearDone)
        XCTAssertEqual(Set(store.tasks.map(\.id)), [finishedToday.id, open.id])
        XCTAssertFalse(controller.canPerform(.clearDone))

        store.undo()
        XCTAssertEqual(store.task(id: doneB.id), doneB, "one Cmd-Z brings back the Inbox's")
        XCTAssertNil(store.task(id: doneA.id), "and only the Inbox's")
        store.undo()
        XCTAssertEqual(store.task(id: doneA.id), doneA, "one Cmd-Z brings back both of Today's")
        XCTAssertEqual(store.task(id: doneC.id), doneC)
    }

    func testClearDoneEndsAnInlineEditOnARowItDeletes() throws {
        var done = AppFixtures.task("done", dueAt: AppFixtures.date(2026, 9, 21))
        done.completedAt = AppFixtures.date(2026, 9, 21, 9)
        let controller = makeController(tasks: [done])
        controller.beginInlineEdit(for: done.id)
        XCTAssertEqual(controller.store.focus, .editing(taskID: done.id))

        controller.perform(.clearDone)

        XCTAssertTrue(controller.store.tasks.isEmpty)
        XCTAssertEqual(controller.store.focus, .browsing)
    }

    func testRightClickDeleteRemovesThatRowFromAnyFocus() throws {
        let controller = makeController(tasks: [AppFixtures.task("a"), AppFixtures.task("b", sortKey: 1)])
        let store = controller.store
        let second = try XCTUnwrap(store.tasks.first { $0.title == "b" })
        // The capture bar owns the keyboard, as it does right after adding a task.
        store.focus = .capturing
        controller.captureText = "half typed"

        controller.deleteTask(second.id)

        XCTAssertEqual(store.tasks.map(\.title), ["a"])
        XCTAssertEqual(store.focus, .browsing)
        XCTAssertEqual(controller.captureText, "half typed", "deleting a row leaves the draft alone")
        store.undo()
        XCTAssertEqual(store.tasks.count, 2)
    }

    func testCommandUpAndDownReorderWithinASection() {
        let controller = makeController(tasks: [
            AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 22), sortKey: 0),
            AppFixtures.task("b", dueAt: AppFixtures.date(2026, 9, 22), sortKey: 1024),
        ])
        let store = controller.store
        guard let second = store.tasks.last else { return XCTFail("missing fixture task") }
        store.selectedTaskID = second.id
        store.focus = .browsing

        XCTAssertTrue(controller.handle(KeyChord(.upArrow, .command)))

        XCTAssertEqual(store.tasks(in: .today).map(\.title), ["b", "a"])
        // A pure reorder never touches the date.
        XCTAssertEqual(store.task(id: second.id)?.dueAt, AppFixtures.date(2026, 9, 22))
    }

    func testCommandDownAcrossASectionEdgeRedatesTheRow() {
        let controller = makeController(tasks: [
            AppFixtures.task("only tomorrow row", dueAt: AppFixtures.date(2026, 9, 23)),
        ])
        let store = controller.store
        store.destination = .scheduled
        guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
        store.selectedTaskID = task.id
        store.focus = .browsing

        XCTAssertTrue(controller.handle(KeyChord(.downArrow, .command)))

        XCTAssertEqual(store.task(id: task.id)?.dueAt, AppFixtures.date(2026, 9, 24), "into the next day, empty or not")
        XCTAssertEqual(store.section(of: XCTUnwrapped(store.task(id: task.id))), .next7)
    }

    func testCommandDownAtTheBottomOfTodayStaysInToday() {
        let controller = makeController(tasks: [
            AppFixtures.task("only today row", dueAt: AppFixtures.date(2026, 9, 22)),
        ])
        let store = controller.store
        guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
        store.selectedTaskID = task.id
        store.focus = .browsing

        controller.perform(.moveWithinSection(delta: 1))

        XCTAssertEqual(store.task(id: task.id)?.dueAt, AppFixtures.date(2026, 9, 22), "nothing below Today to move into")
    }

    // MARK: - Inline edit

    func testUndatedInlineEditKeepsExistingSchedule() throws {
        for date in [nil, AppFixtures.date(2026, 9, 25, 15)] {
            let original = AppFixtures.task("original", dueAt: date, hasTime: date != nil)
            let controller = makeController(tasks: [original])
            controller.beginInlineEdit(for: original.id)
            controller.inlineEditText = "read chapter 5"
            XCTAssertTrue(controller.handle(KeyChord(.return)))
            let edited = try XCTUnwrap(controller.store.task(id: original.id))
            XCTAssertEqual(edited.title, "read chapter 5")
            XCTAssertEqual(edited.dueAt, original.dueAt)
            XCTAssertEqual(edited.dueHasTime, original.dueHasTime)
            XCTAssertEqual(edited.plannedFor, original.plannedFor)
        }
    }

    func testRowDeleteCommitsAnotherRowsInlineEditFirst() throws {
        let original = AppFixtures.task("original")
        let target = AppFixtures.task("delete me", sortKey: 1)
        let controller = makeController(tasks: [original, target])
        controller.beginInlineEdit(for: original.id)
        controller.inlineEditText = "typed draft"
        controller.deleteTask(target.id)
        XCTAssertEqual(controller.store.focus, .browsing)
        XCTAssertFalse(controller.store.isInteracting)
        XCTAssertEqual(controller.store.task(id: original.id)?.title, "typed draft")
        XCTAssertNil(controller.store.task(id: target.id))
        XCTAssertTrue(controller.handle(KeyChord(.character("z"), .command)))
        XCTAssertEqual(controller.store.task(id: target.id), target)
        XCTAssertEqual(controller.store.task(id: original.id)?.title, "typed draft")
    }

    func testReturnBeginsAnInlineEditSeededWithTheCurrentTitle() {
        let controller = makeController(tasks: [AppFixtures.task("write the memo")])
        let store = controller.store
        guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
        store.selectedTaskID = task.id
        store.focus = .browsing

        XCTAssertTrue(controller.handle(KeyChord(.return)))

        XCTAssertEqual(store.focus, .editing(taskID: task.id))
        XCTAssertEqual(controller.inlineEditText, "write the memo")
        // A day roll arriving now would be deferred rather than yanking the row away.
        XCTAssertTrue(store.isInteracting)
    }

    func testCommittingAnInlineEditRerunsTheParser() {
        let controller = makeController(tasks: [AppFixtures.task("write the memo")])
        let store = controller.store
        guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
        store.selectedTaskID = task.id
        store.focus = .browsing
        controller.perform(.beginInlineEdit)

        controller.inlineEditText = "write the memo on friday 3pm"
        XCTAssertTrue(controller.handle(KeyChord(.return)))

        XCTAssertEqual(store.task(id: task.id)?.title, "write the memo")
        XCTAssertEqual(store.task(id: task.id)?.dueAt, AppFixtures.date(2026, 9, 25, 15, 0))
        XCTAssertEqual(store.focus, .browsing)
        XCTAssertFalse(store.isInteracting)
    }

    func testCancellingAnInlineEditChangesNothing() {
        let controller = makeController(tasks: [AppFixtures.task("write the memo")])
        let store = controller.store
        guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
        store.selectedTaskID = task.id
        store.focus = .browsing
        controller.perform(.beginInlineEdit)
        let before = store.tasks

        controller.inlineEditText = "something else entirely"
        XCTAssertTrue(controller.handle(KeyChord(.escape)))

        XCTAssertEqual(store.tasks, before)
        XCTAssertEqual(store.focus, .browsing)
        XCTAssertFalse(store.isInteracting)
    }

    // MARK: - Filter and undo

    func testCommandFOpensTheSearchAndEscapeClearsItThenClosesIt() {
        let controller = makeController(tasks: [AppFixtures.task("alpha"), AppFixtures.task("beta", sortKey: 1)])
        let store = controller.store
        store.focus = .browsing

        XCTAssertTrue(controller.handle(.letter("f", .command)))
        XCTAssertTrue(controller.isFilterActive)
        XCTAssertEqual(store.focus, .capturing)

        store.filterText = "alp"
        XCTAssertEqual(store.orderedTaskIDs().count, 1)

        store.focus = .browsing
        XCTAssertTrue(controller.handle(KeyChord(.escape)))
        XCTAssertTrue(controller.isFilterActive, "the first Esc clears the text")
        XCTAssertEqual(store.filterText, "")
        XCTAssertTrue(controller.handle(KeyChord(.escape)))
        XCTAssertFalse(controller.isFilterActive, "the second closes the search")
    }

    /// `Return` in the search field hands the results the keyboard, so the arrows walk
    /// them, and keeps the search; it searches every list, whatever is on screen.
    func testReturnInTheSearchHandsTheResultsTheKeyboard() {
        let today = AppFixtures.task("essay outline", dueAt: AppFixtures.date(2026, 9, 22))
        let later = AppFixtures.task("history essay", dueAt: AppFixtures.date(2026, 10, 9))
        let controller = makeController(tasks: [today, later])
        let store = controller.store
        controller.perform(.show(.scheduled))
        controller.perform(.beginFilter)
        store.filterText = "essay"

        controller.focusSearchResults()

        XCTAssertEqual(store.focus, .browsing)
        XCTAssertTrue(controller.isFilterActive)
        XCTAssertEqual(store.orderedTaskIDs(), [today.id, later.id], "Today's match is found from Scheduled")
        XCTAssertEqual(store.selectedTaskID, today.id)
        XCTAssertTrue(controller.handle(KeyChord(.downArrow)))
        XCTAssertEqual(store.selectedTaskID, later.id)
    }

    func testUndoAndRedoAreGatedOnTheUndoManager() {
        let controller = makeController()
        XCTAssertFalse(controller.canPerform(.undo))
        XCTAssertFalse(controller.canPerform(.redo))

        controller.store.focus = .capturing
        controller.captureText = "a thought"
        controller.perform(.commitCapture(verbatim: true))
        XCTAssertTrue(controller.canPerform(.undo))

        controller.perform(.undo)
        XCTAssertTrue(controller.store.tasks.isEmpty)
        XCTAssertTrue(controller.canPerform(.redo))

        controller.perform(.redo)
        XCTAssertEqual(controller.store.tasks.count, 1)
    }

    func testTheFirstInteractionDismissesTheAwayFooter() {
        let controller = makeController(tasks: [AppFixtures.task("carried", dueAt: AppFixtures.date(2026, 9, 10))])
        let store = controller.store
        store.lastSeenAt = AppFixtures.date(2026, 9, 10, 10, 0)
        store.rollDayForwardIfNeeded()
        XCTAssertNotNil(store.awaySummary)

        guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
        store.selectedTaskID = task.id
        store.focus = .browsing
        controller.perform(.toggleComplete)

        XCTAssertNil(store.awaySummary)
    }

    // MARK: - Cmd-Up and Cmd-Down under a filter

    /// Search results come from every list in an order nobody made by hand, so `Cmd-Up` and
    /// `Cmd-Down` do nothing there: the edge branch of the command is a `Reschedule`, a
    /// date change nobody asked for.
    func testCommandDownWhileSearchingNeitherMovesNorRedatesTheRow() {
        let today = AppFixtures.date(2026, 9, 22)
        let rows = ["one", "two", "three", "four"].enumerated().map { index, title in
            AppFixtures.task(title, dueAt: today, sortKey: Double(index) * 1024)
        }
        let controller = makeController(tasks: rows)
        let store = controller.store

        // Cmd-F, a filter that matches one row, then a click on it: the filter stays.
        controller.perform(.beginFilter)
        store.filterText = "two"
        store.selectedTaskID = rows[1].id
        controller.setFocus(.browsing)
        XCTAssertEqual(store.tasks(in: .today).map(\.title), ["two"])

        XCTAssertFalse(controller.handle(KeyChord(.downArrow, .command)))

        let moved = XCTUnwrapped(store.task(id: rows[1].id))
        XCTAssertEqual(moved.dueAt, today, "a search artifact rescheduled the row")
        XCTAssertEqual(store.rows(in: .today).map(\.title), ["one", "two", "three", "four"])
    }

    // MARK: - Undo belongs to whatever is being typed

    /// An enabled menu item's key equivalent is matched before the focused field editor
    /// sees the key, so leaving Undo enabled while the user types means `Cmd-Z` deletes
    /// the last task instead of the last typo.
    func testCommandZWhileTypingInTheCaptureBarIsNotTheAppsUndo() {
        let controller = makeController()
        controller.store.focus = .capturing
        controller.captureText = "call mom tomorrow"
        controller.perform(.commitCapture(verbatim: false))
        XCTAssertEqual(controller.store.tasks.count, 1)

        controller.captureText = "buy mi"

        XCTAssertFalse(controller.canPerform(.undo), "the menu item would eat the key")
        XCTAssertFalse(controller.handle(KeyChord(.character("z"), .command)), "the key was swallowed")
        XCTAssertEqual(controller.store.tasks.count, 1, "the typo undo deleted a task")
        XCTAssertEqual(controller.captureText, "buy mi")
    }

    func testCommandZWithAnEmptyCaptureBarIsTheAppsUndo() {
        let controller = makeController()
        controller.store.focus = .capturing
        controller.captureText = "call mom tomorrow"
        controller.perform(.commitCapture(verbatim: false))

        XCTAssertTrue(controller.captureText.isEmpty)
        XCTAssertTrue(controller.canPerform(.undo), "there is no text to undo, so the history is the meaning")
        XCTAssertTrue(controller.handle(KeyChord(.character("z"), .command)))
        XCTAssertTrue(controller.store.tasks.isEmpty)
    }

    func testCommandZDuringAnInlineEditIsNotTheAppsUndo() {
        let controller = makeController(tasks: [AppFixtures.task("write the memo")])
        let store = controller.store
        guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
        store.selectedTaskID = task.id
        store.focus = .browsing
        controller.perform(.toggleComplete)
        XCTAssertTrue(store.canUndo)

        controller.perform(.beginInlineEdit)

        XCTAssertFalse(controller.canPerform(.undo))
        XCTAssertFalse(controller.canPerform(.redo))
        XCTAssertFalse(controller.handle(KeyChord(.character("z"), .command)), "the key was swallowed")
        XCTAssertEqual(store.focus, .editing(taskID: task.id))
        XCTAssertTrue(store.task(id: task.id)?.isCompleted ?? false, "undo ran while the title was being typed")
    }

    // MARK: - The Date menu's forced roll

    /// `Date ▸ Roll Day Forward` forces the roll, but it is still not a reason to yank a
    /// row out from under an open inline edit.
    func testTheMenusForcedRollIsDeferredUntilAnOpenEditEnds() {
        let overdue = AppFixtures.task("overdue", dueAt: AppFixtures.date(2026, 9, 19))
        let controller = makeController(tasks: [overdue])
        let store = controller.store
        store.selectedTaskID = overdue.id
        store.focus = .browsing
        controller.perform(.beginInlineEdit)

        controller.perform(.rollDayForward)

        XCTAssertTrue(store.hasPendingRoll, "the roll ran under the open editor")
        XCTAssertEqual(store.task(id: overdue.id)?.dueAt, AppFixtures.date(2026, 9, 19))

        controller.perform(.cancelInlineEdit)

        XCTAssertFalse(store.hasPendingRoll)
        XCTAssertEqual(store.task(id: overdue.id)?.dueAt, AppFixtures.date(2026, 9, 22))
    }

    // MARK: - The row's right-click menu

    /// Every mutating item in the row menu, run while the capture bar holds a half-typed
    /// draft: the row is selected, the list takes the keyboard, the draft survives, and
    /// one undo reverses the command.
    func testRowMenuCommandsFromCapturingKeepTheDraftAndUndoInOneStep() throws {
        let actions: [AppAction] = [
            .toggleComplete,
            .schedule(.today),
            .schedule(.tomorrow),
            .schedule(.thisWeekend),
            .schedule(.nextWeek),
            .schedule(.clear),
            .deleteSelection,
        ]
        for action in actions {
            let first = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 22))
            let target = AppFixtures.task("b", dueAt: AppFixtures.date(2026, 10, 15), sortKey: 1)
            let controller = makeController(tasks: [first, target])
            let store = controller.store
            store.selectedTaskID = first.id
            store.focus = .capturing
            controller.captureText = "half typed"

            controller.perform(action, onRow: target.id)

            XCTAssertNotEqual(store.task(id: target.id), target, "\(action) changed nothing")
            XCTAssertEqual(store.task(id: first.id), first, "\(action)")
            XCTAssertEqual(store.focus, .browsing, "\(action)")
            XCTAssertEqual(controller.captureText, "half typed", "\(action) cleared the draft")
            if action != .deleteSelection {
                XCTAssertEqual(store.selectedTaskID, target.id, "\(action)")
            }

            XCTAssertTrue(controller.handle(KeyChord(.character("z"), .command)), "\(action)")
            XCTAssertEqual(store.task(id: target.id), target, "\(action)")
            XCTAssertFalse(store.canUndo, "\(action) left more than one undo entry")
        }
    }

    /// The same items with another row mid inline edit: the edit is committed, as
    /// clicking away from it commits, and the day-roll interaction it held is released.
    /// The commit and the menu item are two undo entries, newest first.
    func testRowMenuCommandsCommitAnotherRowsInlineEditAsItsOwnUndoEntry() throws {
        let actions: [AppAction] = [.toggleComplete, .schedule(.nextWeek), .schedule(.clear), .deleteSelection]
        for action in actions {
            let editing = AppFixtures.task("original")
            let target = AppFixtures.task("b", dueAt: AppFixtures.date(2026, 10, 15), sortKey: 1)
            let controller = makeController(tasks: [editing, target])
            let store = controller.store
            controller.captureText = "draft"
            controller.beginInlineEdit(for: editing.id)
            controller.inlineEditText = "typed title tomorrow"

            controller.perform(action, onRow: target.id)

            XCTAssertEqual(store.focus, .browsing, "\(action)")
            XCTAssertFalse(store.isInteracting, "\(action)")
            let edited = try XCTUnwrap(store.task(id: editing.id), "\(action)")
            XCTAssertEqual(edited.title, "typed title", "\(action) threw the typed title away")
            XCTAssertEqual(edited.dueAt, AppFixtures.date(2026, 9, 23), "\(action) skipped the title's date")
            XCTAssertNotEqual(store.task(id: target.id), target, "\(action) changed nothing")
            XCTAssertEqual(controller.captureText, "draft", "\(action)")

            // First Cmd-Z: the menu item.
            XCTAssertTrue(controller.handle(KeyChord(.character("z"), .command)), "\(action)")
            XCTAssertEqual(store.task(id: target.id), target, "\(action)")
            XCTAssertEqual(store.task(id: editing.id)?.title, "typed title", "\(action) undid the title with the menu item")
            // Second Cmd-Z: the title.
            XCTAssertTrue(controller.handle(KeyChord(.character("z"), .command)), "\(action)")
            XCTAssertEqual(store.task(id: editing.id), editing, "\(action)")
            XCTAssertFalse(store.canUndo, "\(action) left more than two undo entries")
        }
    }

    /// The app's undo manager groups by event, so one click would file the commit and
    /// the menu item under a single `Cmd-Z` - and undoing a Delete would quietly take the
    /// typed title with it. The two must stay separate there too.
    func testRowMenuCommitAndItsCommandStaySeparateUnderAGroupingByEventUndoManager() async throws {
        let editing = AppFixtures.task("original")
        let target = AppFixtures.task("b", sortKey: 1)
        let made = AppFixtures.store(tasks: [editing, target])
        let manager = UndoManager()
        manager.groupsByEvent = true
        made.store.undoManager = manager
        undo = manager
        let controller = AppController(store: made.store)
        let store = controller.store
        controller.beginInlineEdit(for: editing.id)
        controller.inlineEditText = "typed title"

        // The click, in one run-loop pass. The manager opens its event group on the first
        // registration and closes it when the pass ends, as it does in the app.
        controller.deleteTask(target.id)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(manager.groupingLevel, 0, "the run loop closed the event group")

        XCTAssertEqual(manager.undoActionName, "Delete Task")
        manager.undo()
        XCTAssertEqual(store.task(id: target.id), target)
        XCTAssertEqual(store.task(id: editing.id)?.title, "typed title", "undoing Delete also undid the title")
        manager.undo()
        XCTAssertEqual(store.task(id: editing.id), editing)
        XCTAssertFalse(manager.canUndo)
    }

    /// A menu item on the row being edited commits that row's title first too.
    func testRowMenuCommandOnTheRowBeingEditedCommitsItFirst() throws {
        let editing = AppFixtures.task("original")
        let controller = makeController(tasks: [editing])
        let store = controller.store
        controller.beginInlineEdit(for: editing.id)
        controller.inlineEditText = "typed title"

        controller.perform(.toggleComplete, onRow: editing.id)

        let task = try XCTUnwrap(store.task(id: editing.id))
        XCTAssertEqual(task.title, "typed title")
        XCTAssertNotNil(task.completedAt)
        XCTAssertEqual(store.focus, .browsing)
        store.undo()
        XCTAssertNil(store.task(id: editing.id)?.completedAt)
        XCTAssertEqual(store.task(id: editing.id)?.title, "typed title")
        store.undo()
        XCTAssertEqual(store.task(id: editing.id), editing)
    }

    /// Edit Title on the row already being edited: the user is already there. Nothing
    /// is committed, and the draft and caret stay as they were.
    func testRowMenuEditTitleOnTheRowBeingEditedKeepsEditing() {
        let editing = AppFixtures.task("original")
        let controller = makeController(tasks: [editing])
        let store = controller.store
        controller.beginInlineEdit(for: editing.id)
        controller.inlineEditText = "half typed"

        controller.perform(.beginInlineEdit, onRow: editing.id)

        XCTAssertEqual(store.focus, .editing(taskID: editing.id))
        XCTAssertEqual(controller.inlineEditText, "half typed")
        XCTAssertEqual(store.task(id: editing.id), editing)
        XCTAssertTrue(store.isInteracting)
        XCTAssertFalse(store.canUndo)
    }

    func testRowMenuEditTitleFromCapturingEditsThatRowAndKeepsTheDraft() {
        let first = AppFixtures.task("a")
        let target = AppFixtures.task("write the memo", sortKey: 1)
        let controller = makeController(tasks: [first, target])
        let store = controller.store
        store.focus = .capturing
        controller.captureText = "half typed"

        controller.perform(.beginInlineEdit, onRow: target.id)

        XCTAssertEqual(store.selectedTaskID, target.id)
        XCTAssertEqual(store.focus, .editing(taskID: target.id))
        XCTAssertEqual(controller.inlineEditText, "write the memo")
        XCTAssertEqual(controller.captureText, "half typed")
        XCTAssertFalse(store.canUndo, "starting an edit is not an undoable change")
    }

    func testRowMenuEditTitleCommitsAnOpenEditAndMovesToThatRow() {
        let editing = AppFixtures.task("original")
        let target = AppFixtures.task("target", sortKey: 1)
        let controller = makeController(tasks: [editing, target])
        let store = controller.store
        controller.beginInlineEdit(for: editing.id)
        controller.inlineEditText = "typed title"

        controller.perform(.beginInlineEdit, onRow: target.id)

        XCTAssertEqual(store.focus, .editing(taskID: target.id))
        XCTAssertEqual(controller.inlineEditText, "target")
        XCTAssertEqual(store.task(id: editing.id)?.title, "typed title")
        // One interaction for the new edit, not two stacked ones.
        XCTAssertTrue(store.isInteracting)
        controller.perform(.cancelInlineEdit)
        XCTAssertFalse(store.isInteracting)
        store.undo()
        XCTAssertEqual(store.task(id: editing.id), editing, "the commit is the only undo entry")
        XCTAssertFalse(store.canUndo)
    }

    func testRowMenuChooseDateOpensThePopoverOnThatRowFromAnyFocus() {
        let editing = AppFixtures.task("original")
        let target = AppFixtures.task("target", sortKey: 1)

        let fromCapture = makeController(tasks: [editing, target])
        fromCapture.store.focus = .capturing
        fromCapture.captureText = "half typed"
        fromCapture.perform(.openDatePopover, onRow: target.id)
        XCTAssertEqual(fromCapture.datePopoverTaskID, target.id)
        XCTAssertEqual(fromCapture.store.selectedTaskID, target.id)
        XCTAssertEqual(fromCapture.store.focus, .browsing)
        XCTAssertEqual(fromCapture.captureText, "half typed")

        let fromEdit = makeController(tasks: [editing, target])
        fromEdit.beginInlineEdit(for: editing.id)
        fromEdit.perform(.openDatePopover, onRow: target.id)
        XCTAssertEqual(fromEdit.datePopoverTaskID, target.id)
        XCTAssertEqual(fromEdit.store.focus, .browsing)
        XCTAssertFalse(fromEdit.store.isInteracting)
        XCTAssertEqual(fromEdit.store.task(id: editing.id), editing)
    }

    /// A stale menu item arriving while the popover is open changes nothing at all -
    /// not even the selection or the focus the preamble would otherwise settle.
    func testRowMenuIsRefusedWholesaleWhileThePopoverIsOpen() {
        let first = AppFixtures.task("a")
        let target = AppFixtures.task("b", sortKey: 1)
        let controller = makeController(tasks: [first, target])
        let store = controller.store
        controller.requestDatePopover(for: first.id)
        store.focus = .capturing

        controller.perform(.toggleComplete, onRow: target.id)

        XCTAssertEqual(store.selectedTaskID, first.id)
        XCTAssertEqual(store.focus, .capturing)
        XCTAssertEqual(store.task(id: target.id), target)
    }

    func testTheRowMenuOffersEveryRowCommandAndNamesItsKey() {
        let open = AppFixtures.task("open", dueAt: AppFixtures.date(2026, 9, 22))
        let controller = makeController(tasks: [open])
        let calendar = controller.store.calendar
        let now = controller.store.now
        func day(_ date: Date) -> String { InputDateFormatting.day(date, now: now, calendar: calendar) }

        let menu = controller.rowMenu(for: open)

        XCTAssertEqual(menu.map { $0.map(\.title) }, [
            ["Complete", "Edit Title", "Notes…"],
            ["Today", "Tomorrow", "This Weekend", "Next Week", "No Date", "Choose Date…"],
            ["Delete"],
        ])
        // The day goes in the quiet subtitle, and only where it adds something.
        XCTAssertEqual(menu[1].map(\.detail), [
            nil, nil, day(AppFixtures.date(2026, 9, 26)), day(AppFixtures.date(2026, 9, 28)), nil, nil,
        ])
        XCTAssertEqual(menu.flatMap { $0 }.map { $0.key?.capLabel }, [
            nil, nil, "⌘I", "T", "M", "W", "N", "X", "D", "⌘⌫",
        ])
        // Every key the menu shows is the key the list answers to for that same action.
        for item in menu.flatMap({ $0 }) {
            guard let key = item.key else { continue }
            XCTAssertEqual(
                KeyRouter.action(for: key, in: .browsing, hasSelection: true),
                item.action,
                item.title
            )
        }
        XCTAssertEqual(menu.map { $0.map(\.action) }, [
            [.toggleComplete, .beginInlineEdit, .openNotes],
            [.schedule(.today), .schedule(.tomorrow), .schedule(.thisWeekend), .schedule(.nextWeek),
             .schedule(.clear), .openDatePopover],
            [.deleteSelection],
        ])
        XCTAssertEqual(menu.flatMap { $0 }.filter(\.isDestructive).map(\.action), [.deleteSelection])
    }

    func testTheRowMenuSaysReopenOnACompletedRowAndHidesNoDateOnAnUndatedRow() {
        var done = AppFixtures.task("done")
        done.completedAt = AppFixtures.date(2026, 9, 22, 9)
        let controller = makeController(tasks: [done])

        let menu = controller.rowMenu(for: done)
        let actions = menu.flatMap { $0 }.map(\.action)

        XCTAssertEqual(menu.first?.first?.title, "Reopen")
        XCTAssertEqual(menu.first?.first?.symbol, "circle")
        XCTAssertFalse(actions.contains(.schedule(.clear)), "clearing an undated row's date does nothing")
        XCTAssertTrue(actions.contains(.schedule(.today)))
        XCTAssertTrue(actions.contains(.openDatePopover))

        controller.perform(.toggleComplete, onRow: done.id)
        XCTAssertEqual(controller.store.task(id: done.id)?.isCompleted, false)
    }

    // MARK: - Notes

    func testCommandIOpensTheNotesBoxSeededWithTheTasksNotes() {
        var task = AppFixtures.task("email Dieter")
        task.notes = "dieter@example.com"
        let controller = makeController(tasks: [task])
        let store = controller.store
        store.selectedTaskID = task.id
        store.focus = .browsing

        XCTAssertTrue(controller.handle(.letter("i", .command)))

        XCTAssertEqual(controller.notesTaskID, task.id)
        XCTAssertEqual(controller.notesDraft, "dieter@example.com")
    }

    func testCommandIIsNotANotesCommandWhileTyping() {
        let task = AppFixtures.task("email Dieter")
        let controller = makeController(tasks: [task])
        let store = controller.store
        store.selectedTaskID = task.id

        for mode: FocusMode in [.capturing, .editing(taskID: task.id)] {
            store.focus = mode
            XCTAssertFalse(controller.handle(.letter("i", .command)), "\(mode)")
            XCTAssertNil(controller.notesTaskID)
        }
    }

    func testClosingTheNotesBoxSavesItAsOneUndoStep() {
        let task = AppFixtures.task("math pset")
        let controller = makeController(tasks: [task])
        let store = controller.store
        store.selectedTaskID = task.id
        store.focus = .browsing

        controller.perform(.openNotes)
        controller.notesDraft = "https://canvas.example.edu/pset3"
        XCTAssertNil(store.task(id: task.id)?.notes, "nothing is written while the box is open")
        controller.closeNotes()

        XCTAssertNil(controller.notesTaskID)
        XCTAssertEqual(store.task(id: task.id)?.notes, "https://canvas.example.edu/pset3")
        XCTAssertEqual(undo?.undoActionName, "Edit Notes")

        controller.perform(.undo)
        XCTAssertNil(store.task(id: task.id)?.notes)
        XCTAssertEqual(store.task(id: task.id)?.title, "math pset")
    }

    func testClosingTheNotesBoxUnchangedRecordsNothing() {
        var task = AppFixtures.task("math pset")
        task.notes = "chapter 4"
        let controller = makeController(tasks: [task])
        let store = controller.store
        store.selectedTaskID = task.id
        store.focus = .browsing

        controller.perform(.openNotes)
        controller.closeNotes()

        XCTAssertEqual(store.task(id: task.id), task)
        XCTAssertFalse(store.canUndo)
    }

    /// While the box is open it owns the keyboard: a letter typed there must not reach the
    /// list as a date command, and `Cmd-Z` belongs to the text.
    func testTheOpenNotesBoxBlocksListCommands() {
        let task = AppFixtures.task("math pset", dueAt: AppFixtures.date(2026, 9, 22))
        let controller = makeController(tasks: [task])
        let store = controller.store
        store.selectedTaskID = task.id
        store.focus = .browsing
        controller.perform(.openNotes)

        XCTAssertFalse(controller.handle(.letter("t")))
        XCTAssertFalse(controller.handle(.letter("z", .command)))
        XCTAssertFalse(controller.canPerform(.deleteSelection))
        XCTAssertFalse(controller.canPerform(.showShortcutSheet))
        XCTAssertEqual(store.task(id: task.id), task)
    }

    func testQuickCaptureSavesAnOpenNotesBox() {
        let task = AppFixtures.task("email Dieter")
        let controller = makeController(tasks: [task])
        let store = controller.store
        store.selectedTaskID = task.id
        store.focus = .browsing
        controller.perform(.openNotes)
        controller.notesDraft = "re: lab position"

        controller.summonCapture()

        XCTAssertNil(controller.notesTaskID)
        XCTAssertEqual(store.task(id: task.id)?.notes, "re: lab position")
        XCTAssertEqual(store.focus, .capturing)
    }

    /// The note icon's click path: selects the row, and commits an open title edit the
    /// way every other row click does, as its own undo step.
    func testClickingTheNoteIconCommitsAnOpenEditAndSelectsTheRow() {
        let editing = AppFixtures.task("stats pset")
        let target = AppFixtures.task("math pset", sortKey: 1)
        let controller = makeController(tasks: [editing, target])
        let store = controller.store
        controller.beginInlineEdit(for: editing.id)
        controller.inlineEditText = "stats pset 4"

        controller.requestNotes(for: target.id)

        XCTAssertEqual(store.task(id: editing.id)?.title, "stats pset 4")
        XCTAssertEqual(store.focus, .browsing)
        XCTAssertEqual(store.selectedTaskID, target.id)
        XCTAssertEqual(controller.notesTaskID, target.id)
    }

    func testTheDatePopoverAndTheNotesBoxCloseEachOther() {
        let a = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 22))
        let b = AppFixtures.task("b", dueAt: AppFixtures.date(2026, 9, 22), sortKey: 1)
        let controller = makeController(tasks: [a, b])
        let store = controller.store
        store.focus = .browsing

        controller.requestNotes(for: a.id)
        controller.notesDraft = "saved on the way out"
        controller.requestDatePopover(for: b.id)
        XCTAssertNil(controller.notesTaskID)
        XCTAssertEqual(controller.datePopoverTaskID, b.id)
        XCTAssertEqual(store.task(id: a.id)?.notes, "saved on the way out")

        controller.requestNotes(for: a.id)
        XCTAssertNil(controller.datePopoverTaskID)
        XCTAssertEqual(controller.notesTaskID, a.id)
        XCTAssertEqual(controller.notesDraft, "saved on the way out")
    }

    // MARK: - Tag labels

    func testClickingATagLabelOpensItsPage() {
        let math = AppFixtures.task("math pset #pset", dueAt: AppFixtures.date(2026, 9, 22))
        let stats = AppFixtures.task("stats pset #pset", dueAt: AppFixtures.date(2026, 9, 25), sortKey: 1)
        let email = AppFixtures.task("email Dieter #email", dueAt: AppFixtures.date(2026, 9, 22), sortKey: 2)
        let controller = makeController(tasks: [math, stats, email])
        let store = controller.store
        store.focus = .capturing
        controller.captureText = "half a thought"
        store.selectedTaskID = email.id

        controller.openPage("pset")

        XCTAssertEqual(store.destination, .page("pset"))
        XCTAssertEqual(store.orderedTaskIDs(), [math.id, stats.id], "the page's tasks, whatever their day")
        XCTAssertEqual(store.selectedTaskID, math.id, "Space never acts on a row off screen")
        XCTAssertEqual(store.focus, .browsing, "the list keeps the keyboard so the arrows walk the page")
        XCTAssertEqual(controller.captureText, "half a thought", "a half-typed capture is kept")
    }

    func testClickingATagLabelInSearchResultsEndsTheSearch() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #pset"), AppFixtures.task("call mom")])
        let store = controller.store
        controller.perform(.show(.page("pset")))
        controller.perform(.beginFilter)
        store.filterText = "pset"
        controller.openPage("pset")
        XCTAssertEqual(store.filterText, "")
        XCTAssertFalse(controller.isFilterActive)
        XCTAssertEqual(store.destination, .page("pset"))
    }

    func testClickingATagLabelCommitsAnOpenEditAndSavesAnOpenNotesBox() {
        let editing = AppFixtures.task("stats pset #pset")
        let noted = AppFixtures.task("math pset #pset", sortKey: 1)
        let controller = makeController(tasks: [editing, noted])
        let store = controller.store
        controller.beginInlineEdit(for: editing.id)
        controller.inlineEditText = "stats pset 4 #pset"
        controller.openPage("pset")
        XCTAssertEqual(store.task(id: editing.id)?.title, "stats pset 4 #pset")

        controller.requestNotes(for: noted.id)
        controller.notesDraft = "canvas link"
        controller.perform(.show(.today))
        controller.openPage("pset")
        XCTAssertNil(controller.notesTaskID)
        XCTAssertEqual(store.task(id: noted.id)?.notes, "canvas link")
    }

    // MARK: - Today, Inbox, Scheduled and the sidebar

    func testCommandOneTwoAndThreeShowTodayTheInboxAndScheduledFromAnyFocus() {
        let today = AppFixtures.task("call mom", dueAt: AppFixtures.date(2026, 9, 22))
        let tomorrow = AppFixtures.task("math pset", dueAt: AppFixtures.date(2026, 9, 23), sortKey: 1)
        let undated = AppFixtures.task("call the bank", sortKey: 2)
        let controller = makeController(tasks: [today, tomorrow, undated])
        let store = controller.store
        store.focus = .browsing
        store.selectedTaskID = today.id
        XCTAssertEqual(store.orderedTaskIDs(), [today.id])

        XCTAssertTrue(controller.handle(.letter("2", .command)))
        XCTAssertEqual(store.destination, .inbox)
        XCTAssertEqual(store.orderedTaskIDs(), [undated.id])
        XCTAssertEqual(store.selectedTaskID, undated.id, "the selection moves onto the list on screen")

        XCTAssertTrue(controller.handle(.letter("3", .command)))
        XCTAssertEqual(store.destination, .scheduled)
        XCTAssertEqual(store.orderedTaskIDs(), [tomorrow.id])
        XCTAssertEqual(store.selectedTaskID, tomorrow.id)

        // Mid-capture too: Command-digits type nothing in a text field, and the draft stays.
        store.focus = .capturing
        controller.captureText = "half"
        XCTAssertTrue(controller.handle(.letter("1", .command)))
        XCTAssertEqual(store.destination, .today)
        XCTAssertEqual(store.focus, .capturing)
        XCTAssertEqual(controller.captureText, "half")
    }

    func testShowingAnotherListEndsAFilterAndCommitsAnOpenEdit() {
        let task = AppFixtures.task("call mom", dueAt: AppFixtures.date(2026, 9, 22))
        let controller = makeController(tasks: [task])
        let store = controller.store
        controller.perform(.beginFilter)
        store.filterText = "mom"
        controller.perform(.show(.scheduled))
        XCTAssertEqual(store.filterText, "")
        XCTAssertFalse(controller.isFilterActive)

        controller.perform(.show(.today))
        controller.beginInlineEdit(for: task.id)
        controller.inlineEditText = "call mom back"
        controller.perform(.show(.scheduled))
        XCTAssertEqual(store.task(id: task.id)?.title, "call mom back")
        XCTAssertEqual(store.focus, .browsing)
    }

    func testAPageOpensOnlyWhenItExists() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #pset")])
        XCTAssertFalse(controller.canPerform(.show(.page("essay"))))
        controller.perform(.show(.page("essay")))
        XCTAssertEqual(controller.store.destination, .today)
        XCTAssertTrue(controller.canPerform(.show(.page("pset"))))
        controller.perform(.show(.page("pset")))
        XCTAssertEqual(controller.store.destination, .page("pset"))
    }

    func testControlCommandSTogglesTheSidebarFromAnyFocusAndItIsRemembered() {
        let session = RememberedSession()
        let store = TaskStore(clock: AppFixtures.clock, session: session)
        let controller = AppController(store: store)
        XCTAssertTrue(controller.isSidebarVisible, "the sidebar shows by default")

        store.focus = .capturing
        XCTAssertTrue(controller.handle(.letter("s", [.control, .command])))
        XCTAssertFalse(controller.isSidebarVisible)
        XCTAssertTrue(session.isSidebarHidden)
        XCTAssertFalse(AppController(store: store).isSidebarVisible, "a relaunch keeps it hidden")

        store.focus = .browsing
        XCTAssertTrue(controller.handle(.letter("s", [.control, .command])))
        XCTAssertTrue(controller.isSidebarVisible)
        XCTAssertFalse(session.isSidebarHidden)
    }

    func testTheListOnScreenIsRememberedBetweenLaunches() {
        let session = RememberedSession()
        let store = TaskStore(clock: AppFixtures.clock, session: session)
        AppController(store: store).perform(.show(.scheduled))
        XCTAssertEqual(session.destination, .scheduled)
        XCTAssertEqual(TaskStore(clock: AppFixtures.clock, session: session).destination, .scheduled)
    }

    /// Quick Capture shows the Inbox, where a thought with no date lands, never a page
    /// chosen days ago that would file it under its tag.
    func testQuickCaptureShowsTheInbox() throws {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school", dueAt: AppFixtures.date(2026, 9, 25))])
        for destination in [Destination.page("school"), .today, .scheduled] {
            controller.perform(.show(destination))
            controller.captureText = "a thought"

            controller.summonCapture()

            XCTAssertEqual(controller.store.destination, .inbox, "from \(destination)")
            XCTAssertEqual(controller.store.focus, .capturing)
            XCTAssertEqual(controller.captureText, "a thought")
            XCTAssertEqual(controller.captureChipText(for: controller.capturePreview), "Inbox")
        }
        controller.perform(.commitCapture(verbatim: false))
        let thought = try XCTUnwrap(controller.store.tasks.first { $0.title == "a thought" })
        XCTAssertNil(thought.dueAt)
        XCTAssertEqual(controller.store.orderedTaskIDs(), [thought.id], "it is on screen, in the Inbox")
        XCTAssertEqual(controller.store.selectedTaskID, thought.id)
    }

    // MARK: - A checkbox while Tick takes no input

    /// While the saved tasks are still loading, or could not be, or Tick is quitting, a
    /// click on a checkbox does nothing at all: it ticks nothing off, reopens nothing, and
    /// does not move on from an open edit, whose draft waits for the click that counts.
    func testACheckboxClickDoesNothingWhileTickTakesNoInput() {
        let controller = makeController(tasks: [AppFixtures.task("call mom"), AppFixtures.task("pay rent")])
        let store = controller.store
        let (call, rent) = (store.tasks[0], store.tasks[1])
        store.toggleComplete(rent.id)
        controller.beginInlineEdit(for: call.id)
        controller.inlineEditText = "call mom back"
        let undoSteps = undo?.canUndo

        for refuse in [{ controller.isPersistenceReady = false }, { controller.isShuttingDown = true }] {
            refuse()
            XCTAssertFalse(controller.acceptsInput)
            controller.toggleComplete(call.id, shownDone: false)
            controller.toggleComplete(rent.id, shownDone: true)
            XCTAssertEqual(store.task(id: call.id)?.isCompleted, false, "nothing ticked off")
            XCTAssertEqual(store.task(id: rent.id)?.isCompleted, true, "nothing reopened")
            XCTAssertEqual(store.focus, .editing(taskID: call.id), "the edit is still open")
            XCTAssertEqual(controller.inlineEditText, "call mom back", "with its draft")
            XCTAssertEqual(store.task(id: call.id)?.title, "call mom")
            XCTAssertEqual(undo?.canUndo, undoSteps)
            controller.isPersistenceReady = true
            controller.isShuttingDown = false
        }

        // Taking input again, the same click moves on from the edit and ticks off.
        controller.toggleComplete(call.id, shownDone: false)
        XCTAssertEqual(store.task(id: call.id)?.title, "call mom back")
        XCTAssertEqual(store.task(id: call.id)?.isCompleted, true)
        XCTAssertEqual(store.focus, .browsing)
    }

    // MARK: - Helpers

    /// `XCTUnwrap` throws, which does not suit the non-throwing assertions above.
    private func XCTUnwrapped(_ task: TickTask?) -> TickTask {
        guard let task else {
            XCTFail("expected a task")
            return AppFixtures.task("missing")
        }
        return task
    }
}
