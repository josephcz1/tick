import Foundation

/// Where one device's log has been read up to: the device and the generation of its
/// sync state. Positions are kept per generation, so a device whose state was restored
/// from a backup, and so starts a new generation, can never reuse one.
public struct SyncLogPosition: Hashable, Sendable {
    public var device: SyncDeviceID
    public var generation: String

    public init(device: SyncDeviceID, generation: String) {
        self.device = device
        self.generation = generation
    }
}

/// A batch of changes from other Macs, handed to the store to apply as one.
public struct SyncIncoming: Hashable, Sendable {
    /// Ops read from other devices' logs.
    public var ops: [SyncOp]

    /// Whole records read from another device's snapshot, merged field by field.
    public var records: [UUID: SyncRecord]

    /// Page ops read from other devices' logs.
    public var pageOps: [PageOp]

    /// Whole page records read from another device's snapshot.
    public var pages: [String: PageRecord]

    /// Study session ops read from other devices' logs.
    public var sessionOps: [SessionOp]

    /// Whole study session records read from another device's snapshot.
    public var sessions: [UUID: SessionRecord]

    /// How far each log has now been read, saved in the same transaction as what was
    /// read, so a crash re-reads rather than skips.
    public var positions: [SyncLogPosition: Int64]

    /// Tag colours chosen on other Macs, from their `device.json`.
    public var tagColors: [String: Stamped<Int>]

    public init(
        ops: [SyncOp] = [],
        records: [UUID: SyncRecord] = [:],
        pageOps: [PageOp] = [],
        pages: [String: PageRecord] = [:],
        sessionOps: [SessionOp] = [],
        sessions: [UUID: SessionRecord] = [:],
        positions: [SyncLogPosition: Int64] = [:],
        tagColors: [String: Stamped<Int>] = [:]
    ) {
        self.ops = ops
        self.records = records
        self.pageOps = pageOps
        self.pages = pages
        self.sessionOps = sessionOps
        self.sessions = sessions
        self.positions = positions
        self.tagColors = tagColors
    }

    /// Ops about any kind of subject, split into ``ops``, ``pageOps`` and ``sessionOps``.
    public init(entries: [SyncEntry], positions: [SyncLogPosition: Int64] = [:]) {
        self.init(
            ops: entries.compactMap(\.taskOp), pageOps: entries.compactMap(\.pageOp),
            sessionOps: entries.compactMap(\.sessionOp), positions: positions)
    }

    public var isEmpty: Bool {
        ops.isEmpty && records.isEmpty && pageOps.isEmpty && pages.isEmpty && sessionOps.isEmpty && sessions.isEmpty
            && positions.isEmpty && tagColors.isEmpty
    }

    /// A later batch folded in, for batches held back while the user is mid-edit.
    public mutating func absorb(_ later: SyncIncoming) {
        ops += later.ops
        for (id, record) in later.records {
            records[id, default: SyncRecord()].merge(record)
        }
        pageOps += later.pageOps
        for (tag, record) in later.pages {
            pages[tag, default: PageRecord()].merge(record)
        }
        sessionOps += later.sessionOps
        for (id, record) in later.sessions {
            sessions[id, default: SessionRecord()].merge(record)
        }
        positions.merge(later.positions) { max($0, $1) }
        tagColors.merge(later.tagColors) { current, newer in newer.stamp > current.stamp ? newer : current }
    }
}

extension PageRecord {
    /// `true` once the page's required fields are there. The rest default to none.
    public var isComplete: Bool {
        PageField.required.allSatisfy { fields[$0] != nil }
    }

    /// The page with every field at its merged value, or `nil` while it does not exist or
    /// is not whole yet. `updatedAt` is this Mac's own.
    public func syncedPage(tag: String, updatedAt: Date) -> Page? {
        guard exists, isComplete else { return nil }
        return page(tag: tag, updatedAt: updatedAt)
    }

    /// The page with every field this record holds, deleted or not; a field it lacks
    /// keeps ``Page``'s default.
    public func page(tag: String, updatedAt: Date) -> Page {
        var page = Page(tag: tag, createdAt: updatedAt, updatedAt: updatedAt)
        for (field, stamped) in fields {
            field.assign(stamped.value, to: &page)
        }
        return page
    }
}

extension SessionRecord {
    /// `true` once every field is there: a session has no defaults.
    public var isComplete: Bool {
        SessionField.required.allSatisfy { fields[$0] != nil }
    }

    /// The stamps of the start and the end, which change together when a Mac's interval
    /// wins (``SessionField/interval``).
    var intervalStamps: [SyncStamp?] {
        [fields[.startedAt]?.stamp, fields[.endedAt]?.stamp]
    }

    /// The session with every field at its merged value, or `nil` while it does not exist
    /// or is not whole yet. `updatedAt` and `timedHere` are this Mac's own.
    public func syncedSession(id: UUID, updatedAt: Date, timedHere: Bool) -> StudySession? {
        guard exists, isComplete else { return nil }
        return session(id: id, updatedAt: updatedAt, timedHere: timedHere)
    }

    /// The session with every field this record holds, deleted or not; a field it lacks
    /// keeps a placeholder: no class, Study, and `updatedAt` for its dates.
    public func session(id: UUID, updatedAt: Date, timedHere: Bool) -> StudySession {
        var session = StudySession(
            id: id, kind: .study, startedAt: updatedAt, createdAt: updatedAt, updatedAt: updatedAt, timedHere: timedHere)
        for (field, stamped) in fields {
            field.assign(stamped.value, to: &session)
        }
        return session
    }
}

extension SyncRecord {
    /// `true` when every format 1 field has a value. The fields format 2 added are
    /// optional, so a task made on a Mac still writing format 1 is whole without them,
    /// and they keep ``Task``'s defaults: no deadline, not a step.
    public var isComplete: Bool {
        SyncField.formatOne.allSatisfy { fields[$0] != nil }
    }

    /// The task with every field at its merged value, as synced: before this Mac's carry.
    ///
    /// `nil` while the task does not exist, and while sync has not heard every format 1
    /// field yet,
    /// which a log read halfway through a batch can leave for a moment. `updatedAt` is
    /// this Mac's own and is never synced, so the caller supplies it.
    public func syncedTask(id: UUID, updatedAt: Date) -> Task? {
        guard exists, isComplete else { return nil }
        return task(id: id, updatedAt: updatedAt)
    }

    /// The task with every field this record holds at its merged value, whether or not it
    /// is deleted; a field it lacks keeps ``Task``'s default.
    public func task(id: UUID, updatedAt: Date) -> Task {
        var task = Task(id: id, title: "", createdAt: updatedAt, updatedAt: updatedAt)
        for (field, stamped) in fields {
            field.assign(stamped.value, to: &task)
        }
        return task
    }
}

