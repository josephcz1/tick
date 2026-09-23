import Foundation

/// One durable row change, the unit the write queue coalesces and flushes.
///
/// Every command reports the changes it made as values of this type, so undo,
/// the write queue and the tests all consume the same currency.
public enum TaskChange: Hashable, Sendable {
    /// Insert the task, or replace the row with the same `id`.
    case upsert(Task)

    /// Remove the row with this `id`, if present.
    case delete(id: UUID)

    /// The row this change touches. The write queue coalesces by this key:
    /// only the newest change per id survives a debounce window.
    public var id: UUID {
        switch self {
        case .upsert(let task): task.id
        case .delete(let id): id
        }
    }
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
}
