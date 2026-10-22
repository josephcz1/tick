import SwiftUI
import TickCore

/// One subtask's row, under its task: a small checkbox and title, indented one checkbox
/// and its gap so the checkbox starts where the task's title does.
///
/// Like a task's row it never changes height (``Theme/subtaskRowHeight``), and it is a row
/// of its own to select, tick, edit in place and delete. It has no date, no badge, no
/// tags and no notes, because a subtask has none. A ticked-off subtask dims and strikes
/// through as a task does and keeps its place; under a ticked-off task an open subtask
/// turns secondary, less dim than a ticked one, so it stays readable.
struct SubtaskRowView: View {
    let store: TaskStore
    let step: TickCore.Task

    /// `true` when the task above is ticked off: an open subtask quietens with it.
    let isTaskDone: Bool

    let isSelected: Bool

    /// `true` only under a task's last row, closing the task off from the next row,
    /// unless the selection or the end of the group says otherwise.
    let showsSeparator: Bool

    @Binding var focus: FocusMode

    /// The app's single inline-edit session, as a task's row uses it.
    let editor: InlineEditor

    /// A click on the checkbox, which the list ticks the subtask for, as a task's row's.
    let onToggleComplete: () -> Void

    @FocusState private var editFieldFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            // The ring keeps its contrast under a ticked-off task: the subtask is still to do.
            RowCheckbox(isDone: step.isCompleted, title: step.title, diameter: Theme.subtaskCheckboxDiameter,
                        glyphSize: Theme.subtaskCheckboxGlyphSize, action: onToggleComplete)
            .padding(.trailing, Theme.checkboxTrailingGap)

            title

            Spacer(minLength: 0)
        }
        .subtaskRowFrame(isSelected: isSelected, showsSeparator: showsSeparator)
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
                    .opacity(step.isCompleted ? 0 : 1)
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

// MARK: - The add row

/// The empty subtask row a task's `+` opens, under the task's last subtask, holding the
/// keyboard: a faint ring where the checkbox will be and a field where the title will be,
/// both where a subtask's are, at a subtask row's height.
///
/// It is an inline edit of a subtask not yet added, with the same draft and keys:
/// `Return` adds the subtask and leaves the row open, empty, under it; `Return` on an
/// empty row or `Esc` closes it; a click anywhere else keeps what was typed as a subtask.
/// The row keeps its identity while it stays open, so the field keeps the keyboard from
/// one subtask to the next.
struct SubtaskDraftRowView: View {
    /// The add row's identity in the list, for scrolling it into view.
    static let scrollID = "subtask-draft-row"

    let showsSeparator: Bool

    /// The app's single inline-edit session: the add row's draft is its text.
    let editor: InlineEditor

    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            Circle()
                .strokeBorder(Color.secondary.opacity(0.55), lineWidth: Theme.checkboxStroke)
                .opacity(Theme.subtaskDraftRingOpacity)
                .frame(width: Theme.subtaskCheckboxDiameter, height: Theme.subtaskCheckboxDiameter)
                .padding(.trailing, Theme.checkboxTrailingGap)
                .accessibilityHidden(true)

            TextField("New subtask", text: editor.text)
                .textFieldStyle(.plain)
                .font(.system(size: Theme.subtaskTitleSize))
                .focused($fieldFocused)
                .onSubmit(editor.commit)
                .onExitCommand(perform: editor.cancel)
                // Claim the keyboard on appearing; never give it back by writing `false`,
                // which SwiftUI carries out after the field has the keyboard.
                .onAppear { fieldFocused = true }
                .accessibilityLabel("New subtask")

            Spacer(minLength: 0)
        }
        .subtaskRowFrame(isSelected: false, showsSeparator: showsSeparator)
    }
}

extension View {
    /// A subtask row's frame: its indent, height, selection and hairline. Shared by a
    /// subtask's row and the add row, so the two line up to the point.
    fileprivate func subtaskRowFrame(isSelected: Bool, showsSeparator: Bool) -> some View {
        self
            .padding(.leading, Theme.rowLeadingPadding + Theme.subtaskIndent)
            .padding(.trailing, Theme.rowTrailingPadding)
            .frame(height: Theme.subtaskRowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .center) { RowSelection(isSelected: isSelected, leadingInset: Theme.subtaskIndent) }
            .overlay(alignment: .bottom) { RowSeparator(isShown: showsSeparator) }
            .contentShape(Rectangle())
    }
}

// MARK: - Row chrome

/// A row's checkbox: a circle at a 1.25 pt stroke, filled with the accent and a white
/// check once done. A task's is 15 pt, a subtask's a size down. VoiceOver names the row it
/// ticks: "Mark draft as done".
struct RowCheckbox: View {
    let isDone: Bool
    /// The row's title as it reads, for VoiceOver.
    let title: String
    let diameter: CGFloat
    let glyphSize: CGFloat
    let action: () -> Void

    /// What VoiceOver says for the checkbox of a row titled `title`.
    static func accessibilityLabel(title: String, isDone: Bool) -> String {
        isDone ? "Mark \(title) as not done" : "Mark \(title) as done"
    }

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
        .accessibilityLabel(Self.accessibilityLabel(title: title, isDone: isDone))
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

    /// How much of the hairline shows: all of it but on a dropped block gliding onto its
    /// row, whose hairline comes in as it lands.
    @Environment(\.rowSeparatorStrength) private var strength

    var body: some View {
        if isShown {
            Rectangle()
                .fill(Theme.separatorColor)
                .frame(height: Theme.separatorHeight)
                .padding(.leading, Theme.separatorInset)
                .opacity(strength)
        }
    }
}

private struct RowSeparatorStrengthKey: EnvironmentKey {
    static let defaultValue: Double = 1
}

extension EnvironmentValues {
    /// How much of a row's hairline shows, from nothing to all of it. See ``RowSeparator``.
    var rowSeparatorStrength: Double {
        get { self[RowSeparatorStrengthKey.self] }
        set { self[RowSeparatorStrengthKey.self] = newValue }
    }
}
