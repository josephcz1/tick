import AppKit
import SwiftUI
import TickCore
import os

/// The app entry point.
///
/// One window, one list. Core task rules live in `TickCore`; UI routing lives here.
///
/// - Note: `TickCore.Task` shadows `_Concurrency.Task` in every file that imports
///   `TickCore`. Spell the concurrency type `_Concurrency.Task` here.
@main
struct TickApp: App {
    @NSApplicationDelegateAdaptor(TickAppDelegate.self) private var delegate

    /// Everything with a process lifetime. Held by the environment, not by this struct,
    /// because the app delegate needs the same store at termination.
    private let environment = AppEnvironment.shared

    var body: some Scene {
        Window(environment.flavor.displayName, id: AppEnvironment.mainWindowID) {
            RootView(controller: environment.controller)
        }
        .defaultSize(width: 420, height: 640)
        .windowResizability(.contentMinSize)
        .commands {
            TickCommands(controller: environment.controller) {
                environment.summonQuickCapture()
            }
        }
    }
}

// MARK: - Process-lifetime state

/// The store, the controller, the undo manager and the day-boundary observers.
///
/// A single owner for all four, because three of them outlive any view: the undo manager
/// must be strongly retained somewhere (`TaskStore.undoManager` is deliberately `weak`,
/// so an unretained manager would silently make Cmd-Z a no-op), the observers must
/// survive as long as the app, and the write queue has to be flushed at termination after
/// the last view is gone.
@MainActor
final class AppEnvironment {
    /// The app's environment, and the only one that syncs, through the `Tick Sync`
    /// folder in iCloud Drive, and only as the standard flavor. Every test builds its
    /// own, which never does unless the test hands it a temporary folder.
    static let shared = launching(.current())

    /// The environment a launch of `flavor` runs: its own database folder under
    /// `support`, and sync only where the flavor has it. Self-update rides on the sync
    /// configuration, so a Tick without one never checks for, offers or publishes a
    /// build. Nothing is resolved outside the flavor's own folder, so a preview never
    /// creates or opens the standard Tick's data.
    ///
    /// `makeSync` builds the sync configuration for the database at a URL; a flavor that
    /// does not sync never calls it.
    static func launching(
        _ flavor: AppFlavor,
        support: () throws -> URL = AppFlavor.applicationSupport,
        session: (any SessionState)? = UserDefaultsSessionState(),
        makeSync: (URL) -> AppSyncConfiguration? = AppSyncConfiguration.iCloudDrive(databaseURL:)
    ) -> AppEnvironment {
        let databaseURL = Result { try flavor.databaseURL(in: support()) }
        let sync = flavor.syncs ? (try? databaseURL.get()).flatMap(makeSync) : nil
        return AppEnvironment(
            openDatabase: { try TaskDatabase.open(at: databaseURL.get()) },
            session: session,
            sync: sync,
            flavor: flavor,
            studyNotifier: SystemStudyNotifier(),
            studySound: SystemStudySound())
    }

    /// The scene id of the one window.
    static let mainWindowID = "tick-main"

    let store: TaskStore
    let controller: AppController

    /// Which Tick this is. See ``AppFlavor``.
    let flavor: AppFlavor

    /// The undo manager Cmd-Z drives. Owned here; `store.undoManager` is a weak reference
    /// to exactly this object.
    let undoManager = UndoManager()

    /// The Dock icon badge counting open tasks left in Today. Starts following the store
    /// in ``start()``.
    let dockBadge: DockBadge

    /// Kept only so the observers are not deallocated. They live for the whole process,
    /// so they are never removed.
    private var observers: [any NSObjectProtocol] = []

    private var hasStarted = false
    private var loadTask: _Concurrency.Task<Void, Never>?

    /// Where and how this environment syncs, or `nil` for none.
    let syncConfiguration: AppSyncConfiguration?

    /// What runs sync once it has started; `nil` before then, with sync off, or when
    /// another Tick on this Mac already syncs.
    private(set) var syncRunner: SyncRunner?

