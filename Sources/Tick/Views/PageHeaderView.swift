import SwiftUI
import TickCore

/// A page's header, above its list: the page's dot and its name, and nothing else. The
/// sidebar counts what is open, and the list below shows it.
///
/// It sits outside the list's scroll view, so rows stay 34 pt.
struct PageHeaderView: View {
    let store: TaskStore
    let tag: String

    var body: some View {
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
            Spacer(minLength: Theme.rowTrailingPadding)
        }
        .padding(.top, Theme.pageHeaderTopPadding)
        .padding(.bottom, Theme.pageHeaderBottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        // One surface with the list it heads.
        .background(Theme.listBackground)
    }
}
