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

    init(store: TaskStore, syncProblem: SyncProblem? = nil, updateLine: UpdateLine? = nil, onUpdate: @escaping () -> Void = {}) {
        self.store = store
        self.syncProblem = syncProblem
        self.updateLine = updateLine
        self.onUpdate = onUpdate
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

    /// Whether the line on show is an update the user can click to install.
    var offersUpdate: Bool {
        !isAway && updateLine?.isActionable == true
    }

    private var isAway: Bool {
        (store.awaySummary?.days ?? 0) > 0
    }

    /// Open tasks in the list on screen, whatever the filter shows. The Study view lists no
    /// task, so it counts none, unless a search shows tasks in its place.
    private var openCount: String {
        if store.destination == .study, !store.isSearching { return "" }
        return "\(plural(store.openCountOnScreen, "task")) open"
    }

    private func plural(_ count: Int, _ noun: String) -> String {
        count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
    }
}
