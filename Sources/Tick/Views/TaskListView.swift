import AppKit
import SwiftUI
import TickCore

/// The list: floating section headers, 34 pt rows with their subtasks' 28 pt rows under
/// them, and drag-to-reorder.
///
/// The headers are whatever ``TaskStore/groupedEntries()`` says for the list the window
/// shows: Today or the Inbox with Done below it, Scheduled's days and months, or a page.
/// Each task is drawn as one block with its subtasks under it, so a subtask is on screen
/// exactly when its task is and moves with it, a drag included. The add row a task's `+`
/// opens sits at the end of its block, a subtask row's height like the rows above it.
///
/// Deliberately `ScrollView` + `LazyVStack` rather than `List`. Every task row is exactly
/// ``Theme/rowHeight``, every subtask row exactly ``Theme/subtaskRowHeight`` and every
/// header exactly ``Theme/sectionHeaderHeight``, so the whole layout is arithmetic rather
/// than measurement: scrolling never sizes content, and a drag can snapshot the entire
/// geometry once at gesture start and never recompute it. See `docs/renderer-notes.md`.
struct TaskListView: View {
    let store: TaskStore

    @Binding var selection: UUID?
    @Binding var focus: FocusMode

    /// The app's single inline-edit session, handed down to whichever row is editing.
    let editor: InlineEditor

    /// The date popover, handed down to whichever row's date cell it belongs to.
    let datePopover: RowPopoverPresenter

    /// The notes box, handed down to whichever row's title it belongs to.
    let notesPopover: RowPopoverPresenter

    /// A click on a row's tag label: show only that tag's tasks.
    let onSelectTag: (String) -> Void

    /// The row's right-click menu. Every item is routed to the controller, so it shares
    /// its key's path and undo.
    let rowMenu: RowMenuPresenter

    /// The Done header's Clear button, routed to the controller like the menu item.
    let onClearDone: () -> Void

    /// Groups the user has explicitly opened or closed, overriding the defaults
    /// (Done starts collapsed; a month collapses past 15 rows).
    @State private var collapseOverrides: [ListGroup: Bool] = [:]

    /// The in-flight reorder, or `nil`. Its layout snapshot is taken once, at drag start.
    @State private var drag: DragState?

    /// Bridge to the enclosing `NSScrollView`, for edge autoscroll during a drag.
    @State private var scroll = ListScrollController()

    /// The task row the pointer is over, which shows its `+`. One for the whole list, so a
    /// `+` can never be left behind on a row the pointer has left; forgotten on a scroll
    /// and a drag, and found again by the pointer's next move.
    @State private var hoveredTaskID: UUID?

    init(
        store: TaskStore,
        selection: Binding<UUID?>,
        focus: Binding<FocusMode>,
        editor: InlineEditor,
        datePopover: RowPopoverPresenter,
        notesPopover: RowPopoverPresenter,
        onSelectTag: @escaping (String) -> Void,
        rowMenu: RowMenuPresenter,
        onClearDone: @escaping () -> Void
    ) {
        self.store = store
        self._selection = selection
        self._focus = focus
        self.editor = editor
        self.datePopover = datePopover
        self.notesPopover = notesPopover
        self.onSelectTag = onSelectTag
        self.rowMenu = rowMenu
        self.onClearDone = onClearDone
    }

