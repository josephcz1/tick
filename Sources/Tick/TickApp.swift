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

    /// The Dock icon badge counting open tasks left in Today. Starts following the store
    /// in ``start()``.
    let dockBadge: DockBadge

    /// Kept only so the observers are not deallocated. They live for the whole process,
    /// so they are never removed.
    private var observers: [any NSObjectProtocol] = []

    private var hasStarted = false
    private var loadTask: _Concurrency.Task<Void, Never>?

    /// Launch instrumentation; measurement limits are in `docs/performance-contract.md`.
    private let launchSignpost = OSSignpostID(log: TickLog.signposts)

    private var hasPaintedFirstFrame = false

    init(
        openDatabase: () throws -> TaskDatabase = { try TaskDatabase.open(at: try TaskDatabase.defaultURL()) },
        session: (any SessionState)? = UserDefaultsSessionState()
    ) {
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

        // `lastSeenAt` lives in `UserDefaults`, not in the task table: the schema is one
        // table of ten columns, and without persisting it every launch looks like the
        // first one, so `Away N days · M carried` could never appear after a quit.
        let store = TaskStore(
            clock: SystemClock(),
            database: database,
            writeQueue: writeQueue,
            session: session
        )
        self.store = store
        self.controller = AppController(store: store)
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
        }
    }

    func shutdown() async -> Bool {
        guard !controller.isShuttingDown else { return false }
        controller.isShuttingDown = true
        defer { controller.isShuttingDown = false }
        await loadTask?.value
        do {
            try await store.flush()
            try await store.writeQueue?.shutdown()
            store.markSeen()
            return true
        } catch {
            controller.persistenceMessage = "Changes could not be saved. Tick will stay open. Try Quit again to retry. \(error.localizedDescription)"
            TickLog.database.error("final flush failed: \(error, privacy: .public)")
            return false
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
