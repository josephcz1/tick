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

    /// A click on a row's checkbox, with whether it showed the row ticked off. The
    /// controller moves on from an open edit first. See
    /// ``AppController/toggleComplete(_:shownDone:)``.
    let onToggleComplete: (UUID, Bool) -> Void

    /// Groups the user has explicitly opened or closed, overriding the defaults
    /// (Done starts collapsed; a month collapses past 15 rows).
    @State private var collapseOverrides: [ListGroup: Bool] = [:]

    /// The in-flight reorder, or `nil`. Its layout snapshot is taken once, at drag start.
    @State private var drag: DragState?

    /// The lifted block settling into its place after a drop, or `nil`. Only drawn: the
    /// drop has already landed in the store and the drag's interaction is closed.
    @State private var landing: Landing?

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
        onClearDone: @escaping () -> Void,
        onToggleComplete: @escaping (UUID, Bool) -> Void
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
        self.onToggleComplete = onToggleComplete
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
                // The rows part for a dragged block as its gap moves; the block itself
                // follows the pointer, so only the stack under it is animated.
                .animation(Theme.dragGapAnimation, value: drag?.gap)
                .coordinateSpace(listSpace)
                .overlay(alignment: .top) { liftedBlock }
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

    /// A group's rows: each task's block, or the placeholder of a list with nothing in it.
    ///
    /// While a task is dragged the rows part for it, as ``ListLayout/init(blocks:parting:)``
    /// lays them out: its block takes no room and a gap its height opens where it would
    /// land, above the task that has that place among the others, or at the group's end.
    /// The gap is padding and the block a zero height, never an `if`, so nothing a gesture
    /// runs on is rebuilt as the gap moves.
    @ViewBuilder
    private func rows(of block: SectionBlock) -> some View {
        let gap = gapIndex(in: block)
        let dragged = drag.flatMap { $0.originGroup == block.group ? $0.originIndex : nil }
        if block.isCollapsed {
            EmptyView()
        } else if block.entries.isEmpty {
            // Today, the Inbox and a page's own list are always there, so only they can
            // be empty.
            emptyPlaceholder
        } else {
            ForEach(Array(block.entries.enumerated()), id: \.element.id) { index, entry in
                let task = entry.task
                let isDragged = index == dragged
                // Its place among the group's tasks with the dragged one taken out.
                let place = index - (dragged.map { $0 < index ? 1 : 0 } ?? 0)
                taskBlock(entry, at: index, in: block, isLifted: false)
                    // Opaque, so a block sliding past another covers it instead of printing
                    // both titles on top of each other.
                    .background(Theme.listBackground)
                    // LazyVStack can reuse stale row inputs across sections. Give the
                    // content a section identity while keeping its UUID scroll anchor.
                    .id("\(block.id)-\(task.id)")
                    .id(task.id)
                    // While it is dragged, the lifted copy above the stack stands in for it,
                    // and the gap for its place.
                    .opacity(isDragged ? 0 : 1)
                    // At once, not with the rows parting: a fading copy left behind under
                    // the lifted one would show the task twice.
                    .animation(nil, value: isDragged)
                    .frame(height: isDragged ? 0 : nil, alignment: .top)
                    .padding(.top, !isDragged && place == gap ? gapHeight : 0)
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
        // The gap at the group's end, after its last row, its folded header or its
        // placeholder: always here, at no height at rest, so it opens rather than appears.
        Color.clear
            .frame(height: gap != nil && gap == placeCount(in: block) ? gapHeight : 0)
            .accessibilityHidden(true)
    }

    /// The place among `block`'s tasks where the dragged block's gap is open, or `nil`.
    private func gapIndex(in block: SectionBlock) -> Int? {
        guard let gap = drag?.gap, gap.group == block.group else { return nil }
        return gap.index
    }

    /// How many places `block` lays out with the dragged task taken out: the gap's index
    /// when it is at the group's end.
    private func placeCount(in block: SectionBlock) -> Int {
        guard !block.isCollapsed else { return 0 }
        return block.entries.count - (drag?.originGroup == block.group ? 1 : 0)
    }

    /// The dragged block's height, which its gap opens to.
    private var gapHeight: CGFloat {
        guard let drag else { return 0 }
        return drag.layout.blocks.lazy.flatMap(\.entries).first { $0.taskID == drag.taskID }?.blockHeight ?? 0
    }

    /// What is drawn under a task's block: nothing more in its group (`isLast`), or a row
    /// that is selected and takes the hairline (`nextIsSelected`).
    ///
    /// While a task is dragged its block takes no room, so the row under a block is the
    /// next one that is not dragged, and the gap stands in for the dragged block, selected
    /// as it is: the row above the gap draws no hairline into it, as the row above the
    /// selected block drew none at rest. The lifted copy is a card of its own and has none.
    private func below(_ index: Int, in block: SectionBlock, isLifted: Bool) -> (isLast: Bool, nextIsSelected: Bool) {
        if isLifted { return (true, false) }
        guard let drag else {
            let isLast = index == block.entries.count - 1
            return (isLast, !isLast && selection == block.entries[index + 1].task.id)
        }
        let dragged = drag.originGroup == block.group ? drag.originIndex : nil
        let place = index - (dragged.map { $0 < index ? 1 : 0 } ?? 0)
        if gapIndex(in: block) == place + 1 { return (false, true) }
        guard let next = block.entries[(index + 1)...].first(where: { $0.task.id != drag.taskID }) else { return (true, false) }
        return (false, selection == next.task.id)
    }

    /// A task's row with its subtasks' rows under it. `isLifted` is the copy a drag
    /// carries above the stack, which takes no clicks and names no row for scrolling.
    @ViewBuilder
    private func taskBlock(_ entry: ListEntry, at index: Int, in block: SectionBlock, isLifted: Bool) -> some View {
        let task = entry.task
        // What is under this task's block, which a selection there takes the hairline from.
        let under = below(index, in: block, isLifted: isLifted)
        let isLast = under.isLast
        let nextIsSelected = under.nextIsSelected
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
                onToggleComplete: { onToggleComplete(task.id, task.isCompleted) },
                // Nor over its title's own edit, whose caret would go under the `+`'s fade.
                showsAddSubtask: !isLifted && drag == nil && hoveredTaskID == task.id && !task.isCompleted && !hasAddRow
                    && focus.editingTaskID != task.id,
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
                    onToggleComplete: { onToggleComplete(step.id, step.isCompleted) }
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
    /// its subtasks with it, and after the drop gliding the last few points into its place.
    ///
    /// Drawn here rather than by offsetting the row in the stack: a `LazyVStack` draws its
    /// rows in order whatever their `zIndex`, so a row dragged down slid under the rows
    /// below it. One view for the drag and the landing, so the landing moves it rather than
    /// drawing another.
    ///
    /// The landing is an implicit animation of how far it has come, so a window drawn
    /// without animation lands it at once, and the block is taken away when it arrives
    /// rather than on a callback that might never come.
    @ViewBuilder
    private var liftedBlock: some View {
        if let lift = drag.flatMap(Lift.init(dragging:)) ?? landing.flatMap(lift(landing:)) {
            taskBlock(lift.entry, at: lift.index, in: lift.block, isLifted: true)
                .background(Theme.listBackground)
                .modifier(LandingGlide(from: lift.from, to: lift.to, progress: lift.progress, onLanded: endLanding))
                .animation(Theme.dropAnimation, value: lift.progress)
        }
    }

    /// The landing block has arrived over its row: take it away.
    private func endLanding() {
        guard landing?.progress == 1 else { return }
        landing = nil
    }

    /// The landing block as it is now: the task as the store has it after the drop, since
    /// a drop into another day gave it that day's date.
    private func lift(landing: Landing) -> Lift? {
        guard let task = store.task(id: landing.taskID) else { return nil }
        let entry = ListEntry(task: task, steps: store.steps(of: task.id))
        let block = SectionBlock(group: landing.group, entries: [entry], isCollapsed: false, isCollapsible: false)
        return Lift(entry: entry, index: 0, block: block, from: landing.from, to: landing.to, progress: landing.progress)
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
            landing = nil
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

            let layout = ListLayout(blocks: blocks)
            guard let frame = layout.frame(of: taskID) else { return }

            store.beginInteraction()
            scroll.onScrolled = { refreshDropPlan() }
            state = DragState(
                taskID: taskID,
                originGroup: origin.group,
                originIndex: origin.index,
                blocks: blocks,
                layout: layout,
                closedUp: ListLayout(blocks: blocks, parting: .init(taskID: taskID, gapAt: nil)),
                originMinY: frame.minY,
                startContentY: value.location.y - value.translation.height,
                contentY: value.location.y,
                viewportY: value.location.y - scroll.offsetY,
                plan: nil
            )
        }

        state.contentY = value.location.y
        state.viewportY = value.location.y - scroll.offsetY
        state.plan = state.closedUp.dropPlan(liftedMinY: state.liftedMinY)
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
        state.plan = state.closedUp.dropPlan(liftedMinY: state.liftedMinY)
        drag = state
    }

    private func endDrag() {
        scroll.setAutoscrollVelocity(0)
        scroll.onScrolled = nil

        // A gesture that never started - the list was filtered - never opened an
        // interaction, and closing one it did not open would run a deferred day roll
        // out from under whatever else is holding it open.
        guard let state = drag else { return }
        // Run after the drop, so a day roll that waited for the drag animates on its own.
        defer { store.endInteraction() }

        // The gap was open where the block lands, its own place when it lands nowhere, so
        // the list as it is drawn after the drop is the list as it was drawn under the
        // block: without animation nothing moves, and the block takes the gap's place.
        let place = ListLayout(blocks: state.blocks, parting: .init(taskID: state.taskID, gapAt: state.gap)).gap?.minY
            ?? state.originMinY
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            drag = nil
            // The lifted block stays where it was let go, over its place in the list.
            landing = Landing(taskID: state.taskID, group: state.gap.group, from: state.liftedMinY, to: place)
            // `plan.index` is already a place among the group's rows with the dragged one
            // taken out, which is what `move` wants.
            if let plan = state.plan, plan != DropPlan(group: state.originGroup, index: state.originIndex) {
                store.move(state.taskID, toIndex: plan.index, in: plan.group)
            }
        }
        // Then, once that is drawn, it glides the rest of the way and is gone.
        _Concurrency.Task {
            guard landing?.taskID == state.taskID else { return }
            landing?.progress = 1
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

    /// Their geometry at rest, computed once from `blocks`: where the lifted block started.
    let layout: ListLayout

    /// Their geometry with the dragged block taken out and no gap, computed once from
    /// `blocks`: what a drop is aimed against. See ``ListLayout/dropPlan(liftedMinY:)``.
    let closedUp: ListLayout

    /// Where the dragged block's top was at rest, in content coordinates.
    let originMinY: CGFloat
    let startContentY: CGFloat

    var contentY: CGFloat
    var viewportY: CGFloat
    var plan: DropPlan?

    /// How far to lift the block from where it sat at rest.
    var offset: CGFloat { contentY - startContentY }

    /// Where the lifted block's top is drawn, in content coordinates.
    var liftedMinY: CGFloat { originMinY + offset }

    /// Where the list opens its gap: where the block would land, or its own place when a
    /// drop there would do nothing, so the list then stands as it did.
    var gap: DropPlan { plan ?? DropPlan(group: originGroup, index: originIndex) }
}

/// The block drawn lifted above the list: the task's block, and where its top is drawn,
/// `progress` of the way from `from` to `to`. A dragged block is where the pointer has
/// it, at no progress; a landing one goes from where it was let go to its row.
private struct Lift {
    let entry: ListEntry
    let index: Int
    let block: SectionBlock
    let from: CGFloat
    let to: CGFloat
    let progress: CGFloat

    /// The dragged block, from the rows as they were when the drag began.
    init?(dragging drag: DragState) {
        guard let block = drag.blocks.first(where: { $0.group == drag.originGroup }),
              block.entries.indices.contains(drag.originIndex) else { return nil }
        self.init(entry: block.entries[drag.originIndex], index: drag.originIndex, block: block,
                  from: drag.liftedMinY, to: drag.liftedMinY, progress: 0)
    }

    init(entry: ListEntry, index: Int, block: SectionBlock, from: CGFloat, to: CGFloat, progress: CGFloat) {
        self.entry = entry
        self.index = index
        self.block = block
        self.from = from
        self.to = to
        self.progress = progress
    }
}

/// A dropped block gliding into its row: which task, the group it landed in, where it was
/// let go and where its row is, and how far it has come.
private struct Landing {
    let taskID: UUID
    let group: ListGroup
    let from: CGFloat
    let to: CGFloat
    var progress: CGFloat = 0
}

/// Draws a lifted block `progress` of the way from `from` to `to`, its shadow fading as it
/// comes, and says when it has arrived. `progress` is what animates, so the block glides
/// under an animation, lands at once without one, and arrives either way.
private struct LandingGlide: ViewModifier, Animatable {
    let from: CGFloat
    let to: CGFloat
    var progress: CGFloat
    let onLanded: () -> Void

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content
            .shadow(color: Theme.dragShadowColor.opacity(1 - progress), radius: Theme.dragShadowRadius)
            .offset(y: from + (to - from) * progress)
            .onChange(of: progress >= 1) { _, arrived in
                if arrived { onLanded() }
            }
    }
}

/// Where a drop would land: a place among a group's tasks with the dragged one taken out,
/// which is what ``TaskStore/move(_:toIndex:in:)`` means by an index.
struct DropPlan: Equatable {
    let group: ListGroup
    let index: Int
}

// MARK: - Layout snapshot

/// The list's vertical geometry, computed arithmetically from fixed row, subtask row and
/// header heights rather than measured.
///
/// Taken once at drag start. Nothing recomputes it mid-gesture, so the drop target
/// cannot shift because a row somewhere else re-laid itself out.
///
/// While a task is dragged the list parts for it: its block takes no room where it was,
/// and a gap its height opens where it would land (``init(blocks:parting:)``). The gap is
/// layout, as a row is, so the rows below it move down rather than being drawn over.
///
/// - Important: this mirrors what `TaskListView` renders. A change to the stack's
///   structure - the empty-Today placeholder, the header's padding, a subtask's row, the
///   gap - has to be made in both places. That is the price of not measuring; see
///   `docs/renderer-notes.md`.
struct ListLayout {
    /// One task's block: its row, then its subtasks' rows, then the add row when it is
    /// open under this task, a subtask row's height.
    struct Entry {
        let taskID: UUID
        let stepIDs: [UUID]
        var hasAddRow = false
        let minY: CGFloat
        /// `true` for the dragged task's block while the list parts for it: it takes no
        /// room, and the gap stands in for it.
        var isTakenOut = false

        /// The block's height as it is drawn at rest.
        var blockHeight: CGFloat { ListLayout.height(subtasks: stepIDs.count + (hasAddRow ? 1 : 0)) }
        var height: CGFloat { isTakenOut ? 0 : blockHeight }
        var maxY: CGFloat { minY + height }
    }

    /// A stretch of the list: where it starts and how tall it is.
    struct Span: Equatable {
        let minY: CGFloat
        let height: CGFloat
        var maxY: CGFloat { minY + height }
    }

    struct Block {
        let group: ListGroup
        let headerMinY: CGFloat
        let rowsMinY: CGFloat
        let entries: [Entry]
        /// How many of ``entries`` are open. They come first; completed ones follow.
        let openCount: Int
        /// The gap a drag has opened in this group, or `nil`.
        let gap: Span?
        let maxY: CGFloat
    }

    /// A drag the list parts for: the task taken out, and where its gap opens, or `nil`
    /// for nowhere, which is the list a drop is aimed against.
    struct Parting {
        let taskID: UUID
        let gapAt: DropPlan?
    }

    let blocks: [Block]
    let contentHeight: CGFloat

    /// The gap a drag has opened, or `nil`.
    var gap: Span? { blocks.lazy.compactMap(\.gap).first }

    /// A task's block: its own row and one subtask row per subtask.
    static func height(subtasks: Int) -> CGFloat {
        Theme.rowHeight + Theme.subtaskRowHeight * CGFloat(subtasks)
    }

    /// The list at rest.
    init(blocks sectionBlocks: [SectionBlock]) {
        self.init(blocks: sectionBlocks, parting: nil)
    }

    /// The list as it is drawn while `parting`'s task is dragged: its block takes no room,
    /// and a gap of its block's height opens at `parting.gapAt`, before the task that has
    /// that index among the group's others, or after the group's last row when none has.
    /// The rows from the gap down sit that much lower; nothing is drawn over anything.
    init(blocks sectionBlocks: [SectionBlock], parting: Parting?) {
        let gapHeight = parting.flatMap { parting in
            sectionBlocks.lazy.flatMap(\.entries).first { $0.task.id == parting.taskID }.map { entry in
                ListLayout.height(subtasks: entry.steps.count
                    + (sectionBlocks.contains { $0.addRowTaskID == parting.taskID } ? 1 : 0))
            }
        } ?? 0

        var cursor: CGFloat = 0
        var built: [Block] = []
        built.reserveCapacity(sectionBlocks.count)

        for block in sectionBlocks {
            let headerMinY = cursor
            if block.hasHeader { cursor += Theme.sectionHeaderHeight }
            let rowsMinY = cursor
            var entries: [Entry] = []
            let gapIndex = parting?.gapAt.flatMap { $0.group == block.group ? $0.index : nil }
            var gap: Span?
            // Tasks laid out so far, the dragged one not counted: the index a gap opens at.
            var others = 0

            if !block.isCollapsed {
                if block.entries.isEmpty {
                    cursor += Theme.rowHeight  // the empty-Today or empty-page placeholder
                } else {
                    entries.reserveCapacity(block.entries.count)
                    for entry in block.entries {
                        let isTakenOut = entry.task.id == parting?.taskID
                        if !isTakenOut, others == gapIndex {
                            gap = Span(minY: cursor, height: gapHeight)
                            cursor += gapHeight
                        }
                        let laid = Entry(taskID: entry.task.id, stepIDs: entry.steps.map(\.id),
                                         hasAddRow: block.addRowTaskID == entry.task.id, minY: cursor,
                                         isTakenOut: isTakenOut)
                        entries.append(laid)
                        cursor = laid.maxY
                        if !isTakenOut { others += 1 }
                    }
                }
            }
            // After the group's last row, a folded group's header or an empty one's
            // placeholder.
            if gap == nil, others == gapIndex {
                gap = Span(minY: cursor, height: gapHeight)
                cursor += gapHeight
            }

            built.append(
                Block(
                    group: block.group,
                    headerMinY: headerMinY,
                    rowsMinY: rowsMinY,
                    entries: entries,
                    openCount: block.isCollapsed ? 0 : block.entries.prefix { !$0.task.isCompleted }.count,
                    gap: gap,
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

    /// Where a dragged block whose top is drawn at `liftedMinY` would land, or `nil` when
    /// it is over a group that takes no drops, such as Done: the place whose gap would sit
    /// closest under it. Asked of the list with the block taken out and no gap
    /// (``Parting/gapAt`` `nil`), which nothing the pointer does can change, so the answer
    /// never depends on where the gap was a moment ago and cannot flicker between two.
    ///
    /// A gap at a place opens with its top where that place starts here, so each place is
    /// that one y: the block lands where it is drawn, and moves on to the next place once
    /// its top is past the middle of the row between them. A drop lands between tasks'
    /// blocks, never among a task's subtasks, and above the completed rows of its group.
    ///
    /// A group that takes no drops is a place too, where its header is drawn while the
    /// block's own place keeps its gap: the block passes to it once it is nearer that
    /// header than the gap it would leave.
    func dropPlan(liftedMinY: CGFloat) -> DropPlan? {
        guard let taken = blocks.enumerated().lazy.compactMap({ index, block in
            block.entries.first(where: \.isTakenOut).map { (block: index, height: $0.blockHeight) }
        }).first else { return nil }

        var best: (distance: CGFloat, plan: DropPlan?)?
        func consider(_ y: CGFloat, _ plan: DropPlan?) {
            let distance = abs(y - liftedMinY)
            if best.map({ distance < $0.distance }) ?? true { best = (distance, plan) }
        }

        for (index, block) in blocks.enumerated() {
            guard block.group.acceptsDrop else {
                consider(block.headerMinY + (index > taken.block ? taken.height : 0), nil)
                continue
            }
            let others = block.entries.filter { !$0.isTakenOut }
            // A dragged row is always open, and open rows always sit above completed ones.
            let open = block.openCount - (index == taken.block ? 1 : 0)
            for place in 0...max(0, min(others.count, open)) {
                consider(others.indices.contains(place) ? others[place].minY : block.maxY,
                         DropPlan(group: block.group, index: place))
            }
        }
        return best?.plan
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
