import SwiftUI
import TickCore

/// The status bar under the list: a 1 pt top rule over the bar background, 11 pt.
///
/// Status precedence and lifetime follow the footer contract in `docs/PLAN.md`.
struct FooterView: View {
    let store: TaskStore
    let syncProblem: SyncProblem?
    let updateLine: UpdateLine?
    let onUpdate: () -> Void
    let onOpenPage: (String) -> Void

    init(store: TaskStore, syncProblem: SyncProblem? = nil, updateLine: UpdateLine? = nil, onUpdate: @escaping () -> Void = {},
         onOpenPage: @escaping (String) -> Void = { _ in }) {
        self.store = store
        self.syncProblem = syncProblem
        self.updateLine = updateLine
        self.onUpdate = onUpdate
        self.onOpenPage = onOpenPage
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Theme.footerRuleColor)
                .frame(height: Theme.footerRuleHeight)

            HStack(spacing: 0) {
                if offersUpdate {
                    // The same quiet line, made clickable: no colour, no underline.
                    Button(action: onUpdate) { statusText }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .help("Install the new Tick and relaunch")
                        .accessibilityIdentifier("update-tick")
                } else if status.isEmpty, let goal = goalLine {
                    // The same quiet line, made clickable: it opens the page.
                    Button { onOpenPage(goal.tag) } label: {
                        Text(goal.text).lineLimit(1).truncationMode(.tail)
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .help("Open the page")
                    .accessibilityIdentifier("footer-goal")
                } else {
                    statusText
                }

                Spacer(minLength: Theme.footerPaddingX)

                Text(openCount)
                    .monospacedDigit()
            }
            .font(.system(size: Theme.footerFontSize))
            .foregroundStyle(Theme.footerTextColor)
            .padding(.horizontal, Theme.footerPaddingX)
            .frame(height: Theme.footerHeight)
            .frame(maxWidth: .infinity)
        }
        .background(.bar)
        .animation(Theme.rollAnimation, value: status)
    }

    private var statusText: some View {
        Text(status)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    /// Empty while all is well. After an absence, the work that moved without the user,
    /// until their first interaction; then a new Tick ready to install, since installing
    /// it often fixes a sync problem; then what is wrong with sync, until it is not.
    var status: String {
        if isAway, let away = store.awaySummary {
            return "Away \(plural(away.days, "day")) · \(away.carried) carried"
        }
        return updateLine?.message ?? syncProblem?.message ?? ""
    }

    /// In the Today view, with nothing else to say: the goal furthest behind pace, as
    /// `Reading 7/12 · 2 behind`. Nothing when no goal is behind.
    var goalLine: (tag: String, text: String)? {
        guard store.destination == .today, !store.isSearching, let behind = store.goalFurthestBehind() else { return nil }
        let name = Page.displayName(title: store.page(behind.tag)?.title, tag: behind.tag)
        let progress = behind.progress
        return (behind.tag, "\(name) \(progress.done)/\(progress.goal.target) · \(progress.behind) behind")
    }

    /// Whether the line on show is an update the user can click to install.
    var offersUpdate: Bool {
        !isAway && updateLine?.isActionable == true
    }

    private var isAway: Bool {
        (store.awaySummary?.days ?? 0) > 0
    }

    /// Open tasks in the list on screen, whatever the filter shows.
    private var openCount: String {
        "\(plural(store.openCountOnScreen, "task")) open"
    }

    private func plural(_ count: Int, _ noun: String) -> String {
        count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
    }
}
