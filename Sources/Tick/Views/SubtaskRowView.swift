import SwiftUI
import TickCore

/// One subtask's row, under its task: a small checkbox and title, indented one checkbox
/// and its gap so the checkbox starts where the task's title does.
///
/// Like a task's row it never changes height (``Theme/subtaskRowHeight``), and it is a row
/// of its own to select, tick, edit in place and delete. It has no date, no badge, no
/// tags and no notes, because a subtask has none. A ticked-off subtask dims and strikes
/// through as a task does and keeps its place; under a ticked-off task every subtask dims
/// with it.
struct SubtaskRowView: View {
    let store: TaskStore
    let step: TickCore.Task

    /// `true` when the task above is ticked off: the subtask dims with it.
    let isTaskDone: Bool

    let isSelected: Bool

    /// `true` only under a task's last subtask, closing the task off from the next row,
    /// unless the selection or the end of the group says otherwise.
    let showsSeparator: Bool

    @Binding var focus: FocusMode

    /// The app's single inline-edit session, as a task's row uses it.
    let editor: InlineEditor

    @FocusState private var editFieldFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            RowCheckbox(isDone: step.isCompleted, diameter: Theme.subtaskCheckboxDiameter,
                        glyphSize: Theme.subtaskCheckboxGlyphSize) {
                store.clearAwaySummary()
                store.toggleComplete(step.id)
            }
            .opacity(isTaskDone && !step.isCompleted ? Theme.completedOpacity : 1)
            .padding(.trailing, Theme.checkboxTrailingGap)

            title

            Spacer(minLength: 0)
        }
        .padding(.leading, Theme.rowLeadingPadding + Theme.subtaskIndent)
        .padding(.trailing, Theme.rowTrailingPadding)
        .frame(height: Theme.subtaskRowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .center) { RowSelection(isSelected: isSelected, leadingInset: Theme.subtaskIndent) }
        .overlay(alignment: .bottom) { RowSeparator(isShown: showsSeparator) }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var title: some View {
        if isEditing {
            // The same draft and commit as a task's title: the controller's.
            TextField("", text: editor.text)
                .textFieldStyle(.plain)
                .font(.system(size: Theme.subtaskTitleSize))
                .focused($editFieldFocused)
                .onSubmit(editor.commit)
                .onExitCommand(perform: editor.cancel)
                .onAppear { editFieldFocused = true }
        } else {
            // Both looks are drawn and only their opacity changes, as on a task's row.
            ZStack(alignment: .leading) {
                titleText
                    .foregroundStyle(isTaskDone ? .secondary : .primary)
                    .opacity(step.isCompleted ? 0 : isTaskDone ? Theme.completedOpacity : 1)
                    .accessibilityHidden(step.isCompleted)
                titleText
                    .strikethrough(color: .secondary)
                    .foregroundStyle(.secondary)
                    .opacity(step.isCompleted ? Theme.completedOpacity : 0)
                    .accessibilityHidden(!step.isCompleted)
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .help(step.title)
        }
    }

    private var titleText: Text {
        Text(step.title).font(.system(size: Theme.subtaskTitleSize))
    }

    private var isEditing: Bool {
        if case .editing(let id) = focus { return id == step.id }
        return false
    }
}

// MARK: - Row chrome

/// A row's checkbox: a circle at a 1.25 pt stroke, filled with the accent and a white
/// check once done. A task's is 15 pt, a subtask's a size down.
struct RowCheckbox: View {
    let isDone: Bool
    let diameter: CGFloat
    let glyphSize: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .strokeBorder(Color.secondary.opacity(0.55), lineWidth: Theme.checkboxStroke)
                    .opacity(isDone ? 0 : 1)
                Circle()
                    .fill(Theme.accent)
                    .opacity(isDone ? 1 : 0)
                Image(systemName: "checkmark")
                    .font(.system(size: glyphSize, weight: .bold))
                    .foregroundStyle(.white)
                    .opacity(isDone ? 1 : 0)
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isDone ? "Mark as not done" : "Mark as done")
    }
}

/// The selection: a 5 pt rounded rect in accent at 9 %, inset from the row's edges, and on
/// a subtask's row from where its indent begins, so it hugs the row it marks.
struct RowSelection: View {
    let isSelected: Bool
    let leadingInset: CGFloat

    var body: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: Theme.selectionRadius, style: .continuous)
                .fill(Theme.accent.opacity(Theme.selectionOpacity))
                .padding(.horizontal, Theme.selectionInsetX)
                .padding(.vertical, Theme.selectionInsetY)
                .padding(.leading, leadingInset)
        }
    }
}

/// The 1 pt hairline under a row, inset 34 pt so it starts after a task's checkbox.
struct RowSeparator: View {
    let isShown: Bool

    var body: some View {
        if isShown {
            Rectangle()
                .fill(Theme.separatorColor)
                .frame(height: Theme.separatorHeight)
                .padding(.leading, Theme.separatorInset)
        }
    }
}
