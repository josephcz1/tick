import SwiftUI
import TickCore

/// One 34 pt row: checkbox, title, carry badge, date column, and the `+` that adds a
/// subtask in a slot of its own at the trailing edge.
///
/// The row never changes height. Completing a task fades the row away (``TickAway``); no
/// list shows a ticked-off task. The date cell is a real control at a fixed x on every
/// row, including a row with no date, which draws nothing there and is just as clickable.
/// A task's subtasks are rows of their own under it (``SubtaskRowView``), and the `+` that
/// shows while the pointer is over an open task opens an empty one under them
/// (``SubtaskDraftRowView``).
struct TaskRowView: View {
    let store: TaskStore
    let task: TickCore.Task
    let isSelected: Bool

    /// `false` above a selected row, beside a selected one, under the last row of a group,
    /// and under a task whose subtasks follow it, which belong with it.
    let showsSeparator: Bool

    /// The tag of the page this row sits in. The header already names it, so the row does
    /// not repeat it.
    let hiddenTag: String?

    @Binding var focus: FocusMode

    /// The app's single inline-edit session. The row draws the field; the draft and the
    /// commit live on ``AppController``. See ``InlineEditor``.
    let editor: InlineEditor

    /// The date popover, anchored to this row's date cell when it is this row's turn.
    let datePopover: RowPopoverPresenter

    /// The notes box, anchored to this row's title when it is this row's turn.
    let notesPopover: RowPopoverPresenter

    /// A click on one of the row's `#tag` labels: show only that tag's tasks.
    let onSelectTag: (String) -> Void

    let onSelect: () -> Void

    /// A click on the checkbox. The list ticks the task, after moving on from whatever
    /// edit is open, as a click on a row does.
    let onToggleComplete: () -> Void

    /// `true` while the pointer is over this open task's row and nothing else is going on,
    /// such as a drag or an edit of its title: the `+` shows in its slot after the date
    /// column. The slot is kept whether or not it shows, so nothing moves when it appears.
    let showsAddSubtask: Bool

    /// The pointer came onto the row (`true`) or left it (`false`).
    let onHover: (Bool) -> Void

    /// A click on the `+`.
    let onAddSubtask: () -> Void

    @FocusState private var editFieldFocused: Bool

    init(
        store: TaskStore,
        task: TickCore.Task,
        isSelected: Bool,
        showsSeparator: Bool,
        hiddenTag: String? = nil,
        focus: Binding<FocusMode>,
        editor: InlineEditor,
        datePopover: RowPopoverPresenter,
        notesPopover: RowPopoverPresenter,
        onSelectTag: @escaping (String) -> Void,
        onSelect: @escaping () -> Void,
        onToggleComplete: @escaping () -> Void,
        showsAddSubtask: Bool,
        onHover: @escaping (Bool) -> Void,
        onAddSubtask: @escaping () -> Void
    ) {
        self.store = store
        self.task = task
        self.isSelected = isSelected
        self.showsSeparator = showsSeparator
        self.hiddenTag = hiddenTag
        self._focus = focus
        self.editor = editor
        self.datePopover = datePopover
        self.notesPopover = notesPopover
        self.onSelectTag = onSelectTag
        self.onSelect = onSelect
        self.onToggleComplete = onToggleComplete
        self.showsAddSubtask = showsAddSubtask
        self.onHover = onHover
        self.onAddSubtask = onAddSubtask
    }

