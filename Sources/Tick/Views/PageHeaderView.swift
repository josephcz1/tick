import SwiftUI
import TickCore

/// A page's header, above its list: the page's dot and name, how many of its tasks are
/// open and done, its goal, and its notes box.
///
/// It sits outside the list's scroll view, so rows stay 34 pt and the notes scroll inside
/// their own box; it is as tall as what it holds, so a goal added or removed moves the
/// list by its line. The box waits to be clicked; while it holds the
/// keyboard it owns every key (``AppController/isEditingPageNotes``), and letting go of
/// it - `Esc`, a click on a row or the capture field, another list - saves it as one undo
/// step.
struct PageHeaderView: View {
    @Bindable var controller: AppController
    let tag: String

    private var store: TaskStore { controller.store }

    var body: some View {
        // One read of the page's tasks per render, for the meta line and its visibility.
        let tasks = store.tasks(inPage: tag)
        let done = tasks.lazy.filter(\.isCompleted).count
        let goal = store.goalProgress(of: tag)
        let isEditingGoal = controller.goalEditingTag == tag
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Circle()
                    .fill(Theme.tagColor(slot: store.tagColors.slot(for: tag)))
                    .frame(width: Theme.pageHeaderDotSize, height: Theme.pageHeaderDotSize)
                    // Centred on a row's checkbox.
                    .padding(.leading, Theme.rowLeadingPadding + (Theme.checkboxDiameter - Theme.pageHeaderDotSize) / 2)
                    .frame(width: Theme.separatorInset, alignment: .leading)
                Text(Page.displayName(title: store.page(tag)?.title, tag: tag))
                    .font(.system(size: Theme.pageHeaderTitleSize, weight: .bold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("page-header-name")
            }
            HStack(spacing: Theme.pageHeaderMetaGap) {
                // A page with no tasks says so in its list; the line keeps its place.
                Text(done == 0 ? "\(tasks.count) open" : "\(tasks.count - done) open · \(done) done")
                    .opacity(tasks.isEmpty ? 0 : 1)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("page-header-meta")
                if goal == nil, !isEditingGoal {
                    Button("Add goal") { controller.beginGoal(for: tag) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                        .accessibilityIdentifier("page-header-add-goal")
                }
            }
            .font(.system(size: Theme.pageHeaderMetaFontSize))
            .padding(.leading, Theme.separatorInset)
            .padding(.top, Theme.pageHeaderMetaTopPadding)
            if isEditingGoal {
                goalField
            } else if let goal {
                goalLine(goal)
            }
            ZStack(alignment: .topLeading) {
                NotesTextView(
                    text: Binding(
                        get: { controller.pageNotesText(for: tag) },
                        set: { controller.pageNotesDraft = $0 }
                    ),
                    takesKeyboardOnAppear: false,
                    onEditingChanged: { editing in
                        if editing { controller.beginPageNotes() } else { controller.endPageNotes() }
                    }
                )
                if controller.pageNotesText(for: tag).isEmpty {
                    Text("Notes")
                        .font(.system(size: Theme.notesFontSize))
                        .foregroundStyle(.tertiary)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: Theme.pageHeaderNotesHeight)
            .padding(.leading, Theme.separatorInset)
            .padding(.trailing, Theme.rowTrailingPadding)
            .padding(.top, Theme.pageHeaderNotesTopPadding)
            .accessibilityIdentifier("page-header-notes")
        }
        .padding(.top, Theme.pageHeaderTopPadding)
        .padding(.bottom, Theme.pageHeaderBottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        // One surface with the list it heads.
        .background(Theme.listBackground)
    }

    // MARK: Goal

    /// The bar, with its pace mark, then `7 of 12` and `on pace` or `2 behind`. Right-click
    /// to change or remove it.
    private func goalLine(_ progress: GoalProgress) -> some View {
        HStack(spacing: Theme.pageHeaderMetaGap) {
            GoalBar(progress: progress)
            Text("\(progress.done) of \(progress.goal.target) · " + goalStanding(progress))
                .font(.system(size: Theme.pageHeaderMetaFontSize))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("page-header-goal")
        }
        .padding(.leading, Theme.separatorInset)
        .padding(.top, Theme.pageHeaderGoalTopPadding)
        .frame(height: Theme.pageHeaderGoalHeight + Theme.pageHeaderGoalTopPadding, alignment: .bottom)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Change Goal…") { controller.beginGoal(for: tag) }
            Button("Remove Goal") { controller.removeGoal(of: tag) }
        }
    }

    /// `on pace`, `2 behind`, or once the period is over `ended`, or `done` when it was met.
    private func goalStanding(_ progress: GoalProgress) -> String {
        if progress.isOver { return progress.done >= progress.goal.target ? "done" : "ended" }
        return progress.behind == 0 ? "on pace" : "\(progress.behind) behind"
    }

    /// The goal field, holding the keyboard: a phrase such as `12 this year`. `Return`
    /// sets it, `Esc` keeps what was there; a phrase that names no goal says what would.
    private var goalField: some View {
        VStack(alignment: .leading, spacing: 2) {
            CaptureTextField(
                text: $controller.goalDraft,
                placeholder: "12 this year, or 10 by Nov 15",
                isFirstResponder: controller.goalEditingTag == tag && store.focus == .capturing && !controller.isEditingPageNotes,
                fontSize: Theme.pageHeaderMetaFontSize + 1,
                onSubmit: { _ in controller.commitGoal() },
                onCancel: { controller.cancelGoal() },
                onFocus: {}
            )
            .frame(width: Theme.pageHeaderGoalFieldWidth, height: Theme.pageHeaderGoalHeight)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: Theme.popoverRowRadius, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.popoverRowRadius, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: Theme.captureBorderWidth)
            )
            .accessibilityIdentifier("page-header-goal-field")
            if let refusal = controller.goalRefusal {
                Text(refusal)
                    .font(.system(size: Theme.pageHeaderMetaFontSize))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.leading, Theme.separatorInset)
        .padding(.top, Theme.pageHeaderGoalTopPadding)
    }
}

/// A goal's progress: the accent fill as far as the page has got, and a mark where the
/// pace says it should be by now.
private struct GoalBar: View {
    let progress: GoalProgress

    var body: some View {
        let width = Theme.pageHeaderGoalBarWidth
        ZStack(alignment: .leading) {
            Capsule().fill(Color.primary.opacity(Theme.pageHeaderGoalTrackOpacity))
            Capsule().fill(Theme.accent).frame(width: width * progress.fraction)
            // Once the period is over there is no pace to keep.
            if !progress.isOver {
                Rectangle()
                    .fill(Color.primary.opacity(Theme.pageHeaderGoalPaceOpacity))
                    .frame(width: Theme.pageHeaderGoalPaceWidth, height: Theme.pageHeaderGoalPaceHeight)
                    .offset(x: max(0, width * progress.paceFraction - Theme.pageHeaderGoalPaceWidth / 2))
            }
        }
        .frame(width: width, height: Theme.pageHeaderGoalBarHeight)
        .frame(height: Theme.pageHeaderGoalPaceHeight)
        // The count beside it says the same.
        .accessibilityHidden(true)
    }

}
