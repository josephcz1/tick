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
        XCTAssertNil(controller.store.tasks.first?.dueAt)
        XCTAssertEqual(controller.store.focus, .capturing)
    }

    func testTheParsePreviewResolvesBeforeTheUserCommits() {
        let controller = makeController()
        controller.captureText = "ship the deck by friday 3pm"

        let preview = controller.capturePreview
        XCTAssertEqual(preview.title, "ship the deck")
        XCTAssertEqual(preview.dueAt, AppFixtures.date(2026, 9, 25, 15, 0))
        XCTAssertTrue(preview.hasTime)
        XCTAssertNotNil(preview.matchedRange)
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
        let controller = makeController(tasks: [AppFixtures.task("someday thing")])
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

        controller.applyPopoverDate(ResolvedDate(date: AppFixtures.date(2026, 12, 25, 9, 0), hasTime: true))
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
            AppFixtures.task("today", dueAt: AppFixtures.date(2026, 9, 22), sortKey: 0),
            AppFixtures.task("tomorrow", dueAt: AppFixtures.date(2026, 9, 23), sortKey: 0),
            AppFixtures.task("someday", sortKey: 0),
        ])
        let store = controller.store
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

    func testSpaceTogglesCompletionAndTheRowStaysPut() {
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
            AppFixtures.task("only today row", dueAt: AppFixtures.date(2026, 9, 22)),
        ])
        let store = controller.store
        guard let task = store.tasks.first else { return XCTFail("missing fixture task") }
        store.selectedTaskID = task.id
        store.focus = .browsing

        XCTAssertTrue(controller.handle(KeyChord(.downArrow, .command)))

        XCTAssertEqual(store.task(id: task.id)?.dueAt, AppFixtures.date(2026, 9, 23))
        XCTAssertEqual(store.section(of: XCTUnwrapped(store.task(id: task.id))), .tomorrow)
    }

    // MARK: - Inline edit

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

        controller.inlineEditText = "write the memo by friday 3pm"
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

    func testCommandFOpensTheFilterAndEscapeClearsIt() {
        let controller = makeController(tasks: [AppFixtures.task("alpha"), AppFixtures.task("beta", sortKey: 1)])
        let store = controller.store
        store.focus = .browsing

        XCTAssertTrue(controller.handle(.letter("f", .command)))
        XCTAssertTrue(controller.isFilterActive)
        XCTAssertEqual(store.focus, .capturing)

        store.filterText = "alp"
        XCTAssertEqual(store.tasks(in: .someday).map(\.title), ["alpha"])

        store.focus = .browsing
        XCTAssertTrue(controller.handle(KeyChord(.escape)))
        XCTAssertFalse(controller.isFilterActive)
        XCTAssertEqual(store.filterText, "")
        XCTAssertEqual(store.tasks(in: .someday).count, 2)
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