    var body: some View {
        HStack(spacing: 0) {
            checkbox
                .padding(.trailing, Theme.checkboxTrailingGap)

            title
                // Attached here, not to the list, so the arrow points at the task the
                // notes are about. Only one row can match `targetID`.
                .popover(
                    isPresented: notesPopover.isPresented(for: task.id),
                    arrowEdge: .bottom
                ) {
                    notesPopover.content()
                }

            tagLabels

            notesIcon

            Spacer(minLength: Theme.carryTrailingGap)

            let shown = presentation
            badge(shown.badge)

            dateCell(shown)

            // Its own slot, kept on every task's row whether or not it shows, so the `+`
            // is at one x on every row and the date column never moves when it appears.
            AddSubtaskButton(isShown: showsAddSubtask, action: onAddSubtask)
                .padding(.leading, Theme.addSubtaskLeadingGap)
        }
        .padding(.leading, Theme.rowLeadingPadding)
        // The `+`'s slot ends clear of the overlay scroller.
        .padding(.trailing, Theme.addSubtaskTrailingInset)
        .frame(height: Theme.rowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .center) { RowSelection(isSelected: isSelected, leadingInset: 0) }
        .overlay(alignment: .bottom) { RowSeparator(isShown: showsSeparator) }
        .contentShape(Rectangle())
        // Continuous rather than enter and exit: after a scroll the list forgets the row
        // the pointer was over, and the next move inside a row has to bring its `+` back.
        .onContinuousHover { phase in
            switch phase {
            case .active: onHover(true)
            case .ended: onHover(false)
            }
        }
    }

    // MARK: - Checkbox

    /// A 15 pt circle at a 1.25 pt stroke; filled with the accent and a white check as the
    /// row fades away after its tick.
    private var checkbox: some View {
        RowCheckbox(store: store, taskID: task.id, title: Self.shownTitle(of: task),
                    diameter: Theme.checkboxDiameter, glyphSize: Theme.checkboxGlyphSize, action: onToggleComplete)
    }

    // MARK: - Title

    @ViewBuilder
    private var title: some View {
        if isEditing {
            // The draft lives on the controller, not here: the same buffer the menu's
            // Edit Title item and the focus machine see. `beginInlineEdit` has already
            // seeded it from the title by the time this appears.
            TextField("", text: editor.text)
                .textFieldStyle(.plain)
                .font(.system(size: Theme.rowTitleSize))
                .keptToTheTitlesPlace()
                .focused($editFieldFocused)
                .onSubmit(editor.commit)
                .onExitCommand(perform: editor.cancel)
                .onAppear { editFieldFocused = true }
        } else {
            Text(Self.shownTitle(of: task))
                .font(.system(size: Theme.rowTitleSize))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                // Notes have nowhere else to show in a fixed 34 pt row.
                .help(task.notes ?? "")
        }
    }

    /// The title as the row shows it and as its checkbox names it for VoiceOver: without
    /// its tags, which are drawn as labels beside it, or whole when it is nothing but tags
    /// (`#school`), so the row and its checkbox are never left without a name.
    static func shownTitle(of task: TickCore.Task) -> String {
        Tags.strippingTags(from: task.title)
    }

    private var isEditing: Bool {
        if case .editing(let id) = focus { return id == task.id }
        return false
    }

    // MARK: - Tag labels

    /// One `#tag` label per tag, after the title, in the tag's own colour so groups can be
    /// told apart at a glance (see ``TagColors``). Clicking one narrows the list to that
    /// tag. The labels keep their size and the title
    /// truncates first. While the title is being edited its tags are in the text field,
    /// so the labels step aside. A title made only of tags already shows them as its
    /// text, so it gets no labels either.
    @ViewBuilder
    private var tagLabels: some View {
        let tags = task.tags.filter { $0 != hiddenTag }
        if !tags.isEmpty && !isEditing && Self.shownTitle(of: task) != task.title {
            HStack(spacing: Theme.tagSpacing) {
                ForEach(tags, id: \.self) { tag in
                    TagLabel(
                        tag: tag,
                        color: Theme.tagColor(slot: store.tagColors.slot(for: tag)),
                        onSelect: { onSelectTag(tag) }
                    )
                }
            }
            .fixedSize()
            .padding(.leading, Theme.tagLeadingGap)
        }
    }

    // MARK: - Notes icon

