import Foundation

/// Everything one batch of row changes means for sync, written in the same SQLite
/// transaction as the rows themselves.
///
/// That shared transaction is the point: a crash can never save a change without
/// queuing its ops for the other Mac, or queue ops for a change that was never saved.
public struct SyncWrite: Hashable, Sendable {
    /// New ops for the outbox, in the order they were made. Never coalesced: each is a
    /// separate fact the other Mac must hear.
    public var ops: [SyncEntry] = []

    /// The merged record of every task the ops touched, after them.
    public var records: [UUID: SyncRecord] = [:]

    /// The merged record of every page the ops touched, after them.
    public var pages: [String: PageRecord] = [:]

    /// The merged record of every study session the ops touched, after them.
    public var sessions: [UUID: SessionRecord] = [:]

    /// The clock after stamping the ops, so a restart never reuses a stamp.
    public var clock: HybridLogicalClock?

    /// How far other devices' logs have been read, saved with what was read from them.
    public var positions: [SyncLogPosition: Int64] = [:]

    /// Every tag's chosen colour, when it changed: saved whole, it is small.
    public var tagColors: [String: Stamped<Int>]?

    /// Tasks where an op just made here lost to one the merged state already held - a
    /// stamp from a Mac whose clock runs days ahead - so the row this Mac wrote is not
    /// what sync says and must be rebuilt from the merged state. Not saved.
    public var overruled: Set<UUID> = []

    /// Pages likewise.
    public var overruledPages: Set<String> = []

    /// Study sessions likewise.
    public var overruledSessions: Set<UUID> = []

    /// Among ``overruledSessions``, those whose interval lost (``SessionField/interval``),
    /// so the row takes the merged start and end, rather than only the other fields.
    public var overruledIntervals: Set<UUID> = []

    public init(
        ops: [SyncEntry] = [],
        records: [UUID: SyncRecord] = [:],
        pages: [String: PageRecord] = [:],
        sessions: [UUID: SessionRecord] = [:],
        clock: HybridLogicalClock? = nil,
        positions: [SyncLogPosition: Int64] = [:],
        tagColors: [String: Stamped<Int>]? = nil
    ) {
        self.ops = ops
        self.records = records
        self.pages = pages
        self.sessions = sessions
        self.clock = clock
        self.positions = positions
        self.tagColors = tagColors
    }

    /// `true` when there is nothing to write.
    public var isEmpty: Bool {
        ops.isEmpty && records.isEmpty && pages.isEmpty && sessions.isEmpty && clock == nil && positions.isEmpty && tagColors == nil
    }

    /// Fold a later write in: its ops follow these, its records and clock replace these,
    /// since they were computed after them, and positions only move forward.
    public mutating func absorb(_ later: SyncWrite) {
        ops += later.ops
        records.merge(later.records) { _, newer in newer }
        pages.merge(later.pages) { _, newer in newer }
        sessions.merge(later.sessions) { _, newer in newer }
        if let clock = later.clock { self.clock = clock }
        positions.merge(later.positions) { max($0, $1) }
        if let tagColors = later.tagColors { self.tagColors = tagColors }
        overruled.formUnion(later.overruled)
        overruledPages.formUnion(later.overruledPages)
        overruledSessions.formUnion(later.overruledSessions)
        overruledIntervals.formUnion(later.overruledIntervals)
    }
}

/// This Mac's side of sync: its device id, its clock, and the merged state of every
/// task, page and study session it has heard of.
///
/// Every row change the store makes passes through ``export(_:now:)``, which turns the
/// change's ``SyncProvenance`` into ops, folds them into ``state``, and returns the
/// ``SyncWrite`` to save with the rows. Nothing here reads a file or the database; the
/// store and the write queue own those.
@MainActor
public final class SyncReplica {
    /// This Mac.
    public let device: SyncDeviceID

    /// The clock that stamps this Mac's changes.
    public private(set) var clock: HybridLogicalClock

    /// The merged state of every subject, deleted ones included.
    public private(set) var state: SyncState

    /// Each tag's colour slot as chosen on some Mac, with the stamp it was chosen under.
    /// The latest choice wins, as for a field; ``TagColors/resolving(_:live:)`` turns it
    /// into the colours shown.
    public private(set) var tagColors: [String: Stamped<Int>]

    /// `true` when ``tagColors`` changed since this Mac last wrote its `device.json`.
    public private(set) var tagColorsUnpublished = false

