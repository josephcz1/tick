import Foundation

/// A task column that syncs between Macs. Each has its own stamp, so two Macs changing
/// different fields of one task at once both keep their change.
///
/// `updatedAt` is deliberately absent: undo moves it backwards, so it stays local to
/// each Mac.
public enum SyncField: String, SyncFieldKind {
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

/// The fields of one kind of sync subject: a task's or a page's.
public protocol SyncFieldKind: RawRepresentable<String>, CaseIterable, Hashable, Sendable {
    /// `true` when `value` has the shape this field stores.
    func accepts(_ value: SyncValue) -> Bool
}

/// A page field that syncs between Macs. Each has its own stamp, as a task's do, so a
/// rename on one Mac and a notes edit on the other both survive.
///
/// `updatedAt` is absent, as for tasks. The tag is not a field: it is the page.
public enum PageField: String, SyncFieldKind {
    case title
    case notes
    case kind
    case goalTarget
    case goalStart
    case goalEnd
    case timeframeLabel
    case timeframeEnd
    case createdAt

    /// The fields a page needs before it can show. Everything else defaults to none.
    public static let required: Set<PageField> = [.createdAt]

    /// Every field in the order a whole page is sent: the optional ones first, so a page
    /// is whole on the other Mac only once all of them are there.
    public static let sendOrder: [PageField] =
        allCases.filter { !required.contains($0) } + allCases.filter { required.contains($0) }

    public func accepts(_ value: SyncValue) -> Bool {
        switch (self, value) {
        case (.title, .text), (.title, .null),
             (.notes, .text), (.notes, .null),
             (.timeframeLabel, .text), (.timeframeLabel, .null):
            return true
        case (.kind, .text(let raw)):
            return Page.Kind(rawValue: raw) != nil
        case (.goalTarget, .number(let target)):
            return target >= 1 && target <= 1_000_000 && target.rounded() == target
        case (.goalTarget, .null):
            return true
        case (.goalStart, .number), (.goalStart, .null),
             (.goalEnd, .number), (.goalEnd, .null),
             (.timeframeEnd, .number), (.timeframeEnd, .null):
            return true
        case (.createdAt, .number):
            return true
        default:
            return false
        }
    }

    /// This field's value in `page`.
    public func value(of page: Page) -> SyncValue {
        switch self {
        case .title: page.title.map(SyncValue.text) ?? .null
        case .notes: page.notes.map(SyncValue.text) ?? .null
        case .kind: .text(page.kind.rawValue)
        case .goalTarget: page.goalTarget.map { .number(Double($0)) } ?? .null
        case .goalStart: SyncValue(date: page.goalStart)
        case .goalEnd: SyncValue(date: page.goalEnd)
        case .timeframeLabel: page.timeframeLabel.map(SyncValue.text) ?? .null
        case .timeframeEnd: SyncValue(date: page.timeframeEnd)
        case .createdAt: .number(page.createdAt.timeIntervalSince1970)
        }
    }

    /// Write `value` into `page`. Does nothing when ``accepts(_:)`` would say no.
    public func assign(_ value: SyncValue, to page: inout Page) {
        guard accepts(value) else { return }
        switch self {
        case .title: page.title = value.text
        case .notes: page.notes = value.text
        case .kind: page.kind = value.text.flatMap(Page.Kind.init(rawValue:)) ?? .list
        case .goalTarget: page.goalTarget = value.number.map { Int($0) }
        case .goalStart: page.goalStart = value.date
        case .goalEnd: page.goalEnd = value.date
        case .timeframeLabel: page.timeframeLabel = value.text
        case .timeframeEnd: page.timeframeEnd = value.date
        case .createdAt: page.createdAt = value.date ?? page.createdAt
        }
    }
}

/// One change to one subject: a `set` changes one field; a `delete` removes the subject,
/// and an `undelete` brings it back with whatever its fields hold by then. Edits never
/// undo a delete: only an `undelete` newer than the delete does.
public enum SyncAction<Field: SyncFieldKind>: Hashable, Sendable {
    case set(Field, SyncValue)
    case delete
    case undelete
}

/// What a sync op is about: a task, by id, or a page, by tag.
public enum SyncSubject: Hashable, Sendable {
    case task(UUID)
    case page(String)
}

/// One change to one task, as it travels between Macs.
public struct SyncOp: Hashable, Sendable {
    public typealias Action = SyncAction<SyncField>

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

/// One change to one page, as it travels between Macs.
public struct PageOp: Hashable, Sendable {
    public typealias Action = SyncAction<PageField>

    /// The page's tag.
    public var tag: String
    public var action: Action
    public var stamp: SyncStamp

    public init(tag: String, action: Action, stamp: SyncStamp) {
        self.tag = tag
        self.action = action
        self.stamp = stamp
    }
}

/// One op about either kind of subject, as the log and the outbox hold them: in the
/// order they were made, whatever each is about.
public enum SyncEntry: Hashable, Sendable {
    case task(SyncOp)
    case page(PageOp)

    public var stamp: SyncStamp {
        switch self {
        case .task(let op): op.stamp
        case .page(let op): op.stamp
        }
    }

    public var subject: SyncSubject {
        switch self {
        case .task(let op): .task(op.taskID)
        case .page(let op): .page(op.tag)
        }
    }

    /// The task op, or `nil` for a page's.
    public var taskOp: SyncOp? {
        if case .task(let op) = self { return op }
        return nil
    }

    /// The page op, or `nil` for a task's.
    public var pageOp: PageOp? {
        if case .page(let op) = self { return op }
        return nil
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
    public var entry: SyncEntry

    /// A random id for one life of the writing device's sync state.
    public var generation: String

    /// Counts up from 1 within ``generation``.
    public var seq: Int64

    /// The writing device, which is always the device that made the change.
    public var device: SyncDeviceID { entry.stamp.device }

    public init(entry: SyncEntry, generation: String, seq: Int64) {
        self.entry = entry
        self.generation = generation
        self.seq = seq
    }

    /// A task's op in its place.
    public init(op: SyncOp, generation: String, seq: Int64) {
        self.init(entry: .task(op), generation: generation, seq: seq)
    }
}
