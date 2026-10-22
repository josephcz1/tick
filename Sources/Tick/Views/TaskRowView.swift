import SwiftUI
import TickCore

/// One 34 pt row: checkbox, title, carry badge, date column, and over them the `+` that
/// adds a subtask.
///
/// The row never changes height. Completing a task dims it, strikes it through and slides
/// it below the open rows of its section; it does not disappear. The date
/// cell is a real control at a fixed x on every row, including a row with no date, which
/// shows a dim dash that is just as clickable. A task's subtasks are rows of their own
/// under it (``SubtaskRowView``), and the `+` that shows while the pointer is over an open
/// task opens an empty one under them (``SubtaskDraftRowView``).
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
    /// such as a drag or an edit of its title: the `+` shows, drawn over the end of the
    /// title, which fades out under it. It takes no room in the row, so nothing moves when
    /// it appears.
    let showsAddSubtask: Bool

    /// The pointer came onto the row (`true`) or left it (`false`).
    let onHover: (Bool) -> Void

    /// A click on the `+`.
    let onAddSubtask: () -> Void

    @FocusState private var editFieldFocused: Bool

    /// The tags and the notes icon that reach into where the title fades out for the `+`,
    /// measured whether or not it shows. While it shows they can be neither clicked nor
    /// read by VoiceOver, so a click on a faded `#school` selects the row rather than
    /// opening a page the user cannot see.
    @State private var partsInFade: Set<FadingPart> = []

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

            // The title and what follows it, which the `+` is drawn over: under it they
            // fade out while it shows, and they have the whole row while it is hidden.
            HStack(spacing: 0) {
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
            }
            .overlay { AddSubtaskFade(isShown: showsAddSubtask, isSelected: isSelected) }

            Spacer(minLength: Theme.carryTrailingGap)

            let shown = presentation
            badge(shown.badge)

            dateCell(shown)
        }
        .padding(.leading, Theme.rowLeadingPadding)
        .padding(.trailing, Theme.rowTrailingPadding)
        .frame(height: Theme.rowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coordinateSpace(.named(Theme.taskRowCoordinateSpace))
        // Over the row rather than in it, at one x on every row whatever its badge, so it
        // takes no width from the title and never moves.
        .overlay(alignment: .trailing) {
            AddSubtaskButton(isShown: showsAddSubtask, isOffered: !task.isCompleted, action: onAddSubtask)
                .padding(.trailing, Theme.addSubtaskTrailingInset)
        }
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

    /// A 15 pt circle at a 1.25 pt stroke; filled with the accent and a white check once
    /// the task is complete.
    private var checkbox: some View {
        RowCheckbox(isDone: task.isCompleted, title: Self.shownTitle(of: task),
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
                .focused($editFieldFocused)
                .onSubmit(editor.commit)
                .onExitCommand(perform: editor.cancel)
                .onAppear { editFieldFocused = true }
        } else {
            // Both looks are always rendered and only their opacity changes; the hidden one
            // is hidden from VoiceOver too. Restyling one `Text` is a content transition,
            // which SwiftUI moves on its own timeline: the title would run ahead of its
            // checkbox while the row slides to the bottom.
            ZStack(alignment: .leading) {
                titleText
                    .foregroundStyle(.primary)
                    .opacity(task.isCompleted ? 0 : 1)
                    .accessibilityHidden(task.isCompleted)
                titleText
                    .strikethrough(color: .secondary)
                    .foregroundStyle(.secondary)
                    .opacity(task.isCompleted ? Theme.completedOpacity : 0)
                    .accessibilityHidden(!task.isCompleted)
            }
            .lineLimit(1)
            .truncationMode(.tail)
            // Notes have nowhere else to show in a fixed 34 pt row.
            .help(task.notes ?? "")
        }
    }

    private var titleText: Text {
        Text(Self.shownTitle(of: task)).font(.system(size: Theme.rowTitleSize))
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
                    .modifier(fadeReach(.tag(tag)))
                }
            }
            .fixedSize()
            .padding(.leading, Theme.tagLeadingGap)
            .opacity(task.isCompleted ? Theme.completedOpacity : 1)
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
            .modifier(fadeReach(.notes))
            .padding(.leading, Theme.notesIconLeadingGap)
            .opacity(task.isCompleted ? Theme.completedOpacity : 1)
            .help(task.notes ?? "")
            .accessibilityLabel("Notes")
        }
    }

    /// Keeps a tag label or the notes icon out of reach while the `+` shows and it reaches
    /// into the fade. See ``partsInFade``.
    private func fadeReach(_ part: FadingPart) -> AddSubtaskFade.Reach {
        AddSubtaskFade.Reach(isOutOfReach: showsAddSubtask && partsInFade.contains(part)) { reaches in
            if reaches {
                partsInFade.insert(part)
            } else {
                partsInFade.remove(part)
            }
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
                .opacity(task.isCompleted ? Theme.completedOpacity : 1)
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
            // Cross-faded rather than restyled, for the same reason as the title.
            ZStack(alignment: .trailing) {
                dateText(shown.text)
                    .foregroundStyle(style(of: shown.emphasis))
                    .opacity(task.isCompleted ? 0 : 1)
                    .accessibilityHidden(task.isCompleted)
                dateText(shown.text)
                    .foregroundStyle(.tertiary)
                    .opacity(task.isCompleted ? 1 : 0)
                    .accessibilityHidden(!task.isCompleted)
            }
            .lineLimit(1)
            .minimumScaleFactor(Theme.dateMinimumScale)
            .frame(width: Theme.dateColumnWidth, alignment: .trailing)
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

    /// The date's colour while the task is open. A completed row's date is always tertiary.
    private func style(of emphasis: DateColumn.Emphasis) -> AnyShapeStyle {
        switch emphasis {
        case .pastDue: AnyShapeStyle(Theme.pastDue)
        case .primary: AnyShapeStyle(.primary)
        case .secondary: AnyShapeStyle(.secondary)
        case .tertiary: AnyShapeStyle(.tertiary)
        }
    }
}

// MARK: - Add a subtask

/// The quiet `+` that opens an empty subtask row under a task, drawn over the row while
/// the pointer is over an open task. It sits at one x on every task's row, just left of
/// the room the widest badge takes, so a badge never reaches it and it never moves from
/// row to row; it takes no width from the row, so nothing moves when it appears.
/// Hovering the `+` itself tints a box in behind it, as a tag label's does.
struct AddSubtaskButton: View {
    /// Drawn and clickable: the pointer is over the row.
    let isShown: Bool
    /// The task can take a subtask: VoiceOver, which never hovers, finds the button on
    /// every open task's row.
    let isOffered: Bool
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
        .accessibilityHidden(!isOffered)
    }
}

