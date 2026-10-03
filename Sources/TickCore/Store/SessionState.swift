import Foundation

/// The facts about the app that have to outlive the process but are not task data: when
/// it was last running, which colour each `#tag` wears, and whether the list is grouped
/// by day or by tag.
///
/// Neither belongs in the task table - the schema is one table of ten columns and stays
/// that way. They are small values the window remembers between launches, which is what
/// `UserDefaults` is for.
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

    /// How the list was last grouped, or `nil` when it never changed from the default.
    var listGrouping: ListGrouping? { get set }
}

/// ``SessionState`` in `UserDefaults`. The app's implementation.
@MainActor
public final class UserDefaultsSessionState: SessionState {
    private let defaults: UserDefaults
    private let key: String
    private let tagColorsKey: String
    private let groupingKey: String

    public init(
        defaults: UserDefaults = .standard,
        key: String = "tick.lastSeenAt",
        tagColorsKey: String = "tick.tagColors",
        groupingKey: String = "tick.listGrouping"
    ) {
        self.defaults = defaults
        self.key = key
        self.tagColorsKey = tagColorsKey
        self.groupingKey = groupingKey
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

    public var listGrouping: ListGrouping? {
        get { defaults.string(forKey: groupingKey).flatMap(ListGrouping.init(rawValue:)) }
        set {
            guard let newValue else { return defaults.removeObject(forKey: groupingKey) }
            defaults.set(newValue.rawValue, forKey: groupingKey)
        }
    }
}
