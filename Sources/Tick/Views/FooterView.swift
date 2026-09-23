import SwiftUI
import TickCore

/// The status bar under the list: a 1 pt top rule over the bar background, 11 pt.
///
/// It carries the two things the day boundary has to say and nothing else. `N done
/// yesterday` shows through the following morning; after a long absence
/// `Away N days · M carried` takes its place until the first interaction clears it.
/// Never a modal, never a notification.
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

    /// The away summary wins while it is showing, because it is the rarer and more
    /// surprising fact: the user has been gone and work moved without them.
    private var status: String {
        if let away = store.awaySummary, away.days > 0 {
            return "Away \(plural(away.days, "day")) · \(away.carried) carried"
        }
        let done = store.doneYesterdayCount
        guard done > 0 else { return "" }
        return "\(done) done yesterday"
    }

    private var openCount: String {
        let open = store.tasks.filter { !$0.isCompleted }.count
        return "\(plural(open, "task")) open"
    }

    private func plural(_ count: Int, _ noun: String) -> String {
        count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
    }
}
