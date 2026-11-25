import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// A date picked for the draft from the capture chip's popover: it stands in for the date
/// the words name, the text stays as typed, and an emptied field drops it. On the pinned
/// Tuesday 22 September 2026.
@MainActor
final class CaptureDatePickTests: XCTestCase {
    private var undo: UndoManager?

    private let wednesday = AppFixtures.date(2026, 9, 23)
    private let friday = AppFixtures.date(2026, 9, 25)
    private let monday = AppFixtures.date(2026, 9, 28)

    private func makeController(in destination: Destination = .inbox, typed: String) -> AppController {
        let made = AppFixtures.store()
        undo = made.undo
        made.store.destination = destination
        let controller = AppController(store: made.store)
        controller.perform(.focusCapture)
        controller.captureText = typed
        return controller
    }

    private func added(_ controller: AppController) throws -> TickTask {
        try XCTUnwrap(controller.store.tasks.last)
    }

    func testAPickedDayIsTheDraftsAndTheTextStaysAsTyped() throws {
        let controller = makeController(typed: "call mom")
        XCTAssertEqual(controller.captureChipText(for: controller.capturePreview), "No date")

        controller.requestCaptureDatePopover()
        XCTAssertTrue(controller.isCaptureDatePopoverOpen)
        XCTAssertNil(controller.datePopoverTaskID, "it is the draft's, not a row's")
        XCTAssertEqual(controller.store.focus, .capturing)
        XCTAssertNil(controller.datePopoverDay, "the draft has no date yet")

        controller.applyPopoverPreset(.tomorrow)
        XCTAssertFalse(controller.isCaptureDatePopoverOpen, "choosing closes the popover")
        XCTAssertEqual(controller.captureText, "call mom", "the text stays as typed")
        XCTAssertTrue(controller.store.tasks.isEmpty, "nothing is added until Return")
        XCTAssertEqual(controller.captureChipText(for: controller.capturePreview),
                       InputDateFormatting.resolved(ResolvedDate(date: wednesday, hasTime: false),
                                                    now: controller.store.now, calendar: controller.store.calendar))

        controller.perform(.commitCapture(verbatim: false))
        let task = try added(controller)
        XCTAssertEqual(task.title, "call mom")
        XCTAssertEqual(task.dueAt, wednesday)
        XCTAssertNil(controller.capturePick, "the next draft starts with no pick")
        XCTAssertEqual(controller.store.focus, .capturing)
    }

    func testAPickStandsInForTheDayTheWordsName() throws {
        let controller = makeController(typed: "call mom tomorrow")
        controller.requestCaptureDatePopover()
        controller.applyPopoverDay(ResolvedDate(date: friday, hasTime: false))

        controller.perform(.commitCapture(verbatim: false))
        let task = try added(controller)
        XCTAssertEqual(task.title, "call mom", "the words still come out of the title")
        XCTAssertEqual(task.dueAt, friday, "the pick wins over `tomorrow`")
    }

    func testOptionReturnKeepsTheWordsAndThePick() throws {
        let controller = makeController(typed: "watch tomorrow never dies")
        controller.requestCaptureDatePopover()
        controller.applyPopoverDay(ResolvedDate(date: friday, hasTime: false))

        controller.perform(.commitCapture(verbatim: true))
        let task = try added(controller)
        XCTAssertEqual(task.title, "watch tomorrow never dies")
        XCTAssertEqual(task.dueAt, friday, "a picked date is no word, so it holds verbatim too")
    }

    func testTheFieldReadsByFridayAsTheDraftsDeadlineAndLeavesItsDay() throws {
        let controller = makeController(typed: "essay tomorrow")
        controller.requestCaptureDatePopover()
        let phrase = try XCTUnwrap(controller.popoverPhrase(for: "by friday"))
        controller.applyPopoverPhrase(phrase)

        controller.perform(.commitCapture(verbatim: false))
        let task = try added(controller)
        XCTAssertEqual(task.dueAt, wednesday, "the day the words name stays")
        XCTAssertEqual(task.deadline, ResolvedDate(date: friday, hasTime: false))
    }

    func testADayPickedPastTheTypedDeadlineTakesItAlong() throws {
        let controller = makeController(typed: "essay by friday")
        controller.requestCaptureDatePopover()
        XCTAssertEqual(controller.datePopoverDeadline, ResolvedDate(date: friday, hasTime: false))
        controller.applyPopoverPreset(.nextWeek)

        controller.perform(.commitCapture(verbatim: false))
        let task = try added(controller)
        XCTAssertEqual(task.dueAt, monday)
        XCTAssertEqual(task.deadline, ResolvedDate(date: monday, hasTime: false), "as a day given to a task does")
    }

    func testNoDateInTodayLandsUndated() throws {
        let controller = makeController(in: .today, typed: "call mom tomorrow")
        controller.requestCaptureDatePopover()
        controller.clearPopoverDates()
        XCTAssertEqual(controller.captureChipText(for: controller.capturePreview), "Inbox")

        controller.perform(.commitCapture(verbatim: false))
        let task = try added(controller)
        XCTAssertEqual(task.title, "call mom")
        XCTAssertNil(task.dueAt, "No Date means none, even in Today")
        XCTAssertNil(task.deadline)
    }

    func testEmptyingTheFieldDropsThePick() {
        let controller = makeController(typed: "call mom")
        controller.requestCaptureDatePopover()
        controller.applyPopoverPreset(.tomorrow)
        XCTAssertNotNil(controller.capturePick)

        controller.perform(.clearCaptureAndBrowse)
        XCTAssertNil(controller.capturePick)
        controller.captureText = "call mom"
        XCTAssertEqual(controller.captureChipText(for: controller.capturePreview), "No date")
    }

    func testClosingWithoutChoosingKeepsTheDraftAsItWas() {
        let controller = makeController(typed: "call mom")
        controller.requestCaptureDatePopover()
        controller.dismissDatePopover()
        XCTAssertFalse(controller.isCaptureDatePopoverOpen)
        XCTAssertNil(controller.capturePick)
        XCTAssertEqual(controller.captureText, "call mom")
        XCTAssertEqual(controller.store.focus, .capturing)
    }

    func testAnEmptyFieldOpensNothing() {
        let controller = makeController(typed: "  ")
        controller.requestCaptureDatePopover()
        XCTAssertFalse(controller.isCaptureDatePopoverOpen)
    }

    /// While the chip's popover is open it owns the keyboard, as a row's does; a row's date
    /// popover opening takes over from it.
    func testThePopoverHoldsCommandsAndARowsPopoverTakesOver() throws {
        let made = AppFixtures.store(tasks: [AppFixtures.task("essay")])
        undo = made.undo
        let controller = AppController(store: made.store)
        let row = try XCTUnwrap(made.store.tasks.first)
        controller.perform(.focusCapture)
        controller.captureText = "call mom"

        controller.requestCaptureDatePopover()
        XCTAssertFalse(controller.canPerform(.commitCapture(verbatim: false)))
        XCTAssertFalse(controller.canPerform(.beginFilter))

        controller.requestDatePopover(for: row.id)
        XCTAssertFalse(controller.isCaptureDatePopoverOpen)
        XCTAssertEqual(controller.datePopoverTaskID, row.id)
        XCTAssertEqual(controller.captureText, "call mom", "the draft is kept")
    }
}
