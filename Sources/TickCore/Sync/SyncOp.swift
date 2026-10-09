import Foundation

/// A task column that syncs between Macs. Each has its own stamp, so two Macs changing
/// different fields of one task at once both keep their change.
///
/// `updatedAt` is deliberately absent: undo moves it backwards, so it stays local to
/// each Mac.
public enum SyncField: String, CaseIterable, Hashable, Sendable {
    case title
    case notes
    case dueAt
    case dueHasTime
    case plannedFor
    case completedAt
    case sortKey
    case createdAt

    /// `true` when `value` has the shape this field stores: a title is text, notes are
    /// text or nothing, a date is a number of seconds or nothing, and so on.
    public func accepts(_ value: SyncValue) -> Bool {
        switch (self, value) {
        case (.title, .text):
            return true
        case (.notes, .text), (.notes, .null):
            return true
        case (.dueAt, .number), (.dueAt, .null),
             (.plannedFor, .number), (.plannedFor, .null),
             (.completedAt, .number), (.completedAt, .null):
            return true
        case (.dueHasTime, .flag):
            return true
        case (.sortKey, .number), (.createdAt, .number):
            return true
        default:
            return false
        }
    }

    /// This field's value in `task`.
    public func value(of task: Task) -> SyncValue {
        switch self {
        case .title: .text(task.title)
        case .notes: task.notes.map(SyncValue.text) ?? .null
        case .dueAt: SyncValue(date: task.dueAt)
        case .dueHasTime: .flag(task.dueHasTime)
        case .plannedFor: SyncValue(date: task.plannedFor)
        case .completedAt: SyncValue(date: task.completedAt)
        case .sortKey: .number(task.sortKey)
        case .createdAt: .number(task.createdAt.timeIntervalSince1970)
        }
    }

    /// Write `value` into `task`. Does nothing when ``accepts(_:)`` would say no.
    public func assign(_ value: SyncValue, to task: inout Task) {
        guard accepts(value) else { return }
        switch self {
        case .title: task.title = value.text ?? task.title
        case .notes: task.notes = value.text
        case .dueAt: task.dueAt = value.date
        case .dueHasTime: task.dueHasTime = value.flag ?? false
        case .plannedFor: task.plannedFor = value.date
        case .completedAt: task.completedAt = value.date
        case .sortKey: task.sortKey = value.number ?? task.sortKey
        case .createdAt: task.createdAt = value.date ?? task.createdAt
        }
    }
}

/// One synced field's value, in the few shapes the wire carries.
///
/// Dates travel as seconds since 1970, the same `Double` the database stores, so a date
/// crosses from one Mac's database to the other's bit for bit.
public enum SyncValue: Hashable, Sendable {
    case text(String)
    case number(Double)
    case flag(Bool)
    case null

    /// A date as seconds since 1970, or ``null`` for no date.
    public init(date: Date?) {
        self = date.map { .number($0.timeIntervalSince1970) } ?? .null
    }

    public var text: String? {
        if case .text(let value) = self { return value }
        return nil
    }

    public var number: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    public var flag: Bool? {
        if case .flag(let value) = self { return value }
        return nil
    }

    public var date: Date? {
        number.map(Date.init(timeIntervalSince1970:))
    }

    /// A total order over values, used only to break a tie between two different values
    /// written under the same stamp, so every Mac picks the same one.
    ///
    /// Stamps include the device, so a tie needs one Mac to write two values under one
    /// stamp, which only a database restored from a backup can do.
    static func tieBreaksBefore(_ lhs: SyncValue, _ rhs: SyncValue) -> Bool {
        switch (lhs, rhs) {
        case (.text(let left), .text(let right)): return left < right
        case (.number(let left), .number(let right)): return left < right
        case (.flag(let left), .flag(let right)): return !left && right
        default: return lhs.rank < rhs.rank
        }
    }

    private var rank: Int {
        switch self {
        case .null: 0
        case .flag: 1
        case .number: 2
        case .text: 3
        }
    }
}

/// One change to one task, as it travels between Macs.
///
/// A `set` changes one field. A `delete` removes the task, and an `undelete` brings it
/// back with whatever its fields hold by then. Edits never undo a delete: only an
/// `undelete` newer than the delete does.
public struct SyncOp: Hashable, Sendable {
    public enum Action: Hashable, Sendable {
        case set(SyncField, SyncValue)
        case delete
        case undelete
    }

    public var taskID: UUID
    public var action: Action

    /// When the change was made, and on which Mac.
    public var stamp: SyncStamp

    public init(taskID: UUID, action: Action, stamp: SyncStamp) {
        self.taskID = taskID
        self.action = action
        self.stamp = stamp
    }
}

/// An op with its place in its device's log: the generation of the device's sync state
/// it was written under and its sequence number there.
///
/// Readers remember the highest sequence number they applied for each device and
/// generation, which survives a file being replaced wholesale, copied as a conflict copy
/// or re-read. A new generation starts whenever a device's sync state is created or
/// restored, so a database restored from a backup can never reuse a position the other
/// Mac already applied.
public struct SyncEnvelope: Hashable, Sendable {
    public var op: SyncOp

    /// A random id for one life of the writing device's sync state.
    public var generation: String

    /// Counts up from 1 within ``generation``.
    public var seq: Int64

    /// The writing device, which is always the device that made the change.
    public var device: SyncDeviceID { op.stamp.device }

    public init(op: SyncOp, generation: String, seq: Int64) {
        self.op = op
        self.generation = generation
        self.seq = seq
    }
}
