import Foundation

/// One stretch of timed study: a class or none, a kind, a start and, once it is over, an
/// end.
///
/// A session's class is a page's tag, so renaming the page keeps its time, and deleting
/// the page leaves its sessions as they are, unfiled while no page has that tag, rather
/// than deleting study that happened.
///
/// A session with no end is running. It is a row like any other, so a quit, a crash or
/// a relaunch keeps it running from the same start.
///
/// Mirrors the `study_session` table one-for-one.
public struct StudySession: Identifiable, Hashable, Sendable {
    /// What the time was spent on.
    public enum Kind: String, CaseIterable, Hashable, Sendable {
        case homework
        case study
    }

    /// A session shorter than this when it ends is discarded rather than kept, so a
    /// mis-click leaves no trace.
    public static let shortest: TimeInterval = 30

    /// `study_session.id` - stable for the life of the session, never reused.
    public var id: UUID

    /// `study_session.page_tag` - the tag of the page the time belongs to, or `nil` for
    /// no class.
    public var pageTag: String?

    /// `study_session.kind`.
    public var kind: Kind

    /// `study_session.started_at`.
    public var startedAt: Date

    /// `study_session.ended_at` - `nil` while the session runs.
    public var endedAt: Date?

    /// `study_session.created_at`.
    public var createdAt: Date

    /// `study_session.updated_at`. Never synced, as for tasks.
    public var updatedAt: Date

    /// `study_session.timed_here` - `true` when this Mac's timer started the session, so
    /// it is this Mac's to end. Never synced: a session the other Mac is timing is the
    /// other Mac's, and runs beside this Mac's own.
    public var timedHere: Bool

    public init(
        id: UUID = UUID(),
        pageTag: String? = nil,
        kind: Kind,
        startedAt: Date,
        endedAt: Date? = nil,
        createdAt: Date,
        updatedAt: Date,
        timedHere: Bool = false
    ) {
        self.id = id
        self.pageTag = pageTag
        self.kind = kind
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.timedHere = timedHere
    }

    /// `true` while the session has no end.
    public var isRunning: Bool { endedAt == nil }

    /// `true` for a session whose end is not after its start: one no edit makes, kept only
    /// from a database written before a session's start and end synced as one unit, a
    /// damaged line, or for a moment a pull that read one Mac's new start but not yet the
    /// end sent with it. It counts for no time, and its day lists it, by its start, marked,
    /// so it can still be found, edited and deleted.
    public var hasConflictingTimes: Bool {
        endedAt.map { $0 <= startedAt } ?? false
    }
}
