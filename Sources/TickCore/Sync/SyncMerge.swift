import Foundation

/// A value and the stamp it was written under.
public struct Stamped<Value: Hashable & Sendable>: Hashable, Sendable {
    public var value: Value
    public var stamp: SyncStamp

    public init(_ value: Value, stamp: SyncStamp) {
        self.value = value
        self.stamp = stamp
    }
}

/// Everything sync knows about one task. See ``SubjectRecord``.
public typealias SyncRecord = SubjectRecord<SyncField>

/// Everything sync knows about one page. See ``SubjectRecord``.
public typealias PageRecord = SubjectRecord<PageField>

/// Everything sync knows about one study session. See ``SubjectRecord``.
public typealias SessionRecord = SubjectRecord<SessionField>

/// Everything sync knows about one subject, a task, a page or a study session: each
/// field's newest value with its stamp, and the newest delete or undelete.
///
/// Records are never trimmed. A deleted subject keeps its record, so an `undelete` brings
/// it back with every edit made to it in the meantime, and a late edit can never
/// resurrect it.
public struct SubjectRecord<Field: SyncFieldKind>: Hashable, Sendable {
    /// Each field's winning value. A field nobody has set yet is absent.
    public private(set) var fields: [Field: Stamped<SyncValue>]

    /// The newest delete (`true`) or undelete (`false`), or `nil` when there has been
    /// neither.
    public private(set) var deletion: Stamped<Bool>?

    public init(fields: [Field: Stamped<SyncValue>] = [:], deletion: Stamped<Bool>? = nil) {
        self.fields = fields
        self.deletion = deletion
    }

    /// A subject exists once any field has been set and while its newest existence op is
    /// not a delete.
    public var exists: Bool {
        !fields.isEmpty && deletion?.value != true
    }

    /// `true` when the newest existence op is a delete.
    public var isDeleted: Bool {
        deletion?.value == true
    }

    /// The highest stamp anywhere in the record.
    public var newestStamp: SyncStamp? {
        (fields.values.map(\.stamp) + [deletion?.stamp].compactMap { $0 }).max()
    }

    /// Fold one op in. Returns `true` when the record changed.
    @discardableResult
    public mutating func apply(_ action: SyncAction<Field>, stamp: SyncStamp) -> Bool {
        switch action {
        case .set(let field, let value):
            return absorb(field, Stamped(value, stamp: stamp))
        case .delete:
            return absorbDeletion(Stamped(true, stamp: stamp))
        case .undelete:
            return absorbDeletion(Stamped(false, stamp: stamp))
        }
    }

    /// Fold another record for the same subject in, field by field. Returns `true` when
    /// this record changed.
    @discardableResult
    public mutating func merge(_ other: SubjectRecord) -> Bool {
        var changed = false
        for (field, candidate) in other.fields where absorb(field, candidate) {
            changed = true
        }
        if let deletion = other.deletion, absorbDeletion(deletion) {
            changed = true
        }
        return changed
    }

    /// Keep `candidate` when it beats the field's current value.
    private mutating func absorb(_ field: Field, _ candidate: Stamped<SyncValue>) -> Bool {
        if let current = fields[field], !Self.wins(candidate, over: current) { return false }
        fields[field] = candidate
        return true
    }

    private mutating func absorbDeletion(_ candidate: Stamped<Bool>) -> Bool {
        if let current = deletion {
            // Equal stamps can only come from one Mac writing twice under one stamp; the
            // delete wins that tie, as it wins every other argument.
            let beats = candidate.stamp > current.stamp || (candidate.stamp == current.stamp && candidate.value && !current.value)
            guard beats else { return false }
        }
        deletion = candidate
        return true
    }

    /// Highest stamp wins. Two different values under one stamp, which only a database
    /// restored from a backup can produce, are settled by the values themselves, so every
    /// Mac settles them the same way.
    static func wins(_ candidate: Stamped<SyncValue>, over current: Stamped<SyncValue>) -> Bool {
        if candidate.stamp != current.stamp { return candidate.stamp > current.stamp }
        return SyncValue.tieBreaksBefore(current.value, candidate.value)
    }
}

