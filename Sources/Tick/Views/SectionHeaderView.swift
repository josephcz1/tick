import SwiftUI
import TickCore

/// A floating section header: 16 pt of air above, 6 pt below, 11 pt bold uppercase at
/// 0.1 em tracking in the secondary colour, with the resolved date and a count.
///
/// Grouped by tag, a tag's header is the tag in its own colour instead, so the group
/// reads as the same thing as the tag's pill and its row labels.
///
/// Its height is fixed at ``Theme/sectionHeaderHeight`` so the list's geometry stays
/// computable without measuring anything - which is what lets a drag snapshot the whole
/// layout at gesture start.
struct SectionHeaderView: View {
    let title: String

    /// The title's colour, or `nil` for the usual secondary grey.
    let tint: Color?

    let resolvedDate: String?
    let count: Int
    let isCollapsible: Bool
    let isCollapsed: Bool
    let onToggleCollapse: () -> Void

    /// When set, a quiet `Clear` button sits left of the count. Only Done has one.
    let onClear: (() -> Void)?

    @State private var isHoveringClear = false

    init(
        title: String,
        tint: Color? = nil,
        resolvedDate: String?,
        count: Int,
        isCollapsible: Bool,
        isCollapsed: Bool,
        onToggleCollapse: @escaping () -> Void,
        onClear: (() -> Void)? = nil
    ) {
        self.title = title
        self.tint = tint
        self.resolvedDate = resolvedDate
        self.count = count
        self.isCollapsible = isCollapsible
        self.isCollapsed = isCollapsed
        self.onToggleCollapse = onToggleCollapse
        self.onClear = onClear
    }

    var body: some View {
        HStack(spacing: 0) {
            // The chevron lives in the gutter, so the title keeps the same x as the row
            // titles below it whether or not the section can collapse.
            chevron
                .frame(width: Theme.sectionHeaderGutter, alignment: .leading)

            Text(title.uppercased())
                .font(.system(size: Theme.sectionHeaderFontSize, weight: .bold))
                .tracking(Theme.sectionHeaderTracking)
                .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                // A long tag name truncates rather than wrapping the fixed-height header;
                // a day's title never needs to, and wins over its date for the room.
                .lineLimit(1)
                .layoutPriority(1)

            if let resolvedDate {
                Text(resolvedDate)
                    .font(.system(size: Theme.sectionHeaderFontSize))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .padding(.leading, Theme.carryTrailingGap)
                    .lineLimit(1)
            }

            Spacer(minLength: Theme.carryTrailingGap)

            if let onClear {
                // A plain button, so clicking it never also toggles the collapse below.
                // Colour is reserved, so hover lifts it from tertiary to secondary instead.
                Button("Clear", action: onClear)
                    .buttonStyle(.plain)
                    .font(.system(size: Theme.sectionHeaderFontSize, weight: .medium))
                    .foregroundStyle(isHoveringClear ? .secondary : .tertiary)
                    .onHover { isHoveringClear = $0 }
                    .help("Delete every task in Done")
            }

            // Right-aligned in a date-column-wide box, so counts line up with dates.
            // An empty section says nothing rather than "0".
            Text(count > 0 ? count.formatted(.number) : "")
                .font(.system(size: Theme.sectionHeaderFontSize))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .frame(width: Theme.dateColumnWidth, alignment: .trailing)
        }
        .padding(.leading, Theme.rowLeadingPadding)
        .padding(.trailing, Theme.rowTrailingPadding)
        .frame(height: Theme.sectionHeaderContentHeight)
        .padding(.top, Theme.sectionHeaderTopPadding)
        .padding(.bottom, Theme.sectionHeaderBottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Opaque: the header floats, so rows scroll underneath it.
        .background(Theme.listBackground)
        .contentShape(Rectangle())
        .onTapGesture {
            guard isCollapsible else { return }
            onToggleCollapse()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCollapsible ? .isButton : [])
    }

    @ViewBuilder
    private var chevron: some View {
        if isCollapsible {
            Image(systemName: "chevron.right")
                .font(.system(size: Theme.sectionHeaderChevronSize, weight: .bold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                .animation(Theme.selectionAnimation, value: isCollapsed)
        } else {
            Color.clear.frame(width: 0, height: 0)
        }
    }
}
