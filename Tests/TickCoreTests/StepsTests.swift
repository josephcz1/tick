import Foundation
import XCTest
@testable import TickCore

/// Steps: checklist lines inside a task, stored as tasks with a parent. They are never
/// rows or counted; every delete of a task takes its steps; ticking off the last open
/// step ticks off the task; an orphan shows as a loose task; and they hide and come back
/// with their task.
///
/// Pinned to Tuesday 22 September 2026, 10:00 in Los Angeles.
@MainActor
final class StepsTests: XCTestCase {
    private let undo = UndoManager()
    private let today = Fixtures.date(2026, 9, 22)

    private func store(_ tasks: [TickTask]) -> TaskStore {
        let store = Fixtures.store(tasks: tasks)
        undo.groupsByEvent = false
        store.undoManager = undo
        return store
    }

    private func titles(_ rows: [TickTask]) -> [String] { rows.map(\.title) }

    /// A store holding `essay` due today with three steps, in order.
    private func essayWithSteps(title: String = "history essay", due: Date? = nil) -> (TaskStore, TickTask, [TickTask]) {
        let essay = Fixtures.task(title: title, dueAt: due ?? today, plannedFor: due ?? today)
        let store = store([essay])
        let steps = ["outline", "draft", "edit"].compactMap { store.addStep(to: essay.id, title: $0) }
        return (store, essay, steps)
    }

    // MARK: - Adding, editing, ordering

    func testStepsKeepTheirOrderAndEachIntentIsOneUndoStep() {
        let (store, essay, steps) = essayWithSteps()
        XCTAssertEqual(titles(store.steps(of: essay.id)), ["outline", "draft", "edit"])
        XCTAssertTrue(steps.allSatisfy { $0.parentID == essay.id && $0.dueAt == nil && $0.deadlineAt == nil })

        store.addStep(to: essay.id, title: "find sources", at: 1)
        XCTAssertEqual(titles(store.steps(of: essay.id)), ["outline", "find sources", "draft", "edit"])
        store.moveStep(steps[2].id, toIndex: 0)
        XCTAssertEqual(titles(store.steps(of: essay.id)), ["edit", "outline", "find sources", "draft"])
        store.editStep(steps[0].id, to: "outline by friday")
        XCTAssertEqual(store.task(id: steps[0].id)?.title, "outline by friday", "the parser never runs on a step")
        XCTAssertNil(store.task(id: steps[0].id)?.deadlineAt)

        store.undo()
        store.undo()
        store.undo()
        XCTAssertEqual(titles(store.steps(of: essay.id)), ["outline", "draft", "edit"])
        XCTAssertNil(store.addStep(to: essay.id, title: "   "), "a blank step is no step")
        XCTAssertNil(store.addStep(to: steps[0].id, title: "nested"), "a step has no steps")
    }

    // MARK: - Never a row

    func testStepsNeverAppearAsRowsOrInCounts() {
        let (store, essay, _) = essayWithSteps(title: "history essay #school")
        store.addStep(to: essay.id, title: "read #reading chapter")
        XCTAssertEqual(titles(store.todayRows()), ["history essay #school"])
        XCTAssertEqual(store.openTodayCount, 1)
        XCTAssertEqual(store.sidebarPages().map(\.tag), ["school"], "a tag in a step makes no page")
        XCTAssertEqual(store.sidebarPages().first?.openCount, 1)
        store.destination = .page("school")
        XCTAssertEqual(store.groupedTasks().flatMap(\.tasks).map(\.id), [essay.id])
        store.destination = .upcoming
        XCTAssertTrue(store.groupedTasks().isEmpty, "an undated step is not Someday's")
        XCTAssertEqual(store.stepProgress(of: essay.id).total, 4)
    }

    // MARK: - Ticking

    func testTickingTheLastOpenStepTicksTheTaskOffInOneUndoStep() {
        let (store, essay, steps) = essayWithSteps()
        store.toggleStep(steps[0].id)
        store.toggleComplete(steps[1].id)
        XCTAssertNil(store.task(id: essay.id)?.completedAt)
        XCTAssertEqual(store.stepProgress(of: essay.id).done, 2)

        store.toggleStep(steps[2].id)
        XCTAssertNotNil(store.task(id: essay.id)?.completedAt, "the last step finishes the task")
        XCTAssertEqual(undo.undoActionName, "Complete")
        store.undo()
        XCTAssertNil(store.task(id: essay.id)?.completedAt, "one undo reopens both")
        XCTAssertNil(store.task(id: steps[2].id)?.completedAt)
        XCTAssertNotNil(store.task(id: steps[1].id)?.completedAt)
    }

