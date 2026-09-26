import SwiftUI
import TickCore

/// The status bar under the list: a 1 pt top rule over the bar background, 11 pt.
///
/// Status precedence and lifetime follow the footer contract in `docs/PLAN.md`.
struct FooterView: View {
    let store: TaskStore

    init(store: TaskStore) {
        self.store = store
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
            .foregroundStyle(.secondary)
            .padding(.horizontal, Theme.footerPaddingX)
            .frame(height: Theme.footerHeight)
            .frame(maxWidth: .infinity)
        }
        .background(.bar)
        .animation(Theme.rollAnimation, value: status)
    }

    /// Empty unless the user has been away: then, the work that moved without them.
    private var status: String {
        guard let away = store.awaySummary, away.days > 0 else { return "" }
        return "Away \(plural(away.days, "day")) · \(away.carried) carried"
    }

    private var openCount: String {
        let open = store.tasks.filter { !$0.isCompleted }.count
        return "\(plural(open, "task")) open"
    }

    private func plural(_ count: Int, _ noun: String) -> String {
        count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
    }
}
