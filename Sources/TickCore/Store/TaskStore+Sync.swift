import Foundation

/// The store's side of receiving changes from the other Mac.
///
/// Every row a change from the other Mac touches is recomputed from the merged state, as
/// `shown = carry(merged, today)` and then the rule that hides old completed rows, so this
/// Mac's view of a task is always a pure function of what both Macs said about it. Carries are never
/// received: each Mac derives them, which is why a Mac waking with stale data can never
/// overwrite the other Mac's reschedule.
extension TaskStore {
    // MARK: - Turning sync on

    /// Switch sync on with `replica`, after ``load()``.
    ///
    /// Every task this Mac already has - including completed ones the day boundary hid
    /// from memory, which are only on disk - gets a sync record of its current values,
    /// so the first snapshot carries the whole list and the other Mac, starting empty,
    /// picks it all up. The records are saved before any change from the other Mac is
    /// applied.
    ///
    /// - Parameter seedingTagColors: `true` only for the first sync ever on this Mac: the
    ///   colours it gave tags before sync was on then become its first choices. On a later
    ///   launch a colour without a choice was lent to a tag first seen in the other Mac's
    ///   rows, and recording it as this Mac's choice would outrank the other Mac's.
    public func startSync(_ replica: SyncReplica, seedingTagColors: Bool = false) async throws {
        try await flush()
        var onDisk: [Task] = []
        if let database {
            onDisk = try await _Concurrency.Task.detached(priority: .utility) { try database.loadAll() }.value
        }
        // Memory is the truth for every row it holds; the disk adds only the completed
        // rows the day boundary hid. A row on disk but neither in memory nor hidden was
        // deleted while the read ran, and must not come back.
        let inMemory = Set(tasks.map(\.id))
        let hiddenIDs = DayBoundary.hiddenIDs(in: onDisk, now: sectionDate, calendar: sectionCalendar)
        let hidden = onDisk.filter { !inMemory.contains($0.id) && hiddenIDs.contains($0.id) }
        var seed = replica.seed(tasks + hidden, pages: Array(pages.values), sessions: Array(sessions.values), now: now)
        if seedingTagColors {
            let unchosen = tagColors.slots.filter { replica.tagColors[$0.key] == nil }
            seed.absorb(replica.chooseTagColors(unchosen, now: now))
        }
        syncReplica = replica
        persist([], sync: seed)
        // A hidden step whose task was deleted on the other Mac while both were hidden.
        let deadHidden = hidden.filter { isStepOfDeletedTask($0) }
        if !deadHidden.isEmpty { enqueue(deadHidden.flatMap { changes(deleting: $0.id) }) }
        refreshTagColors()
        applyHeldIncoming()
    }

    // MARK: - Receiving

    /// Apply a batch from other Macs, or hold it until nothing is in the way.
    ///
    /// Held while the list is still loading, so the load can never wipe it; while the user
    /// is mid-drag or mid-inline-edit, or has a popover or the notes box open
    /// (``holdsRemoteChanges``), so no row changes under them; while the list's rows move
    /// after a tick or its undo (``holdWhileRowsMove()``), so a row arriving never lands
    /// over one that has not moved yet; and while a day roll is waiting, so the batch is
    /// applied against the right day. Held batches are merged and
    /// applied as one the moment the last of these ends.
    ///
    /// Remote changes are never put on the undo stack: Cmd-Z undoes this Mac's own actions.
    ///
    /// - Returns: `true` when the batch was applied now, so a ``flush()`` saves it;
    ///   `false` when it was held or sync is off.
    @discardableResult
    public func receive(_ incoming: SyncIncoming) -> Bool {
        guard syncReplica != nil else { return false }
        guard !incoming.isEmpty else { return true }
        if isHoldingIncoming {
            if heldIncoming == nil {
                heldIncoming = incoming
            } else {
                heldIncoming?.absorb(incoming)
            }
            return false
        }
        apply(incoming)
        return true
    }