    var body: some View {
        let blocks = sectionBlocks()

        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(blocks) { block in
                        if block.hasHeader {
                            SwiftUI.Section {
                                rows(of: block)
                            } header: {
                                header(of: block)
                            }
                        } else {
                            rows(of: block)
                        }
                    }
                    // Today and the Inbox are always there to say they are empty.
                    // Scheduled has no header when it has nothing, so a list with nothing
                    // to show says so here.
                    if blocks.isEmpty {
                        emptyPlaceholder
                            .padding(.top, Theme.sectionHeaderTopPadding)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .coordinateSpace(listSpace)
                .overlay(alignment: .top) { liftedBlock }
                .overlay(alignment: .top) { insertionIndicator }
                .background { ScrollViewBridge(controller: scroll) }
                .padding(.bottom, Theme.sectionHeaderTopPadding)
                .animation(Theme.rollAnimation, value: layoutSignature)
            }
            .background(Theme.listBackground)
            .onChange(of: selection) { _, newValue in
                store.selectedTaskID = newValue
                guard let newValue, drag == nil else { return }
                reveal(newValue, using: proxy)
            }
            // A row popover is presented by its row, so the row has to exist: in a
            // `LazyVStack` a row scrolled far out of view does not. `D` or `Cmd-I` on a
            // row the user has scrolled away from would otherwise open nothing at all.
            .onChange(of: store.boundaryRevision) { _, _ in
                guard let selection, drag == nil else { return }
                reveal(selection, using: proxy)
            }
            .onChange(of: store.destination) { _, _ in
                guard let selection, drag == nil else { return }
                _Concurrency.Task { reveal(selection, using: proxy) }
            }
            .onChange(of: datePopover.targetID) { _, target in
                guard let target else { return }
                reveal(target, using: proxy)
            }
            .onChange(of: notesPopover.targetID) { _, target in
                guard let target else { return }
                reveal(target, using: proxy)
            }
            // The add row opening, or moving down under the subtask just added: keep it,
            // and so the caret, on screen.
            .onChange(of: addRowPlace) { _, place in
                guard place != nil, drag == nil else { return }
                _Concurrency.Task {
                    withAnimation(Theme.revealAnimation) { proxy.scrollTo(SubtaskDraftRowView.scrollID, anchor: nil) }
                }
            }
            .onAppear {
                scroll.onScroll = { hoveredTaskID = nil }
            }
            .onDisappear {
                scroll.setAutoscrollVelocity(0)
                scroll.onScroll = nil
            }
        }
    }

    // MARK: - Content

    @ViewBuilder
    private func rows(of block: SectionBlock) -> some View {
        if block.isCollapsed {
            EmptyView()
        } else if block.entries.isEmpty {
            // Today, the Inbox and a page's own list are always there, so only they can
            // be empty.
            emptyPlaceholder
        } else {
            ForEach(Array(block.entries.enumerated()), id: \.element.id) { index, entry in
                let task = entry.task
                taskBlock(entry, at: index, in: block, isLifted: false)
                    // Opaque, so a block sliding past another covers it instead of printing
                    // both titles on top of each other.
                    .background(Theme.listBackground)
                    // LazyVStack can reuse stale row inputs across sections. Give the
                    // content a section identity while keeping its UUID scroll anchor.
                    .id("\(block.id)-\(task.id)")
                    .id(task.id)
                    // While it is dragged, the lifted copy above the stack stands in for it.
                    .opacity(drag?.taskID == task.id ? 0 : 1)
                    // A `DragGesture` has no cancellation callback, and edge autoscroll can
                    // carry the dragged row out of the `LazyVStack`'s realized range, which
                    // destroys the view that owns the gesture: `onEnded` then never arrives,
                    // `drag` stays non-nil, the list freezes on its snapshot and the day roll
                    // is deferred forever. This is the escape hatch.
                    .onDisappear {
                        guard drag?.taskID == task.id else { return }
                        endDrag()
                    }
            }
        }
    }

    /// A task's row with its subtasks' rows under it. `isLifted` is the copy a drag
    /// carries above the stack, which takes no clicks and names no row for scrolling.
    @ViewBuilder
    private func taskBlock(_ entry: ListEntry, at index: Int, in block: SectionBlock, isLifted: Bool) -> some View {
        let task = entry.task
        let isLast = index == block.entries.count - 1
        // The row under this task's block, which a selection there takes the hairline from.
        let nextIsSelected = !isLast && selection == block.entries[index + 1].task.id
        // The add row, when it is open under this task. The lifted copy never carries it,
        // and a drag closes it before it starts.
        let hasAddRow = !isLifted && block.addRowTaskID == task.id

        VStack(spacing: 0) {
            TaskRowView(
                store: store,
                task: task,
                isSelected: selection == task.id,
                // Its subtasks belong with it: the hairline goes under the last one.
                showsSeparator: entry.steps.isEmpty && !hasAddRow && !isLast && selection != task.id && !nextIsSelected,
                // The header above names the page, so its rows leave its tag out.
                hiddenTag: block.group.pageTag ?? (isFiltering ? nil : store.destination.pageTag),
                focus: $focus,
                editor: editor,
                datePopover: datePopover,
                notesPopover: notesPopover,
                onSelectTag: onSelectTag,
                onSelect: { select(task.id) },
                onToggleComplete: { toggleComplete(task.id) },
                showsAddSubtask: !isLifted && drag == nil && hoveredTaskID == task.id && !task.isCompleted && !hasAddRow,
                onHover: { inside in hover(task.id, inside: inside, isLifted: isLifted) },
                onAddSubtask: { addSubtask(to: task.id) }
            )
            .onTapGesture(count: 2) { beginEditing(task.id) }
            .onTapGesture { select(task.id) }
            .gesture(dragGesture(taskID: task.id))
            .contextMenu { rowMenuContent(for: task) }

            ForEach(Array(entry.steps.enumerated()), id: \.element.id) { stepIndex, step in
                let isLastStep = stepIndex == entry.steps.count - 1
                SubtaskRowView(
                    store: store,
                    step: step,
                    isTaskDone: task.isCompleted,
                    isSelected: selection == step.id,
                    showsSeparator: isLastStep && !hasAddRow && !isLast && selection != step.id && !nextIsSelected,
                    focus: $focus,
                    editor: editor,
                    onToggleComplete: { toggleComplete(step.id) }
                )
                .id(isLifted ? AnyHashable("lifted-\(step.id)") : AnyHashable(step.id))
                .onTapGesture(count: 2) { beginEditing(step.id) }
                .onTapGesture { select(step.id) }
                // A subtask is never dragged on its own: it moves with its task.
                .contextMenu { rowMenuContent(for: step) }
            }

            if hasAddRow {
                SubtaskDraftRowView(showsSeparator: !isLast && !nextIsSelected, editor: editor)
                    .id(SubtaskDraftRowView.scrollID)
            }
        }
        .allowsHitTesting(!isLifted)
    }

    /// The dragged task's block, lifted above the whole stack and following the pointer,
    /// its subtasks with it.
    ///
    /// Drawn here rather than by offsetting the row in the stack: a `LazyVStack` draws its
    /// rows in order whatever their `zIndex`, so a row dragged down slid under the rows
    /// below it.
    @ViewBuilder
    private var liftedBlock: some View {
        if let drag, let frame = drag.layout.frame(of: drag.taskID),
           let block = drag.blocks.first(where: { $0.group == drag.originGroup }),
           block.entries.indices.contains(drag.originIndex) {
            taskBlock(block.entries[drag.originIndex], at: drag.originIndex, in: block, isLifted: true)
                .background(Theme.listBackground)
                .shadow(color: .black.opacity(Theme.dragShadowOpacity), radius: Theme.dragShadowRadius)
                .offset(y: frame.minY + drag.offset)
        }
    }

    /// The row's right-click menu: the controller decides the items, this only lays them
    /// out with a divider between groups.
    @ViewBuilder
    private func rowMenuContent(for task: Task) -> some View {
        let groups = rowMenu.items(task)
        ForEach(groups.indices, id: \.self) { index in
            if index > 0 { Divider() }
            ForEach(groups[index]) { item in
                Button(role: item.isDestructive ? .destructive : nil) {
                    rowMenu.perform(item.action, task.id)
                } label: {
                    Label {
                        if let detail = item.detail {
                            Text(item.title) + Text("  \(detail)").foregroundStyle(.secondary)
                        } else {
                            Text(item.title)
                        }
                    } icon: {
                        Image(systemName: item.symbol)
                    }
                }
                .keyboardShortcut(item.key?.menuShortcut)
            }
        }
    }

    private func header(of block: SectionBlock) -> some View {
        let header = DateColumn.header(for: block.group, now: store.sectionDate, calendar: store.sectionCalendar)
        return SectionHeaderView(
            title: header.title,
            tint: block.group.pageTag.map { Theme.tagColor(slot: store.tagColors.slot(for: $0)) },
            resolvedDate: header.date,
            // What is left to do, as the sidebar and the badge count; Done counts its rows.
            count: block.section == .done ? block.rows.count : block.rows.lazy.filter { !$0.isCompleted }.count,
            isCollapsible: block.isCollapsible,
            isCollapsed: block.isCollapsed,
            onToggleCollapse: { toggleCollapse(block) },
            // Today's and the Inbox's Done clear, each only its own rows: a page's Done is
            // its history, and a search's is only the matches.
            onClear: block.section == .done && store.offersClearDone ? onClearDone : nil
        )
    }

    private var emptyPlaceholder: some View {
        Text(emptyText)
            .font(.system(size: Theme.rowTitleSize))
            .foregroundStyle(.tertiary)
            .padding(.leading, Theme.separatorInset)
            .frame(height: Theme.rowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var emptyText: String {
        if isFiltering { return "No matching tasks" }
        switch store.destination {
        case .today: return "Nothing due today"
        case .inbox: return "Nothing in the Inbox"
        case .scheduled: return "Nothing scheduled"
        // A page with only done tasks left has had something in it.
        case .page(let tag): return store.tasks(inPage: tag).isEmpty ? "Nothing here yet" : "Nothing left to do"
        }
    }

    /// The 2 pt bar showing where the dragged row will land. Drawn in content
    /// coordinates, so it stays put while the list autoscrolls beneath it.
    @ViewBuilder
    private var insertionIndicator: some View {
        if let plan = drag?.plan {
            RoundedRectangle(cornerRadius: Theme.insertionIndicatorRadius, style: .continuous)
                .fill(Theme.accent)
                .frame(height: Theme.insertionIndicatorHeight)
                .padding(.leading, Theme.separatorInset)
                .padding(.trailing, Theme.rowTrailingPadding)
                .offset(y: plan.indicatorY - Theme.insertionIndicatorHeight / 2)
                .allowsHitTesting(false)
        }
    }

    // MARK: - Sections

    /// The rendered sections. Empty sections are dropped, except Today.
    ///
    /// One `store.groupedTasks()` rather than a call per group, and one definition of what
    /// `Cmd-F` shows rather than a copy of the store's predicate here.
    /// Measured at 5,000 tasks, release: 232 ms the naive way, 1.03 ms this way. See
    /// `docs/renderer-notes.md`.
    ///
    /// Frozen for the duration of a drag. The store defers day rolls while an
    /// interaction is in progress and the user cannot be editing, so the rows genuinely
    /// cannot change mid-gesture; recomputing them 60 times a second would only burn the
    /// frame budget to arrive at the same answer.
    private func sectionBlocks() -> [SectionBlock] {
        if let drag { return drag.blocks }

        let addRowTaskID = editor.addRowTask()
        return store.groupedEntries().map { group, entries in
            SectionBlock(
                group: group,
                entries: entries,
                isCollapsed: isCollapsed(group, count: entries.count),
                // A search opens every group, so none offers to close.
                isCollapsible: !isFiltering && isCollapsible(group, count: entries.count),
                // A page's own list sits under the page's header, which already names it.
                hasHeader: isFiltering || group.pageTag == nil,
                addRowTaskID: addRowTaskID
            )
        }
    }

    /// `true` while `Cmd-F` is narrowing the list.
    private var isFiltering: Bool { store.isNarrowed }

    /// Done starts collapsed; a month collapses past its 15-row threshold. An active
    /// search opens everything, because a hidden match is a broken search.
    /// `count` is an autoclosure because only a month's threshold ever needs it, and
    /// asking the store for a section count is a full pass over every task.
    /// A page's group never collapses: it is the thing the user asked to see.
    private func isCollapsed(_ group: ListGroup, count: @autoclosure () -> Int) -> Bool {
        guard !isFiltering, isCollapsible(group, count: count()) else { return false }
        if let override = collapseOverrides[group] { return override }
        return true
    }

    private func isCollapsible(_ group: ListGroup, count: @autoclosure () -> Int) -> Bool {
        group.isCollapsible(rowCount: group.isCollapsedByDefault || group.collapseThreshold == nil ? 0 : count())
    }

    private func toggleCollapse(_ block: SectionBlock) {
        withAnimation(Theme.rollAnimation) {
            collapseOverrides[block.group] = !block.isCollapsed
        }
    }

    /// Cheap stand-in for "the list's shape changed", so the roll animation fires
    /// without hashing every row on every render.
    private var layoutSignature: Int {
        var hasher = Hasher()
        hasher.combine(store.tasks.count)
        hasher.combine(store.boundaryRevision)
        hasher.combine(store.filterText)
        hasher.combine(store.destination)
        hasher.combine(collapseOverrides)
        // Ticking a row off re-sorts it below the open rows, which is a shape change too.
        hasher.combine(store.tasks.lazy.filter(\.isCompleted).count)
        // So is the add row opening or closing.
        hasher.combine(editor.addRowTask())
        return hasher.finalize()
    }

    /// Where the add row is: its task and the subtasks above it, or `nil` when it is
    /// closed. Each subtask added moves it down a row.
    private var addRowPlace: [UUID]? {
        editor.addRowTask().map { [$0] + store.steps(of: $0).map(\.id) }
    }

    // MARK: - Selection and editing

    /// Scroll a row back into view, opening its section first if it is closed.
    ///
    /// `Up`/`Down` walk `store.orderedTaskIDs()`, which does not know about collapsed
    /// sections, so selection can land on a row inside a closed Done or month. Silently
    /// selecting something invisible is worse than opening the section. A subtask's
    /// section is its task's.
    ///
    /// A subtask's row is inside its task's block, and a `LazyVStack` only knows the ids of
    /// its own rows, the blocks, until a block is drawn: a subtask whose block is far out
    /// of view has no row to scroll to. Such a subtask is reached in two steps, its block
    /// first and then, once the block is drawn, the subtask itself. One already on screen
    /// is left where it is, so the list never jumps to its task and back.
    private func reveal(_ id: UUID, using proxy: ScrollViewProxy) {
        let block = blockID(of: id)
        let opened = expandSection(containing: id)
        guard opened || (block != id && !isOnScreen(id)) else {
            withAnimation(Theme.revealAnimation) { proxy.scrollTo(id, anchor: nil) }
            return
        }
        // Either the section was closed and its rows do not exist yet on this pass, or the
        // subtask's block is not drawn: bring the block in, then the row once it is laid out.
        if !opened { proxy.scrollTo(block, anchor: nil) }
        _Concurrency.Task {
            if opened, block != id { proxy.scrollTo(block, anchor: nil) }
            _Concurrency.Task {
                withAnimation(Theme.revealAnimation) { proxy.scrollTo(id, anchor: nil) }
            }
        }
    }

    /// The block a row is drawn in: its task's for a subtask, its own for a task.
    private func blockID(of id: UUID) -> UUID {
        guard let task = store.task(id: id), store.isSubtask(task), let parent = task.parentID else { return id }
        return parent
    }

    /// `true` when the row is laid out inside the visible part of the list, by the list's
    /// own arithmetic rather than by asking which rows happen to be drawn.
    private func isOnScreen(_ id: UUID) -> Bool {
        guard let frame = ListLayout(blocks: sectionBlocks()).frame(of: id) else { return false }
        let top = scroll.offsetY
        return frame.minY >= top && frame.minY + frame.height <= top + scroll.viewportHeight
    }

    /// - Returns: `true` when a section had to be opened.
    private func expandSection(containing id: UUID) -> Bool {
        guard var task = store.task(id: id) else { return false }
        if store.isSubtask(task), let parent = task.parentID.flatMap(store.task(id:)) { task = parent }
        guard let group = store.group(of: task) else { return false }
        let count = store.groupedTasks().first { $0.group == group }?.tasks.count ?? 0
        guard isCollapsed(group, count: count) else { return false }
        withAnimation(Theme.rollAnimation) { collapseOverrides[group] = false }
        return true
    }

    private func select(_ id: UUID) {
        store.clearAwaySummary()

        // Clicking away from an open editor commits it, the way a Finder rename does.
        // It must go through the editor rather than just writing `focus`: the edit holds
        // an interaction open, and an interaction that is never closed defers the day
        // roll forever.
        if case .editing(let editingID) = focus {
            guard editingID != id else { return }
            editor.finish()
        }

        selection = id
        store.selectedTaskID = id
        focus = .browsing
    }

    /// A click on a row's checkbox, a task's or a subtask's. It moves on from an open edit
    /// first, as a click on a row does, so what was typed is kept: a title, or the add
    /// row's draft as a subtask, added before the tick lands, so nothing is ever added to
    /// a task already ticked off. The tick is an undo step of its own.
    ///
    /// The add row therefore closes whenever a checkbox is clicked, its own task's and the
    /// one of a last open subtask that ticks off its task included, so it never stays open
    /// under a task that has been ticked off.
    private func toggleComplete(_ id: UUID) {
        store.clearAwaySummary()
        if focus.editingTaskID != nil {
            editor.finish()
            store.endUndoEntry()
        }
        store.toggleComplete(id)
    }

    /// Double-click. It goes through the controller rather than writing `focus` here, so
    /// the mouse and `Return` land in exactly the same state: draft seeded, interaction
    /// begun, focus machine transitioned.
    private func beginEditing(_ id: UUID) {
        store.clearAwaySummary()
        selection = id
        editor.begin(id)
    }

    // MARK: - Adding a subtask

    /// The pointer came onto a task's row or left it. Only the row it is over shows a `+`.
    private func hover(_ taskID: UUID, inside: Bool, isLifted: Bool) {
        guard !isLifted else { return }
        if inside {
            if hoveredTaskID != taskID { hoveredTaskID = taskID }
        } else if hoveredTaskID == taskID {
            hoveredTaskID = nil
        }
    }

    /// A click on a task's `+`: the controller opens the add row under its subtasks, as it
    /// opens an inline edit, so the focus machine knows the row holds the keyboard.
    private func addSubtask(to taskID: UUID) {
        store.clearAwaySummary()
        editor.beginAddingSubtask(taskID)
    }

    // MARK: - Drag to reorder

    private var listSpace: NamedCoordinateSpace { .named(Theme.listCoordinateSpace) }

    private func dragGesture(taskID: UUID) -> some Gesture {
        DragGesture(minimumDistance: Theme.dragMinimumDistance, coordinateSpace: listSpace)
            .onChanged { value in
                updateDrag(taskID: taskID, value: value)
            }
            .onEnded { _ in
                endDrag()
            }
    }

    private func updateDrag(taskID: UUID, value: DragGesture.Value) {
        // A filtered list shows a subset of each section, so a drop index computed from
        // it would not mean what the store's reorder means. Reorder is disabled instead
        // of being subtly wrong.
        guard !isFiltering else { return }
        if drag == nil {
            // Completed rows are ordered by when they were completed, and due-soon
            // deadlines by their deadline, not by hand, so there is nowhere to drag one to.
            guard let task = store.task(id: taskID), !task.isCompleted else { return }
            if store.destination == .today, store.todayGroup(of: task) == .deadline { return }
        }

        var state: DragState
        let isStart: Bool
        if let existing = drag, existing.taskID == taskID {
            state = existing
            isStart = false
        } else {
            isStart = true
            store.clearAwaySummary()
            // No `+` while a row is carried; the pointer's next move brings it back.
            hoveredTaskID = nil
            // An open inline edit is closed *before* the snapshot and before this drag
            // opens its own interaction. Committing re-runs the parser, so it can move a
            // row into another section: a snapshot taken first would be one row out for
            // the whole gesture, and the drop index computed against it would land wrong.
            commitOpenEdit()

            // Snapshotted once, here, and never recomputed for the rest of the gesture.
            let blocks = sectionBlocks()
            guard let origin = origin(of: taskID, in: blocks) else { return }

            store.beginInteraction()
            scroll.onScrolled = { refreshDropPlan() }
            state = DragState(
                taskID: taskID,
                originGroup: origin.group,
                originIndex: origin.index,
                blocks: blocks,
                layout: ListLayout(blocks: blocks),
                startContentY: value.location.y - value.translation.height,
                contentY: value.location.y,
                viewportY: value.location.y - scroll.offsetY,
                plan: nil
            )
        }

        state.contentY = value.location.y
        state.viewportY = value.location.y - scroll.offsetY
        state.plan = state.layout.dropPlan(pointerY: state.contentY, dragging: taskID)
        drag = state

        // Selected only once `drag` is set, so the selection change does not also try to
        // scroll the row the user is already holding back into view. Any edit was already
        // committed above, so this only moves the selection.
        if isStart { select(taskID) }

        scroll.setAutoscrollVelocity(autoscrollVelocity(viewportY: state.viewportY))
    }

    /// Close an inline edit before a gesture snapshots the list. It goes through the
    /// editor rather than writing `focus`, so the edit's own interaction is closed too.
    private func commitOpenEdit() {
        guard focus.editingTaskID != nil else { return }
        editor.finish()
    }

    /// Where a row sits in a snapshot: its group and its index within it.
    private func origin(of taskID: UUID, in blocks: [SectionBlock]) -> (group: ListGroup, index: Int)? {
        for block in blocks {
            if let index = block.entries.firstIndex(where: { $0.task.id == taskID }) {
                return (block.group, index)
            }
        }
        return nil
    }

    /// Autoscroll moved the content under a stationary pointer, so the pointer is over a
    /// different row than it was: recompute the drop, not the geometry.
    private func refreshDropPlan() {
        guard var state = drag else { return }
        state.contentY = state.viewportY + scroll.offsetY
        state.plan = state.layout.dropPlan(pointerY: state.contentY, dragging: state.taskID)
        drag = state
    }

    private func endDrag() {
        scroll.setAutoscrollVelocity(0)
        scroll.onScrolled = nil

        let state = drag
        drag = nil

        // A gesture that never started - the list was filtered - never opened an
        // interaction, and closing one it did not open would run a deferred day roll
        // out from under whatever else is holding it open.
        guard let state else { return }
        defer { store.endInteraction() }

        guard let plan = state.plan else { return }

        var index = plan.index
        if plan.group == state.originGroup {
            // `move` wants the destination among the section's rows *after* removal.
            if index > state.originIndex { index -= 1 }
            guard index != state.originIndex else { return }
        }

        withAnimation(Theme.rollAnimation) {
            store.move(state.taskID, toIndex: index, in: plan.group)
        }
    }

    /// Linear ramp from nothing at ``Theme/autoscrollEdgeInset`` to full speed at the edge.
    private func autoscrollVelocity(viewportY: CGFloat) -> CGFloat {
        let inset = Theme.autoscrollEdgeInset
        let height = scroll.viewportHeight
        guard height > inset * 2 else { return 0 }

        if viewportY < inset {
            return -Theme.autoscrollMaxSpeed * min(1, (inset - viewportY) / inset)
        }
        if viewportY > height - inset {
            return Theme.autoscrollMaxSpeed * min(1, (viewportY - (height - inset)) / inset)
        }
        return 0
    }
}

// MARK: - Section block

/// One rendered group - Today, the Inbox, a day, a month, a page or Done - with its rows and
/// whether it is showing them. Each entry is a task with its subtasks under it.
struct SectionBlock: Identifiable {
    let group: ListGroup
    let entries: [ListEntry]
    let isCollapsed: Bool
    let isCollapsible: Bool
    /// `false` for a page's own list, under the page's header instead of one of its own.
    var hasHeader = true

    /// The task whose add row is open, or `nil`: the row sits at the end of that task's
    /// block, here and in ``ListLayout``.
    var addRowTaskID: UUID?

    var id: String { group.id }

    /// The group's tasks, in order: what a drop index counts.
    var rows: [TickCore.Task] { entries.map(\.task) }

    /// The section, when the group is one.
    var section: TickCore.Section? { group.section }
}

// MARK: - Drag state

/// Everything a reorder needs, fixed at gesture start except the pointer.
struct DragState {
    let taskID: UUID
    let originGroup: ListGroup
    let originIndex: Int

    /// The rows as they were when the gesture began. They cannot change while it runs.
    let blocks: [SectionBlock]

    /// Their geometry, computed once from `blocks`.
    let layout: ListLayout
    let startContentY: CGFloat

    var contentY: CGFloat
    var viewportY: CGFloat
    var plan: DropPlan?

    /// How far to lift the row from where it sits in the stack.
    var offset: CGFloat { contentY - startContentY }
}

/// Where a drop would land.
struct DropPlan: Equatable {
    let group: ListGroup
    let index: Int
    let indicatorY: CGFloat
}

// MARK: - Layout snapshot

/// The list's vertical geometry, computed arithmetically from fixed row, subtask row and
/// header heights rather than measured.
///
/// Taken once at drag start. Nothing recomputes it mid-gesture, so the drop target
/// cannot shift because a row somewhere else re-laid itself out.
///
/// - Important: this mirrors what `TaskListView` renders. A change to the stack's
///   structure - the empty-Today placeholder, the header's padding, a subtask's row - has
///   to be made in both places. That is the price of not measuring; see
///   `docs/renderer-notes.md`.
struct ListLayout {
    /// One task's block: its row, then its subtasks' rows, then the add row when it is
    /// open under this task, a subtask row's height.
    struct Entry {
        let taskID: UUID
        let stepIDs: [UUID]
        var hasAddRow = false
        let minY: CGFloat

        var height: CGFloat { ListLayout.height(subtasks: stepIDs.count + (hasAddRow ? 1 : 0)) }
        var maxY: CGFloat { minY + height }
    }

    struct Block {
        let group: ListGroup
        let headerMinY: CGFloat
        let rowsMinY: CGFloat
        let entries: [Entry]
        /// How many of ``entries`` are open. They come first; completed ones follow.
        let openCount: Int
        let maxY: CGFloat
    }

    let blocks: [Block]
    let contentHeight: CGFloat

    /// A task's block: its own row and one subtask row per subtask.
    static func height(subtasks: Int) -> CGFloat {
        Theme.rowHeight + Theme.subtaskRowHeight * CGFloat(subtasks)
    }

    init(blocks sectionBlocks: [SectionBlock]) {
        var cursor: CGFloat = 0
        var built: [Block] = []
        built.reserveCapacity(sectionBlocks.count)

        for block in sectionBlocks {
            let headerMinY = cursor
            if block.hasHeader { cursor += Theme.sectionHeaderHeight }
            let rowsMinY = cursor
            var entries: [Entry] = []

            if !block.isCollapsed {
                if block.entries.isEmpty {
                    cursor += Theme.rowHeight  // the empty-Today or empty-page placeholder
                } else {
                    entries.reserveCapacity(block.entries.count)
                    for entry in block.entries {
                        let laid = Entry(taskID: entry.task.id, stepIDs: entry.steps.map(\.id),
                                         hasAddRow: block.addRowTaskID == entry.task.id, minY: cursor)
                        entries.append(laid)
                        cursor = laid.maxY
                    }
                }
            }

            built.append(
                Block(
                    group: block.group,
                    headerMinY: headerMinY,
                    rowsMinY: rowsMinY,
                    entries: entries,
                    openCount: block.isCollapsed ? 0 : block.entries.prefix { !$0.task.isCompleted }.count,
                    maxY: cursor
                )
            )
        }

        self.blocks = built
        self.contentHeight = cursor
    }

    /// Where a task's or a subtask's row starts and how tall it is, in content
    /// coordinates, or `nil` when it is not laid out.
    func frame(of id: UUID) -> (minY: CGFloat, height: CGFloat)? {
        for block in blocks {
            for entry in block.entries {
                if entry.taskID == id { return (entry.minY, Theme.rowHeight) }
                if let index = entry.stepIDs.firstIndex(of: id) {
                    return (entry.minY + Theme.rowHeight + Theme.subtaskRowHeight * CGFloat(index), Theme.subtaskRowHeight)
                }
            }
        }
        return nil
    }

    /// Where the add row under `taskID` starts and how tall it is, or `nil` when it is not
    /// open there.
    func frameOfAddRow(under taskID: UUID) -> (minY: CGFloat, height: CGFloat)? {
        for block in blocks {
            for entry in block.entries where entry.taskID == taskID && entry.hasAddRow {
                return (entry.maxY - Theme.subtaskRowHeight, Theme.subtaskRowHeight)
            }
        }
        return nil
    }

    /// The drop for a pointer at `pointerY` in content coordinates, or `nil` when it is
    /// over a section that does not accept drops. A drop lands between tasks' blocks,
    /// never among a task's subtasks.
    func dropPlan(pointerY: CGFloat, dragging taskID: UUID) -> DropPlan? {
        guard let last = blocks.last else { return nil }
        let block = blocks.first { pointerY < $0.maxY } ?? last
        guard block.group.acceptsDrop else { return nil }

        var index = 0
        for (position, entry) in block.entries.enumerated() where pointerY >= entry.minY + entry.height / 2 {
            index = position + 1
        }
        // A dragged row is always open, and open rows always sit above completed ones.
        index = min(index, block.openCount)

        return DropPlan(
            group: block.group,
            index: index,
            indicatorY: block.entries.indices.contains(index) ? block.entries[index].minY : block.entries.last?.maxY ?? block.rowsMinY
        )
    }
}

// MARK: - Scroll bridge

/// Edge autoscroll, driven straight against the enclosing `NSScrollView`.
///
/// `ScrollViewProxy` can only scroll to a row identity, which steps rather than glides;
/// SwiftUI's programmatic scroll offset is macOS 15. Nudging the clip view is the only
/// way to get a smooth, speed-ramped autoscroll on the macOS 14 deployment target.
@MainActor
final class ListScrollController {
    private weak var scrollView: NSScrollView?
    private var driver: _Concurrency.Task<Void, Never>?
    private var velocity: CGFloat = 0

    /// Called after each autoscroll step, so the drag can re-target without the pointer
    /// having moved.
    var onScrolled: (() -> Void)?

    /// Called whenever the list scrolls, by any means: the rows move under a still pointer.
    var onScroll: (() -> Void)?

    /// Written only on the main actor; read again only by `deinit`, when nothing else can.
    nonisolated(unsafe) private var boundsObserver: (any NSObjectProtocol)?

    deinit {
        if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
    }

    func attach(_ scrollView: NSScrollView?) {
        guard scrollView !== self.scrollView else { return }
        if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
        boundsObserver = nil
        self.scrollView = scrollView
        guard let clipView = scrollView?.contentView else { return }
        clipView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onScroll?() }
        }
    }

    /// How far the content is scrolled. SwiftUI's document view is flipped, so this
    /// grows downwards and content y minus this is viewport y.
    var offsetY: CGFloat { scrollView?.contentView.bounds.origin.y ?? 0 }

    var viewportHeight: CGFloat { scrollView?.contentView.bounds.height ?? 0 }

    private var maximumOffsetY: CGFloat {
        guard let documentHeight = scrollView?.documentView?.frame.height else { return 0 }
        return max(0, documentHeight - viewportHeight)
    }

    /// Points per second, signed. Zero stops the driver.
    func setAutoscrollVelocity(_ newValue: CGFloat) {
        velocity = newValue

        guard newValue != 0 else {
            driver?.cancel()
            driver = nil
            return
        }
        guard driver == nil else { return }

        driver = _Concurrency.Task { [weak self] in
            var previous = ContinuousClock.now
            while !_Concurrency.Task.isCancelled {
                try? await _Concurrency.Task.sleep(for: Theme.autoscrollTick)
                guard !_Concurrency.Task.isCancelled, let self else { return }

                let now = ContinuousClock.now
                let elapsed = ListScrollController.seconds(previous.duration(to: now))
                previous = now

                guard self.velocity != 0, self.scroll(by: self.velocity * elapsed) else { continue }
                self.onScrolled?()
            }
        }
    }

    /// - Returns: `true` when the content actually moved.
    @discardableResult
    func scroll(by delta: CGFloat) -> Bool {
        guard let scrollView else { return false }
        let clipView = scrollView.contentView
        let current = clipView.bounds.origin.y
        let target = min(max(0, current + delta), maximumOffsetY)
        guard abs(target - current) > 0.01 else { return false }

        clipView.scroll(to: CGPoint(x: clipView.bounds.origin.x, y: target))
        scrollView.reflectScrolledClipView(clipView)
        return true
    }

    private static func seconds(_ duration: Duration) -> CGFloat {
        let components = duration.components
        return CGFloat(components.seconds) + CGFloat(components.attoseconds) / 1e18
    }
}

/// A zero-size view planted in the scroll content, purely to hand the enclosing
/// `NSScrollView` to ``ListScrollController``.
struct ScrollViewBridge: NSViewRepresentable {
    let controller: ListScrollController

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.onAttach = { [controller] scrollView in
            controller.attach(scrollView)
        }
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        controller.attach(nsView.enclosingScrollView)
    }

    final class BridgeView: NSView {
        var onAttach: ((NSScrollView?) -> Void)?

        override var intrinsicContentSize: NSSize { .zero }

        /// Invisible and untouchable: it exists only to name its scroll view.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onAttach?(enclosingScrollView)
        }
    }
}
