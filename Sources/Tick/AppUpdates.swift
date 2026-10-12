import AppKit
import Foundation
import TickCore

/// How this Tick updates itself: what it is, and how it starts the new copy once the
/// bundle is swapped. Tests inject both.
@MainActor
struct AppUpdates {
    var running: RunningApp
    var relaunch: @MainActor (URL) throws -> Void

    /// Start the Tick at `app` once this process has gone, then quit through the normal
    /// path, which saves first.
    ///
    /// A tiny shell process waits for this one to exit before opening the new copy, so
    /// the new Tick never starts while this one still holds the sync lock. It waits by
    /// reading a pipe only this process can write to and never does, which ends when
    /// this process does, so it uses no CPU however long Tick stays open. If that
    /// process cannot start, this Tick does not quit: the new copy opens next time.
    static func relaunch(into app: URL) throws {
        if relaunchWaiter == nil {
            let exited = Pipe()
            let waiter = Process()
            waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
            waiter.arguments = ["-c", "read _; /usr/bin/open \"$1\"", "tick-relaunch", app.path]
            waiter.standardInput = exited
            try waiter.run()
            relaunchWaiter = exited
        }
        // Asked from the run loop, as a Cmd-Q is, never from inside the task that called
        // this: SwiftUI's quit handling needs the main actor, and a quit asked for from a
        // main-actor task waits on that task forever. It did on the second Mac's first
        // update.
        RunLoop.main.perform {
            MainActor.assumeIsolated { NSApplication.shared.terminate(nil) }
        }
    }

    /// The pipe the relaunch waiter reads, held open until this process exits. A quit
    /// that did not happen leaves it waiting, so a later update reuses it rather than
    /// letting it open the new copy while this one still runs.
    private static var relaunchWaiter: Pipe?
}

/// What the footer says about updating Tick, when there is anything to say.
enum UpdateLine: Equatable {
    /// A newer build another Mac published, ready to install.
    case ready(AppBuild, from: SyncDeviceID)
    /// Installing it now.
    case installing
    /// The last try failed; the running app is untouched.
    case failed(AppBuild, from: SyncDeviceID)
    /// A newer build is ready, but this Tick runs from where macOS will not let it
    /// replace itself: opened straight from Downloads, so macOS runs a read-only copy.
    case moveToApplications

    var message: String {
        switch self {
        case .ready: "A new Tick is ready. Click to update."
        case .installing: "Updating Tick…"
        case .failed: "Couldn't update Tick. Click to try again."
        case .moveToApplications: "Move Tick to Applications to update it."
        }
    }

    /// Whether clicking the line installs the update.
    var isActionable: Bool {
        switch self {
        case .ready, .failed: true
        case .installing, .moveToApplications: false
        }
    }
}
