import Foundation

/// The facts about the app that have to outlive the process but are not task data: when
/// it was last running, which colour each `#tag` wears, which list the window shows,
/// whether the sidebar is hidden, whether the Study view's week graphic is open, and the
/// study timer's break and when it was last seen timing.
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

    /// `true` while the Study view's `This Week` graphic is open. It starts closed, and
    /// stays as it was left on this Mac.
    var isStudyWeekOpen: Bool { get set }

    /// The study timer's break, or `nil` when it is not on one. This Mac's alone, so it
    /// lives here rather than in the synced tables. See ``StudyBreak``.
    var studyBreak: StudyBreak? { get set }

    /// The last instant Tick was seen timing a session, or `nil`. This Mac's alone, like
    /// the break. See ``TimerSeen``.
    var timerSeen: TimerSeen? { get set }
}

/// ``SessionState`` in `UserDefaults`. The app's implementation.
@MainActor
public final class UserDefaultsSessionState: SessionState {
    private let defaults: UserDefaults
    private let key: String
    private let tagColorsKey: String
    private let destinationKey: String
    private let sidebarKey: String
    private let studyWeekKey: String
    private let studyBreakKey: String
    private let timerSeenKey: String

    public init(
        defaults: UserDefaults = .standard,
        key: String = "tick.lastSeenAt",
        tagColorsKey: String = "tick.tagColors",
        destinationKey: String = "tick.destination",
        sidebarKey: String = "tick.sidebarHidden",
        studyWeekKey: String = "tick.studyWeekOpen",
        studyBreakKey: String = "tick.studyBreak",
        timerSeenKey: String = "tick.timerSeen"
    ) {
        self.defaults = defaults
        self.key = key
        self.tagColorsKey = tagColorsKey
        self.destinationKey = destinationKey
        self.sidebarKey = sidebarKey
        self.studyWeekKey = studyWeekKey
        self.studyBreakKey = studyBreakKey
        self.timerSeenKey = timerSeenKey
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

    public var isStudyWeekOpen: Bool {
        get { defaults.bool(forKey: studyWeekKey) }
        set { defaults.set(newValue, forKey: studyWeekKey) }
    }

    /// Kept as JSON. A value this build cannot read, such as one a later Tick wrote, reads
    /// as no break rather than failing the launch.
    public var studyBreak: StudyBreak? {
        get {
            guard let data = defaults.data(forKey: studyBreakKey) else { return nil }
            return try? JSONDecoder().decode(StudyBreak.self, from: data)
        }
        set {
            guard let newValue, let data = try? JSONEncoder().encode(newValue) else {
                return defaults.removeObject(forKey: studyBreakKey)
            }
            defaults.set(data, forKey: studyBreakKey)
        }
    }

    /// Kept as JSON, like the break, and read as none when this build cannot read it.
    public var timerSeen: TimerSeen? {
        get {
            guard let data = defaults.data(forKey: timerSeenKey) else { return nil }
            return try? JSONDecoder().decode(TimerSeen.self, from: data)
        }
        set {
            guard let newValue, let data = try? JSONEncoder().encode(newValue) else {
                return defaults.removeObject(forKey: timerSeenKey)
            }
            defaults.set(data, forKey: timerSeenKey)
        }
    }
}