    public init(
        device: SyncDeviceID,
        clock: HybridLogicalClock? = nil,
        state: SyncState = SyncState(),
        tagColors: [String: Stamped<Int>] = [:]
    ) {
        self.device = device
        // A clock saved under another device id - a database Migration Assistant copied
        // to a new Mac - keeps its reading but stamps for this device.
        self.clock = clock.map { HybridLogicalClock(device: device, wall: $0.wall, counter: $0.counter) } ?? HybridLogicalClock(device: device)
        self.state = state
        self.tagColors = tagColors
    }

    /// Record the colour slots this Mac just chose for new tags, stamped now. Returns the
    /// write that saves them.
    public func chooseTagColors(_ slots: [String: Int], now: Date) -> SyncWrite {
        guard !slots.isEmpty else { return SyncWrite() }
        for (tag, slot) in slots.sorted(by: { $0.key < $1.key }) where tagColors[tag]?.value != slot {
            tagColors[tag] = Stamped(slot, stamp: clock.tick(now: now))
            tagColorsUnpublished = true
        }
        return SyncWrite(clock: clock, tagColors: tagColors)
    }

    /// Note that this Mac's `device.json` now carries `published`, the colours copied for
    /// the write. A colour chosen while the file was being written is not in it, so the
    /// colours stay unpublished until a later write carries them too.
    public func markTagColorsPublished(_ published: [String: Stamped<Int>]) {
        guard published == tagColors else { return }
        tagColorsUnpublished = false
    }