/// The merged state of every task, page and study session sync has ever heard of,
/// deleted ones included.
///
/// A pure value. Applying ops or merging another state is commutative, associative and
/// idempotent: two Macs that have seen the same ops, in any order, any number of times,
/// and partly through each other's snapshots, hold the same state.
public struct SyncState: Hashable, Sendable {
    public private(set) var records: [UUID: SyncRecord]

    /// Every page's record, by tag.
    public private(set) var pages: [String: PageRecord]

    /// Every study session's record, by id.
    public private(set) var sessions: [UUID: SessionRecord]

    public init(records: [UUID: SyncRecord] = [:], pages: [String: PageRecord] = [:], sessions: [UUID: SessionRecord] = [:]) {
        self.records = records
        self.pages = pages
        self.sessions = sessions
    }

    public subscript(id: UUID) -> SyncRecord? {
        records[id]
    }

    public subscript(page tag: String) -> PageRecord? {
        pages[tag]
    }

    public subscript(session id: UUID) -> SessionRecord? {
        sessions[id]
    }

    /// Fold one session op in. Returns `true` when the session's record changed.
    @discardableResult
    public mutating func apply(_ op: SessionOp) -> Bool {
        sessions[op.sessionID, default: SessionRecord()].apply(op.action, stamp: op.stamp)
    }

    /// Fold one session's record in, as read from another Mac's snapshot. Returns `true`
    /// when the session's record changed.
    @discardableResult
    public mutating func merge(_ record: SessionRecord, forSession id: UUID) -> Bool {
        sessions[id, default: SessionRecord()].merge(record)
    }

    /// Fold one page op in. Returns `true` when the page's record changed.
    @discardableResult
    public mutating func apply(_ op: PageOp) -> Bool {
        pages[op.tag, default: PageRecord()].apply(op.action, stamp: op.stamp)
    }

    /// Fold one op about any kind of subject in. Returns `true` when its record changed.
    @discardableResult
    public mutating func apply(_ entry: SyncEntry) -> Bool {
        switch entry {
        case .task(let op): apply(op)
        case .page(let op): apply(op)
        case .session(let op): apply(op)
        }
    }

    /// Fold many ops about any kind of subject in.
    public mutating func apply(_ entries: some Sequence<SyncEntry>) {
        for entry in entries { apply(entry) }
    }

    /// Fold one page's record in, as read from another Mac's snapshot. Returns `true`
    /// when the page's record changed.
    @discardableResult
    public mutating func merge(_ record: PageRecord, forPage tag: String) -> Bool {
        pages[tag, default: PageRecord()].merge(record)
    }

    /// Fold one op in. Returns `true` when the task's record changed.
    @discardableResult
    public mutating func apply(_ op: SyncOp) -> Bool {
        records[op.taskID, default: SyncRecord()].apply(op.action, stamp: op.stamp)
    }

    /// Fold many ops in. Returns the tasks whose records changed.
    @discardableResult
    public mutating func apply(_ ops: some Sequence<SyncOp>) -> Set<UUID> {
        var changed: Set<UUID> = []
        for op in ops where apply(op) {
            changed.insert(op.taskID)
        }
        return changed
    }

    /// Fold one task's record in, as read from another Mac's snapshot. Returns `true`
    /// when the task's record changed.
    @discardableResult
    public mutating func merge(_ record: SyncRecord, for id: UUID) -> Bool {
        records[id, default: SyncRecord()].merge(record)
    }

    /// Fold another whole state in. Returns the tasks whose records changed; pages and
    /// sessions merge too.
    @discardableResult
    public mutating func merge(_ other: SyncState) -> Set<UUID> {
        var changed: Set<UUID> = []
        for (id, record) in other.records where merge(record, for: id) {
            changed.insert(id)
        }
        for (tag, record) in other.pages {
            merge(record, forPage: tag)
        }
        for (id, record) in other.sessions {
            merge(record, forSession: id)
        }
        return changed
    }
}
