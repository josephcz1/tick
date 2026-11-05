import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// Deadlines through the controller: Clear Deadline, No Date, and a capture that names a deadline.
/// The date popover's own rules are in `DatePopoverControllerTests`.
@MainActor
final class DeadlineControllerTests: XCTestCase {
    private var undo: UndoManager?

    private func makeController(tasks: [TickTask] = []) -> AppController {
        let made = AppFixtures.store(tasks: tasks)
        // `TaskStore.undoManager` is weak, so the test has to hold the manager itself.
        undo = made.undo
        return AppController(store: made.store)
    }

    private let friday = ResolvedDate(date: AppFixtures.date(2026, 9, 25), hasTime: false)

    private func selected(_ title: String, due: Date? = AppFixtures.date(2026, 9, 24)) -> (AppController, TickTask) {
        let task = AppFixtures.task(title, dueAt: due)
        let controller = makeController(tasks: [task])
        controller.store.selectedTaskID = task.id
        controller.store.focus = .browsing
        return (controller, task)
    }

    func testClearDeadlineIsOfferedOnlyForARowWithOne() {
        let (controller, task) = selected("essay")
        XCTAssertFalse(controller.canPerform(.clearDeadline))
        XCTAssertFalse(controller.rowMenu(for: task).flatMap { $0 }.contains { $0.action == .clearDeadline })
        controller.store.setDeadline(task.id, to: friday)
        XCTAssertTrue(controller.canPerform(.clearDeadline))
        let refreshed = try? XCTUnwrap(controller.store.task(id: task.id))
        XCTAssertTrue(controller.rowMenu(for: refreshed ?? task).flatMap { $0 }.contains { $0.action == .clearDeadline })
        controller.perform(.clearDeadline)
        XCTAssertNil(controller.store.task(id: task.id)?.deadlineAt)
        controller.perform(.undo)
        XCTAssertEqual(controller.store.task(id: task.id)?.deadline, friday)
    }

    /// The real date keys and nudge chords on a task whose day passes its deadline: each moves
    /// the deadline to the day in one undo step. On the pinned Tuesday 22 September 2026.
    func testTheDateKeysAndNudgesTakeAMissedDeadlineToTheDayInOneUndoStep() throws {
        let monday = AppFixtures.date(2026, 9, 21)
        let paths: [(String, KeyChord, Date?, Date)] = [
            ("T", .letter("t"), nil, AppFixtures.date(2026, 9, 22)),
            ("M", .letter("m"), nil, AppFixtures.date(2026, 9, 23)),
            ("W", .letter("w"), nil, AppFixtures.date(2026, 9, 26)),
            ("N", .letter("n"), nil, AppFixtures.date(2026, 9, 28)),
            ("Cmd-Right", KeyChord(.rightArrow, .command), monday, AppFixtures.date(2026, 9, 22)),
            ("Cmd-Shift-Right", KeyChord(.rightArrow, [.command, .shift]), monday, AppFixtures.date(2026, 9, 28)),
            ("Cmd-Left", KeyChord(.leftArrow, .command), AppFixtures.date(2026, 9, 25), AppFixtures.date(2026, 9, 24)),
        ]
        for (name, chord, due, day) in paths {
            let (controller, task) = selected("essay", due: due)
            controller.store.setDeadline(task.id, to: ResolvedDate(date: monday, hasTime: false))
            let start = try XCTUnwrap(controller.store.task(id: task.id))
            XCTAssertTrue(controller.handle(chord), name)
            XCTAssertEqual(controller.store.task(id: task.id)?.dueAt, day, name)
            XCTAssertEqual(controller.store.task(id: task.id)?.deadline, ResolvedDate(date: day, hasTime: false), name)
            controller.perform(.undo)
            XCTAssertEqual(controller.store.task(id: task.id), start, "\(name): one undo brings both back")
        }
    }

