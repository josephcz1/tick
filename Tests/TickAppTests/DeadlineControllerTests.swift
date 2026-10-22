import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// Deadlines through the controller: Clear Deadline, and a capture that names a deadline.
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
        XCTAssertEqual(controller.captureChipText(for: controller.capturePreview), "School · due Fri")
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        let added = store.tasks.first { $0.title.hasPrefix("essay") }
        XCTAssertEqual(added?.title, "essay #school")
        XCTAssertEqual(added?.deadline, friday)
        XCTAssertNil(added?.dueAt)
    }
}