    func testReopeningAStepLeavesTheTaskAsItIsAndATickedOffTaskIsNotTickedAgain() {
        let (store, essay, steps) = essayWithSteps()
        for step in steps { store.toggleStep(step.id) }
        let completedAt = store.task(id: essay.id)?.completedAt
        XCTAssertNotNil(completedAt)
        store.toggleStep(steps[0].id)
        XCTAssertEqual(store.task(id: essay.id)?.completedAt, completedAt, "reopening a step does not reopen the task")
        store.toggleStep(steps[0].id)
        XCTAssertEqual(store.task(id: essay.id)?.completedAt, completedAt, "nor tick it off a second time")
    }

    // MARK: - The cascade

    func testDeletingATaskDeletesItsStepsAndOneUndoBringsThemBack() {
        let (store, essay, steps) = essayWithSteps()
        store.delete(essay.id)
        XCTAssertTrue(store.tasks.isEmpty)
        store.undo()
        XCTAssertEqual(Set(store.tasks.map(\.id)), Set([essay.id] + steps.map(\.id)))
        XCTAssertEqual(titles(store.steps(of: essay.id)), ["outline", "draft", "edit"])
    }

    func testClearDoneDeletesTheStepsOfWhatItClears() {
        let (store, essay, steps) = essayWithSteps(due: Fixtures.date(2026, 9, 21))
        store.toggleComplete(essay.id)
        store.clock = Fixtures.clock.advanced(byDays: 1)
        store.lastSeenAt = Fixtures.now
        store.rollDayForwardIfNeeded()
        XCTAssertEqual(store.todayDoneRows().map(\.id), [essay.id])
        store.clearDone()
        XCTAssertTrue(store.tasks.isEmpty)
        store.undo()
        XCTAssertEqual(store.steps(of: essay.id).map(\.id), steps.map(\.id))
    }

    func testDeletePageDeletesTheStepsOfTheTasksItDeletesAndKeepsTheOthers() {
        let (store, essay, steps) = essayWithSteps(title: "history essay #school")
        let shared = Fixtures.task(title: "read #school #reading")
        store.upsert(shared)
        let sharedStep = store.addStep(to: shared.id, title: "chapter 1")
        store.deletePage("school")
        XCTAssertNil(store.task(id: essay.id))
        XCTAssertTrue(steps.allSatisfy { store.task(id: $0.id) == nil })
        XCTAssertNotNil(sharedStep.flatMap { store.task(id: $0.id) }, "a task kept in its other page keeps its steps")
        store.undo()
        XCTAssertEqual(store.steps(of: essay.id).count, 3)
    }

    // MARK: - Orphans

    func testAStepWhoseTaskIsMissingShowsAsALooseTask() {
        let orphan = Fixtures.task(title: "draft the intro")
        var step = orphan
        step.parentID = UUID()
        let store = store([step])
        store.destination = .upcoming
        XCTAssertEqual(store.groupedTasks().map(\.group), [.section(.someday)])
        XCTAssertEqual(titles(store.groupedTasks().first?.tasks ?? []), ["draft the intro"])
        XCTAssertTrue(store.isListRow(step))
    }

    // MARK: - Hiding