    /// `true` while changes from the other Mac wait to be applied.
    public var hasHeldIncoming: Bool {
        heldIncoming != nil
    }

    /// `true` while a change from the other Mac must wait.
    var isHoldingIncoming: Bool {
        isHydrating || isInteracting || holdsRemoteChanges || hasPendingRoll || rowMotions > 0
    }

    /// Hold the other Mac's changes while the list's rows move after a tick or its undo,
    /// until ``rowsStoppedMoving()``. Motions nest, each released once.
    public func holdWhileRowsMove() {
        rowMotions += 1
    }

    /// The list's rows are still again: apply what waited, if nothing else holds it.
    public func rowsStoppedMoving() {
        guard rowMotions > 0 else { return }
        rowMotions -= 1
        applyHeldIncoming()
    }

    /// Apply whatever waited, if nothing holds it any more.
    func applyHeldIncoming() {
        guard !isHoldingIncoming, let held = heldIncoming else { return }
        heldIncoming = nil
        apply(held)
    }

    /// Merge `incoming` and bring every row it changed in line with the merged state, as
    /// one change to ``tasks`` and one transaction on disk, pages and study sessions
    /// included.
    private func apply(_ incoming: SyncIncoming) {
        guard let replica = syncReplica else { return }
        let colorsBefore = replica.tagColors
        let changed = replica.receive(incoming, now: now)
        // Colours that arrived with these rows are in place before the rows, so a tag new
        // to this Mac shows the colour the other Mac chose for it.
        let colorsChanged = replica.tagColors != colorsBefore
        if colorsChanged { refreshTagColors() }
        let rowChanges = settle(changed.tasks) + settlePages(changed.pages)
            + settleSessions(changed.sessions, newIntervals: changed.intervals)
        var records: [UUID: SyncRecord] = [:]
        for id in changed.tasks {
            records[id] = replica.state[id]
        }
        var pageRecords: [String: PageRecord] = [:]
        for tag in changed.pages {
            pageRecords[tag] = replica.state[page: tag]
        }
        var sessionRecords: [UUID: SessionRecord] = [:]
        for id in changed.sessions {
            sessionRecords[id] = replica.state[session: id]
        }
        persist(rowChanges, sync: SyncWrite(
            records: records, pages: pageRecords, sessions: sessionRecords, clock: replica.clock, positions: incoming.positions,
            tagColors: colorsChanged ? replica.tagColors : nil))
        deleteStepsOfDeletedParents()
        // A page or a tag that left frees its colour for the next new one.
        if rowChanges.contains(where: { if case .deletePage = $0 { true } else { false } }) { refreshTagColors() }
        leaveVanishedPage()
    }

    /// Bring the rows of `ids` in line with the merged state, in memory as one change to
    /// ``tasks``, and return the row changes to save. Nothing is sent.
    ///
    /// Used for changes from the other Mac, and for this Mac's own edits that lost to a
    /// newer stamp already merged (``SyncWrite/overruled``): the row then shows the winner,
    /// as the other Mac does.
    func settle(_ ids: Set<UUID>) -> [TaskChange] {
        var changes: [TaskChange] = []
        keepingSelectionOnScreen { changes = settleRows(ids) }
        return changes
    }