    /// A quiet icon after the title when the task has notes, so a row that keeps a link
    /// or an email says so. Clicking it opens the notes box.
    @ViewBuilder
    private var notesIcon: some View {
        if task.notes != nil && !isEditing {
            Button {
                notesPopover.open(task.id)
            } label: {
                Image(systemName: Theme.notesSymbol)
                    .font(.system(size: Theme.notesIconSize))
                    .foregroundStyle(.tertiary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .padding(.leading, Theme.notesIconLeadingGap)
            .help(task.notes ?? "")
            .accessibilityLabel("Notes")
        }
    }

    // MARK: - Badge

    /// Immediately left of the date column: a deadline's countdown or missed count, which
    /// takes the carry's place, else the carry. See ``DateColumn/badge(for:carriedDays:now:calendar:)``.
    /// The trailing edge's badge, date text and emphasis, worked out once per render.
    private var presentation: DateColumn.Presentation {
        DateColumn.presentation(for: task, carriedDays: store.carriedDays(for: task), now: store.now, calendar: store.calendar)
    }

    @ViewBuilder
    private func badge(_ badge: DateColumn.Badge?) -> some View {
        switch badge {
        case .carry(let days): carryBadge(days: days)
        case .countdown(let days): deadlineBadge(days: days, missed: false)
        case .missed(let days): deadlineBadge(days: days, missed: true)
        case nil: EmptyView()
        }
    }

    /// Days left before the deadline in an accent outline, or days since a missed one on
    /// past-due red. Sized exactly as the carry badge, so the date column never moves.
    private func deadlineBadge(days: Int, missed: Bool) -> some View {
        let description = missed
            ? (days == 1 ? "Deadline missed 1 day ago" : "Deadline missed \(days) days ago")
            : (days == 1 ? "1 day left" : "\(days) days left")
        let box = RoundedRectangle(cornerRadius: Theme.carryCornerRadius, style: .continuous)
        return Text("\(days)")
            .font(.system(size: Theme.carryFontSize, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(missed ? Color.white : Theme.accent)
            .padding(.horizontal, Theme.carryPaddingX)
            .padding(.vertical, Theme.carryPaddingY)
            .frame(minWidth: Theme.carryMinWidth)
            .background {
                if missed { box.fill(Theme.pastDue) }
            }
            .overlay {
                if !missed { box.strokeBorder(Theme.accent, lineWidth: Theme.deadlineOutlineWidth) }
            }
            .padding(.trailing, Theme.carryTrailingGap)
            .help(description)
            .accessibilityLabel(description)
    }

    /// Nothing at 0. Otherwise the number of days the task has been put off, in a box
    /// that is pale yellow at 1 and warms a step every day until it is red at
    /// ``Theme/carryRedDays``. Sits immediately left of the date column.
    @ViewBuilder
    private func carryBadge(days: Int) -> some View {
        if days > 0 {
            let colors = Theme.carryColors(days: days)
            let description = days == 1 ? "Put off 1 day" : "Put off \(days) days"
            Text(DateColumn.carryText(days: days))
                .font(.system(size: Theme.carryFontSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(colors.text)
                .padding(.horizontal, Theme.carryPaddingX)
                .padding(.vertical, Theme.carryPaddingY)
                .frame(minWidth: Theme.carryMinWidth)
                .background {
                    // The tint sits on the list colour, not straight on the row: over the
                    // blue selection a pale yellow would mix into khaki.
                    let box = RoundedRectangle(cornerRadius: Theme.carryCornerRadius, style: .continuous)
                    box.fill(Theme.listBackground)
                    box.fill(colors.fill)
                }
                .padding(.trailing, Theme.carryTrailingGap)
                .help(description)
                .accessibilityLabel(description)
        }
    }

    // MARK: - Date column

    /// 76 pt, right-aligned, 11.5 pt, tabular figures, at a fixed x on every row.
    /// `monospacedDigit()` asks the system font for tabular figures; it does not switch
    /// to a monospaced face.
    private func dateCell(_ shown: DateColumn.Presentation) -> some View {
        Button {
            store.clearAwaySummary()
            onSelect()
            datePopover.open(task.id)
        } label: {
            dateText(shown.text)
                .foregroundStyle(style(of: shown.emphasis))
                .lineLimit(1)
                .minimumScaleFactor(Theme.dateMinimumScale)
                // The row's full height, so the column is as easy to hit with no date in
                // it, when it draws nothing, as with one.
                .frame(width: Theme.dateColumnWidth, alignment: .trailing)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Change date")
        // Attached here, not to the list, so the arrow points at the control the
        // popover is about. Only one row can match `targetID`, so only one is ever open.
        .popover(
            isPresented: datePopover.isPresented(for: task.id),
            arrowEdge: .bottom
        ) {
            datePopover.content()
        }
    }

    private func dateText(_ text: String) -> Text {
        Text(text)
            .font(.system(size: Theme.dateFontSize))
            .monospacedDigit()
    }

    /// The date's colour.
    private func style(of emphasis: DateColumn.Emphasis) -> AnyShapeStyle {
        switch emphasis {
        case .pastDue: AnyShapeStyle(Theme.pastDue)
        case .primary: AnyShapeStyle(.primary)
        case .secondary: AnyShapeStyle(.secondary)
        }
    }
}

// MARK: - Add a subtask

/// The quiet `+` that opens an empty subtask row under a task, shown while the pointer is
/// over an open task. It sits in a slot of its own at the row's trailing edge, after the
/// date column, which every task's row keeps whether or not it shows, so it is at one x
/// on every row, dated or not, and nothing moves when it appears.
/// Hovering the `+` itself tints a box in behind it, as a tag label's does.
struct AddSubtaskButton: View {
    /// Drawn and clickable: the pointer is over the row. VoiceOver, which never hovers,
    /// finds the button on every row, since every row a list shows is an open task's.
    let isShown: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: Theme.addSubtaskSymbol)
                .font(.system(size: Theme.addSubtaskGlyphSize, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: Theme.addSubtaskButtonSize, height: Theme.addSubtaskButtonSize)
                .background(
                    RoundedRectangle(cornerRadius: Theme.carryCornerRadius, style: .continuous)
                        .fill(Color.primary.opacity(isHovering ? Theme.addSubtaskHoverOpacity : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .opacity(isShown ? 1 : 0)
        .allowsHitTesting(isShown)
        // No tooltip from a `+` that is not there.
        .help(isShown ? "Add a subtask" : "")
        .accessibilityLabel("Add a subtask")
    }
}

// MARK: - Tag label

/// A row's `#tag`: the tag in its colour, with no box, so a row with tags stays as quiet
/// as one without. Hovering tints a box in behind it, which says it can be clicked.
private struct TagLabel: View {
    let tag: String
    let color: Color
    let onSelect: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            Text("#\(tag)")
                .font(.system(size: Theme.tagFontSize, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(color)
                .padding(.horizontal, Theme.tagPaddingX)
                .padding(.vertical, Theme.tagPaddingY)
                .background(
                    RoundedRectangle(cornerRadius: Theme.carryCornerRadius, style: .continuous)
                        .fill(color.opacity(isHovering ? Theme.tagFillOpacity : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("Open the #\(tag) page")
        .accessibilityLabel("Tag \(tag). Show only this group")
    }
}

// MARK: - A title being edited

extension View {
    /// A title edited in place, a task's or a subtask's, kept to where the title is drawn.
    ///
    /// A title too long for its row scrolls as it is typed, and a plain text field
    /// scrolls it past the field's frame at each end (``Theme/fieldEditorOverhang``), up to
    /// the checkbox and the badge. So the field ends that much short of the title's place
    /// and is clipped to it, reaching half a caret further each way so a caret before the
    /// first letter or after the last is drawn whole.
    func keptToTheTitlesPlace() -> some View {
        padding(.leading, Theme.caretHalfWidth)
            .padding(.trailing, Theme.fieldEditorOverhang + Theme.caretHalfWidth)
            .clipped()
            .padding(.horizontal, -Theme.caretHalfWidth)
    }
}
