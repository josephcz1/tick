import SwiftUI
import TickCore

/// One subtask's row, under its task: a small checkbox and title, indented one checkbox
/// and its gap so the checkbox starts where the task's title does.
///
/// Like a task's row it never changes height (``Theme/subtaskRowHeight``), and it is a row
/// of its own to select, tick, edit in place and delete. It has no date, no badge, no
/// tags and no notes, because a subtask has none. Ticked off, it fades away as a task's
/// row does.
struct SubtaskRowView: View {
    let store: TaskStore
    let step: TickCore.Task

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
            RowCheckbox(store: store, taskID: step.id, title: step.title, diameter: Theme.subtaskCheckboxDiameter,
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
                .keptToTheTitlesPlace()
                .focused($editFieldFocused)
                .onSubmit(editor.commit)
                .onExitCommand(perform: editor.cancel)
                .onAppear { editFieldFocused = true }
        } else {
            Text(step.title)
                .font(.system(size: Theme.subtaskTitleSize))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(step.title)
        }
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
/// check while its row fades away after its tick (``TickAway``). A task's is 15 pt, a
/// subtask's a size down. VoiceOver names the row it ticks: "Mark draft as done".
struct RowCheckbox: View {
    let store: TaskStore
    /// The row's task or subtask, which is asked, as the row fades, whether it was ticked
    /// off: a row deleted, or left out by a search, fades with its circle as it was.
    let taskID: UUID
    /// The row's title as it reads, for VoiceOver.
    let title: String
    let diameter: CGFloat
    let glyphSize: CGFloat
    let action: () -> Void

    /// `true` while the row is leaving the list, for whatever reason.
    @Environment(\.isTickedAway) private var isLeaving

    /// Filled only while the row leaves because it was ticked off. The store is asked only
    /// then, so a row at rest observes nothing of it.
    private var isDone: Bool {
        isLeaving && store.task(id: taskID)?.isCompleted == true
    }

    /// What VoiceOver says for the checkbox of a row titled `title`.
    static func accessibilityLabel(title: String) -> String {
        "Mark \(title) as done"
    }

    var body: some View {
        Button(action: action) {
            // Filled and emptied at once, whatever animation the change runs under: the row's
            // own fade is the motion, and a row put back by `Cmd-Z` must never be drawn in
            // full with its circle still filled.
            ZStack {
                Circle()
                    .strokeBorder(Color.secondary.opacity(0.55), lineWidth: Theme.checkboxStroke)
                    .animation(nil) { $0.opacity(isDone ? 0 : 1) }
                Circle()
                    .fill(Theme.accent)
                    .animation(nil) { $0.opacity(isDone ? 1 : 0) }
                Image(systemName: "checkmark")
                    .font(.system(size: glyphSize, weight: .bold))
                    .foregroundStyle(.white)
                    .animation(nil) { $0.opacity(isDone ? 1 : 0) }
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.accessibilityLabel(title: title))
    }
}

/// How a row leaves the list: it fades out where it is, its checkbox filled when it was
/// ticked off (``RowCheckbox``), and comes back the same way, its checkbox empty, when the
/// tick is undone. Opacity is all it animates; the rows below moving up over its place are
/// the list's own animation.
///
/// `nonisolated`: SwiftUI asks a transition for its body on its render thread while an
/// animation runs, and a main-actor body traps there on Swift 6's isolation check.
struct TickAway: Transition {
    nonisolated func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .environment(\.isTickedAway, phase == .didDisappear)
            .opacity(phase.isIdentity ? 1 : 0)
    }
}

private struct TickedAwayKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// `true` inside a row fading away after its tick. See ``TickAway``.
    var isTickedAway: Bool {
        get { self[TickedAwayKey.self] }
        set { self[TickedAwayKey.self] = newValue }
    }
}

/// The selection: a 5 pt rounded rect in accent at 9 %, inset from the row's edges, and on
/// a subtask's row from where its indent begins, so it hugs the row it marks.
///
/// It comes and goes at once, whatever animation the change runs under, while it moves
/// with its row: `Space` takes it to the row below as the ticked row starts to fade, where
/// that row still is, not once the rows have closed up. A row fading away after its tick
/// shows none, so only one row is ever tinted.
///
/// Always there and only hidden: a tint inserted mid-animation has no place to start
/// from, so it would sit where its row is going rather than where it is.
struct RowSelection: View {
    let isSelected: Bool
    let leadingInset: CGFloat

    @Environment(\.isTickedAway) private var isLeaving

    var body: some View {
        RoundedRectangle(cornerRadius: Theme.selectionRadius, style: .continuous)
            .fill(Theme.accent.opacity(Theme.selectionOpacity))
            .padding(.horizontal, Theme.selectionInsetX)
            .padding(.vertical, Theme.selectionInsetY)
            .padding(.leading, leadingInset)
            // Only the opacity is drawn at once; where it is still moves with its row.
            .animation(nil) { $0.opacity(isSelected && !isLeaving ? 1 : 0) }
            .accessibilityHidden(true)
    }
}

/// The 1 pt hairline under a row, inset 34 pt so it starts after a task's checkbox.
struct RowSeparator: View {
    let isShown: Bool

    /// How much of the hairline shows: all of it but on a dropped block gliding onto its
    /// row, whose hairline comes in as it lands.
    @Environment(\.rowSeparatorStrength) private var strength

    var body: some View {
        Rectangle()
            .fill(Theme.separatorColor)
            .frame(height: Theme.separatorHeight)
            .padding(.leading, Theme.separatorInset)
            .opacity(strength)
            // Shown and hidden with the selection, at once and where its row is, as the
            // tint is (see ``RowSelection``); a landing's strength still comes in under its
            // own animation.
            .animation(nil) { $0.opacity(isShown ? 1 : 0) }
            .accessibilityHidden(true)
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
