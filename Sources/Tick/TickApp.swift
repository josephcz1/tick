import AppKit
import SwiftUI
import TickCore
import os

/// The app entry point.
///
/// One window, one list. This target stays thin: every rule lives in `TickCore`.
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
        Window("Tick", id: "tick-main") {
            RootView(controller: environment.controller)
        }
        .defaultSize(width: 420, height: 640)
        .windowResizability(.contentMinSize)
        .commands {
            TickCommands(controller: environment.controller)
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
    static let shared = AppEnvironment()

    let store: TaskStore
    let controller: AppController

    /// The undo manager Cmd-Z drives. Owned here; `store.undoManager` is a weak reference
    /// to exactly this object.
    let undoManager = UndoManager()

    /// Kept only so the observers are not deallocated. They live for the whole process,
    /// so they are never removed.
    private var observers: [any NSObjectProtocol] = []

    private var hasStarted = false

    /// Open interval for the 250 ms cold-launch budget, closed by the first painted
    /// frame in ``RootView``.
    private let launchSignpost = OSSignpostID(log: TickLog.signposts)

    private var hasPaintedFirstFrame = false

    private init() {
        os_signpost(.begin, log: TickLog.signposts, name: "launch.firstFrame", signpostID: launchSignpost)

        var database: TaskDatabase?
        var writeQueue: WriteQueue?
        do {
            let opened = try TaskDatabase.open(at: try TaskDatabase.defaultURL())
            database = opened
            writeQueue = WriteQueue(database: opened)
        } catch {
            // A todo list that cannot reach its file is still a usable todo list for this
            // session. Losing the window would be the worse failure.
            TickLog.database.error("could not open the database; running in memory: \(error, privacy: .public)")
        }

        // `lastSeenAt` lives in `UserDefaults`, not in the task table: the schema is one
        // table of ten columns, and without persisting it every launch looks like the
        // first one, so `Away N days · M carried` could never appear after a quit.
        let store = TaskStore(
            clock: SystemClock(),
            database: database,
            writeQueue: writeQueue,
            session: UserDefaultsSessionState()
        )
        self.store = store
        self.controller = AppController(store: store)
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

        _Concurrency.Task { [store] in
            do {
                try await store.load()
            } catch {
                TickLog.store.error("load failed: \(error, privacy: .public)")
            }
        }
    }

    /// Flush every pending write and stop the queue. Called from
    /// `applicationShouldTerminate`, which waits for it.
    func shutdown() async {
        // The next launch measures the absence from here.
        store.markSeen()
        do {
            try await store.flush()
        } catch {
            TickLog.database.error("final flush failed: \(error, privacy: .public)")
        }
        await store.writeQueue?.shutdown()
    }

    /// The day boundary is driven by three notifications and no timer, so idle CPU stays
    /// at 0.0 %.
    private func observeDayBoundary() {
        let roll: @Sendable (Notification) -> Void = { [store] _ in
            MainActor.assumeIsolated {
                store.rollDayForwardIfNeeded()
            }
        }

        let center = NotificationCenter.default
        for name in [NSNotification.Name.NSCalendarDayChanged, NSNotification.Name.NSSystemClockDidChange] {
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
        TickLog.boundary.info("watching the day boundary on three notifications")
    }
}

// MARK: - App delegate

/// Exists for exactly one reason: termination has to wait for the write queue.
///
/// `applicationShouldTerminate` is the only hook that can hold the app open while an
/// async flush finishes.
@MainActor
final class TickAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppEnvironment.shared.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        _Concurrency.Task {
            await AppEnvironment.shared.shutdown()
            NSApplication.shared.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
