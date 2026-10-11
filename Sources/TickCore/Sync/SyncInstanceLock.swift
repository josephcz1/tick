import Foundation

/// The claim one Tick process holds to sync, as an `flock` on a file in its Application
/// Support folder.
///
/// A second Tick on the same Mac - a debug build beside the installed one, or a copy
/// opened twice - fails to take it, and runs without syncing: two processes appending to
/// one device's log would number ops twice. The lock is released when this object goes
/// away or the process ends, however it ends.
public final class SyncInstanceLock: Sendable {
    /// What trying to take the lock found.
    public enum Outcome: Sendable {
        case acquired(SyncInstanceLock)
        /// Another process holds it: another Tick on this Mac is syncing.
        case heldElsewhere
        /// The lock file could not be opened at all, with `errno`'s description.
        case unavailable(String)
    }

    private let descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    /// Take the lock at `url`, creating the file if needed.
    public static func acquire(at url: URL) -> Outcome {
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { return .unavailable(String(cString: strerror(errno))) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return .heldElsewhere
        }
        return .acquired(SyncInstanceLock(descriptor: descriptor))
    }

    deinit {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}