    /// The same keys leave a deadline on or after the day they give.
    func testTheDateKeysAndNudgesLeaveADeadlineOnOrAfterTheDay() throws {
        let saturday = ResolvedDate(date: AppFixtures.date(2026, 9, 26), hasTime: false)
        let paths: [(String, KeyChord, Date?, Date)] = [
            ("T", .letter("t"), nil, AppFixtures.date(2026, 9, 22)),
            ("M", .letter("m"), nil, AppFixtures.date(2026, 9, 23)),
            ("W, the deadline's own day", .letter("w"), nil, AppFixtures.date(2026, 9, 26)),
            ("Cmd-Right", KeyChord(.rightArrow, .command), AppFixtures.date(2026, 9, 25), AppFixtures.date(2026, 9, 26)),
        ]
        for (name, chord, due, day) in paths {
            let (controller, task) = selected("essay", due: due)
            controller.store.setDeadline(task.id, to: saturday)
            XCTAssertTrue(controller.handle(chord), name)
            XCTAssertEqual(controller.store.task(id: task.id)?.dueAt, day, name)
            XCTAssertEqual(controller.store.task(id: task.id)?.deadline, saturday, name)
        }
    }

    /// No Date means one thing everywhere: the `X` key, the Date menu's No Date and the row
    /// menu's take away the day and the deadline, as the popover's No date does, in one
    /// undo step. A deadline-only task offers it too; an undated one records nothing.
    func testNoDateFromTheKeyAndBothMenusTakesTheDayAndTheDeadline() throws {
        let paths: [(String, (AppController, UUID) -> Void)] = [
            ("X", { controller, _ in XCTAssertTrue(controller.handle(.letter("x"))) }),
            ("Date menu", { controller, _ in
                XCTAssertTrue(controller.canPerform(.schedule(.clear)))
                controller.perform(.schedule(.clear))
            }),
            ("row menu", { controller, id in controller.perform(.schedule(.clear), onRow: id) }),
        ]
        for (path, clear) in paths {
            for due in [AppFixtures.date(2026, 9, 24), nil] {
                let (controller, plain) = selected("essay", due: due)
                controller.store.setDeadline(plain.id, to: friday)
                let task = try XCTUnwrap(controller.store.task(id: plain.id))
                let menu = controller.rowMenu(for: task).flatMap { $0 }.map(\.action)
                XCTAssertTrue(menu.contains(.schedule(.clear)), "\(path): the row menu offers No Date")
                XCTAssertTrue(menu.contains(.clearDeadline), "\(path): and Clear Deadline")

                clear(controller, task.id)
                let after = try XCTUnwrap(controller.store.task(id: task.id))
                XCTAssertTrue(after.isUndated, "\(path), day \(String(describing: due)): both gone")
                XCTAssertNil(after.plannedFor, path)
                XCTAssertEqual(undo?.undoActionName, "Clear Date", path)
                controller.perform(.undo)
                XCTAssertEqual(controller.store.task(id: task.id), task, "\(path): one undo brings both back")
            }
        }

        let (controller, undated) = selected("call mom", due: nil)
        XCTAssertFalse(controller.rowMenu(for: undated).flatMap { $0 }.contains { $0.action == .schedule(.clear) })
        XCTAssertTrue(controller.handle(.letter("x")))
        XCTAssertFalse(controller.store.canUndo, "nothing to take away records nothing")
    }

    func testACaptureNamingADeadlineHasNoDayAndTheChipSaysDue() {
        let controller = makeController()
        let store = controller.store
        store.focus = .capturing
        controller.captureText = "essay by friday"
        XCTAssertEqual(controller.captureChipText(for: controller.capturePreview), "due Fri")
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        let added = store.tasks.first
        XCTAssertEqual(added?.title, "essay")
        XCTAssertEqual(added?.deadline, friday)
        XCTAssertNil(added?.dueAt, "a deadline is not a day to do it, so it does not land in Today by date")
    }

    func testACaptureInsideAPageNamingADeadlineSaysThePageAndTheDeadline() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school")])
        let store = controller.store
        controller.perform(.show(.page("school")))
        store.focus = .capturing
        controller.captureText = "essay due fri"
        XCTAssertEqual(controller.captureChipText(for: controller.capturePreview), "school · due Fri")
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        let added = store.tasks.first { $0.title.hasPrefix("essay") }
        XCTAssertEqual(added?.title, "essay #school")
        XCTAssertEqual(added?.deadline, friday)
        XCTAssertNil(added?.dueAt)
    }
}
