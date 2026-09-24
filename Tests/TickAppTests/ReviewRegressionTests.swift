import Foundation
import GRDB
import XCTest
@testable import Tick
@testable import TickCore

@MainActor
final class ReviewRegressionTests: XCTestCase {
    func testOpeningFailureIsVisibleAndCannotAcceptCaptures() async {
        let environment = AppEnvironment(openDatabase: {
            throw NSError(domain: "Storage unavailable", code: 1)
        }, session: nil)
        let controller = environment.controller
        XCTAssertNotNil(controller.persistenceMessage)
        XCTAssertFalse(controller.acceptsInput)
        controller.captureText = "keep this draft"
        controller.perform(.commitCapture(verbatim: true))
        await environment.load()
        XCTAssertTrue(environment.store.tasks.isEmpty)
        XCTAssertEqual(controller.captureText, "keep this draft")
        XCTAssertFalse(controller.isPersistenceReady)
        XCTAssertNotNil(controller.persistenceMessage)
    }

    func testLoadFailureBlocksEditingAndPreservesTheDraft() async throws {
        let database = try TaskDatabase.inMemory()
        try database.close()
        let environment = AppEnvironment(openDatabase: { database }, session: nil)
        environment.controller.captureText = "draft before loading"
        await environment.load()
        XCTAssertFalse(environment.controller.acceptsInput)
        XCTAssertTrue(environment.controller.persistenceMessage?.contains("could not be loaded") ?? false)
        environment.controller.perform(.commitCapture(verbatim: true))
        XCTAssertEqual(environment.controller.captureText, "draft before loading")
        XCTAssertTrue(environment.store.tasks.isEmpty)
    }

    func testQuitFailureKeepsChangesAndAllowsRetry() async throws {
        let database = try TaskDatabase.inMemory()
        let environment = AppEnvironment(openDatabase: { database }, session: nil)
        await environment.load()
        environment.undoManager.groupsByEvent = false
        try await database.writer.write { db in
            try db.execute(sql: "CREATE TRIGGER reject_write BEFORE INSERT ON task BEGIN SELECT RAISE(FAIL, 'storage unavailable'); END")
        }
        environment.controller.captureText = "saved on retry"
        environment.controller.perform(.commitCapture(verbatim: true))
        let refused = await environment.shutdown()
        XCTAssertFalse(refused)
        XCTAssertTrue(environment.controller.acceptsInput)
        XCTAssertTrue(environment.controller.persistenceMessage?.contains("could not be saved") ?? false)
        let queue = try XCTUnwrap(environment.store.writeQueue)
        let pending = await queue.pending
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(environment.store.tasks.map(\.title), ["saved on retry"])
        try await database.writer.write { db in
            try db.execute(sql: "DROP TRIGGER reject_write")
        }
        let accepted = await environment.shutdown()
        XCTAssertTrue(accepted)
        XCTAssertEqual(try database.loadAll().map(\.title), ["saved on retry"])
        let remaining = await queue.pending
        XCTAssertTrue(remaining.isEmpty)
    }

    func testPopoverOwnsKeyboardValidationAndDirectExecution() {
        let task = AppFixtures.task("selected", dueAt: AppFixtures.now)
        let (store, undo) = AppFixtures.store(tasks: [task])
        let controller = AppController(store: store)
        store.focus = .browsing
        store.selectedTaskID = task.id
        store.toggleComplete(task.id)
        controller.requestDatePopover(for: task.id)
        let before = store.tasks
        let actions: [AppAction] = [.undo, .redo, .deleteSelection, .nudge(days: -1), .nudge(days: 1), .toggleComplete, .focusCapture]
        for action in actions {
            XCTAssertFalse(controller.canPerform(action))
            controller.perform(action)
            XCTAssertEqual(store.tasks, before)
        }
        XCTAssertFalse(controller.handle(KeyChord(.delete, .command)))
        XCTAssertFalse(controller.handle(.letter("z", .command)))
        controller.datePopoverTaskID = nil
        XCTAssertTrue(controller.canPerform(.undo))
        controller.perform(.undo)
        XCTAssertEqual(store.tasks, [task])
        withExtendedLifetime(undo) {}
    }

    func testNewTaskLeavesFilterAndCommitsToCapture() {
        let (store, undo) = AppFixtures.store()
        let controller = AppController(store: store)
        controller.perform(.beginFilter)
        store.filterText = "hidden"
        controller.perform(.beginFilter)
        XCTAssertEqual(store.filterText, "hidden")
        XCTAssertTrue(controller.handle(.letter("n", .command)))
        XCTAssertFalse(controller.isFilterActive)
        XCTAssertEqual(store.filterText, "")
        XCTAssertEqual(store.focus, .capturing)
        controller.captureText = "new thought"
        controller.perform(.commitCapture(verbatim: true))
        XCTAssertEqual(store.tasks.map(\.title), ["new thought"])
        withExtendedLifetime(undo) {}
    }

    func testFocusingFilterPreservesQueryAndReturnsFromBrowsing() {
        let task = AppFixtures.task("matching task")
        let (store, undo) = AppFixtures.store(tasks: [task, AppFixtures.task("other task")])
        let controller = AppController(store: store)
        controller.captureText = "capture draft"
        XCTAssertTrue(controller.handle(.letter("f", .command)))
        store.filterText = "matching"
        controller.perform(.beginFilter)
        XCTAssertTrue(controller.isFilterActive)
        XCTAssertEqual(store.filterText, "matching")
        XCTAssertEqual(store.focus, .capturing)
        XCTAssertEqual(store.tasks(in: .someday), [task])
        controller.setFocus(.browsing)
        controller.perform(.beginFilter)
        XCTAssertTrue(controller.isFilterActive)
        XCTAssertEqual(store.filterText, "matching")
        XCTAssertEqual(store.focus, .capturing)
        XCTAssertEqual(controller.captureText, "capture draft")
        withExtendedLifetime(undo) {}
    }

}