    /// ``settle(_:)``'s work, without minding the selection.
    private func settleRows(_ ids: Set<UUID>) -> [TaskChange] {
        guard let replica = syncReplica, !ids.isEmpty else { return [] }
        let positions = rowPositions()
        var upserts: [Task] = []
        var removals: Set<UUID> = []
        var rowChanges: [TaskChange] = []
        var hiddenParents: Set<UUID> = []
        for id in ids {
            guard let record = replica.state[id] else { continue }
            let row = positions[id].map { tasks[$0] }
            if record.isDeleted {
                if row != nil { removals.insert(id) }
                rowChanges.append(.delete(id: id))
                continue
            }
            // Not every field heard yet: the rest of the batch that wrote it is still on
            // its way, so the row waits for it.
            guard var shown = record.syncedTask(id: id, updatedAt: row?.updatedAt ?? now).map(shownRow) else { continue }
            if let row, shown == row { continue }
            shown.updatedAt = now
            rowChanges.append(.upsert(shown, .local))
            // Completed long ago and not on screen, or a step of a task that is: it stays
            // hidden, kept on disk only. Steps that arrived first go into hiding with it.
            if row == nil, DayBoundary.isHidden(shown, now: sectionDate, calendar: sectionCalendar) {
                hiddenParents.insert(id)
                continue
            }
            if row == nil, shown.parentID.map(isHiddenFromMemory) == true { continue }
            upserts.append(shown)
        }

        if !hiddenParents.isEmpty {
            for (parent, steps) in stepIndex.byParent where hiddenParents.contains(parent) {
                removals.formUnion(steps.map(\.id))
            }
        }
        // Colours are resolved again only when some row's tags changed: walking every
        // task's tags for each batch would cost more than the batch.
        if applyRows(upserting: upserts, removing: removals, positions: positions) {
            refreshTagColors()
        }
        return rowChanges
    }

    /// Bring the page records of `tags` in line with the merged state, and return the
    /// row changes to save. Nothing is sent.
    func settlePages(_ tags: Set<String>) -> [TaskChange] {
        guard let replica = syncReplica, !tags.isEmpty else { return [] }
        var rowChanges: [TaskChange] = []
        for tag in tags.sorted() {
            guard let record = replica.state[page: tag] else { continue }
            let row = pages[tag]
            if record.isDeleted {
                if removePage(tag: tag) != nil { rowChanges.append(.deletePage(tag: tag)) }
                continue
            }
            guard var shown = record.syncedPage(tag: tag, updatedAt: row?.updatedAt ?? now) else { continue }
            if let row, shown == row { continue }
            shown.updatedAt = now
            upsertPage(shown, choosingColor: false)
            rowChanges.append(.upsertPage(shown, .local))
        }
        return rowChanges
    }

    /// Bring the study sessions of `ids` in line with the merged state, and return the
    /// row changes to save. Nothing is sent.
    ///
    /// Whether this Mac's timer started a session is this Mac's own and never synced, so
    /// a session keeps it here, and one arriving from the other Mac is never this Mac's.
    ///
    /// The other Mac's newer interval can bring back running a session this Mac's timer
    /// timed and has since ended, such as an edit of its start made there before it heard
    /// of the Stop, or the undo of an end it gave. While this Mac's timer runs no other
    /// session it takes the session back, so the menu bar shows it running and Stop ends
    /// it; once the timer has moved on to another, it runs with no Mac timing it
    /// (``isTimedByNoMac(_:)``), marked so it is given an end, and this Mac never runs two
    /// sessions of its own. Should one batch bring back several, the timer takes the one
    /// that started last, then by id, so every run settles them alike.
    ///
    /// The session this Mac's timer runs keeps its start when the clock follow has moved
    /// it here and not sent it yet (``followClockSetting()``), as long as no newer interval
    /// for it came with these changes: a change of its class or kind leaves the start this
    /// Mac keeps, while the other Mac's start or end, such as its Set End, wins whole.
    ///
    /// - Parameter newIntervals: The sessions among `ids` whose interval the merged state
    ///   took from elsewhere: heard from the other Mac, or kept over this Mac's own edit.
    func settleSessions(_ ids: Set<UUID>, newIntervals: Set<UUID>) -> [TaskChange] {
        guard let replica = syncReplica, !ids.isEmpty else { return [] }
        var rowChanges: [TaskChange] = []
        // Each key is worked out once, so a snapshot of thousands of sessions sorts cheaply.
        struct Settled {
            let id: UUID
            let record: SessionRecord
            let start: Double
            let name: String
        }
        var ordered: [Settled] = []
        for id in ids {
            guard let record = replica.state[session: id] else { continue }
            let start = record.fields[.startedAt]?.value.number ?? -Double.infinity
            ordered.append(Settled(id: id, record: record, start: start, name: id.uuidString))
        }
        ordered.sort { $0.start != $1.start ? $0.start > $1.start : $0.name < $1.name }
        for settled in ordered {
            let (id, record) = (settled.id, settled.record)
            let row = sessions[id]
            if record.isDeleted {
                if removeSession(id: id) != nil { rowChanges.append(.deleteSession(id: id)) }
                continue
            }
            let mergedIsRunning = record.fields[.endedAt]?.value == .null
            let reopened = row.map { !$0.isRunning && mergedIsRunning } ?? false
            let timerIsFree = runningHereIDs.subtracting([id]).isEmpty
            let timedHere = (row?.timedHere ?? false) && (!reopened || timerIsFree)
            guard var shown = record.syncedSession(id: id, updatedAt: row?.updatedAt ?? now, timedHere: timedHere)
            else { continue }
            if let row, row.timedHere, row.isRunning, mergedIsRunning, !newIntervals.contains(id) {
                shown.startedAt = row.startedAt
            }
            if let row, shown == row { continue }
            shown.updatedAt = now
            upsertSession(shown)
            rowChanges.append(.upsertSession(shown, .local))
        }
        return rowChanges
    }

