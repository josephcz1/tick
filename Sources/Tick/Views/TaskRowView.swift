import SwiftUI
import TickCore

/// One 34 pt row: checkbox, title, carry marker, date column.
///
/// The row never changes height. Completing a task dims it and strikes it through and it
/// stays exactly where it is; it does not disappear and it does not re-sort. The date
/// cell is a real control at a fixed x on every row, including a row with no date, which
/// shows a dim `—` that is just as clickable.
struct TaskRowView: View {
    let store: TaskStore
    let task: TickCore.Task
    let isSelected: Bool
    let suppressesSeparator: Bool
    let isLastInSection: Bool

    @Binding var focus: FocusMode

    let onSelect: () -> Void
    let onRequestDatePopover: (UUID) -> Void

    @State private var editText = ""
    @FocusState private var editFieldFocused: Bool

    init(
        store: TaskStore,
        task: TickCore.Task,
        isSelected: Bool,
        suppressesSeparator: Bool,
        isLastInSection: Bool,
        focus: Binding<FocusMode>,
        onSelect: @escaping () -> Void,
        onRequestDatePopover: @escaping (UUID) -> Void
    ) {
        self.store = store
        self.task = task
        self.isSelected = isSelected
        self.suppressesSeparator = suppressesSeparator
        self.isLastInSection = isLastInSection
        self._focus = focus
        self.onSelect = onSelect
        self.onRequestDatePopover = onRequestDatePopover
    }

    var body: some View {
        HStack(spacing: 0) {
            checkbox
                .padding(.trailing, Theme.checkboxTrailingGap)

            title

            Spacer(minLength: Theme.carryTrailingGap)

            carryMarker

            dateCell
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

    /// A 15 pt circle at a 1.25 pt stroke; filled with the accent and a white check once
    /// the task is complete.
    private var checkbox: some View {
        Button {
            store.clearAwaySummary()
            store.toggleComplete(task.id)
        } label: {
            ZStack {
                if task.isCompleted {
                    Circle()
                        .fill(Theme.accent)
                    Image(systemName: "checkmark")
                        .font(.system(size: Theme.checkboxGlyphSize, weight: .bold))
                        .foregroundStyle(.white)
                } else {
                    Circle()
                        .strokeBorder(Color.secondary.opacity(0.55), lineWidth: Theme.checkboxStroke)
                }
            }
            .frame(width: Theme.checkboxDiameter, height: Theme.checkboxDiameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(task.isCompleted ? "Mark as not done" : "Mark as done")
    }

    // MARK: - Title

    @ViewBuilder
    private var title: some View {
        if isEditing {
            TextField("", text: $editText)
                .textFieldStyle(.plain)
                .font(.system(size: Theme.rowTitleSize))
                .focused($editFieldFocused)
                .onSubmit(commitEdit)
                .onExitCommand(perform: cancelEdit)
                .onAppear {
                    editText = task.title
                    editFieldFocused = true
                    store.beginInteraction()
                }
                .onDisappear {
                    store.endInteraction()
                }
        } else {
            Text(task.title)
                .font(.system(size: Theme.rowTitleSize))
                .lineLimit(1)
                .truncationMode(.tail)
                .strikethrough(task.isCompleted, color: .secondary)
                .foregroundStyle(task.isCompleted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .opacity(task.isCompleted ? Theme.completedOpacity : 1)
                // Notes have nowhere else to show in a fixed 34 pt row.
                .help(task.notes ?? "")
        }
    }

    private var isEditing: Bool {
        if case .editing(let id) = focus { return id == task.id }
        return false
    }

    private func commitEdit() {
        let text = editText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, text != task.title {
            store.editTitle(task.id, to: editText)
        }
        focus = .browsing
    }

    private func cancelEdit() {
        focus = .browsing
    }

    // MARK: - Carry marker

    /// Nothing at 0, a quiet marker at 1 and 2, the same marker in amber with a 10 %
    /// amber fill at 3 or more. Sits immediately left of the date column.
    @ViewBuilder
    private var carryMarker: some View {
        let days = store.carriedDays(for: task)
        if days > 0 {
            let isAmber = days >= Theme.carryAmberThreshold
            Text(DateColumn.carryText(days: days))
                .font(.system(size: Theme.carryFontSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(isAmber ? AnyShapeStyle(Theme.carryAmber) : AnyShapeStyle(.secondary))
                .padding(.horizontal, Theme.carryPaddingX)
                .padding(.vertical, Theme.carryPaddingY)
                .background {
                    RoundedRectangle(cornerRadius: Theme.carryCornerRadius, style: .continuous)
                        .fill(isAmber ? Theme.carryAmber.opacity(Theme.carryFillOpacity) : .clear)
                }
                .opacity(task.isCompleted ? Theme.completedOpacity : 1)
                .padding(.trailing, Theme.carryTrailingGap)
                .accessibilityLabel("Carried \(days) days")
        }
    }

    // MARK: - Date column

    /// 76 pt, right-aligned, 11.5 pt, tabular figures, at a fixed x on every row.
    /// `monospacedDigit()` asks the system font for tabular figures; it does not switch
    /// to a monospaced face.
    private var dateCell: some View {
        Button {
            store.clearAwaySummary()
            onSelect()
            onRequestDatePopover(task.id)
        } label: {
            Text(DateColumn.text(for: task, now: store.now, calendar: store.calendar))
                .font(.system(size: Theme.dateFontSize))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(Theme.dateMinimumScale)
                .foregroundStyle(dateStyle)
                .frame(width: Theme.dateColumnWidth, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Change date")
    }

    private var dateStyle: AnyShapeStyle {
        if task.isCompleted { return AnyShapeStyle(.tertiary) }
        if store.isPastDue(task) { return AnyShapeStyle(Theme.pastDue) }
        if task.isSomeday { return AnyShapeStyle(.tertiary) }
        return AnyShapeStyle(.secondary)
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
