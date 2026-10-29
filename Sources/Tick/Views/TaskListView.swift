import AppKit
import SwiftUI
import TickCore

/// The list: floating section headers, 34 pt rows with their subtasks' 28 pt rows under
/// them, and drag-to-reorder.
///
/// The headers are whatever ``TaskStore/groupedEntries()`` says for the list the window
/// shows: the Inbox's Today, days, months and No date, Today, or a page. Each task is drawn as
/// one block with its open subtasks under it, so a subtask is on screen exactly when its
/// task is and moves with it, a drag included. The add row a task's `+` opens sits at the
/// end of its block, a subtask row's height like the rows above it.
///
/// A row ticked off fades away where it is, whole (``Theme/tickAwayAnimation``), and only
/// then do the rows below close up over its place (``Theme/tickCloseAnimation``); with
/// Reduce Motion on it goes at once. `Cmd-Z` brings it back, the rows parting as it fades
/// in (``Theme/reopenAnimation``).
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

    /// A click on a row's checkbox, which ticks it off. The controller moves on from an
    /// open edit first. See ``AppController/tickOff(_:)``.
    let onTickOff: (UUID) -> Void

    /// Groups the user has explicitly opened or closed, overriding the default: a month
    /// collapses past 15 rows.
    @State private var collapseOverrides: [ListGroup: Bool] = [:]

    /// The system's Reduce Motion: a ticked-off row then goes at once, and nothing in the
    /// list glides.
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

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
        onTickOff: @escaping (UUID) -> Void
    ) {
        self.store = store
        self._selection = selection
        self._focus = focus
        self.editor = editor
        self.datePopover = datePopover
        self.notesPopover = notesPopover
        self.onSelectTag = onSelectTag
        self.rowMenu = rowMenu
        self.onTickOff = onTickOff
    }

    var body: some View {
        let blocks = sectionBlocks()
        let comingBack = RowsComingBack(
            revision: store.reopenedRevision,
            selection: selection.flatMap { ListLayout(blocks: blocks).frame(of: $0) }.map { ListLayout.Span(minY: $0.minY, height: $0.height) }
        )

        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(blocks) { block in
                        if block.hasHeader {
                            SwiftUI.Section {
                                rows(of: block)
                            } header: {
                                header(of: block)
                                    .modifier(waitsForTheFade)
                            }
                        } else {
                            rows(of: block)
                        }
                    }
                    // Today and a page are always there to say they are empty. The Inbox
                    // leaves out its empty groups, so with nothing to show it says so here.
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
                .overlay(alignment: .top) { liftedBlock(over: blocks) }
                .background { ScrollViewBridge(controller: scroll) }
                .padding(.bottom, Theme.sectionHeaderTopPadding)
                .animation(reducesMotion ? nil : Theme.rollAnimation, value: layoutSignature)
                // Keyed on ticks alone, so an add, a delete or an edit animates as it always
                // has. The row a tick takes away fades on this; the rows that stay wait
                // for it on their own (``waitsForTheFade``).
                .animation(reducesMotion ? nil : Theme.tickAwayAnimation, value: store.tickedOffRevision)
                .animation(reducesMotion ? nil : Theme.reopenAnimation, value: store.reopenedRevision)
            }
            .background(Theme.listBackground)
            // How long the rows move after a tick, for the store to hold the other Mac's
            // changes from the tick itself (``TaskStore/rowMotionDuration``); with Reduce
            // Motion on nothing moves, so nothing waits.
            .onChange(of: reducesMotion, initial: true) { _, reduces in
                store.rowMotionDuration = reduces ? nil : Theme.tickMotionDuration
            }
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
            // Rows a tick took away coming back, by an undo or from the other Mac, push
            // the rows below them down, and can push the selected row out of view, where
            // `Space` would tick off a row nobody can see. Only a row that was in view is
            // kept there: a list scrolled away from its selection stays where it is.
            .onChange(of: comingBack) { before, after in
                guard before.revision != after.revision, let selection, drag == nil,
                      let was = before.selection, was.minY >= scroll.offsetY,
                      was.maxY <= scroll.offsetY + scroll.viewportHeight else { return }
                _Concurrency.Task { reveal(selection, using: proxy) }
            }
            // A block still gliding onto a row the list no longer draws, deleted or in
            // another list, is let go rather than left to glide over nothing.
            .onChange(of: landing.map { locate($0.taskID, in: blocks) == nil } ?? false) { _, orphaned in
                if orphaned { landing = nil }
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
                scroll.onScroll = { if hoveredTaskID != nil { hoveredTaskID = nil } }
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
                // The lifted copy stands in for the row while it is carried and until it has
                // glided onto it, so the row never shows under the copy, nor beside it.
                let isStoodIn = isDragged || landing?.taskID == task.id
                // Its place among the group's tasks with the dragged one taken out.
                let place = index - (dragged.map { $0 < index ? 1 : 0 } ?? 0)
                taskBlock(entry, at: index, in: block, copy: .row)
                    // Opaque, so a block sliding past another covers it instead of printing
                    // both titles on top of each other.
                    .background(Theme.listBackground)
                    // LazyVStack can reuse stale row inputs across sections. Give the
                    // content a section identity while keeping its UUID scroll anchor.
                    .id("\(block.id)-\(task.id)")
                    .id(task.id)
                    // While it is dragged, the lifted copy above the stack stands in for it,
                    // and the gap for its place.
                    .opacity(isStoodIn ? 0 : 1)
                    // At once, not with the rows parting: a fading copy left behind under
                    // the lifted one would show the task twice.
                    .animation(nil, value: isStoodIn)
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
                    .modifier(waitsForTheFade)
                    .transition(TickAway())
            }
        }
        // The gap at the group's end, after its last row, its folded header or its
        // placeholder: always here, at no height at rest, so it opens rather than appears.
        Color.clear
            .frame(height: gap != nil && gap == placeCount(in: block) ? gapHeight : 0)
            .accessibilityHidden(true)
            .modifier(waitsForTheFade)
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
    private var gapHeight: CGFloat { drag?.gapHeight ?? 0 }

    /// What is drawn under a task's block: nothing more in its group (`isLast`), or a row
    /// that is selected and takes the hairline (`nextIsSelected`).
    ///
    /// While a task is dragged its block takes no room, so the row under a block is the
    /// next one that is not dragged, and the gap stands in for the dragged block, selected
    /// as it is: the row above the gap draws no hairline into it, as the row above the
    /// selected block drew none at rest. The carried copy is a card of its own and has
    /// none; the landing one has the hairline of the row it lands on, which it turns into.
    private func below(_ index: Int, in block: SectionBlock, copy: BlockCopy) -> (isLast: Bool, nextIsSelected: Bool) {
        if copy == .carried { return (true, false) }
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

    /// A task's row with its subtasks' rows under it, as the stack draws it or as a copy
    /// lifted above the stack, which takes no clicks and names no row for scrolling.
    @ViewBuilder
    private func taskBlock(_ entry: ListEntry, at index: Int, in block: SectionBlock, copy: BlockCopy) -> some View {
        let task = entry.task
        let isLifted = copy != .row
        // What is under this task's block, which a selection there takes the hairline from.
        let under = below(index, in: block, copy: copy)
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
                onToggleComplete: { onTickOff(task.id) },
                // Nor while its title is being edited: the row is the edit's until it ends.
                showsAddSubtask: !isLifted && drag == nil && hoveredTaskID == task.id && !hasAddRow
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
                    isSelected: selection == step.id,
                    showsSeparator: isLastStep && !hasAddRow && !isLast && selection != step.id && !nextIsSelected,
                    focus: $focus,
                    editor: editor,
                    onToggleComplete: { onTickOff(step.id) }
                )
                .id(isLifted ? AnyHashable("lifted-\(step.id)") : AnyHashable(step.id))
                .onTapGesture(count: 2) { beginEditing(step.id) }
                .onTapGesture { select(step.id) }
                // A subtask is never dragged on its own: it moves with its task.
                .contextMenu { rowMenuContent(for: step) }
                .modifier(waitsForTheFade)
                .transition(TickAway())
            }

            if hasAddRow {
                SubtaskDraftRowView(showsSeparator: !isLast && !nextIsSelected, editor: editor)
                    .id(SubtaskDraftRowView.scrollID)
            }
        }
        .allowsHitTesting(!isLifted)
    }

    /// A row that stays while a tick takes another away moves to its new place only once
    /// the other has faded (``Theme/tickCloseAnimation``), so nothing slides over a row that
    /// can still be seen. The row that goes fades on the list's own animation.
    private var waitsForTheFade: WaitsForTheFade {
        WaitsForTheFade(revision: store.tickedOffRevision, animation: reducesMotion ? nil : Theme.tickCloseAnimation)
    }

    /// The dragged task's block, lifted above the whole stack and following the pointer,
    /// its subtasks with it, and after the drop gliding the last few points onto its row.
    ///
    /// Drawn here rather than by offsetting the row in the stack: a `LazyVStack` draws its
    /// rows in order whatever their `zIndex`, so a row dragged down slid under the rows
    /// below it. One view for the drag and the landing, so the landing moves it rather than
    /// drawing another.
    ///
    /// The landing is an implicit animation of how far it has come, so a window drawn
    /// without animation lands it at once, and the block is taken away when it arrives
    /// rather than on a callback that might never come. Landing, it is the row it lands on
    /// as `blocks` draws it, hairline and all, so taking it away changes no pixel.
    @ViewBuilder
    private func liftedBlock(over blocks: [SectionBlock]) -> some View {
        if let lift = drag.flatMap(Lift.init(dragging:)) ?? landing.flatMap({ lift(landing: $0, over: blocks) }) {
            taskBlock(lift.entry, at: lift.index, in: lift.block, copy: lift.copy)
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

    /// The landing block as it is now: the task's block as the list draws it after the
    /// drop, which gave it another day's date when it was dropped into another day, gliding
    /// to where its row is drawn now, so a day roll that waited for the drag and runs as it
    /// lands moves where it lands too.
    private func lift(landing: Landing, over blocks: [SectionBlock]) -> Lift? {
        guard let (block, index) = locate(landing.taskID, in: blocks) else { return nil }
        let to = ListLayout(blocks: blocks).frame(of: landing.taskID)?.minY ?? landing.to
        return Lift(entry: block.entries[index], index: index, block: block, copy: .landing,
                    from: landing.from, to: to, progress: landing.progress)
    }

    /// The group a task's block is drawn in and its index there, or `nil` when the list
    /// does not draw it.
    private func locate(_ taskID: UUID, in blocks: [SectionBlock]) -> (block: SectionBlock, index: Int)? {
        for block in blocks {
            if let index = block.entries.firstIndex(where: { $0.task.id == taskID }) { return (block, index) }
        }
        return nil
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
            // A page's group is called what its page is, the tag as the tasks write it.
            title: block.group.pageTag.map(store.pageName) ?? header.title,
            tint: block.group.pageTag.map { Theme.tagColor(slot: store.tagColors.slot(for: $0)) },
            resolvedDate: header.date,
            // What is left to do, as the sidebar and the badge count.
            count: block.rows.count,
            isCollapsible: block.isCollapsible,
            isCollapsed: block.isCollapsed,
            onToggleCollapse: { toggleCollapse(block) }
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
        // The Study view shows the list only for a search, which says so above.
        case .study: return "No matching tasks"
        // A page whose tasks are all ticked off has had something in it.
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
        return liveBlocks()
    }

    /// The rendered sections as the store has them now, whether or not a drag is running.
    private func liveBlocks() -> [SectionBlock] {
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

    /// A month collapses past its 15-row threshold. An active search opens everything,
    /// because a hidden match is a broken search.
    /// `count` is an autoclosure because only a month's threshold ever needs it, and
    /// asking the store for a section count is a full pass over every task.
    /// A page's group never collapses: it is the thing the user asked to see.
    private func isCollapsed(_ group: ListGroup, count: @autoclosure () -> Int) -> Bool {
        guard !isFiltering, isCollapsible(group, count: count()) else { return false }
        if let override = collapseOverrides[group] { return override }
        return true
    }

    private func isCollapsible(_ group: ListGroup, count: @autoclosure () -> Int) -> Bool {
        group.isCollapsible(rowCount: group.collapseThreshold == nil ? 0 : count())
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
    /// sections, so selection can land on a row inside a closed month. Silently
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
            // Today's deadline rows are ordered by their deadline, not by hand, so there is
            // nowhere to drag one to.
            guard let task = store.task(id: taskID), !task.isCompleted else { return }
            if store.destination.pageTag == nil, store.todayGroup(of: task) == .deadline { return }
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
            guard let frame = layout.frame(of: taskID), let height = layout.blockHeight(of: taskID) else { return }

            // Every place the block may land, by the store's own rule for where a drop
            // lands: the gap only ever opens where a drop there puts the row.
            let rule = store.dropRule(for: taskID, into: blocks.map(\.group))
            let places = ListLayout(blocks: blocks, parting: .init(taskID: taskID, gapAt: nil))
                .dropPlaces { rule.landing(at: $0.index, in: $0.group) == $0 }

            store.beginInteraction()
            scroll.onScrolled = { refreshDropPlan() }
            state = DragState(
                taskID: taskID,
                originGroup: origin.group,
                originIndex: origin.index,
                blocks: blocks,
                places: places,
                gapHeight: height,
                originMinY: frame.minY,
                startContentY: value.location.y - value.translation.height,
                contentY: value.location.y,
                viewportY: value.location.y - scroll.offsetY,
                plan: nil
            )
        }

        state.contentY = value.location.y
        state.viewportY = value.location.y - scroll.offsetY
        state.plan = state.places.plan(liftedMinY: state.liftedMinY)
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
        state.plan = state.places.plan(liftedMinY: state.liftedMinY)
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

        // The gap was open where the block lands, its own place when it lands nowhere: the
        // store's rule put it there. So the list as it is drawn after the drop is the list
        // as it was drawn under the block, and without animation nothing moves.
        let gapTop = ListLayout(blocks: state.blocks, parting: .init(taskID: state.taskID, gapAt: state.gap)).gap?.minY
            ?? state.originMinY
        var rowTop = gapTop
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            // `plan.index` is already a place among the group's rows with the dragged one
            // taken out, which is what `move` wants.
            if let plan = state.plan, plan != DropPlan(group: state.originGroup, index: state.originIndex) {
                store.move(state.taskID, toIndex: plan.index, in: plan.group)
            }
            // Where its row is now, by the list as the store has it after the drop: under
            // a folded header there is none, and the block settles where its gap was.
            rowTop = ListLayout(blocks: liveBlocks()).frame(of: state.taskID)?.minY ?? gapTop
            guard abs(rowTop - gapTop) < 0.5 else { return }
            drag = nil
            // The lifted block stays where it was let go, over its place in the list.
            landing = Landing(taskID: state.taskID, from: state.liftedMinY, to: rowTop)
        }
        if drag != nil {
            // The store put the row somewhere other than the gap, as when it refused the
            // drop because the rows changed under the drag: the rows close back with the
            // gap's animation while the block glides to where its row is, so nothing jumps.
            drag = nil
            landing = Landing(taskID: state.taskID, from: state.liftedMinY, to: rowTop)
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

/// One rendered group - Today, the Inbox, a day, a month or a page - with its rows and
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

    /// Every place the block may land, computed once from `blocks` and the store's rule:
    /// what a drop is aimed against. See ``ListLayout/dropPlaces(honouring:)``.
    let places: DropPlaces

    /// The dragged block's height, a task with its subtasks: what its gap opens to.
    let gapHeight: CGFloat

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
    let copy: BlockCopy
    let from: CGFloat
    let to: CGFloat
    let progress: CGFloat

    /// The dragged block, from the rows as they were when the drag began.
    init?(dragging drag: DragState) {
        guard let block = drag.blocks.first(where: { $0.group == drag.originGroup }),
              block.entries.indices.contains(drag.originIndex) else { return nil }
        self.init(entry: block.entries[drag.originIndex], index: drag.originIndex, block: block, copy: .carried,
                  from: drag.liftedMinY, to: drag.liftedMinY, progress: 0)
    }

    init(entry: ListEntry, index: Int, block: SectionBlock, copy: BlockCopy, from: CGFloat, to: CGFloat, progress: CGFloat) {
        self.entry = entry
        self.index = index
        self.block = block
        self.copy = copy
        self.from = from
        self.to = to
        self.progress = progress
    }
}

/// Which drawing of a task's block: the row in the stack, or a copy lifted above it.
private enum BlockCopy {
    /// The row in the stack.
    case row
    /// Carried under the pointer: a card of its own, with no hairline.
    case carried
    /// Gliding onto its row after a drop: the row as it will be drawn, its hairline
    /// coming in as it comes.
    case landing
}

/// A dropped block gliding onto its row: which task, where it was let go and where its row
/// is, and how far it has come.
private struct Landing {
    let taskID: UUID
    let from: CGFloat
    let to: CGFloat
    var progress: CGFloat = 0
}

/// Draws a lifted block `progress` of the way from `from` to `to`, its shadow fading as it
/// comes, and says when it has arrived. `progress` is what animates, so the block glides
/// under an animation, lands at once without one, and arrives either way.
///
/// Its body is `nonisolated`: SwiftUI may ask an animatable modifier for its body with
/// each frame of its animation on its render thread, where a main-actor body traps (see
/// ``TickAway``).
struct LandingGlide: ViewModifier, Animatable {
    let from: CGFloat
    let to: CGFloat
    var progress: CGFloat
    /// Called from `onChange`'s action, which runs on the main thread.
    let onLanded: @MainActor () -> Void

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    nonisolated func body(content: Content) -> some View {
        content
            // A carried block has no hairline; a landing one has its row's, coming in as
            // its shadow goes, so it is whole when it turns into the row.
            .environment(\.rowSeparatorStrength, progress)
            .shadow(color: Theme.dragShadowColor.opacity(1 - progress), radius: Theme.dragShadowRadius)
            .offset(y: from + (to - from) * progress)
            .onChange(of: progress >= 1) { _, arrived in
                if arrived { MainActor.assumeIsolated { onLanded() } }
            }
    }
}

// MARK: - Layout snapshot

/// How many times ticked rows have come back, with where the selected row is laid out:
/// the list compares one render's with the last's, to keep the selection in view only if
/// it was in view before the rows came back above it.
private struct RowsComingBack: Equatable {
    let revision: Int
    /// `nil` with nothing selected, or the selection in a closed section.
    let selection: ListLayout.Span?
}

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

    /// How tall a task's block is drawn at rest, its subtasks and an open add row included,
    /// or `nil` when it is not laid out.
    func blockHeight(of taskID: UUID) -> CGFloat? {
        for block in blocks {
            if let entry = block.entries.first(where: { $0.taskID == taskID }) { return entry.blockHeight }
        }
        return nil
    }

    /// Every place the block this list has taken out may land, where its gap would open:
    /// what a drag is aimed against, taken once when it begins. Asked of the list with the
    /// block taken out and no gap (``Parting/gapAt`` `nil`), which nothing the pointer does
    /// can change, so where the block lands never depends on where the gap was a moment ago
    /// and cannot flicker between two.
    ///
    /// A gap at a place opens with its top where that place starts here, so each place is
    /// that one y. A drop lands between tasks' blocks, never among a task's subtasks. Of
    /// those, only the places `lands` says a drop puts the row at are offered, so the gap
    /// never opens where the row would not land; the block's own place always is, since a
    /// drop there leaves it where it was.
    func dropPlaces(honouring lands: (DropPlan) -> Bool = { _ in true }) -> DropPlaces {
        guard let taken = blocks.enumerated().lazy.compactMap({ index, block in
            block.entries.firstIndex(where: \.isTakenOut).map { (block: index, place: $0) }
        }).first else { return DropPlaces(places: []) }

        var places: [DropPlaces.Place] = []
        for (index, block) in blocks.enumerated() {
            let others = block.entries.filter { !$0.isTakenOut }
            for place in 0...others.count {
                let plan = DropPlan(group: block.group, index: place)
                guard (index == taken.block && place == taken.place) || lands(plan) else { continue }
                places.append(.init(y: others.indices.contains(place) ? others[place].minY : block.maxY, plan: plan))
            }
        }
        return DropPlaces(places: places)
    }
}

/// The places a dragged block may land, top to bottom, each where its gap would open:
/// found once when the drag begins (``ListLayout/dropPlaces(honouring:)``), so each move
/// of the pointer is a binary search rather than a walk of the list.
struct DropPlaces {
    struct Place {
        /// Where the gap's top would be, in the list with the block taken out.
        let y: CGFloat
        /// Where a drop there lands.
        let plan: DropPlan
    }

    /// By `y`, and in list order among places at the same `y`.
    let places: [Place]

    init(places: [Place]) {
        self.places = places.enumerated()
            .sorted { $0.element.y == $1.element.y ? $0.offset < $1.offset : $0.element.y < $1.element.y }
            .map(\.element)
    }

    /// Where a block whose top is drawn at `liftedMinY` would land: the place whose gap
    /// would sit nearest it, the upper of two as near, so the block lands where it is
    /// drawn and moves on to the next place once its top is past the middle of the row
    /// between them. `nil` when there is nowhere at all.
    func plan(liftedMinY y: CGFloat) -> DropPlan? {
        // The first place at or below `y`, and the last above it.
        var low = 0
        var high = places.count
        while low < high {
            let middle = (low + high) / 2
            if places[middle].y < y { low = middle + 1 } else { high = middle }
        }
        guard low < places.count else { return places.last?.plan }
        guard low > 0 else { return places[low].plan }
        let above = places[low - 1]
        let below = places[low]
        return y - above.y <= below.y - y ? above.plan : below.plan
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
    ///
    /// Called just after the scroll rather than during it: AppKit also moves the clip
    /// view inside SwiftUI's own layout, as when a tick shortens a list scrolled to its
    /// end, and state written from there is SwiftUI's "Modifying state during view
    /// update". A burst of scrolls between two turns of the run loop calls it once.
    var onScroll: (() -> Void)?

    /// Whether a call to ``onScroll`` is already on its way.
    private var scrollPending = false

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
            MainActor.assumeIsolated { self?.scrolled() }
        }
    }

    private func scrolled() {
        guard !scrollPending else { return }
        scrollPending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scrollPending = false
                self.onScroll?()
            }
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

/// Moves a row to its new place, when a tick took another row away, on
/// ``Theme/tickCloseAnimation`` rather than the list's own animation.
///
/// `nonisolated`, as every modifier and transition here whose body SwiftUI may ask for
/// while an animation runs: see ``TickAway``.
struct WaitsForTheFade: ViewModifier {
    let revision: Int
    let animation: Animation?

    nonisolated func body(content: Content) -> some View {
        content.animation(animation, value: revision)
    }
}
