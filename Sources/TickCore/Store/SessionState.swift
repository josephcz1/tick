import Foundation

/// The one fact about the app that has to outlive the process: when it was last running.
///
/// It is not task data, so it does not belong in the task table - the schema is one
/// table of ten columns and stays that way. It is a single scalar the window remembers
/// between launches, which is what `UserDefaults` is for.
///
/// Injected into ``TaskStore`` so tests can hand it a value without touching the user's
/// defaults, and so an in-memory store simply has none.
@MainActor
public protocol SessionState: AnyObject {
    /// The last instant the app was known to be running, or `nil` when there is no record.
    ///
    /// ``TaskStore/load()`` seeds ``TaskStore/lastSeenAt`` from this before deciding
    /// whether a day roll is due, which is what lets `Away N days · M carried` appear
    /// after a quit rather than only after a sleep.
    var lastSeenAt: Date? { get set }
}

/// ``SessionState`` in `UserDefaults`. The app's implementation.
@MainActor
public final class UserDefaultsSessionState: SessionState {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "tick.lastSeenAt") {
        self.defaults = defaults
        self.key = key
    }

    public var lastSeenAt: Date? {
        get {
            // `object(forKey:)` rather than `double(forKey:)`: an absent key and the epoch
            // are different answers, and only one of them means "never seen".
            guard let seconds = defaults.object(forKey: key) as? Double else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }
        set {
            guard let newValue else { return defaults.removeObject(forKey: key) }
            defaults.set(newValue.timeIntervalSince1970, forKey: key)
        }
    }
}