    /// Bring a deleted study session back, for undoing its delete or redoing its start.
    ///
    /// With sync on it comes back as the merged state says, so the other Mac's edits made
    /// after the delete survive; when the other Mac made the newest delete, it stays
    /// deleted.
    func changes(reinsertingSession session: StudySession) -> [TaskChange] {
        guard let replica = syncReplica, let record = replica.state[session: session.id], record.isComplete else {
            upsertSession(session)
            return [.upsertSession(session, .reinsert)]
        }
        if let deletion = record.deletion, deletion.value, deletion.stamp.device != replica.device { return [] }
        var row = record.session(id: session.id, updatedAt: session.updatedAt, timedHere: session.timedHere)
        // The session this Mac's timer ran keeps a start the clock follow moved and had not
        // sent, while the merged interval is still this Mac's own last one: no other Mac's
        // start or end has come since.
        if session.timedHere, session.isRunning, row.isRunning, record.fields[.startedAt]?.stamp.device == replica.device {
            row.startedAt = session.startedAt
        }
        upsertSession(row)
        return [.upsertSession(row, .reinsert)]
    }

    /// ``removeSession(id:)`` reported as the delete to persist and send. A session the
    /// other Mac already deleted changes nothing.
    func changes(deletingSession id: UUID) -> [TaskChange] {
        if removeSession(id: id) == nil, syncReplica?.state[session: id]?.isDeleted == true { return [] }
        return [.deleteSession(id: id)]
    }

    /// Bring a deleted page back, for undoing its delete or redoing its creation.
    ///
    /// With sync on it comes back as the merged state says, so the other Mac's edits made
    /// after the delete survive; when the other Mac made the newest delete, it stays
    /// deleted.
    func changes(reinsertingPage page: Page) -> [TaskChange] {
        guard let replica = syncReplica, let record = replica.state[page: page.tag], record.isComplete else {
            upsertPage(page)
            return [.upsertPage(page, .reinsert)]
        }
        if let deletion = record.deletion, deletion.value, deletion.stamp.device != replica.device { return [] }
        var row = record.page(tag: page.tag, updatedAt: page.updatedAt)
        row.updatedAt = page.updatedAt
        upsertPage(row)
        return [.upsertPage(row, .reinsert)]
    }

    /// ``removePage(tag:)`` reported as the delete to persist and send. A page the other
    /// Mac already deleted changes nothing.
    func changes(deletingPage tag: String) -> [TaskChange] {
        if removePage(tag: tag) == nil, syncReplica?.state[page: tag]?.isDeleted == true { return [] }
        return [.deletePage(tag: tag)]
    }

    /// A synced task as this Mac's list shows it today: carried forward when it is open
    /// and overdue.
    func shownRow(_ synced: Task) -> Task {
        // The section date is already a start of day: no `Calendar` work per row.
        DayBoundary.carried(synced, today: sectionDate, calendar: sectionCalendar)
    }