    /// The ops a batch of row changes means, stamped at `now` and already folded into
    /// ``state``.
    ///
    /// - A user change sends the new value of each field it touched, and only those; but a
    ///   study session's start and end are one unit, so a change to either sends both,
    ///   under one stamp (``SessionField/interval``).
    /// - A local change, such as the day roll, sends nothing.
    /// - A reinsert sends an `undelete` only when this Mac made the newest delete, so a
    ///   delete made on the other Mac still wins.
    /// - A user change or a reinsert of a task whose record lacks any field, such as one
    ///   made before sync was on, first sends every field's current value, so the other
    ///   Mac never holds a task it knows only part of. A user change then has nothing
    ///   more to send: its touched fields went with the rest.
    /// - A delete sends a `delete`.
    ///
    /// Each op is folded into ``state`` as it is made, so a later change in the same
    /// batch sees what the earlier ones sent.
    public func export(_ changes: [TaskChange], now: Date) -> SyncWrite {
        var ops: [SyncEntry] = []
        var overruled: Set<UUID> = []
        var overruledPages: Set<String> = []
        var overruledSessions: Set<UUID> = []
        var overruledIntervals: Set<UUID> = []
        func send(_ taskID: UUID, _ action: SyncOp.Action) {
            let op = SyncOp(taskID: taskID, action: action, stamp: clock.tick(now: now))
            // Folding an op in that changes nothing means a newer stamp already holds
            // the field: the row this Mac just wrote is not what sync says.
            if !state.apply(op) { overruled.insert(taskID) }
            ops.append(.task(op))
        }
        func sendEveryField(of task: Task) {
            for field in SyncField.sendOrder {
                send(task.id, .set(field, field.value(of: task)))
            }
        }
        func send(page tag: String, _ action: PageOp.Action) {
            let op = PageOp(tag: tag, action: action, stamp: clock.tick(now: now))
            if !state.apply(op) { overruledPages.insert(tag) }
            ops.append(.page(op))
        }
        func sendEveryField(of page: Page) {
            for field in PageField.sendOrder {
                send(page: page.tag, .set(field, field.value(of: page)))
            }
        }
        func send(session id: UUID, _ action: SessionOp.Action, stamp: SyncStamp? = nil) {
            let op = SessionOp(sessionID: id, action: action, stamp: stamp ?? clock.tick(now: now))
            if !state.apply(op) {
                overruledSessions.insert(id)
                if case .set(let field, _) = action, SessionField.interval.contains(field) { overruledIntervals.insert(id) }
            }
            ops.append(.session(op))
        }
        /// `fields` of `session`, its start and end always together under one stamp
        /// (``SessionField/interval``), whichever of them changed.
        func send(_ fields: Set<SessionField>, of session: StudySession) {
            var sent = fields
            if !sent.isDisjoint(with: SessionField.interval) { sent.formUnion(SessionField.interval) }
            var intervalStamp: SyncStamp?
            for field in SessionField.sendOrder where sent.contains(field) {
                let inInterval = SessionField.interval.contains(field)
                let stamp = (inInterval ? intervalStamp : nil) ?? clock.tick(now: now)
                if inInterval { intervalStamp = stamp }
                send(session: session.id, .set(field, field.value(of: session)), stamp: stamp)
            }
        }
        func sendEveryField(of session: StudySession) {
            send(Set(SessionField.allCases), of: session)
        }

        for change in changes {
            switch change {
            case .upsert(let task, .user(let fields)):
                guard hasEveryField(task.id) else {
                    sendEveryField(of: task)
                    continue
                }
                for field in SyncField.allCases where fields.contains(field) {
                    send(task.id, .set(field, field.value(of: task)))
                }
            case .upsert(_, .local):
                continue
            case .upsert(let task, .reinsert):
                if !hasEveryField(task.id) {
                    sendEveryField(of: task)
                }
                if let deletion = state[task.id]?.deletion, deletion.value, deletion.stamp.device == device {
                    send(task.id, .undelete)
                }
            case .delete(let id):
                send(id, .delete)
            case .upsertPage(let page, .user(let fields)):
                if state[page: page.tag]?.isDeleted == true {
                    // Made again with the tag of a deleted page: a fresh page, every field
                    // reset, and the user's decision is newer than that delete.
                    sendEveryField(of: page)
                    send(page: page.tag, .undelete)
                    continue
                }
                // A page's first record sends what the user set and the fields it cannot
                // exist without, never defaults for the rest: a default sent with a fresh
                // stamp would overwrite a rename the other Mac made meanwhile.
                var sent = fields
                if state[page: page.tag]?.isComplete != true { sent.formUnion(PageField.required) }
                for field in PageField.sendOrder where sent.contains(field) {
                    send(page: page.tag, .set(field, field.value(of: page)))
                }
                // Fields the other Mac set before this Mac had the whole page, such as a
                // name given while the page was still on its way, are part of the page now:
                // the row this Mac wrote without them is rebuilt from the merged state.
                if let merged = state[page: page.tag]?.syncedPage(tag: page.tag, updatedAt: page.updatedAt), merged != page {
                    overruledPages.insert(page.tag)
                }
            case .upsertPage(_, .local):
                continue
            case .upsertPage(let page, .reinsert):
                if state[page: page.tag]?.isComplete != true {
                    sendEveryField(of: page)
                }
                if let deletion = state[page: page.tag]?.deletion, deletion.value, deletion.stamp.device == device {
                    send(page: page.tag, .undelete)
                }
            case .deletePage(let tag):
                send(page: tag, .delete)
            case .upsertSession(let session, .user(let fields)):
                // Made here, or held only in part: every field goes, as for a task.
                guard state[session: session.id]?.isComplete == true else {
                    sendEveryField(of: session)
                    continue
                }
                send(fields, of: session)
            case .upsertSession(_, .local):
                continue
            case .upsertSession(let session, .reinsert):
                if state[session: session.id]?.isComplete != true {
                    sendEveryField(of: session)
                }
                if let deletion = state[session: session.id]?.deletion, deletion.value, deletion.stamp.device == device {
                    send(session: session.id, .undelete)
                }
            case .deleteSession(let id):
                send(session: id, .delete)
            }
        }
        guard !ops.isEmpty else { return SyncWrite() }

        var records: [UUID: SyncRecord] = [:]
        var pages: [String: PageRecord] = [:]
        var sessions: [UUID: SessionRecord] = [:]
        for op in ops {
            switch op {
            case .task(let op): records[op.taskID] = state[op.taskID]
            case .page(let op): pages[op.tag] = state[page: op.tag]
            case .session(let op): sessions[op.sessionID] = state[session: op.sessionID]
            }
        }
        var write = SyncWrite(ops: ops, records: records, pages: pages, sessions: sessions, clock: clock)
        write.overruled = overruled
        write.overruledPages = overruledPages
        write.overruledSessions = overruledSessions
        write.overruledIntervals = overruledIntervals
        return write
    }

