import SwiftUI
import TickCore

/// One 34 pt row: checkbox, title, carry badge, date column.
///
/// The row never changes height. Completing a task dims it, strikes it through and slides
/// it below the open rows of its section; it does not disappear. The date
/// cell is a real control at a fixed x on every row, including a row with no date, which
/// shows a dim `—` that is just as clickable.
struct TaskRowView: View {
    let store: TaskStore
    let task: TickCore.Task
    let isSelected: Bool
    let suppressesSeparator: Bool
    let isLastInSection: Bool

    /// The tag of the page this row sits in. The header already names it, so the row does
    /// not repeat it.
    let hiddenTag: String?

    /// The task's steps, `nil` when it has none: the row shows `done/total`.
    let steps: TaskStore.StepSummary?

    /// `true` in the Today view: a row with an open step shows `task › next step`, and its
    /// checkbox ticks that step.
    let showsNextStep: Bool

    /// `true` for an idea in an ideas page: a bullet where the checkbox would be.
    let isIdea: Bool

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

    @FocusState private var editFieldFocused: Bool

    init(
        store: TaskStore,
        task: TickCore.Task,
        isSelected: Bool,
        suppressesSeparator: Bool,
        isLastInSection: Bool,
        hiddenTag: String? = nil,
        steps: TaskStore.StepSummary? = nil,
        showsNextStep: Bool = false,
        isIdea: Bool = false,
        focus: Binding<FocusMode>,
        editor: InlineEditor,
        datePopover: RowPopoverPresenter,
        notesPopover: RowPopoverPresenter,
        onSelectTag: @escaping (String) -> Void,
        onSelect: @escaping () -> Void
    ) {
        self.store = store
        self.task = task
        self.isSelected = isSelected
        self.suppressesSeparator = suppressesSeparator
        self.isLastInSection = isLastInSection
        self.hiddenTag = hiddenTag
        self.steps = steps
        self.showsNextStep = showsNextStep
        self.isIdea = isIdea
        self._focus = focus
        self.editor = editor
        self.datePopover = datePopover
        self.notesPopover = notesPopover
        self.onSelectTag = onSelectTag
        self.onSelect = onSelect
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
            stepCount
            badge(shown.badge)

            dateCell(shown)
        }
        .padding(.leading, Theme.rowLeadingPadding)
        .padding(.trailing, Theme.rowTrailingPadding)
        .frame(height: Theme.rowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .center) { selectionBackground }
        .overlay(alignment: .bottom) { separator }
        .contentShape(Rectangle())
    }

    // MARK: - Checkbox

    /// The step the row stands for in the Today view, or `nil` when it stands for itself.
    private var nextStep: TickCore.Task? {
        showsNextStep && !task.isCompleted ? steps?.next : nil
    }

    /// A 15 pt circle at a 1.25 pt stroke; filled with the accent and a white check once
    /// the task is complete. In the Today view it ticks the row's next step.
    @ViewBuilder
    private var checkbox: some View {
        if isIdea {
            // An idea is not a to-do yet: a bullet, centred where the checkbox sits.
            Circle()
                .fill(Color.secondary.opacity(Theme.ideaBulletOpacity))
                .frame(width: Theme.ideaBulletSize, height: Theme.ideaBulletSize)
                .frame(width: Theme.checkboxDiameter, height: Theme.checkboxDiameter)
                .accessibilityElement()
                .accessibilityLabel("Idea")
        } else {
            checkboxButton
        }
    }

    private var checkboxButton: some View {
        Button {
            store.clearAwaySummary()
            store.toggleComplete(nextStep?.id ?? task.id)
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(Color.secondary.opacity(0.55), lineWidth: Theme.checkboxStroke)
                    .opacity(task.isCompleted ? 0 : 1)
                Circle()
                    .fill(Theme.accent)
                    .opacity(task.isCompleted ? 1 : 0)
                Image(systemName: "checkmark")
                    .font(.system(size: Theme.checkboxGlyphSize, weight: .bold))
                    .foregroundStyle(.white)
                    .opacity(task.isCompleted ? 1 : 0)
            }
            .frame(width: Theme.checkboxDiameter, height: Theme.checkboxDiameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(nextStep.map { "Mark \($0.title) as done" } ?? (task.isCompleted ? "Mark as not done" : "Mark as done"))
    }

    // MARK: - Steps

    /// `2/4` in secondary text, just left of the badge and the date: how many of the
    /// task's steps are ticked off. Dimmed with the row once it is done.
    @ViewBuilder
    private var stepCount: some View {
        if let steps, steps.total > 0 {
            Text("\(steps.done)/\(steps.total)")
                .font(.system(size: Theme.dateFontSize))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .opacity(task.isCompleted ? Theme.completedOpacity : 1)
                .padding(.trailing, Theme.carryTrailingGap)
                .accessibilityLabel("\(steps.done) of \(steps.total) steps done")
        }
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

    /// The title as the row shows it: its tags are drawn as labels beside it instead. In
    /// the Today view a row with an open step reads `history essay › draft`, the task in
    /// secondary text and the step it stands for in the row's own.
    private var titleText: Text {
        let base = Text(Tags.strippingTags(from: task.title))
        guard let nextStep else { return base.font(.system(size: Theme.rowTitleSize)) }
        return (base.foregroundStyle(.secondary) + Text(" \u{203A} ").foregroundStyle(.tertiary) + Text(nextStep.title))
            .font(.system(size: Theme.rowTitleSize))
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
        if !tags.isEmpty && !isEditing && Tags.strippingTags(from: task.title) != task.title {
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
            .padding(.leading, Theme.notesIconLeadingGap)
            .opacity(task.isCompleted ? Theme.completedOpacity : 1)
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

    // MARK: - Chrome

    @ViewBuilder
    private var selectionBackground: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: Theme.selectionRadius, style: .continuous)
                .fill(Theme.accent.opacity(Theme.selectionOpacity))
                .padding(.horizontal, Theme.selectionInsetX)
                .padding(.vertical, Theme.selectionInsetY)
        }
    }

    /// The 1 pt hairline, inset 34 pt so it starts after the checkbox, suppressed above
    /// and below a selected row and never drawn under the last row of a section.
    @ViewBuilder
    private var separator: some View {
        if !suppressesSeparator && !isLastInSection {
            Rectangle()
                .fill(Theme.separatorColor)
                .frame(height: Theme.separatorHeight)
                .padding(.leading, Theme.separatorInset)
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
