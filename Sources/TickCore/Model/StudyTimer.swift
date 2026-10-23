import Foundation

/// What this Mac's study timer is doing: nothing, or timing a session.
///
/// Worked out from the session this Mac is running, never stored as itself (see
/// ``TaskStore/studyTimer``), so it cannot disagree with the sessions.
/// A session the other Mac is timing is that Mac's, and never makes this timer run.
/// Stop ends the session, and the next Start begins a new one.
public enum StudyTimer: Hashable, Sendable {
    /// Not timing.
    case idle

    /// Timing this session, which this Mac started and which has no end yet.
    case running(StudySession)
}

/// The last instant Tick was seen timing a session: what a running session keeps when the
/// clock was set back past its start while Tick was not running, after a crash as much as
/// after a quit.
///
/// Written at most once a minute while the session runs (see
/// ``TaskStore/noteTimerSeen()``), and remembered between launches in ``SessionState``.
/// It names its session, so a sighting of a session that has since ended never counts
/// for the next one.
public struct TimerSeen: Hashable, Sendable, Codable {
    /// The session this Mac's timer was running.
    public var sessionID: UUID

    /// When Tick last saw it running, on the clock as it read then.
    public var at: Date

    public init(sessionID: UUID, at: Date) {
        self.sessionID = sessionID
        self.at = at
    }
}
