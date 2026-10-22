import Foundation

/// What this Mac's study timer is doing: nothing, timing a session, or on a break.
///
/// Worked out from the session this Mac is running and its break, never stored as itself
/// (see ``TaskStore/studyTimer``), so it cannot disagree with the sessions.
/// A session the other Mac is timing is that Mac's, and never makes this timer run.
public enum StudyTimer: Hashable, Sendable {
    /// Not timing, and no break to resume.
    case idle

    /// Timing this session, which this Mac started and which has no end yet.
    case running(StudySession)

    /// On a break: Pause ended the session and kept its class and kind for Resume.
    case onBreak(StudyBreak)
}

/// A break: the class and kind Resume starts the next session with, and when it began.
///
/// The time on a break counts for nothing, since no session runs.
/// A break is this Mac's alone: it is never synced, and it is remembered between launches
/// in ``SessionState`` beside the list the window shows, so a break taken before a quit
/// is still there to resume after it.
/// It is never ended by itself, as the timer never pauses or stops by itself.
public struct StudyBreak: Hashable, Sendable, Codable {
    /// The class of the session Pause ended: a page's tag, or `nil` for none.
    public var pageTag: String?

    /// The kind of the session Pause ended.
    public var kind: StudySession.Kind

    /// When Pause began the break.
    public var since: Date

    public init(pageTag: String?, kind: StudySession.Kind, since: Date) {
        self.pageTag = pageTag
        self.kind = kind
        self.since = since
    }

    /// How long the break has lasted at `now`, never less than zero.
    public func length(now: Date) -> TimeInterval {
        max(0, now.timeIntervalSince(since))
    }
}

extension StudySession.Kind: Codable {}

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
