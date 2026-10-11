import SwiftUI
import TickCore

/// The status bar under the list: a 1 pt top rule over the bar background, 11 pt.
///
/// Status precedence and lifetime follow the footer contract in `docs/PLAN.md`.
struct FooterView: View {
    let store: TaskStore
    let syncProblem: SyncProblem?

    init(store: TaskStore, syncProblem: SyncProblem? = nil) {
        self.store = store
        self.syncProblem = syncProblem
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Theme.footerRuleColor)
                .frame(height: Theme.footerRuleHeight)

            HStack(spacing: 0) {
                Text(status)
                    .lineLimit(1)
                    .truncationMode(.tail)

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

    /// Empty while all is well. After an absence, the work that moved without the user,
    /// until their first interaction; otherwise what is wrong with sync, until it is not.
    var status: String {
        if let away = store.awaySummary, away.days > 0 {
            return "Away \(plural(away.days, "day")) · \(away.carried) carried"
        }
        return syncProblem?.message ?? ""
    }

    private var openCount: String {
        let open = store.tasks.filter { !$0.isCompleted }.count
        return "\(plural(open, "task")) open"
    }

    private func plural(_ count: Int, _ noun: String) -> String {
        count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
    }
}
