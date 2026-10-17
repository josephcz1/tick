import Foundation

/// The facts about the app that have to outlive the process but are not task data: when
/// it was last running, which colour each `#tag` wears, which list the window shows and
/// whether the sidebar is hidden.
///
/// None belongs in the task table, whose columns are the task and nothing else. They
/// are small values the window remembers between launches, which is what `UserDefaults`
/// is for.
///
/// Injected into ``TaskStore`` so tests can hand it values without touching the user's
/// defaults, and so an in-memory store simply has none.
@MainActor
public protocol SessionState: AnyObject {
    /// The last instant the app was known to be running, or `nil` when there is no record.
    ///
    /// ``TaskStore/load()`` seeds ``TaskStore/lastSeenAt`` from this before deciding
    /// whether a day roll is due, which is what lets `Away N days · M carried` appear
    /// after a quit rather than only after a sleep.
    var lastSeenAt: Date? { get set }

    /// Every tag's colour slot, by lowercased name. See ``TagColors``.
    var tagColorSlots: [String: Int] { get set }

    /// The list the window last showed, or `nil` when it never changed from Today.
    var destination: Destination? { get set }

    /// `true` once the user hid the sidebar.
    var isSidebarHidden: Bool { get set }
}

/// ``SessionState`` in `UserDefaults`. The app's implementation.
@MainActor
public final class UserDefaultsSessionState: SessionState {
    private let defaults: UserDefaults
    private let key: String
    private let tagColorsKey: String
    private let destinationKey: String
    private let sidebarKey: String

    public init(
        defaults: UserDefaults = .standard,
        key: String = "tick.lastSeenAt",
        tagColorsKey: String = "tick.tagColors",
        destinationKey: String = "tick.destination",
        sidebarKey: String = "tick.sidebarHidden"
    ) {
        self.defaults = defaults
        self.key = key
        self.tagColorsKey = tagColorsKey
        self.destinationKey = destinationKey
        self.sidebarKey = sidebarKey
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

    public var tagColorSlots: [String: Int] {
        get { defaults.dictionary(forKey: tagColorsKey) as? [String: Int] ?? [:] }
        set { defaults.set(newValue, forKey: tagColorsKey) }
    }

    public var destination: Destination? {
        get { defaults.string(forKey: destinationKey).flatMap(Destination.init(rawValue:)) }
        set {
            guard let newValue else { return defaults.removeObject(forKey: destinationKey) }
            defaults.set(newValue.rawValue, forKey: destinationKey)
        }
    }

    public var isSidebarHidden: Bool {
        get { defaults.bool(forKey: sidebarKey) }
        set { defaults.set(newValue, forKey: sidebarKey) }
    }
}
