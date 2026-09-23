import AppKit
import SwiftUI
import TickCore

// MARK: - Metrics
//
// `Theme` is owned by the list agent; at merge each constant here becomes a `Theme.`
// reference and this enum goes away.

private enum ShellMetrics {
    static let minimumWidth: CGFloat = 420
    static let minimumHeight: CGFloat = 640
    static let footerHeight: CGFloat = 26
    static let footerSize: CGFloat = 11
    static let hairlineOpacity: Double = 0.055
    static let frameAutosaveName = "TickMainWindow"
}

// MARK: - The window

/// The window: capture bar on top, the one list in the middle, footer at the bottom.
///
/// This view is also the app's key surface. Every key that is not a menu key equivalent
/// arrives here, is turned into a ``KeyChord`` and handed to ``KeyRouter`` through
/// ``AppController/handle(_:)``. Nothing else in the app reads raw key presses, which is
/// what keeps the focus machine authoritative.
struct RootView: View {
    let controller: AppController

    /// SwiftUI focus for the list. The focus machine decides its value; it never decides
    /// the focus machine's.
    @FocusState private var listHasKeyboard: Bool

    private var store: TaskStore { controller.store }

    var body: some View {
        VStack(spacing: 0) {
            CaptureBar(controller: controller)
            hairline
            list
            hairline
            footer
        }
        .frame(minWidth: ShellMetrics.minimumWidth, minHeight: ShellMetrics.minimumHeight)
        .background(WindowConfigurator(
            autosaveName: ShellMetrics.frameAutosaveName,
            minSize: CGSize(width: ShellMetrics.minimumWidth, height: ShellMetrics.minimumHeight)
        ))
        .focusable()
        .focusEffectDisabled()
        .focused($listHasKeyboard)
        .onKeyPress(phases: .down) { press in
            controller.handle(KeyChord(press)) ? .handled : .ignored
        }
        .onChange(of: store.focus, initial: true) { _, mode in
            listHasKeyboard = (mode == .browsing)
        }
        .task {
            AppEnvironment.shared.start()
        }
    }

    // MARK: List

    // INTEGRATION POINT.
    //
    // `TaskListView` is owned by the list agent, per the view contract:
    //
    //     TaskListView(store:selection:focus:onRequestDatePopover:)
    //
    // It does not exist in this worktree, so `PlaceholderList` below stands in with
    // exactly those four parameters. Merging the two slices is this one call site.
    private var list: some View {
        PlaceholderList(
            store: store,
            selection: Binding(
                get: { store.selectedTaskID },
                set: { store.selectedTaskID = $0 }
            ),
            focus: Binding(
                get: { store.focus },
                set: { store.focus = $0 }
            ),
            onRequestDatePopover: { controller.requestDatePopover(for: $0) }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .popover(isPresented: isDatePopoverPresented, attachmentAnchor: .rect(.bounds), arrowEdge: .trailing) {
            DatePopover(controller: controller)
                .id(controller.datePopoverTaskID)
        }
    }

    private var isDatePopoverPresented: Binding<Bool> {
        Binding(
            get: { controller.datePopoverTaskID != nil },
            set: { presented in if !presented { controller.datePopoverTaskID = nil } }
        )
    }

    // MARK: Chrome

    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(ShellMetrics.hairlineOpacity))
            .frame(height: 1)
    }

    /// A 1 pt top rule over the bar background, 11 pt text.
    private var footer: some View {
        HStack(spacing: 6) {
            Text(footerText)
                .font(.system(size: ShellMetrics.footerSize))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: ShellMetrics.footerHeight)
        .background(.bar)
    }

    /// `Away N days · M carried` outranks the done count, and both outrank the open count.
    private var footerText: String {
        if let away = store.awaySummary {
            return "Away \(plural(away.days, "day")) · \(away.carried) carried"
        }
        if store.doneYesterdayCount > 0 {
            return "\(plural(store.doneYesterdayCount, "task")) done yesterday"
        }
        let open = store.tasks.filter { !$0.isCompleted }.count
        return open == 0 ? "Nothing open" : "\(plural(open, "task")) open"
    }

    private func plural(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }
}

// MARK: - Placeholder list

/// Stands in for `TaskListView` until the list slice merges.
///
/// It honours the view contract exactly - same four parameters, same meanings - so the
/// integration is a rename at one call site and nothing else.
private struct PlaceholderList: View {
    let store: TaskStore
    @Binding var selection: UUID?
    @Binding var focus: FocusMode
    var onRequestDatePopover: (UUID) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(store.visibleSections()) { section in
                        header(section)
                        ForEach(store.tasks(in: section)) { task in
                            row(task)
                                .id(task.id)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .onChange(of: selection) { _, id in
                guard let id else { return }
                withAnimation(.snappy(duration: 0.22)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    /// `Section` is ambiguous in any file that imports both SwiftUI and TickCore, so the
    /// model type is always spelled in full here.
    private func header(_ section: TickCore.Section) -> some View {
        HStack(spacing: 6) {
            Text(section.title.uppercased())
                .font(.system(size: 11, weight: .bold))
                .tracking(1.1)
            Text("\(store.count(in: section))")
                .font(.system(size: 11))
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.top, 16)
        .padding(.bottom, 6)
    }

    private func row(_ task: Task) -> some View {
        HStack(spacing: 8) {
            Image(systemName: task.isCompleted ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 15))
                .foregroundStyle(task.isCompleted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(HierarchicalShapeStyle.tertiary))
                .onTapGesture { store.toggleComplete(task.id) }

            Text(task.title)
                .font(.system(size: 13))
                .strikethrough(task.isCompleted)
                .foregroundStyle(task.isCompleted ? AnyShapeStyle(HierarchicalShapeStyle.tertiary) : AnyShapeStyle(HierarchicalShapeStyle.primary))
                .lineLimit(1)

            Spacer(minLength: 0)

            Button {
                onRequestDatePopover(task.id)
            } label: {
                Text(dateText(task))
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(store.isPastDue(task) ? AnyShapeStyle(Color.red) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
                    .frame(width: 76, alignment: .trailing)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(selection == task.id ? Color.accentColor.opacity(0.09) : .clear)
                .padding(.horizontal, 6)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selection = task.id
            focus = .browsing
        }
    }

    private func dateText(_ task: Task) -> String {
        guard let dueAt = task.dueAt else { return "—" }
        return InputDateFormatting.resolved(
            ResolvedDate(date: dueAt, hasTime: task.dueHasTime),
            now: store.now,
            calendar: store.calendar
        )
    }
}

// MARK: - Window plumbing

/// Gives the SwiftUI window its minimum size and its frame autosave name, so the window
/// comes back where the user left it across launches.
private struct WindowConfigurator: NSViewRepresentable {
    let autosaveName: String
    let minSize: CGSize

    func makeNSView(context: Context) -> NSView {
        let view = ConfiguringView()
        view.configure = { window in
            window.minSize = minSize
            // AppKit restores the saved frame the moment the name is set.
            if window.frameAutosaveName != autosaveName {
                window.setFrameAutosaveName(autosaveName)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    /// `viewDidMoveToWindow` is the one hook that fires exactly when the window exists,
    /// which avoids dispatching onto the main queue and the Sendable problem that brings.
    private final class ConfiguringView: NSView {
        var configure: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            configure?(window)
        }
    }
}
