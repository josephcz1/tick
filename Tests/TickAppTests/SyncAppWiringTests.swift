import AppKit
import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// Done means check 7: the real app wiring syncs by itself.
///
/// Two `AppEnvironment`s, each with its own database, share one temporary sync folder.
/// The only things the test drives are what the system would: the scheduler's delay
/// running out, and the watcher event the folder change would cause. No import is called
/// by hand.
@MainActor
final class SyncAppWiringTests: XCTestCase {
    /// A scheduler that runs what it holds when the test says.
    final class ManualScheduler: SyncScheduler {
        private var pending: (@MainActor () -> Void)?

        func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) {
            pending = work
        }

        func runPending() {
            let work = pending
            pending = nil
            work?()
        }
    }

    /// A scheduler that runs what it is handed at once, as a quit timer whose limit has
    /// already passed.
    final class ImmediateScheduler: SyncScheduler {
        func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) {
            work()
        }
    }

    /// A watcher the test fires by hand, as FSEvents would on a delivery.
    final class ManualWatcher: SyncWatcher {
        private var onChange: (@MainActor () -> Void)?

        func start(_ onChange: @escaping @MainActor () -> Void) {
            self.onChange = onChange
        }

        func stop() {
            onChange = nil
        }

        func fire() {
            onChange?()
        }
    }

    /// One Mac running the real app wiring.
    @MainActor
    struct Mac {
        let environment: AppEnvironment
        let scheduler: ManualScheduler
        let watcher: ManualWatcher

        var store: TaskStore { environment.store }
        var controller: AppController { environment.controller }

        /// Let the publish the last edit asked for run, and wait for it.
        func publish() async {
            scheduler.runPending()
            await environment.syncRunner?.idle()
        }

        /// The folder changed under this Mac.
        func folderChanged() async {
            watcher.fire()
            await environment.syncRunner?.idle()
            try? await store.flush()
        }
    }

    /// A Mac whose database is `<container>/<name>/<database>`. Its sync lock sits beside
    /// the database, so two environments in one folder are two Ticks on one Mac.
    /// `waitForSync: false` returns as soon as the list has loaded, with sync still
    /// starting. The quit timer never fires unless the test hands it one that does.
    private func makeMac(
        _ name: String, root: URL, container: URL, database: String = "tasks.sqlite", waitForSync: Bool = true,
        quitTimer: any SyncScheduler = ManualScheduler()
    ) async throws -> Mac {
        let scheduler = ManualScheduler()
        let watcher = ManualWatcher()
        let databaseURL = container.appendingPathComponent("\(name)/\(database)")
        try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let configuration = try XCTUnwrap(AppSyncConfiguration.make(
            root: root, databaseURL: databaseURL, hardware: "hardware-\(name)", name: name, today: AppFixtures.now,
            makeWatcher: { _ in watcher }, scheduler: scheduler, quitTimer: quitTimer))
        let environment = AppEnvironment(openDatabase: { try TaskDatabase.open(at: databaseURL) }, session: nil, sync: configuration)
        // Tests never read the wall clock.
        environment.store.clock = AppFixtures.clock
        environment.store.lastSeenAt = AppFixtures.now
        environment.undoManager.groupsByEvent = false
        await environment.load()
        if waitForSync {
            await environment.syncStarted()
            XCTAssertNotNil(environment.syncRunner, "\(name) is syncing")
            await environment.syncRunner?.idle()
        }
        return Mac(environment: environment, scheduler: scheduler, watcher: watcher)
    }

    func testATaskCapturedOnOneMacAppearsOnTheOtherAndATickComesBack() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container)
        let b = try await makeMac("mac-b", root: root, container: container)

        a.controller.captureText = "buy oat milk"
        a.controller.perform(.commitCapture(verbatim: false))
        let added = try XCTUnwrap(a.store.tasks.first { $0.title == "buy oat milk" })
        await a.publish()
        await b.folderChanged()

        XCTAssertEqual(b.store.task(id: added.id)?.title, "buy oat milk", "B has it with no import called by hand")

        b.store.selectedTaskID = added.id
        b.store.focus = .browsing
        b.controller.perform(.toggleComplete)
        XCTAssertTrue(b.store.task(id: added.id)?.isCompleted ?? false)
        await b.publish()
        await a.folderChanged()

        XCTAssertTrue(a.store.task(id: added.id)?.isCompleted ?? false, "and B's tick reached A")
    }

    func testAnOpenPopoverHoldsChangesFromTheOtherMacUntilItCloses() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container)
        let b = try await makeMac("mac-b", root: root, container: container)
        let task = a.store.add(title: "renew passport")
        await a.publish()
        await b.folderChanged()

        b.store.selectedTaskID = task.id
        b.store.focus = .browsing
        b.controller.perform(.openNotes)
        XCTAssertTrue(b.store.holdsRemoteChanges)
        a.store.editTitle(task.id, to: "renew passport before the trip", reparse: false)
        await a.publish()
        await b.folderChanged()
        XCTAssertEqual(b.store.task(id: task.id)?.title, "renew passport", "not under the open notes box")

        b.controller.closeNotes()
        XCTAssertFalse(b.store.holdsRemoteChanges)
        XCTAssertEqual(b.store.task(id: task.id)?.title, "renew passport before the trip")
    }

    func testAnOpenDatePopoverHoldsChangesFromTheOtherMacUntilItCloses() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container)
        let b = try await makeMac("mac-b", root: root, container: container)
        let task = a.store.add(title: "call the dentist")
        await a.publish()
        await b.folderChanged()

        b.store.selectedTaskID = task.id
        b.store.focus = .browsing
        b.controller.requestDatePopover(for: task.id)
        XCTAssertTrue(b.store.holdsRemoteChanges)
        a.store.editTitle(task.id, to: "call the dentist about Friday", reparse: false)
        await a.publish()
        await b.folderChanged()
        XCTAssertEqual(b.store.task(id: task.id)?.title, "call the dentist", "not under the open date popover")

        b.controller.dismissDatePopover()
        XCTAssertFalse(b.store.holdsRemoteChanges)
        XCTAssertEqual(b.store.task(id: task.id)?.title, "call the dentist about Friday")
    }

    func testClosingTheNotesBoxUnchangedLeavesTheOtherMacsNotes() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container)
        let b = try await makeMac("mac-b", root: root, container: container)
        let task = a.store.add(title: "renew passport")
        a.store.editNotes(task.id, to: "form DS-82")
        await a.publish()
        await b.folderChanged()

        b.store.selectedTaskID = task.id
        b.store.focus = .browsing
        b.controller.perform(.openNotes)
        XCTAssertEqual(b.controller.notesDraft, "form DS-82")
        a.store.editNotes(task.id, to: "form DS-82, two photos")
        await a.publish()
        await b.folderChanged()
        XCTAssertEqual(b.store.task(id: task.id)?.notes, "form DS-82", "not under the open notes box")

        b.controller.closeNotes()
        XCTAssertEqual(b.store.task(id: task.id)?.notes, "form DS-82, two photos", "B typed nothing")
        await b.publish()
        await a.folderChanged()
        XCTAssertEqual(a.store.task(id: task.id)?.notes, "form DS-82, two photos", "and nothing undid A's notes")
    }

    func testClosingTheNotesBoxWithANewDraftWinsOverTheOtherMacsNotes() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container)
        let b = try await makeMac("mac-b", root: root, container: container)
        let task = a.store.add(title: "renew passport")
        a.store.editNotes(task.id, to: "form DS-82")
        await a.publish()
        await b.folderChanged()

        b.store.selectedTaskID = task.id
        b.store.focus = .browsing
        b.controller.perform(.openNotes)
        a.store.editNotes(task.id, to: "form DS-82, two photos")
        await a.publish()
        await b.folderChanged()

        b.store.clock = AppFixtures.clock.advanced(by: 60)
        b.controller.notesDraft = "form DS-82, two photos, old passport"
        b.controller.closeNotes()
        XCTAssertEqual(b.store.task(id: task.id)?.notes, "form DS-82, two photos, old passport", "B's draft is the later edit")
        await b.publish()
        await a.folderChanged()
        XCTAssertEqual(a.store.task(id: task.id)?.notes, "form DS-82, two photos, old passport")
    }

    func testWakingAndComingForwardPullWhatTheOtherMacPublished() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container)
        let b = try await makeMac("mac-b", root: root, container: container)

        let woke = a.store.add(title: "sent while B slept")
        await a.publish()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        await b.environment.syncRunner?.idle()
        XCTAssertNotNil(b.store.task(id: woke.id), "a wake pulls, with no folder event")

        let forward = a.store.add(title: "sent while B was behind other windows")
        await a.publish()
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await b.environment.syncRunner?.idle()
        XCTAssertNotNil(b.store.task(id: forward.id), "coming forward pulls, with no folder event")
    }

    func testQuittingPublishesWhatIsQueuedAndThenSyncStops() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container)
        let b = try await makeMac("mac-b", root: root, container: container)

        // Quit before the publish delay runs out: the quit sends it.
        let last = a.store.add(title: "added just before quitting")
        let quit = await a.environment.shutdown()
        XCTAssertTrue(quit)
        await b.folderChanged()
        XCTAssertNotNil(b.store.task(id: last.id), "the quit published it")

        // Nothing wakes a stopped runner: not the folder, not a pull, not a delay.
        XCTAssertEqual(a.environment.syncRunner?.isRunning, false)
        let after = b.store.add(title: "added after A quit")
        await b.publish()
        a.watcher.fire()
        a.environment.syncRunner?.pullNow()
        a.environment.syncRunner?.publishSoon()
        a.scheduler.runPending()
        await a.environment.syncRunner?.idle()
        XCTAssertNil(a.store.task(id: after.id), "A no longer reads the folder")
    }

    func testQuittingWhileSyncIsStillStartingWaitsForItAndPublishes() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let b = try await makeMac("mac-b", root: root, container: container)
        let a = try await makeMac("mac-a", root: root, container: container, waitForSync: false)

        let last = a.store.add(title: "added while sync was starting")
        let quit = await a.environment.shutdown()
        XCTAssertTrue(quit)
        XCTAssertEqual(a.environment.syncRunner?.isRunning, false, "the start finished inside the quit, which then stopped it")
        await b.folderChanged()
        XCTAssertNotNil(b.store.task(id: last.id), "the quit waited for the start, then published")
    }

    func testAQuitThatRunsOutOfTimeLeavesWhatIsQueuedForTheNextLaunch() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container, quitTimer: ImmediateScheduler())

        let last = a.store.add(title: "added as the quit ran out of time")
        let quit = await a.environment.shutdown()
        XCTAssertTrue(quit, "the quit did not wait for the publish")
        XCTAssertEqual(a.environment.syncRunner?.isRunning, false)
        let outbox = try XCTUnwrap(a.store.database).loadOutbox()
        XCTAssertTrue(outbox.contains { $0.taskOp?.taskID == last.id }, "it waits in the outbox for the next launch")
    }

    func testAStartThatOutlastsTheQuitIsLeftStopped() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container, waitForSync: false, quitTimer: ImmediateScheduler())
        let task = a.store.add(title: "added while sync was starting")

        let quit = await a.environment.shutdown()
        XCTAssertTrue(quit, "the quit did not wait for the start")
        await a.environment.syncStarted()
        // Whichever way the start and the last save interleave, nothing syncs after the
        // quit, and an identity is only ever saved with the seed on disk; without one, the
        // next launch is the first sync again.
        XCTAssertNotEqual(a.environment.syncRunner?.isRunning, true, "a start finishing after the quit stays stopped")
        let database = try XCTUnwrap(a.store.database)
        if try database.loadIdentity() != nil {
            XCTAssertNotNil(try database.loadSyncState()[task.id], "an identity saved with its seed")
        }
    }

    func testAQuitThatCannotSaveKeepsTickSyncing() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container)
        let b = try await makeMac("mac-b", root: root, container: container)
        let database = try XCTUnwrap(a.store.database)
        try await database.writer.write { db in
            try db.execute(sql: "CREATE TRIGGER reject_write BEFORE INSERT ON tasks BEGIN SELECT RAISE(FAIL, 'storage unavailable'); END")
        }
        a.store.add(title: "cannot be saved")
        let quit = await a.environment.shutdown()
        XCTAssertFalse(quit, "Tick stays open")

        XCTAssertEqual(a.environment.syncRunner?.isRunning, true)
        // A pull saves first, so nothing arrives until storage works again.
        try await database.writer.write { db in
            try db.execute(sql: "DROP TRIGGER reject_write")
        }
        let fromB = b.store.add(title: "still arrives")
        await b.publish()
        await a.folderChanged()
        XCTAssertNotNil(a.store.task(id: fromB.id), "A still reads the folder")
    }

    func testASecondTickOnTheSameMacLeavesSyncOffAndTheListWorks() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let first = try await makeMac("mac-a", root: root, container: container)
        let second = try await makeMac("mac-a", root: root, container: container, database: "copy.sqlite", waitForSync: false)
        await second.environment.syncStarted()

        XCTAssertNotNil(first.environment.syncRunner)
        XCTAssertNil(second.environment.syncRunner, "the lock is held by the first Tick")
        XCTAssertTrue(second.controller.acceptsInput)
        second.controller.captureText = "still works"
        second.controller.perform(.commitCapture(verbatim: true))
        XCTAssertEqual(second.store.tasks.map(\.title), ["still works"])
    }

    func testWhatIsWrongWithSyncReachesTheFooterAndLeavesWhenFixed() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let cloudDocs = container.appendingPathComponent("com~apple~CloudDocs", isDirectory: true)
        let a = try await makeMac("mac-a", root: cloudDocs.appendingPathComponent("Tick Sync"), container: container)

        XCTAssertEqual(a.controller.syncProblem, .iCloudDriveOff)
        XCTAssertEqual(FooterView(store: a.store, syncProblem: a.controller.syncProblem).status, "iCloud Drive is off. Not syncing.")

        try FileManager.default.createDirectory(at: cloudDocs, withIntermediateDirectories: false)
        await a.folderChanged()
        XCTAssertNil(a.controller.syncProblem, "the pull found iCloud Drive back and published")
        XCTAssertEqual(FooterView(store: a.store, syncProblem: a.controller.syncProblem).status, "")
    }

    func testAFailedRetryIsNotRetriedByEveryPullWithinAMinute() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container)
        let device = try XCTUnwrap(a.environment.syncRunner?.engine.folder.device)
        let folder = root.appendingPathComponent("devices/\(device.rawValue)", isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        }

        a.store.add(title: "cannot go out yet")
        await a.publish()
        XCTAssertEqual(a.controller.syncProblem, .cannotWrite)
        await a.folderChanged()
        XCTAssertEqual(a.controller.syncProblem, .cannotWrite, "the pull's retry failed too")

        // Fixed now, but the next pulls within the minute do not try again.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        await a.folderChanged()
        XCTAssertEqual(a.controller.syncProblem, .cannotWrite, "held back after a failed retry")

        a.store.clock = AppFixtures.clock.advanced(by: SyncRunner.retryBackoff)
        await a.folderChanged()
        XCTAssertNil(a.controller.syncProblem, "a minute on, the retry goes out and works")
    }

    func testTheAwaySummaryComesBeforeASyncProblemUntilTheFirstInteraction() throws {
        let (store, _) = AppFixtures.store(tasks: [AppFixtures.task("old", dueAt: AppFixtures.now.addingTimeInterval(-3 * 86_400))])
        store.lastSeenAt = AppFixtures.now.addingTimeInterval(-3 * 86_400)
        store.rollDayForwardIfNeeded()
        let away = try XCTUnwrap(store.awaySummary, "a three-day absence")

        XCTAssertEqual(FooterView(store: store, syncProblem: .iCloudDriveOff).status, "Away \(away.days) days · \(away.carried) carried")
        store.clearAwaySummary()
        XCTAssertEqual(FooterView(store: store, syncProblem: .iCloudDriveOff).status, "iCloud Drive is off. Not syncing.")
    }

    func testANewDaySendsTheHeartbeatWithNoEditsAtAll() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container)
        let b = try await makeMac("mac-b", root: root, container: container)
        await a.folderChanged()
        let device = try XCTUnwrap(b.environment.syncRunner?.engine.folder.device)
        let before = try XCTUnwrap(a.environment.syncRunner?.engine.devices[device]?.heartbeat)

        b.store.clock = AppFixtures.clock.advanced(by: 86_400)
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        await b.environment.syncRunner?.idle()
        await a.folderChanged()

        let after = try XCTUnwrap(a.environment.syncRunner?.engine.devices[device]?.heartbeat)
        XCTAssertEqual(after - before, 86_400_000, "B said it was alive a day later")
    }

    /// Subtasks added in the add row a task's `+` opens reach the other Mac under their
    /// task, in order, as typed; undoing one there takes it away on the other Mac too.
    func testSubtasksAddedInTheAddRowReachTheOtherMac() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container)
        let b = try await makeMac("mac-b", root: root, container: container)
        let essay = a.store.add(title: "history essay")
        await a.publish()
        await b.folderChanged()

        a.controller.beginAddingSubtask(to: essay.id)
        for title in ["outline", "draft by friday"] {
            a.controller.inlineEditText = title
            XCTAssertTrue(a.controller.handle(KeyChord(.return)))
        }
        XCTAssertTrue(a.controller.handle(KeyChord(.escape)))
        await a.publish()
        await b.folderChanged()

        XCTAssertEqual(b.store.steps(of: essay.id).map(\.title), ["outline", "draft by friday"])
        XCTAssertNil(b.store.steps(of: essay.id).last?.deadlineAt, "a subtask's words are never read as a date")
        XCTAssertEqual(b.store.listRows().map(\.id), [essay.id], "no subtask is a loose row on the other Mac")

        XCTAssertEqual(a.environment.undoManager.undoActionName, "Add Subtask")
        a.controller.perform(.undo)
        await a.publish()
        await b.folderChanged()
        XCTAssertEqual(b.store.steps(of: essay.id).map(\.title), ["outline"], "each subtask is its own undo step, on both Macs")
    }

    /// The other Mac deleting or ticking off a task never leaves an add row open under it.
    /// Its changes wait while the row is open, as they wait for any edit, and arrive when it
    /// closes; and when a click on a task's `+` settles another edit and lets them in, the
    /// row does not open under a task they took away or ticked off, leaving the list with
    /// the keyboard rather than an edit with no field.
    func testTheOtherMacTakingAwayOrTickingOffTheTaskNeverStrandsTheAddRow() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container)
        let b = try await makeMac("mac-b", root: root, container: container)
        let essay = a.store.add(title: "history essay")
        let call = a.store.add(title: "call mom")
        let walk = a.store.add(title: "walk the dog")
        let rent = a.store.add(title: "pay rent")
        await a.publish()
        await b.folderChanged()

        // Open on the essay while B deletes it: the deletion waits for the row.
        a.store.selectedTaskID = essay.id
        a.store.focus = .browsing
        a.controller.beginAddingSubtask(to: essay.id)
        b.store.delete(essay.id)
        await b.publish()
        await a.folderChanged()
        XCTAssertNotNil(a.store.task(id: essay.id), "the deletion waits while the row is open")
        XCTAssertEqual(a.controller.subtaskDraft?.parentID, essay.id)
        XCTAssertTrue(a.controller.handle(KeyChord(.escape)))
        XCTAssertNil(a.store.task(id: essay.id), "and arrives when it closes")
        XCTAssertEqual(a.store.focus, .browsing)
        XCTAssertNotEqual(a.store.selectedTaskID, essay.id, "the selection moved off the deleted task")

        // With an edit open, B deletes the walk and ticks off the rent; both wait. A click on
        // either one's `+` settles the edit, lets them in, and opens nothing.
        for (target, change) in [(walk.id, { b.store.delete(walk.id) }), (rent.id, { b.store.toggleComplete(rent.id) })] {
            a.controller.beginAddingSubtask(to: call.id)
            a.controller.inlineEditText = "dial"
            change()
            await b.publish()
            await a.folderChanged()
            a.controller.beginAddingSubtask(to: target)
            XCTAssertNil(a.controller.subtaskDraft, "no row under a task the other Mac took away or ticked off")
            XCTAssertEqual(a.store.focus, .browsing, "the list holds the keyboard, not an edit with no field")
            XCTAssertFalse(a.store.isInteracting)
            XCTAssertFalse(a.store.hasHeldIncoming, "B's change is in")
        }
        XCTAssertNil(a.store.task(id: walk.id))
        XCTAssertEqual(a.store.task(id: rent.id)?.isCompleted, true)
        XCTAssertEqual(a.store.steps(of: call.id).map(\.title), ["dial", "dial"], "each draft was kept as the edit settled")
    }

    /// A click on a checkbox, or the row menu's Complete, moves on from an open edit, which
    /// lets in the changes from the other Mac that waited for it. A click that meant "done"
    /// on a task the other Mac has just ticked off leaves it ticked off rather than
    /// reopening it, and one on a task the other Mac deleted does nothing; what was typed
    /// is kept either way.
    func testAClickThatMeantDoneNeverReopensATaskTheOtherMacTickedOff() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container)
        let b = try await makeMac("mac-b", root: root, container: container)
        let essay = a.store.add(title: "history essay")
        let call = a.store.add(title: "call mom")
        let rent = a.store.add(title: "pay rent")
        let walk = a.store.add(title: "walk the dog")
        await a.publish()
        await b.folderChanged()

        // A is adding a subtask to the essay while B ticks off the call.
        a.controller.beginAddingSubtask(to: essay.id)
        a.controller.inlineEditText = "outline"
        b.store.toggleComplete(call.id)
        await b.publish()
        await a.folderChanged()
        XCTAssertEqual(a.store.task(id: call.id)?.isCompleted, false, "B's tick waits while the row is open")
        a.controller.toggleComplete(call.id, shownDone: false)
        XCTAssertEqual(a.store.task(id: call.id)?.isCompleted, true, "B's tick is in, and the click did not undo it")
        XCTAssertEqual(a.store.steps(of: essay.id).map(\.title), ["outline"], "the draft was kept as the row closed")
        XCTAssertEqual(a.environment.undoManager.undoActionName, "Add Subtask", "the click recorded nothing")
        XCTAssertFalse(a.store.hasHeldIncoming)

        // A is renaming the walk while B deletes the rent: the click on the rent's checkbox
        // does nothing, and the new title is kept.
        a.controller.beginInlineEdit(for: walk.id)
        a.controller.inlineEditText = "walk the dog twice"
        b.store.delete(rent.id)
        await b.publish()
        await a.folderChanged()
        XCTAssertNotNil(a.store.task(id: rent.id), "B's deletion waits while the title is edited")
        a.controller.toggleComplete(rent.id, shownDone: false)
        XCTAssertNil(a.store.task(id: rent.id))
        XCTAssertEqual(a.store.task(id: walk.id)?.title, "walk the dog twice")
        XCTAssertEqual(a.store.focus, .browsing)

        // The row menu's Complete, picked while A adds a subtask and B ticks off the walk.
        a.controller.beginAddingSubtask(to: essay.id)
        a.controller.inlineEditText = "draft"
        b.store.toggleComplete(walk.id)
        await b.publish()
        await a.folderChanged()
        XCTAssertEqual(a.store.task(id: walk.id)?.isCompleted, false, "B's tick waits while the row is open")
        a.controller.perform(.toggleComplete, onRow: walk.id)
        XCTAssertEqual(a.store.task(id: walk.id)?.isCompleted, true, "Complete did not reopen what B ticked off")
        XCTAssertEqual(a.store.steps(of: essay.id).map(\.title), ["outline", "draft"])

        // With nothing waiting, the click ticks off as ever, and reopens what it showed done.
        a.controller.toggleComplete(essay.id, shownDone: false)
        XCTAssertEqual(a.store.task(id: essay.id)?.isCompleted, true)
        a.controller.toggleComplete(walk.id, shownDone: true)
        XCTAssertEqual(a.store.task(id: walk.id)?.isCompleted, false)
        await a.publish()
        await b.folderChanged()
        XCTAssertEqual(b.store.task(id: call.id)?.isCompleted, true, "and B still has the call ticked off")
        XCTAssertEqual(b.store.task(id: essay.id)?.isCompleted, true)
        XCTAssertEqual(b.store.task(id: walk.id)?.isCompleted, false)
    }

    /// A row's menu picked while A edits a title and B has deleted that row: settling the
    /// edit lets B's deletion in, and then every item does nothing, rather than select a row
    /// that is gone or act on the row that was selected. The title is kept, the edited row
    /// stays selected and untouched, nothing opens, and the title is the last undo step.
    func testARowMenuItemOnARowTheOtherMacDeletedDoesNothing() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container)
        let b = try await makeMac("mac-b", root: root, container: container)
        let walk = a.store.add(title: "walk the dog")
        let actions: [AppAction] = [.deleteSelection, .beginInlineEdit, .toggleComplete, .schedule(.tomorrow),
                                    .schedule(.clear), .openNotes, .openDatePopover, .clearDeadline]
        let gone = actions.indices.map { a.store.add(title: "errand \($0) by friday") }
        await a.publish()
        await b.folderChanged()

        for (action, row) in zip(actions, gone) {
            let before = try XCTUnwrap(a.store.task(id: walk.id))
            a.controller.beginInlineEdit(for: walk.id)
            a.controller.inlineEditText = before.title + " again"
            b.store.delete(row.id)
            await b.publish()
            await a.folderChanged()
            XCTAssertNotNil(a.store.task(id: row.id), "\(action): B's deletion waits while the title is edited")

            a.controller.perform(action, onRow: row.id)
            XCTAssertNil(a.store.task(id: row.id), "\(action): B's deletion is in")
            let after = try XCTUnwrap(a.store.task(id: walk.id), "\(action): the edited row is not deleted")
            XCTAssertEqual(after.title, before.title + " again", "\(action): the title is kept")
            XCTAssertEqual(after.isCompleted, before.isCompleted, "\(action)")
            XCTAssertEqual(after.dueAt, before.dueAt, "\(action)")
            XCTAssertEqual(after.deadlineAt, before.deadlineAt, "\(action)")
            XCTAssertEqual(a.store.selectedTaskID, walk.id, "\(action): the selection stays on the edited row")
            XCTAssertEqual(a.store.focus, .browsing, "\(action): no edit opens")
            XCTAssertNil(a.controller.notesTaskID, "\(action): no notes box opens")
            XCTAssertNil(a.controller.datePopoverTaskID, "\(action): no date popover opens")
            XCTAssertFalse(a.store.hasHeldIncoming)

            // The last undo step is the title: the item recorded nothing.
            a.environment.undoManager.undo()
            XCTAssertEqual(a.store.task(id: walk.id)?.title, before.title, "\(action): undo takes back the title")
            a.environment.undoManager.redo()
            XCTAssertEqual(a.store.task(id: walk.id)?.title, before.title + " again")
        }
        XCTAssertEqual(a.store.tasks.filter { !a.store.isSubtask($0) }.map(\.id), [walk.id], "only the edited row is left")
    }

    func testARemoteDeleteOfTheSelectedRowMovesTheSelectionToItsNeighbour() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeMac("mac-a", root: root, container: container)
        let b = try await makeMac("mac-b", root: root, container: container)
        // Undated and untagged, so B shows them in its Inbox.
        b.store.destination = .inbox
        let first = a.store.add(title: "first")
        let second = a.store.add(title: "second")
        await a.publish()
        await b.folderChanged()

        let ordered = b.store.orderedTaskIDs()
        guard ordered.count == 2 else { return XCTFail("B should have both tasks, has \(ordered.count)") }
        b.store.selectedTaskID = ordered[0]
        a.store.delete(ordered[0])
        await a.publish()
        await b.folderChanged()

        XCTAssertEqual(b.store.selectedTaskID, ordered[1], "the selection moved to the row that took its place")
        XCTAssertEqual(Set([first.id, second.id]).subtracting([ordered[0]]), [ordered[1]])

        // One batch deleting the selected row and one above it: the row below takes its place.
        for title in ["third", "fourth", "fifth", "sixth"] {
            a.store.add(title: title)
        }
        await a.publish()
        await b.folderChanged()
        let five = b.store.orderedTaskIDs()
        guard five.count == 5 else { return XCTFail("B should have five tasks, has \(five.count)") }
        b.store.selectedTaskID = five[2]
        a.store.delete(five[0])
        a.store.delete(five[2])
        await a.publish()
        await b.folderChanged()

        XCTAssertEqual(b.store.orderedTaskIDs(), [five[1], five[3], five[4]])
        XCTAssertEqual(b.store.selectedTaskID, five[3], "as deleting both here would leave it")
    }

    func testTheLiveDatabaseIsNeverPlacedInsideTheSyncFolder() throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        func configuration(database: URL) -> AppSyncConfiguration? {
            AppSyncConfiguration.make(
                root: root, databaseURL: database, hardware: "x", name: "x", today: AppFixtures.now,
                makeWatcher: { _ in ManualWatcher() }, scheduler: ManualScheduler(), quitTimer: ManualScheduler())
        }
        XCTAssertNil(configuration(database: root.appendingPathComponent("tasks.sqlite")))
        XCTAssertNil(configuration(database: container.appendingPathComponent("tick sync/tasks.sqlite")),
                     "the Mac's volume ignores case, so neither does the guard")
        let outside = try XCTUnwrap(configuration(database: container.appendingPathComponent("Tick/tasks.sqlite")))
        XCTAssertEqual(outside.setup.backupURL.lastPathComponent, "tasks-backup-presync-2026-09-22.sqlite")
        XCTAssertEqual(outside.setup.lockURL, container.appendingPathComponent("Tick/sync.lock"))
    }

    func testTheInstalledAppSyncsThroughTickSyncInICloudDriveAndTestsNever() throws {
        let root = AppSyncConfiguration.iCloudDriveRoot(home: URL(fileURLWithPath: "/Users/someone"))
        XCTAssertEqual(root.path, "/Users/someone/Library/Mobile Documents/com~apple~CloudDocs/Tick Sync")
        XCTAssertNil(AppEnvironment(openDatabase: { try TaskDatabase.inMemory() }, session: nil).syncConfiguration,
                     "an environment a test builds never syncs unless it is handed a folder")
    }
}

/// A fresh temporary folder standing in for iCloud Drive's own, removed by the test's
/// teardown.
@MainActor
func makeTemporaryCloudDrive(for test: XCTestCase) throws -> URL {
    let container = FileManager.default.temporaryDirectory
        .appendingPathComponent("tick-sync-app-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
    test.addTeardownBlock {
        try? FileManager.default.removeItem(at: container)
    }
    return container
}