    /// Turning sync on, which runs after the list loads and off the path the user waits
    /// on: it reads the sync folder, and a file iCloud has evicted downloads first.
    private var syncStart: _Concurrency.Task<Void, Never>?

    /// How long quitting waits for sync: a start still running, then a last publish.
    static let syncQuitLimit: Duration = .seconds(3)

    /// Set once quitting has stopped sync, before it writes the database for the last
    /// time; cleared if that write fails and Tick stays open.
    private var syncHasStopped = false

    /// Launch instrumentation; measurement limits are in `docs/performance-contract.md`.
    private let launchSignpost = OSSignpostID(log: TickLog.signposts)

    private var hasPaintedFirstFrame = false

    /// The global Quick Capture key, held for the life of the process once launch
    /// finishes. `nil` before that and after termination releases it.
    private var quickCaptureHotKey: GlobalHotKey?

    /// Re-creates the main window scene. Handed over by the root view, because
    /// `openWindow` is only reachable from inside a scene.
    ///
    /// Closing the window leaves Tick running, its study timer in the menu bar, so this is
    /// how Quick Capture and a click on the Dock icon bring the window back.
    var openMainWindow: (() -> Void)?

    /// Brings Tick in front of whatever app the person is using, un-hiding it first. A test
    /// hands in its own, so the test process never takes the keyboard from the person at
    /// the Mac.
    var bringAppForward: () -> Void = {
        NSApplication.shared.unhide(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    /// The study timer's item in the menu bar, from launch until quit. `nil` in tests,
    /// which never put an item in the real menu bar.
    private var statusItem: NSStatusItem?

    /// What drives ``statusItem``'s label and menu.
    private(set) var menuBarTimer: MenuBarTimer?

    init(
        openDatabase: () throws -> TaskDatabase = { try TaskDatabase.open(at: try TaskDatabase.defaultURL()) },
        session: (any SessionState)? = UserDefaultsSessionState(),
        sync: AppSyncConfiguration? = nil,
        flavor: AppFlavor = .standard,
        studyNotifier: any StudyNotifier = QuietStudyNotifier(),
        studySound: any StudySound = QuietStudySound()
    ) {
        self.flavor = flavor
        self.syncConfiguration = sync
        os_signpost(.begin, log: TickLog.signposts, name: "launch.firstFrame", signpostID: launchSignpost)

        var database: TaskDatabase?
        var writeQueue: WriteQueue?
        var persistenceMessage: String?
        do {
            let opened = try openDatabase()
            database = opened
            writeQueue = WriteQueue(database: opened)
        } catch {
            persistenceMessage = "Task storage is unavailable. Editing is disabled. Restart Tick to retry. \(error.localizedDescription)"
            TickLog.database.error("could not open the database: \(error, privacy: .public)")
        }

        // `lastSeenAt` lives in `UserDefaults`, not in the task table, whose columns are
        // the task and nothing else. Without persisting it every launch looks like the
        // first one, so `Away N days · M carried` could never appear after a quit.
        let store = TaskStore(
            clock: SystemClock(),
            database: database,
            writeQueue: writeQueue,
            session: session
        )
        self.store = store
        // A timer's sound and notification are the app's alone: an environment a test
        // builds stays quiet.
        self.controller = AppController(store: store, flavor: flavor, studyNotifier: studyNotifier, studySound: studySound)
        self.dockBadge = DockBadge(store: store)
        controller.isPersistenceReady = false
        controller.persistenceMessage = persistenceMessage ?? "Loading saved tasks…"
        store.undoManager = undoManager
    }

    /// Called by the root view's first `onAppear`, closing the cold-launch interval.
    /// Idempotent: later appearances are not launches.
    func didPaintFirstFrame() {
        guard !hasPaintedFirstFrame else { return }
        hasPaintedFirstFrame = true
        os_signpost(.end, log: TickLog.signposts, name: "launch.firstFrame", signpostID: launchSignpost)
    }

    /// Load the table and start watching for the day boundary. Idempotent.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        observeDayBoundary()
        dockBadge.start()
        controller.studyTicker.start()

        loadTask = _Concurrency.Task {
            await load()
        }
    }

    func load() async {
        guard store.database != nil else { return }
        do {
            try await store.load()
            controller.isPersistenceReady = true
            controller.persistenceMessage = nil
        } catch {
            controller.persistenceMessage = "Saved tasks could not be loaded. Editing is disabled. Restart Tick to retry. \(error.localizedDescription)"
            TickLog.store.error("load failed: \(error, privacy: .public)")
            return
        }
        // Sync starts only after the load, so the load can never wipe what sync brings in.
        if syncConfiguration != nil, syncStart == nil {
            syncStart = _Concurrency.Task { await startSync() }
        }
    }

    // MARK: Sync

    /// Turn sync on, then keep it running: publish after local changes, pull when the
    /// folder changes, when the Mac wakes and when Tick comes forward. A start that
    /// fails - iCloud Drive off, a full disk - leaves sync off for this launch; the list
    /// works as before, and the next launch tries again.
    ///
    /// A start that finishes after quitting stopped sync leaves its runner stopped, as the
    /// quit is writing the database for the last time. If that quit fails, it starts it.
    private func startSync() async {
        guard let configuration = syncConfiguration, let database = store.database else { return }
        do {
            guard let engine = try await SyncEngine.start(store: store, database: database, setup: configuration.setup) else {
                TickLog.sync.notice("not syncing this launch")
                return
            }
            let runner = SyncRunner(engine: engine, watcher: configuration.makeWatcher(configuration.setup.root), scheduler: configuration.scheduler)
            runner.onProblemChange = { [controller] in controller.syncProblem = $0 }
            if configuration.updates != nil {
                runner.onIdle = { [weak self] in self?.checkForUpdate() }
                controller.installUpdate = { [weak self] in self?.installOfferedUpdate() }
            }
            syncRunner = runner
            observeSyncTriggers()
            guard !syncHasStopped else { return }
            runner.start()
            TickLog.sync.notice("syncing through \(configuration.setup.root.path, privacy: .public) as \(engine.folder.device.rawValue, privacy: .public)")
        } catch {
            TickLog.sync.error("sync did not start: \(error, privacy: .public)")
        }
    }

    // MARK: Updating Tick

    /// The shelf both Macs publish their builds on, once sync runs.
    private var shelf: AppShelf? {
        guard let folder = syncRunner?.engine.folder else { return nil }
        return AppShelf(root: folder.root, device: folder.device)
    }

    /// The update check under way, so two never overlap.
    private var updateCheck: _Concurrency.Task<Void, Never>?

    /// Publish this build if it is newer than every published one, then offer the newest
    /// build another Mac published, if this Mac can run it, its zip is whole here and no
    /// sync work is unsent.
    /// Runs whenever sync goes idle: after it starts, and after every pull. No timer.
    func checkForUpdate() {
        guard updateCheck == nil else {
            // One under way may have looked before what prompted this arrived.
            checksAgain = true
            return
        }
        guard controller.updateLine != .installing,
              let updates = syncConfiguration?.updates, let shelf, let database = store.database
        else { return }
        let running = updates.running
        updateCheck = _Concurrency.Task { [weak self] in
            var published = await shelf.published()
            if AppUpdate.shouldPublish(running, over: published) {
                do {
                    published[shelf.device] = try await shelf.publish(running)
                    TickLog.app.notice("published build \(running.build) for the other Mac")
                } catch {
                    TickLog.app.error("could not publish build \(running.build): \(error, privacy: .public)")
                }
            }
            // Only a build whose zip is already whole on this Mac is offered; one still on
            // its way is asked for, and the pull its arrival causes looks again.
            let downloaded = await shelf.downloaded(AppUpdate.candidates(for: running, from: published))
            let outboxIsEmpty = await _Concurrency.Task.detached(priority: .utility) {
                (try? database.loadOutbox(limit: 1).isEmpty) ?? false
            }.value
            guard let self else { return }
            updateCheck = nil
            let syncIsIdle = outboxIsEmpty && !store.hasHeldIncoming
            let offer = AppUpdate.offer(for: running, from: downloaded, syncIsIdle: syncIsIdle)
            switch controller.updateLine {
            case .installing:
                break
            case .failed(let build, _) where offer?.build == build:
                // Still the build that failed: keep saying so until the user tries again.
                break
            default:
                // While this Mac's changes wait to go out nothing is offered; the check
                // after they go out offers it again.
                controller.updateLine = offer.map {
                    running.isTranslocated ? .moveToApplications : .ready($0.build, from: $0.device)
                }
            }
            if checksAgain {
                checksAgain = false
                checkForUpdate()
            }
        }
    }

    /// Set when a check was asked for while one ran, so it runs once more after.
    private var checksAgain = false

    /// Wait for update checks under way, including one asked for meanwhile. For tests.
    func updateChecked() async {
        while let check = updateCheck {
            await check.value
            if updateCheck == check { return }
        }
    }

    /// The install under way, if any.
    private var updateInstall: _Concurrency.Task<Void, Never>?

    /// Wait for an install under way. For tests.
    func updateInstalled() async {
        await updateInstall?.value
    }

    /// Install the build the footer offers: send and save what is pending, check the
    /// build, swap it in, and relaunch. Any failure leaves this Tick running as it was
    /// and says so in the footer.
    func installOfferedUpdate() {
        guard let updates = syncConfiguration?.updates, let shelf, let runner = syncRunner, let database = store.database else { return }
        let build: AppBuild
        let owner: SyncDeviceID
        switch controller.updateLine {
        case .ready(let offered, let from), .failed(let offered, let from):
            (build, owner) = (offered, from)
        case .installing, .moveToApplications, nil:
            return
        }
        controller.updateLine = .installing
        let installed = updates.running.bundleURL
        updateInstall = _Concurrency.Task { [weak self] in
            // Nothing this Mac changed may wait on the update.
            await runner.publishNow()
            do {
                guard let self else { return }
                try await store.flush()
                let outboxIsEmpty = try await _Concurrency.Task.detached { try database.loadOutbox(limit: 1).isEmpty }.value
                guard outboxIsEmpty, !store.hasHeldIncoming else { throw AppUpdateError.syncWorkUnsent }
                let prepared = try await shelf.prepare(build, from: owner, replacing: installed)
                try await AppShelf.install(prepared, over: installed)
                TickLog.app.notice("updated Tick to build \(build.build); relaunching")
                try updates.relaunch(installed)
            } catch {
                TickLog.app.error("update to build \(build.build) failed: \(error, privacy: .public)")
                self?.controller.updateLine = .failed(build, from: owner)
            }
        }
    }

    /// Run `work`, but stop waiting for it once `timer` has waited `limit`. The work
    /// itself goes on.
    private static func wait(
        atMost limit: Duration, on timer: any SyncScheduler, for work: @escaping @MainActor () async -> Void
    ) async {
        let finished = FirstOfTwo()
        await withCheckedContinuation { continuation in
            finished.continuation = continuation
            timer.schedule(after: limit) { finished.finish() }
            _Concurrency.Task { @MainActor in
                await work()
                finished.finish()
            }
        }
    }

    /// Wait for sync to finish starting. For tests.
    func syncStarted() async {
        await syncStart?.value
    }

    /// A wake or Tick coming forward may mean the other Mac changed something while this
    /// one was not looking: pull. A new day pulls too, with nothing else to prompt it: the
    /// pull sends this Mac's daily heartbeat and reckons the other Mac's anew. No timer.
    private func observeSyncTriggers() {
        let pull: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.syncRunner?.pullNow() }
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: pull))
        for name in [NSApplication.didBecomeActiveNotification, .NSCalendarDayChanged] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main, using: pull))
        }
    }

    func shutdown() async -> Bool {
        guard !controller.isShuttingDown else { return false }
        // Notes typed into a still-open box are saved before the final flush writes them.
        controller.closeNotes()
        controller.isShuttingDown = true
        defer { controller.isShuttingDown = false }
        await loadTask?.value
        // What is queued for the other Mac goes out now if it can, within a few seconds,
        // including behind a start still reading the folder: an evicted file waiting on a
        // network that is not there must not hold the quit. Whatever does not go out
        // waits in the outbox for the next launch. Publishing saves the list first.
        if syncStart != nil, let configuration = syncConfiguration {
            await Self.wait(atMost: Self.syncQuitLimit, on: configuration.quitTimer) { [self] in
                await syncStart?.value
                await syncRunner?.publishNow()
            }
        }
        // Stopped before the last save, so it holds everything sync brought in.
        syncHasStopped = true
        syncRunner?.stop()
        do {
            try await store.flush()
            try await store.writeQueue?.shutdown()
            store.markSeen()
            return true
        } catch {
            // Tick stays open, so sync goes on, including a runner whose start finished
            // after this quit stopped sync.
            syncHasStopped = false
            syncRunner?.start()
            // A quit an update asked for: the new Tick is in place and opens once this
            // one does quit, so the footer stops saying it is updating.
            if controller.updateLine == .installing { controller.updateLine = nil }
            controller.persistenceMessage = "Changes could not be saved. Tick will stay open. Try Quit again to retry. \(error.localizedDescription)"
            TickLog.database.error("final flush failed: \(error, privacy: .public)")
            return false
        }
    }

    // MARK: Quick Capture

    /// The chord ``registerQuickCaptureHotKey()`` claims: the flavor's.
    var quickCaptureCombo: GlobalHotKey.Combo { flavor.quickCaptureCombo }

    /// Claim the flavor's Quick Capture chord system-wide. Idempotent.
    ///
    /// A combo another app already owns is logged by ``GlobalHotKey`` and otherwise
    /// ignored: Tick still launches, and File > Quick Capture still works in-app.
    func registerQuickCaptureHotKey() {
        guard quickCaptureHotKey == nil else { return }
        let hotKey = GlobalHotKey(quickCaptureCombo) { [weak self] in
            self?.summonQuickCapture()
        }
        hotKey.register()
        quickCaptureHotKey = hotKey
    }

    /// Give the combo back to the system. Idempotent.
    func unregisterQuickCaptureHotKey() {
        quickCaptureHotKey?.unregister()
        quickCaptureHotKey = nil
    }

    /// Bring Tick forward from wherever the user is and put the caret in the capture
    /// field, keeping any half-typed draft.
    ///
    /// The window half lives here because it needs AppKit; the focus half is
    /// ``AppController/summonCapture()``, which runs the ordinary `Cmd-N` path.
    func summonQuickCapture() {
        showMainWindow()
        controller.summonCapture()
    }

    /// Bring Tick and its window forward: un-hiding, un-minimizing, or opening the window
    /// again when it was closed, which leaves Tick running in the menu bar.
    ///
    /// The window is looked for among `windows`, the app's own unless a test hands in the
    /// ones its environment has.
    func showMainWindow(among windows: [NSWindow]? = nil) {
        bringAppForward()

        if let window = Self.mainWindow(in: windows ?? NSApplication.shared.windows) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else if let openMainWindow {
            openMainWindow()
        } else {
            TickLog.app.error("no main window and no way to open one")
        }
    }

    // MARK: The menu bar timer

    /// The menu bar's `Open Study…`: bring the window forward, opening it again when it was
    /// closed, on the Study view with its quick start card ready. `windows` is as for
    /// ``showMainWindow(among:)``.
    func openStudy(among windows: [NSWindow]? = nil) {
        showMainWindow(among: windows)
        controller.summonStudy()
    }

    /// Put the study timer in the menu bar, for the life of the process. Idempotent.
    ///
    /// An `NSStatusItem` rather than SwiftUI's `MenuBarExtra`: a `MenuBarExtra` beside the
    /// window's scene is documented as an app's primary scene, quitting the app when the
    /// item is removed, and its label is a SwiftUI view whose colour and redraws Tick
    /// cannot hold; the item's label here is plain AppKit, written once a second and
    /// nowhere else, and its menu is plain values a test can read.
    func showMenuBarTimer() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "tick.studyTimer"
        guard let button = item.button else {
            TickLog.app.error("the menu bar gave the study timer no button")
            NSStatusBar.system.removeStatusItem(item)
            return
        }
        let timer = MenuBarTimer(controller: controller, flavor: flavor, button: button, openStudy: { [weak self] in
            self?.openStudy()
        })
        item.menu = timer.menu
        timer.start()
        statusItem = item
        menuBarTimer = timer
    }

    /// The main window, if it is on screen or in the Dock.
    ///
    /// SwiftUI names the window after the scene id. A window that exists but is neither
    /// visible nor minimized has been closed, and its SwiftUI content torn down, so it
    /// does not count: the scene has to be opened again instead.
    static func mainWindow(in windows: [NSWindow]) -> NSWindow? {
        windows.first { window in
            guard let identifier = window.identifier?.rawValue, identifier.hasPrefix(mainWindowID) else { return false }
            return window.isVisible || window.isMiniaturized
        }
    }

    /// Notification-driven boundary updates avoid idle polling. Calendar context changes
    /// must trigger a refresh even when the local date has not advanced.
    private func observeDayBoundary() {
        let roll: @Sendable (Notification) -> Void = { [store, controller] _ in
            MainActor.assumeIsolated {
                guard controller.acceptsInput else { return }
                store.rollDayForwardIfNeeded()
            }
        }

        let center = NotificationCenter.default
        for name in [
            NSNotification.Name.NSCalendarDayChanged,
            NSNotification.Name.NSSystemClockDidChange,
            NSNotification.Name.NSSystemTimeZoneDidChange,
            NSLocale.currentLocaleDidChangeNotification,
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main, using: roll))
        }
        observers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main,
                using: roll
            )
        )
        TickLog.boundary.info("watching the day boundary on five notifications")
    }
}

