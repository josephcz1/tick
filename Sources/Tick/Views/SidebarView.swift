import AppKit
import SwiftUI
import TickCore

/// The sidebar: Today with its open count, Upcoming, then every page, a New Page row, and
/// the sync status line at the bottom.
///
/// It never takes the keyboard: lists are reached with the mouse and `Cmd-1` / `Cmd-2`,
/// so the list keeps every key the focus machine routes.
struct SidebarView: View {
    let controller: AppController

    private var store: TaskStore { controller.store }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: Theme.sidebarRowSpacing) {
                    row(.today, title: "Today", symbol: "sun.max", count: store.openTodayCount)
                    row(.upcoming, title: "Upcoming", symbol: "calendar", count: nil)
                    pages
                }
                .padding(.horizontal, Theme.sidebarInsetX)
                .padding(.top, Theme.sidebarTopPadding)
                .padding(.bottom, Theme.sidebarInsetX)
            }
            .scrollIndicators(.never)
            if let problem = controller.syncProblem {
                Text(problem.message)
                    .font(.system(size: Theme.footerFontSize))
                    .foregroundStyle(Theme.footerTextColor)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Theme.sidebarInsetX + Theme.sidebarRowPaddingX)
                    .padding(.bottom, Theme.sidebarSyncBottomPadding)
                    .accessibilityIdentifier("sidebar-sync-status")
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background { SidebarMaterial() }
    }

    // MARK: Pages

    @ViewBuilder
    private var pages: some View {
        let listed = store.sidebarPages()
        Text("Pages")
            .font(.system(size: Theme.sidebarGroupFontSize, weight: .semibold))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, Theme.sidebarRowPaddingX)
            .padding(.top, Theme.sidebarGroupTopPadding)
            .padding(.bottom, Theme.sidebarGroupBottomPadding)
            .accessibilityAddTraits(.isHeader)
        ForEach(listed) { page in
            pageRow(page)
        }
        newPageRow
    }

    private func pageRow(_ page: SidebarPage) -> some View {
        SidebarRow(
            isSelected: store.destination == .page(page.tag),
            isEnabled: controller.canPerform(.show(.page(page.tag))),
            action: { controller.perform(.show(.page(page.tag))) },
            leading: {
                Circle()
                    .fill(Theme.tagColor(slot: store.tagColors.slot(for: page.tag)))
                    .frame(width: Theme.sidebarDotSize, height: Theme.sidebarDotSize)
                    .frame(width: Theme.sidebarIconSize)
            },
            title: page.displayName,
            count: page.openCount > 0 ? "\(page.openCount)" : nil
        )
    }

    private var newPageRow: some View {
        SidebarRow(
            isSelected: false,
            isEnabled: false,
            isQuiet: true,
            action: {},
            leading: {
                Image(systemName: "plus")
                    .font(.system(size: Theme.sidebarIconSize - 3, weight: .medium))
                    .frame(width: Theme.sidebarIconSize)
            },
            title: "New Page",
            count: nil
        )
    }

    // MARK: Today and Upcoming

    private func row(_ destination: Destination, title: String, symbol: String, count: Int?) -> some View {
        SidebarRow(
            isSelected: store.destination == destination,
            isEnabled: controller.canPerform(.show(destination)) || store.destination == destination,
            action: { controller.perform(.show(destination)) },
            leading: {
                Image(systemName: symbol)
                    .font(.system(size: Theme.sidebarIconSize - 1))
                    .foregroundStyle(Theme.accent)
                    .frame(width: Theme.sidebarIconSize)
            },
            title: title,
            count: count.flatMap { $0 > 0 ? "\($0)" : nil }
        )
    }
}

/// One sidebar row: an icon or dot, a title, and a count at the trailing edge.
private struct SidebarRow<Leading: View>: View {
    let isSelected: Bool
    let isEnabled: Bool
    var isQuiet = false
    let action: () -> Void
    @ViewBuilder let leading: () -> Leading
    let title: String
    let count: String?

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.sidebarIconGap) {
                leading()
                Text(title)
                    .font(.system(size: Theme.rowTitleSize, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isQuiet ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if let count {
                    Text(count)
                        .font(.system(size: Theme.sidebarCountFontSize))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, Theme.sidebarRowPaddingX)
            .frame(height: Theme.sidebarRowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.sidebarRowRadius, style: .continuous)
                    .fill(Color.primary.opacity(fillOpacity))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Never a key view, even with Full Keyboard Access: the list keeps every key.
        .focusable(false)
        .focusEffectDisabled()
        .disabled(!isEnabled)
        .opacity(isEnabled || isSelected || isQuiet ? 1 : Theme.sidebarDisabledOpacity)
        .onHover { isHovered = $0 && isEnabled }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var fillOpacity: Double {
        if isSelected { return Theme.sidebarSelectionOpacity }
        return isHovered ? Theme.sidebarHoverOpacity : 0
    }
}

/// The system's own sidebar material, as Mail and Notes use it.
private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