    // MARK: - Undo and redo with sync on

    /// Bring a deleted row back, for undoing a delete or redoing an add.
    ///
    /// With sync on, the row comes back as the merged state says, not as the command's old
    /// snapshot, so edits the other Mac made after the delete survive; and when the other
    /// Mac made the newest delete, it stays deleted and nothing comes back.
    func changes(reinserting task: Task) -> [TaskChange] {
        // A step whose task the other Mac deleted meanwhile stays deleted with it.
        if isStepOfDeletedTask(task) { return [] }
        guard let replica = syncReplica, let record = replica.state[task.id], record.isComplete else {
            upsert(task)
            return [.upsert(task, .reinsert)]
        }
        if let deletion = record.deletion, deletion.value, deletion.stamp.device != replica.device { return [] }
        var row = shownRow(record.task(id: task.id, updatedAt: task.updatedAt))
        row.updatedAt = task.updatedAt
        upsert(row)
        return [.upsert(row, .reinsert)]
    }

    /// Bring back into memory a completed row the day roll hid, for undoing the roll.
    ///
    /// With sync on it comes back as the merged state has it now, not as the roll saw
    /// it, since the other Mac may have changed it while it was hidden; and not at all if
    /// the other Mac deleted it meanwhile. Memory only: the row never left the disk.
    func restoreHidden(_ task: Task) {
        guard let replica = syncReplica, let record = replica.state[task.id], record.isComplete else {
            upsert(task)
            return
        }
        guard let synced = record.syncedTask(id: task.id, updatedAt: task.updatedAt) else { return }
        upsert(shownRow(synced))
    }

    /// `true` when the task's synced `dueAt` still holds the stamp a command captured, so
    /// undoing or redoing the command may put the date it saw back.
    ///
    /// - Parameter captured: The stamp the command saw, or `nil` when sync was off then -
    ///   the roll a launch runs comes before sync starts. Without one, only a stamp from
    ///   the other Mac counts as a change: turning sync on stamps every task as this Mac's.
    func dueAtIsUnchanged(_ id: UUID, since captured: SyncStamp?) -> Bool {
        guard let replica = syncReplica, let current = replica.state[id]?.fields[.dueAt]?.stamp else { return true }
        if let captured { return current == captured }
        return current.device == replica.device
    }

    /// Give `task`, whose `completedAt` a toggle has just set, the `dueAt` and `dueHasTime`
    /// the list shows for it today.
    ///
    /// The values the toggle found come back exactly, and an open task due before today
    /// is then carried to today. When the other Mac has set `dueAt` since the toggle was
    /// made, its merged values replace them and take the carry rule whether open or not,
    /// as the other Mac shows them. Local either way: the toggle sends only `completedAt`.
    func showDue(of task: inout Task, dueAt: Date?, dueHasTime: Bool, captured: SyncStamp?) {
        if dueAtIsUnchanged(task.id, since: captured) {
            task.dueAt = dueAt
            task.dueHasTime = dueHasTime
        } else if let synced = syncReplica?.state[task.id]?.syncedTask(id: task.id, updatedAt: task.updatedAt) {
            task.dueAt = synced.dueAt
            task.dueHasTime = synced.dueHasTime
            task = shownRow(task)
            return
        }
        if task.completedAt == nil { task = shownRow(task) }
    }

    /// Where in the room between two rows this Mac puts a new sort key: its own fixed
    /// jitter with sync on, so two Macs inserting at one spot pick different keys, and the
    /// exact middle with sync off.
    var sortJitter: Double {
        syncReplica.map { SortKey.jitter(for: $0.device) } ?? 0
    }

    /// The stamp sync holds for one field of one task, or `nil` with sync off.
    func syncStamp(of id: UUID, _ field: SyncField) -> SyncStamp? {
        syncReplica?.state[id]?.fields[field]?.stamp
    }
}
