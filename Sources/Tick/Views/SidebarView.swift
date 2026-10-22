import AppKit
import SwiftUI
import TickCore

/// The sidebar: Today with its open count, Upcoming, then every page, a New Page row, and
/// the sync status line at the bottom.
///
/// It takes the keyboard only for the name field New Page and Rename open: lists are
/// reached with the mouse and `Cmd-1` through `Cmd-9`, so the list keeps every key the
/// focus machine routes.
struct SidebarView: View {
    @Bindable var controller: AppController

    private var store: TaskStore { controller.store }

    @State private var flagsMonitor: Any?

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
        .onAppear {
            flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [controller] event in
                controller.isCommandHeld = event.modifierFlags.contains(.command)
                return event
            }
        }
        .onDisappear {
            if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
            flagsMonitor = nil
        }
        // `Cmd-Tab` lets go of Command in another app, where the monitor cannot see it.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            controller.isCommandHeld = false
        }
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
        let numbers = Dictionary(uniqueKeysWithValues: controller.numberedPages.enumerated().map { ($1, $0 + 3) })
        let goals = store.goalProgress()
        ForEach(listed) { page in
            if controller.pageNaming == .rename(page.tag) {
                nameField(dot: page.tag)
            } else {
                pageRow(page, number: numbers[page.tag], goal: goals[page.tag])
            }
        }
        if controller.pageNaming == .new {
            nameField(dot: nil)
        } else {
            newPageRow
        }
    }

    private func pageDot(_ tag: String?) -> some View {
        Circle()
            .fill(tag.map { Theme.tagColor(slot: store.tagColors.slot(for: $0)) } ?? Color.secondary.opacity(0.4))
            .frame(width: Theme.sidebarDotSize, height: Theme.sidebarDotSize)
            .frame(width: Theme.sidebarIconSize)
    }

    private func pageRow(_ page: SidebarPage, number: Int?, goal: GoalProgress?) -> some View {
        // While Command is held a numbered page shows its key, so a new #tag never moves one.
        // A page with a goal counts toward it, `7/12`, rather than what is open.
        let count = controller.isCommandHeld ? number.map { "⌘\($0)" }
            : goal.map { "\($0.done)/\($0.goal.target)" } ?? (page.openCount > 0 ? "\(page.openCount)" : nil)
        let countLabel = goal.map { "\($0.done) of \($0.goal.target) toward the goal" }
        return SidebarRow(
            isSelected: store.destination == .page(page.tag),
            isEnabled: controller.canPerform(.show(.page(page.tag))),
            action: { controller.perform(.show(.page(page.tag))) },
            leading: { pageDot(page.tag) },
            title: page.displayName,
            count: count,
            countLabel: countLabel
        )
        // A page's timeframe shows when the pointer rests on its row.
        .help(store.page(page.tag)?.timeframe?.shownLabel(at: store.now) ?? "")
        .contextMenu {
            Button("Rename…") { controller.beginRenamingPage(page.tag) }
            Divider()
            Button("Delete Page…", role: .destructive) { controller.requestDeletePage(page.tag) }
        }
    }

    private var newPageRow: some View {
        SidebarRow(
            isSelected: false,
            isEnabled: controller.canPerform(.newPage),
            isQuiet: true,
            action: { controller.perform(.newPage) },
            leading: {
                // As quiet as its title.
                Image(systemName: "plus")
                    .font(.system(size: Theme.sidebarIconSize - 3, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .frame(width: Theme.sidebarIconSize)
            },
            title: "New Page",
            count: nil
        )
    }

    /// The name field, in place of the row it names: a page's, or New Page's. `Return`
    /// keeps the name; `Esc`, a click on a row, a list or the capture field, or any
    /// command keeps nothing; a name no page can have says why under the field.
    private func nameField(dot tag: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: Theme.sidebarIconGap) {
                pageDot(tag)
                CaptureTextField(
                    text: $controller.pageNameDraft,
                    placeholder: "Page name",
                    isFirstResponder: controller.pageNaming != nil && controller.headerField == nil && store.focus == .capturing
                        && !controller.isEditingPageNotes,
                    fontSize: Theme.rowTitleSize,
                    onSubmit: { _ in controller.commitPageName() },
                    onCancel: { controller.cancelPageName() },
                    onFocus: {}
                )
                .frame(height: Theme.sidebarRowHeight - 8)
                .accessibilityIdentifier("sidebar-page-name")
            }
            .padding(.horizontal, Theme.sidebarRowPaddingX)
            .frame(height: Theme.sidebarRowHeight)
            .background(
                RoundedRectangle(cornerRadius: Theme.sidebarRowRadius, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.sidebarRowRadius, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: Theme.captureBorderWidth)
            )
            if let refusal = controller.pageNameRefusal {
                Text(refusal)
                    .font(.system(size: Theme.sidebarCountFontSize))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Theme.sidebarRowPaddingX)
            }
        }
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
    /// What VoiceOver reads for the count, when the digits alone would not say it.
    var countLabel: String?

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
                        .accessibilityLabel(countLabel ?? count)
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