    /// Fold a batch from other Macs into ``state`` and move the clock past every stamp in
    /// it, so this Mac's next edit is later than everything it has seen. Returns the tasks,
    /// the pages and the study sessions whose records changed, and, among those sessions,
    /// the ones whose interval changed (``SessionField/interval``): a start or an end the
    /// other Mac sent that won here.
    public func receive(_ incoming: SyncIncoming, now: Date)
        -> (tasks: Set<UUID>, pages: Set<String>, sessions: Set<UUID>, intervals: Set<UUID>) {
        var changed = state.apply(incoming.ops)
        for (id, record) in incoming.records where state.merge(record, for: id) {
            changed.insert(id)
        }
        var changedPages: Set<String> = []
        for op in incoming.pageOps where state.apply(op) {
            changedPages.insert(op.tag)
        }
        for (tag, record) in incoming.pages where state.merge(record, forPage: tag) {
            changedPages.insert(tag)
        }
        var changedSessions: Set<UUID> = []
        var changedIntervals: Set<UUID> = []
        for op in incoming.sessionOps where state.apply(op) {
            changedSessions.insert(op.sessionID)
            if case .set(let field, _) = op.action, SessionField.interval.contains(field) {
                changedIntervals.insert(op.sessionID)
            }
        }
        for (id, record) in incoming.sessions {
            let before = state[session: id]?.intervalStamps
            guard state.merge(record, forSession: id) else { continue }
            changedSessions.insert(id)
            if state[session: id]?.intervalStamps != before { changedIntervals.insert(id) }
        }
        for (tag, choice) in incoming.tagColors {
            if let current = tagColors[tag] {
                guard choice.stamp > current.stamp || (choice.stamp == current.stamp && choice.value > current.value) else { continue }
            }
            tagColors[tag] = choice
        }
        let stamps = incoming.ops.map(\.stamp) + incoming.records.values.compactMap(\.newestStamp)
            + incoming.pageOps.map(\.stamp) + incoming.pages.values.compactMap(\.newestStamp)
            + incoming.sessionOps.map(\.stamp) + incoming.sessions.values.compactMap(\.newestStamp)
            + incoming.tagColors.values.map(\.stamp)
        if let newest = stamps.max() {
            clock.observe(newest, now: now)
        }
        return (changed, changedPages, changedSessions, changedIntervals)
    }

    /// Give every task, page and study session sync has not heard in full a record of its
    /// current values, stamped now: what turning sync on does with what is already on
    /// this Mac, completed rows hidden from memory included.
    ///
    /// Records only, no ops: the first snapshot carries them to the other Mac. A field
    /// sync already holds keeps its value and stamp.
    public func seed(_ tasks: [Task], pages: [Page] = [], sessions: [StudySession] = [], now: Date) -> SyncWrite {
        var records: [UUID: SyncRecord] = [:]
        for task in tasks where !(state[task.id]?.isComplete ?? false) {
            for field in SyncField.allCases where state[task.id]?.fields[field] == nil {
                state.apply(SyncOp(taskID: task.id, action: .set(field, field.value(of: task)), stamp: clock.tick(now: now)))
            }
            records[task.id] = state[task.id]
        }
        var pageRecords: [String: PageRecord] = [:]
        for page in pages where !(state[page: page.tag]?.isComplete ?? false) {
            for field in PageField.allCases where state[page: page.tag]?.fields[field] == nil {
                state.apply(PageOp(tag: page.tag, action: .set(field, field.value(of: page)), stamp: clock.tick(now: now)))
            }
            pageRecords[page.tag] = state[page: page.tag]
        }
        var sessionRecords: [UUID: SessionRecord] = [:]
        for session in sessions where !(state[session: session.id]?.isComplete ?? false) {
            // The start and the end it lacks share one stamp, as every change of them does.
            var intervalStamp: SyncStamp?
            for field in SessionField.allCases where state[session: session.id]?.fields[field] == nil {
                let inInterval = SessionField.interval.contains(field)
                let stamp = (inInterval ? intervalStamp : nil) ?? clock.tick(now: now)
                if inInterval { intervalStamp = stamp }
                state.apply(SessionOp(sessionID: session.id, action: .set(field, field.value(of: session)), stamp: stamp))
            }
            sessionRecords[session.id] = state[session: session.id]
        }
        guard !records.isEmpty || !pageRecords.isEmpty || !sessionRecords.isEmpty else { return SyncWrite() }
        return SyncWrite(records: records, pages: pageRecords, sessions: sessionRecords, clock: clock)
    }

    /// `true` when sync holds a value for every field of this task.
    private func hasEveryField(_ taskID: UUID) -> Bool {
        state[taskID]?.isComplete == true
    }

}
