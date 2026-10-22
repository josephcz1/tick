import SwiftUI
import TickCore

/// A page's header, above its list: the page's dot and name with its timeframe, how many
/// of its tasks are open and done, its goal, and its notes box; a menu on the right sets
/// the goal and the timeframe and makes it an ideas page.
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
        let page = store.page(tag)
        let ideas = page?.isIdeas == true ? tasks.lazy.filter { store.isIdea($0, inPage: tag) }.count : 0
        let goal = store.goalProgress(of: tag)
        let field = controller.headerField?.tag == tag ? controller.headerField?.kind : nil
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Circle()
                    .fill(Theme.tagColor(slot: store.tagColors.slot(for: tag)))
                    .frame(width: Theme.pageHeaderDotSize, height: Theme.pageHeaderDotSize)
                    // Centred on a row's checkbox.
                    .padding(.leading, Theme.rowLeadingPadding + (Theme.checkboxDiameter - Theme.pageHeaderDotSize) / 2)
                    .frame(width: Theme.separatorInset, alignment: .leading)
                Text(Page.displayName(title: page?.title, tag: tag))
                    .font(.system(size: Theme.pageHeaderTitleSize, weight: .bold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                    .accessibilityIdentifier("page-header-name")
                if let timeframe = page?.timeframe, field != .timeframe {
                    // The chip keeps its size; a long name is what gives way.
                    timeframeChip(timeframe)
                        .fixedSize()
                        .padding(.leading, Theme.pageHeaderMetaGap)
                }
                Spacer(minLength: Theme.pageHeaderMetaGap)
                headerMenu(page: page, hasGoal: goal != nil)
                    .padding(.trailing, Theme.rowTrailingPadding)
            }
            let offersGoal = goal == nil && field != .goal
            let offersTimeframe = page?.timeframe == nil && field != .timeframe
            HStack(spacing: Theme.pageHeaderMetaGap) {
                // A page with no tasks says so in its list. The count is left out then, so
                // "Add goal" starts the line, or kept hidden to hold the line's place.
                if !tasks.isEmpty || !(offersGoal || offersTimeframe) {
                    Text(Self.meta(open: tasks.count - done - ideas, done: done, ideas: ideas))
                        .opacity(tasks.isEmpty ? 0 : 1)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("page-header-meta")
                }
                if offersGoal {
                    Button("Add goal") { controller.beginHeaderField(.goal, for: tag) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                        .accessibilityIdentifier("page-header-add-goal")
                }
                if offersTimeframe {
                    Button("Add timeframe") { controller.beginHeaderField(.timeframe, for: tag) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                        .accessibilityIdentifier("page-header-add-timeframe")
                }
            }
            .font(.system(size: Theme.pageHeaderMetaFontSize))
            .padding(.leading, Theme.separatorInset)
            .padding(.top, Theme.pageHeaderMetaTopPadding)
            if let field {
                headerFieldView(field)
            }
            if let goal, field != .goal {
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

    /// The meta line's counts: `3 open · 2 done`, or in an ideas page `4 ideas · 1 open`.
    static func meta(open: Int, done: Int, ideas: Int) -> String {
        var parts: [String] = []
        if ideas > 0 { parts.append(ideas == 1 ? "1 idea" : "\(ideas) ideas") }
        if open > 0 || ideas == 0 { parts.append("\(open) open") }
        if done > 0 { parts.append("\(done) done") }
        return parts.joined(separator: " · ")
    }

    // MARK: Timeframe and menu

    /// The timeframe, `Summer 2027`, in a quiet chip after the name, dimmer and saying
    /// `ended` once it is over. Right-click to change or remove it. It moves nothing.
    private func timeframeChip(_ timeframe: Timeframe) -> some View {
        let isOver = store.now >= timeframe.end
        return Text(timeframe.shownLabel(at: store.now))
            .font(.system(size: Theme.pageHeaderMetaFontSize, weight: .medium))
            .foregroundStyle(isOver ? .tertiary : .secondary)
            .lineLimit(1)
            .padding(.horizontal, Theme.pageHeaderChipPaddingX)
            .padding(.vertical, Theme.pageHeaderChipPaddingY)
            .background(
                Capsule().fill(Color.primary.opacity(Theme.pageHeaderChipFillOpacity))
            )
            .contextMenu {
                Button("Change Timeframe…") { controller.beginHeaderField(.timeframe, for: tag) }
                Button("Remove Timeframe") { controller.removeTimeframe(of: tag) }
            }
            .help("The timeframe this page is for. It moves nothing.")
            .accessibilityLabel("Timeframe: \(timeframe.shownLabel(at: store.now))")
            .accessibilityIdentifier("page-header-timeframe")
    }

    /// The header's menu: the goal, the timeframe, and whether it is an ideas page.
    private func headerMenu(page: Page?, hasGoal: Bool) -> some View {
        Menu {
            Button(hasGoal ? "Change Goal…" : "Set Goal…") { controller.beginHeaderField(.goal, for: tag) }
            if hasGoal { Button("Remove Goal") { controller.removeGoal(of: tag) } }
            Divider()
            Button(page?.timeframe == nil ? "Set Timeframe…" : "Change Timeframe…") {
                controller.beginHeaderField(.timeframe, for: tag)
            }
            if page?.timeframe != nil { Button("Remove Timeframe") { controller.removeTimeframe(of: tag) } }
            Divider()
            Button(page?.isIdeas == true ? "Use as Task List" : "Use as Ideas Page") {
                controller.perform(.toggleIdeasPage)
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: Theme.pageHeaderMenuIconSize))
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Goal, timeframe and ideas")
        .accessibilityLabel("Page options")
        .accessibilityIdentifier("page-header-menu")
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
            Button("Change Goal…") { controller.beginHeaderField(.goal, for: tag) }
            Button("Remove Goal") { controller.removeGoal(of: tag) }
        }
    }

    /// `on pace`, `2 behind`, or once the period is over `ended`, or `done` when it was met.
    private func goalStanding(_ progress: GoalProgress) -> String {
        if progress.isOver { return progress.done >= progress.goal.target ? "done" : "ended" }
        return progress.behind == 0 ? "on pace" : "\(progress.behind) behind"
    }

    /// The header's field, holding the keyboard: a goal such as `12 this year`, or a
    /// timeframe such as `next summer`. `Return` sets it, `Esc` keeps what was there; a
    /// phrase that names neither says what would.
    private func headerFieldView(_ kind: AppController.HeaderFieldKind) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            CaptureTextField(
                text: $controller.headerDraft,
                placeholder: kind == .goal ? "12 this year, or 10 by Nov 15" : "next summer, or by December",
                isFirstResponder: controller.headerField?.tag == tag && store.focus == .capturing && !controller.isEditingPageNotes,
                fontSize: Theme.pageHeaderMetaFontSize + 1,
                onSubmit: { _ in controller.commitHeaderField() },
                onCancel: { controller.cancelHeaderField() },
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
            .accessibilityIdentifier(kind == .goal ? "page-header-goal-field" : "page-header-timeframe-field")
            if let refusal = controller.headerRefusal {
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
                // Where the fill has reached it, the mark is a notch in the background's
                // colour, which reads on the accent where a dark mark would not.
                Rectangle()
                    .fill(progress.fraction >= progress.paceFraction
                          ? AnyShapeStyle(Theme.listBackground)
                          : AnyShapeStyle(Color.primary.opacity(Theme.pageHeaderGoalPaceOpacity)))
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