// MARK: - App delegate

/// Exists for four reasons: termination has to wait for the write queue, the global
/// Quick Capture key has to be claimed at launch and released at quit, the study timer
/// lives in the menu bar, so closing the window must leave Tick running, and window
/// tabbing must be off before the window opens.
///
/// `applicationShouldTerminate` is the only hook that can hold the app open while an
/// async flush finishes.
@MainActor
final class TickAppDelegate: NSObject, NSApplicationDelegate {
    /// Tick has one window, so it never offers window tabs: no View ▸ Show Tab Bar, whose
    /// `Shift-Cmd-T` would otherwise be the study timer's.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppEnvironment.shared.start()
        AppEnvironment.shared.registerQuickCaptureHotKey()
        AppEnvironment.shared.showMenuBarTimer()
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppEnvironment.shared.unregisterQuickCaptureHotKey()
    }

    /// `false`: the study timer in the menu bar starts and stops with the window
    /// closed, so closing it leaves Tick running, as a `Window` scene would otherwise quit.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// A click on the Dock icon with the window closed opens it again.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows else { return true }
        AppEnvironment.shared.showMainWindow()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        _Concurrency.Task {
            let saved = await AppEnvironment.shared.shutdown()
            NSApplication.shared.reply(toApplicationShouldTerminate: saved)
            if !saved {
                NSApplication.shared.activate(ignoringOtherApps: true)
                NSApplication.shared.windows.first?.makeKeyAndOrderFront(nil)
            }
        }
        return .terminateLater
    }
}

/// Resumes a waiter when the first of two things finishes, and ignores the second.
@MainActor
private final class FirstOfTwo {
    var continuation: CheckedContinuation<Void, Never>?

    func finish() {
        continuation?.resume()
        continuation = nil
    }
}