/// A part of a task's row the `+` can fade out: one of its tag labels, or its notes icon.
private enum FadingPart: Hashable {
    case tag(String)
    case notes
}

/// The fade over the end of a task's title, its tags and its notes icon while the `+`
/// shows: they fade out over 16 pt that end 4 pt before the `+`'s box, and are gone from
/// there to the row's end, so a long title never runs into the glyph or out the other
/// side of it.
///
/// It is the row's own background, the list's colour and the selection's tint when the row
/// is selected, drawn over them from clear to whole, so the title fades into exactly what
/// is behind it. Laid over them rather than masking them, it leaves the views under it
/// as they are while it comes and goes: nothing moves, nothing is rebuilt, and a drag, a
/// field or a popover begun on them carries on. It is drawn only while the `+` shows, so
/// it costs nothing on every other row; its own gradient is the one mask, on one row. The
/// `+`, drawn over the whole row, keeps its hover tint above it.
///
/// The fade's place is counted from the row's trailing edge, found through the row's
/// coordinate space, since the title's region ends wherever the row's badge begins.
private struct AddSubtaskFade: View {
    let isShown: Bool
    let isSelected: Bool

    /// Where the title is gone, a little before the `+`'s box, for a row whose trailing
    /// edge is at `rowMaxX`, in the same coordinates.
    static func end(rowMaxX: CGFloat) -> CGFloat {
        rowMaxX - Theme.addSubtaskTrailingInset - Theme.addSubtaskButtonSize - Theme.addSubtaskFadeGap
    }

    /// Where the title starts to fade.
    static func start(rowMaxX: CGFloat) -> CGFloat {
        end(rowMaxX: rowMaxX) - Theme.addSubtaskFadeWidth
    }

    /// `true` when the view `proxy` measures reaches past where the fade starts, so the
    /// `+` showing would fade it out at least in part. `false` outside a task's row.
    static func reachesFade(_ proxy: GeometryProxy) -> Bool {
        guard let row = proxy.bounds(of: .named(Theme.taskRowCoordinateSpace)) else { return false }
        return proxy.size.width > start(rowMaxX: row.maxX)
    }

    var body: some View {
        if isShown {
            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                let row = proxy.bounds(of: .named(Theme.taskRowCoordinateSpace)) ?? CGRect(origin: .zero, size: proxy.size)
                ZStack {
                    Theme.listBackground
                    if isSelected { Theme.accent.opacity(Theme.selectionOpacity) }
                }
                .mask {
                    // Unit points beyond 0...1 carry the end colours on, so a region that
                    // ends before the fade is untouched and one that starts after it is
                    // covered whole.
                    LinearGradient(
                        colors: [.clear, .black],
                        startPoint: UnitPoint(x: Self.start(rowMaxX: row.maxX) / width, y: 0.5),
                        endPoint: UnitPoint(x: Self.end(rowMaxX: row.maxX) / width, y: 0.5)
                    )
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// A tag label or the notes icon, which reports whether it reaches into the fade and,
    /// while the `+` shows and it does, can be neither clicked nor read by VoiceOver.
    /// Only the part of the row still fully drawn stays interactive.
    struct Reach: ViewModifier {
        let isOutOfReach: Bool
        let onChange: (Bool) -> Void

        func body(content: Content) -> some View {
            content
                .onGeometryChange(for: Bool.self, of: AddSubtaskFade.reachesFade, action: onChange)
                .allowsHitTesting(!isOutOfReach)
                .accessibilityHidden(isOutOfReach)
        }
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
