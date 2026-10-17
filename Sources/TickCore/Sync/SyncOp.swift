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
    // Format 2.
    case deadlineAt
    case deadlineHasTime
    case parent

    /// The fields format 1 has. A record is whole once it holds these: a task made on a
    /// Mac still writing format 1 never sends the newer ones, which default to none.
    public static let formatOne: Set<SyncField> = [
        .title, .notes, .dueAt, .dueHasTime, .plannedFor, .completedAt, .sortKey, .createdAt,
    ]

    /// Every field in the order a whole task is sent: the optional ones first.
    ///
    /// A task becomes whole on the other Mac with its last format 1 field, so a Mac that
    /// reads part of the batch shows it only once its deadline and parent have arrived
    /// too, and a step never shows for a moment as a loose row of its own.
    public static let sendOrder: [SyncField] =
        allCases.filter { !formatOne.contains($0) } + allCases.filter { formatOne.contains($0) }

    /// The oldest sync format that has this field.
    public var format: Int { Self.formatOne.contains(self) ? 1 : 2 }

    /// `true` when `value` has the shape this field stores: a title is text, notes are
    /// text or nothing, a date is a number of seconds or nothing, a parent is a task id
    /// or nothing, and so on.
    public func accepts(_ value: SyncValue) -> Bool {
        switch (self, value) {
        case (.title, .text):
            return true
        case (.parent, .text(let id)):
            return UUID(uuidString: id) != nil
        case (.parent, .null):
            return true
        case (.notes, .text), (.notes, .null):
            return true
        case (.dueAt, .number), (.dueAt, .null),
             (.plannedFor, .number), (.plannedFor, .null),
             (.completedAt, .number), (.completedAt, .null),
             (.deadlineAt, .number), (.deadlineAt, .null):
            return true
        case (.dueHasTime, .flag), (.deadlineHasTime, .flag):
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
        case .deadlineAt: SyncValue(date: task.deadlineAt)
        case .deadlineHasTime: .flag(task.deadlineHasTime)
        case .parent: task.parentID.map { .text($0.uuidString) } ?? .null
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
        case .deadlineAt: task.deadlineAt = value.date
        case .deadlineHasTime: task.deadlineHasTime = value.flag ?? false
        case .parent: task.parentID = value.text.flatMap(UUID.init(uuidString:))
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