    func testStepsHideAndComeBackWithTheirTaskAndAPagesTaskKeepsThem() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tick-steps-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("tasks.sqlite")
        let longAgo = Fixtures.date(2026, 6, 1, 9)
        func done(_ title: String) -> TickTask { Fixtures.task(title: title, completedAt: longAgo) }
        let untagged = done("filed taxes")
        let tagged = done("history essay #school")
        func step(_ title: String, of parent: TickTask) -> TickTask {
            var step = Fixtures.task(title: title)
            step.parentID = parent.id
            return step
        }
        do {
            let database = try TaskDatabase.open(at: url, now: Fixtures.now)
            try database.apply([untagged, tagged, step("receipts", of: untagged), step("outline", of: tagged)].map { .upsert($0, .local) })
            try database.close()
        }
        let database = try TaskDatabase.open(at: url, now: Fixtures.now)
        defer { try? database.close() }
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        try await store.load()
        XCTAssertEqual(Set(titles(store.tasks)), ["history essay #school", "outline"],
                       "the old untagged task is hidden and its step with it, never shown as an orphan")
        store.destination = .upcoming
        XCTAssertTrue(store.groupedTasks().isEmpty)
        XCTAssertEqual(try database.loadAll().count, 4)
    }

    // MARK: - The notes box closing

    func testClosingTheBoxWritesEveryStepChangeAndTheNotesAsOneUndoStep() {
        let (store, essay, steps) = essayWithSteps()
        let before = store.tasks
        store.editStepsAndNotes(of: essay.id, steps: [
            .init(id: steps[1].id, title: "first draft", isDone: true),
            .init(id: nil, title: "find sources", isDone: false),
            .init(id: steps[0].id, title: "outline", isDone: false),
            .init(id: nil, title: "   ", isDone: false),
        ], notes: "  due to Dr. Lee  ")
        XCTAssertEqual(titles(store.steps(of: essay.id)), ["first draft", "find sources", "outline"],
                       "the order shown; a blank line is no step; a step left out is deleted")
        XCTAssertNotNil(store.task(id: steps[1].id)?.completedAt)
        XCTAssertNil(store.task(id: steps[2].id))
        XCTAssertEqual(store.task(id: essay.id)?.notes, "due to Dr. Lee")
        XCTAssertNil(store.task(id: essay.id)?.completedAt)
        XCTAssertEqual(undo.undoActionName, "Edit Steps")
        store.undo()
        XCTAssertEqual(Set(store.tasks), Set(before), "one undo step puts everything back")
    }

    func testClosingTheBoxWithEveryStepTickedOffTicksTheTaskOff() {
        let (store, essay, steps) = essayWithSteps()
        store.editStepsAndNotes(of: essay.id, steps: steps.map { .init(id: $0.id, title: $0.title, isDone: true) },
                                notes: nil)
        XCTAssertNotNil(store.task(id: essay.id)?.completedAt)
        store.undo()
        XCTAssertNil(store.task(id: essay.id)?.completedAt)
        XCTAssertEqual(store.stepProgress(of: essay.id).done, 0)
    }

    func testClosingTheBoxUnchangedRecordsNothingAndSendsNoKey() {
        let (store, essay, steps) = essayWithSteps()
        let before = store.tasks
        undo.removeAllActions()
        store.editStepsAndNotes(of: essay.id, steps: steps.map { .init(id: $0.id, title: $0.title, isDone: false) },
                                notes: nil)
        XCTAssertFalse(undo.canUndo)
        XCTAssertEqual(store.tasks, before)
    }

    func testStepKeysKeepRunsAndRenumberOnAMove() {
        let gap = SortKey.gap
        XCTAssertEqual(TaskStore.stepKeys(for: [gap, nil, 2 * gap]), [gap, 1.5 * gap, 2 * gap])
        XCTAssertEqual(TaskStore.stepKeys(for: [nil, gap]), [0, gap])
        XCTAssertEqual(TaskStore.stepKeys(for: [gap, nil, nil]), [gap, 2 * gap, 3 * gap])
        XCTAssertEqual(TaskStore.stepKeys(for: [nil, nil]), [gap, 2 * gap])
        XCTAssertEqual(TaskStore.stepKeys(for: [2 * gap, gap]), SortKey.rebalanced(count: 2), "a move renumbers")
    }

    func testStepSummariesCountAndNameTheNextOpenStep() {
        let (store, essay, steps) = essayWithSteps()
        store.toggleStep(steps[0].id)
        let summary = store.stepSummaries()[essay.id]
        XCTAssertEqual(summary?.done, 1)
        XCTAssertEqual(summary?.total, 3)
        XCTAssertEqual(summary?.next?.id, steps[1].id)
        XCTAssertEqual(store.stepSummaries().count, 1, "tasks without steps are left out")
    }

    // MARK: - Turn into Page

    func testTurnIntoPageMakesAPageOfTheTaskItsNotesAndItsSteps() {
        let (store, essay, steps) = essayWithSteps(title: "Japan trip #travel", due: Fixtures.date(2026, 9, 24))
        store.editNotes(essay.id, to: "budget 2000")
        store.setDeadline(essay.id, to: ResolvedDate(date: Fixtures.date(2026, 10, 1), hasTime: false))
        store.toggleStep(steps[0].id)
        let before = store.tasks

        let tag = store.turnIntoPage(essay.id)
        XCTAssertEqual(tag, "japan-trip")
        XCTAssertEqual(store.page("japan-trip")?.title, "Japan trip")
        XCTAssertEqual(store.page("japan-trip")?.notes, "budget 2000")
        let task = store.task(id: essay.id)
        XCTAssertEqual(task?.title, "Japan trip #travel #japan-trip")
        XCTAssertNil(task?.notes)
        XCTAssertEqual(task?.dueAt, Fixtures.date(2026, 9, 24), "keeps its day")
        XCTAssertEqual(task?.deadlineAt, Fixtures.date(2026, 10, 1), "and its deadline")
        XCTAssertTrue(store.steps(of: essay.id).isEmpty)
        store.destination = .page("japan-trip")
        XCTAssertEqual(Set(store.groupedTasks().flatMap(\.tasks).map(\.id)), Set([essay.id] + steps.map(\.id)),
                       "the task and its old steps are the page's")
        let loose = steps.compactMap { store.task(id: $0.id) }
        XCTAssertTrue(loose.allSatisfy { $0.parentID == nil && $0.dueAt == nil && $0.title.hasSuffix(" #japan-trip") })
        XCTAssertEqual(loose.sorted(by: Lens.byHand).map(\.id), steps.map(\.id), "in the same order")
        XCTAssertNotNil(store.task(id: steps[0].id)?.completedAt, "a ticked-off step stays ticked off")
        XCTAssertEqual(undo.undoActionName, "Turn into Page")

        store.undo()
        XCTAssertNil(store.page("japan-trip"))
        XCTAssertEqual(Set(store.tasks), Set(before), "one undo step")
    }

    func testUndoingTurnIntoPageKeepsWhatTheOtherMacChangedMeanwhile() async throws {
        let macs = try await TwoMacs.make()
        let essay = macs.a.store.add(title: "history essay", dueAt: Fixtures.date(2026, 9, 24))
        macs.a.store.addStep(to: essay.id, title: "outline")
        try await macs.sync()
        macs.a.store.turnIntoPage(essay.id)
        try await macs.sync()
        macs.b.store.reschedule(essay.id, to: Fixtures.date(2026, 9, 30), hasTime: false)
        try await macs.sync()

        macs.a.store.undo()
        XCTAssertEqual(macs.a.store.task(id: essay.id)?.title, "history essay", "the title Turn into Page changed comes back")
        XCTAssertEqual(macs.a.store.task(id: essay.id)?.dueAt, Fixtures.date(2026, 9, 30), "the other Mac's new day stays")
        try await macs.sync()
        XCTAssertEqual(macs.b.store.task(id: essay.id), macs.a.store.task(id: essay.id).map { var task = $0; task.updatedAt = macs.b.store.task(id: essay.id)?.updatedAt ?? task.updatedAt; return task })
    }

    func testClosingTheBoxLeavesAStepTheOtherMacAddedWhileItWasOpen() {
        let (store, essay, steps) = essayWithSteps()
        let opened = Set(steps.map(\.id))
        // The other Mac adds a step while the box shows these three, and deletes one of them.
        let late = store.addStep(to: essay.id, title: "proofread")
        store.deleteStep(steps[2].id)
        store.editStepsAndNotes(of: essay.id, steps: steps.map { .init(id: $0.id, title: $0.title, isDone: false) },
                                notes: nil, openedWith: opened)
        XCTAssertNotNil(late.flatMap { store.task(id: $0.id) }, "not the box's to delete")
        XCTAssertNil(store.task(id: steps[2].id), "and a step deleted meanwhile is not brought back")
        XCTAssertEqual(store.steps(of: essay.id).count, 3)
    }

    func testATitleThatNamesNoPageCannotBeTurnedIntoOne() {
        let store = store([Fixtures.task(title: "???"), Fixtures.task(title: "!!!")])
        XCTAssertTrue(store.tasks.allSatisfy { !store.canTurnIntoPage($0) })
        XCTAssertNil(store.turnIntoPage(store.tasks[0].id))
        XCTAssertTrue(store.pages.isEmpty)
    }

    func testAStepCannotBeTurnedIntoAPage() {
        let (store, _, steps) = essayWithSteps()
        XCTAssertNil(store.turnIntoPage(steps[0].id))
        XCTAssertTrue(store.pages.isEmpty)
    }

    // MARK: - Steps stay steps

    func testAStepTakesNoTagColourAndNoDate() {
        let (store, essay, steps) = essayWithSteps()
        store.addStep(to: essay.id, title: "email #acme")
        XCTAssertNil(store.tagColors.slot(for: "acme"), "a step's tag makes no page, so it takes no colour")

        store.reschedule(steps[0].id, to: today, hasTime: false)
        store.nudge(steps[0].id, byDays: 1)
        store.setDeadline(steps[0].id, to: ResolvedDate(date: today, hasTime: false))
        store.editTitle(steps[0].id, to: "outline tomorrow")
        let step = store.task(id: steps[0].id)
        XCTAssertNil(step?.dueAt)
        XCTAssertNil(step?.deadlineAt)
        XCTAssertEqual(step?.title, "outline tomorrow", "the parser never runs on a step")

        // A loose step, whose task is missing, is a task like any other.
        var loose = Fixtures.task(title: "draft the intro")
        loose.parentID = UUID()
        let other = self.store([loose])
        other.reschedule(loose.id, to: today, hasTime: false)
        XCTAssertEqual(other.task(id: loose.id)?.dueAt, today)
    }

    func testUndoingAnAddAfterTheOtherMacGaveItAStepTakesTheStepToo() async throws {
        let macs = try await TwoMacs.make()
        let essay = macs.a.store.add(title: "history essay")
        try await macs.sync()
        macs.b.store.addStep(to: essay.id, title: "outline")
        try await macs.sync()
        XCTAssertEqual(macs.a.store.steps(of: essay.id).count, 1)

        macs.a.store.undo()
        XCTAssertNil(macs.a.store.task(id: essay.id))
        XCTAssertTrue(macs.a.store.tasks.isEmpty, "no loose step is left behind")
        try await macs.sync()
        try await macs.sync()
        XCTAssertTrue(macs.b.store.tasks.isEmpty)
    }

    func testUndoingAStepDeleteAfterTheOtherMacDeletedItsTaskLeavesItDeleted() async throws {
        let macs = try await TwoMacs.make()
        let essay = macs.a.store.add(title: "history essay")
        let step = try XCTUnwrap(macs.a.store.addStep(to: essay.id, title: "outline"))
        try await macs.sync()
        macs.a.store.deleteStep(step.id)
        macs.b.store.delete(essay.id)
        try await macs.sync()
        try await macs.sync()
        macs.a.store.undo()
        XCTAssertNil(macs.a.store.task(id: step.id), "its task is gone, so the step stays gone")
        try await macs.sync()
        XCTAssertTrue(macs.a.store.tasks.isEmpty)
        XCTAssertTrue(macs.b.store.tasks.isEmpty)
    }

    // MARK: - Sync

    func testAStepAndItsTaskSyncAndTheOtherMacSeesNoLooseRow() async throws {
        let macs = try await TwoMacs.make()
        let essay = macs.a.store.add(title: "history essay")
        macs.a.store.addStep(to: essay.id, title: "outline")
        try await macs.sync()
        XCTAssertEqual(titles(macs.b.store.steps(of: essay.id)), ["outline"])
        XCTAssertEqual(macs.b.store.listRows().map(\.id), [essay.id])
    }

    func testDeletingATaskOnOneMacDeletesTheStepsTheOtherMacAddedMeanwhile() async throws {
        let macs = try await TwoMacs.make()
        let essay = macs.a.store.add(title: "history essay")
        macs.a.store.addStep(to: essay.id, title: "outline")
        try await macs.sync()

        // B deletes the task while A adds a step to it.
        macs.b.store.delete(essay.id)
        let late = macs.a.store.addStep(to: essay.id, title: "draft")
        try await macs.deliver(from: macs.b, to: macs.a)
        XCTAssertNil(macs.a.store.task(id: essay.id))
        XCTAssertNil(late.flatMap { macs.a.store.task(id: $0.id) }, "the remote delete takes the step added here too")
        XCTAssertTrue(macs.a.store.tasks.isEmpty)

        try await macs.sync()
        try await macs.sync()
        XCTAssertTrue(macs.b.store.tasks.isEmpty, "the other Mac hears of the step's delete: no orphan is left")
        XCTAssertEqual(macs.a.replica.state.records.filter { !$0.value.isDeleted }.count, 0)
        XCTAssertEqual(macs.b.replica.state.records.filter { !$0.value.isDeleted }.count, 0)
    }

    func testAStepArrivingForATaskAlreadyDeletedHereIsDeletedRatherThanLeftLoose() async throws {
        let macs = try await TwoMacs.make()
        let essay = macs.a.store.add(title: "history essay")
        try await macs.sync()
        macs.b.store.delete(essay.id)
        macs.a.store.addStep(to: essay.id, title: "outline")
        // B hears of the step before A hears of the delete.
        try await macs.deliver(from: macs.a, to: macs.b)
        XCTAssertTrue(macs.b.store.listRows().isEmpty, "B deletes it on arrival")
        try await macs.sync()
        try await macs.sync()
        XCTAssertTrue(macs.a.store.tasks.isEmpty)
        XCTAssertTrue(macs.b.store.tasks.isEmpty)
    }
}
