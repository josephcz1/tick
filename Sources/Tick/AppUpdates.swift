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
    /// the new Tick never starts while this one still holds the sync lock. If that
    /// process cannot start, this Tick does not quit: the new copy opens next time.
    static func relaunch(into app: URL) throws {
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = [
            "-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
            "tick-relaunch", "\(ProcessInfo.processInfo.processIdentifier)", app.path,
        ]
        try waiter.run()
        NSApplication.shared.terminate(nil)
    }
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
