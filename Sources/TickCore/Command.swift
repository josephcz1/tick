import Foundation

/// One durable row change, the unit the write queue coalesces and flushes.
///
/// Every command reports the changes it made as values of this type, so undo,
/// the write queue, sync and the tests all consume the same currency.
public enum TaskChange: Hashable, Sendable {
    /// Insert the task, or replace the row with the same `id`, saying what sync should
    /// send for it.
    case upsert(Task, SyncProvenance)

    /// Remove the row with this `id`, if present. Sync sends a delete.
    case delete(id: UUID)

    /// Insert the page, or replace the row with the same tag, saying what sync should
    /// send for it.
    case upsertPage(Page, PageProvenance)

    /// Remove the page's row, if present. Sync sends a delete. Its tasks are separate
    /// changes.
    case deletePage(tag: String)

    /// Insert the study session, or replace the row with the same `id`, saying what sync
    /// should send for it.
    case upsertSession(StudySession, SessionProvenance)

    /// Remove the study session's row, if present. Sync sends a delete.
    case deleteSession(id: UUID)

    /// The row this change touches. The write queue coalesces by this key: only the
    /// newest change per row survives a debounce window.
    public var key: SyncSubject {
        switch self {
        case .upsert(let task, _): .task(task.id)
        case .delete(let id): .task(id)
        case .upsertPage(let page, _): .page(page.tag)
        case .deletePage(let tag): .page(tag)
        case .upsertSession(let session, _): .session(session.id)
        case .deleteSession(let id): .session(id)
        }
    }
}

/// What sync sends for a study session row a command wrote. See ``SyncProvenance``.
public enum SessionProvenance: Hashable, Sendable {
    /// The user changed these fields: send each one's new value, and nothing else.
    case user(Set<SessionField>)

    /// A change this Mac makes for itself: send nothing.
    case local

    /// A session coming back whole, from undoing its delete or redoing its start: send
    /// an `undelete`, and only when this Mac made the newest delete.
    case reinsert

    /// Every synced field: what a new session sends.
    public static let created = SessionProvenance.user(Set(SessionField.allCases))
}

/// What sync sends for a page row a command wrote. See ``SyncProvenance``.
public enum PageProvenance: Hashable, Sendable {
    /// The user changed these fields: send each one's new value, and nothing else.
    case user(Set<PageField>)

    /// A change this Mac makes for itself: send nothing.
    case local

    /// A page coming back whole, from undoing its delete or redoing its creation: send
    /// an `undelete`, and only when this Mac made the newest delete.
    case reinsert
}

/// What sync sends for a row a command wrote, declared by the command itself.
///
/// Sync never works this out by comparing rows: an undo writes old values back, and the
/// day roll writes dates that are this Mac's own view, so only the command knows which
/// of the values it wrote are news for the other Mac.
public enum SyncProvenance: Hashable, Sendable {
    /// The user changed these fields: send each one's new value, and nothing else, so a
    /// field the command did not touch is never sent, not even by its undo.
    case user(Set<SyncField>)

    /// A change this Mac makes for itself, such as the day roll carrying a task and the
    /// undo of that: send nothing. Each Mac derives carries on its own.
    case local

    /// A row coming back whole, from undoing a delete or redoing an add: send an
    /// `undelete`, and only when this Mac made the newest delete, so the other Mac's
    /// delete still wins.
    case reinsert

    /// Every synced field: what a new task sends.
    public static let created = SyncProvenance.user(Set(SyncField.allCases))
}

/// Every mutation in Tick is a `Command` value.
///
/// A command carries *both* sides of the change - the values before and after - so
/// ``apply(to:)`` and ``revert(in:)`` are pure with respect to the store and can be
/// replayed in either direction without re-reading state. Commands are registered with
/// the window's `UndoManager`, which gives Cmd-Z and the Edit menu for free.
///
/// Construct a command through the matching `TaskStore` intent method (``TaskStore/add(_:)``,
/// ``TaskStore/reschedule(_:to:hasTime:undoName:)``, ...) rather than by hand: those
/// methods read the current values needed for the revert side.
public protocol Command: Sendable {
    /// The name the Edit menu shows, e.g. `"Reschedule"` in "Undo Reschedule".
    /// Title case, no leading "Undo".
    var undoName: String { get }

    /// Mutate the store's in-memory array forward, synchronously.
    /// - Returns: the row changes to persist.
    @MainActor
    @discardableResult
    func apply(to store: TaskStore) -> [TaskChange]

    /// Mutate the store's in-memory array back to the pre-``apply(to:)`` state, synchronously.
    /// - Returns: the row changes to persist.
    @MainActor
    @discardableResult
    func revert(in store: TaskStore) -> [TaskChange]

    /// Redo: ``apply(to:)`` again after an undo.
    ///
    /// The same rows, but not always the same news for sync: redoing an add brings back a
    /// task this Mac's undo deleted, which is a ``SyncProvenance/reinsert``, not a new
    /// task. Defaults to ``apply(to:)``.
    @MainActor
    @discardableResult
    func reapply(to store: TaskStore) -> [TaskChange]
}

extension Command {
    @MainActor
    @discardableResult
    public func reapply(to store: TaskStore) -> [TaskChange] {
        apply(to: store)
    }
}

/// Several commands that undo and redo as one.
///
/// Used wherever a single gesture spans two concerns - a drag that both reorders and
/// re-dates, or an inline title edit whose re-parse also moves the date.
/// ``revert(in:)`` walks the children in reverse order.
public struct CompositeCommand: Command {
    /// The children, in apply order.
    public let commands: [any Command]

    public let undoName: String

    public init(undoName: String, _ commands: [any Command]) {
        self.undoName = undoName
        self.commands = commands
    }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        commands.flatMap { $0.apply(to: store) }
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        commands.reversed().flatMap { $0.revert(in: store) }
    }

    @MainActor
    @discardableResult
    public func reapply(to store: TaskStore) -> [TaskChange] {
        commands.flatMap { $0.reapply(to: store) }
    }
}
