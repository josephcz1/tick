import AppKit
import SwiftUI
import TickCore

// MARK: - Metrics

/// The one shell constant the visual spec does not own: where AppKit saves the frame.
private let frameAutosaveName = "TickMainWindow"

// MARK: - The window

/// The window: capture bar on top, the one list in the middle, footer at the bottom.
///
/// This view is also the app's key surface. Every key that is not a menu key equivalent
/// arrives here, is turned into a ``KeyChord`` and handed to ``KeyRouter`` through
/// ``AppController/handle(_:)``. Nothing else in the app reads raw key presses, which is
/// what keeps the focus machine authoritative.
struct RootView: View {
    let controller: AppController

    /// Handed to ``AppEnvironment/openMainWindow`` so Quick Capture can bring the window
    /// back from outside any scene.
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        RootContent(controller: controller)
            .background(WindowConfigurator(
                autosaveName: frameAutosaveName,
                minSize: CGSize(width: Theme.windowMinWidth(sidebar: controller.isSidebarVisible), height: Theme.windowMinHeight)
            ))
            .task {
                AppEnvironment.shared.start()
            }
            // Instrumentation limits are documented in `docs/performance-contract.md`.
            .onAppear {
                AppEnvironment.shared.didPaintFirstFrame()
                AppEnvironment.shared.openMainWindow = { [openWindow] in
                    openWindow(id: AppEnvironment.mainWindowID)
                }
            }
    }
}

/// Everything the window shows, for any controller: what ``RootView`` wraps in the app's
/// own lifecycle.
///
/// Kept apart so a test can mount the production window contents over an environment of
/// its own, without touching ``AppEnvironment/shared``, which opens the real database.
/// The UI evidence tests render exactly this view.
struct RootContent: View {
    let controller: AppController

    /// SwiftUI focus for the list. The focus machine decides its value; it never decides
    /// the focus machine's.
    @FocusState private var listHasKeyboard: Bool

    private var store: TaskStore { controller.store }

    var body: some View {
        HStack(spacing: 0) {
            if controller.isSidebarVisible {
                SidebarView(controller: controller)
                    .frame(width: Theme.sidebarWidth)
                    .disabled(!controller.acceptsInput)
                Rectangle()
                    .fill(Theme.footerRuleColor)
                    .frame(width: Theme.sidebarRuleWidth)
            }
            main
        }
        .shortcutSheet(controller)
        .frame(minWidth: Theme.windowMinWidth(sidebar: controller.isSidebarVisible), minHeight: Theme.windowMinHeight)
        .focusable()
        .focusEffectDisabled()
        .focused($listHasKeyboard)
        .onKeyPress(phases: .down) { press in
            controller.handle(KeyChord(press)) ? .handled : .ignored
        }
        .onChange(of: store.focus, initial: true) { _, mode in
            listHasKeyboard = (mode == .browsing)
        }
        // A popover of the window's own, the clock's class picker, gives the keyboard back
        // as it closes, though the focus machine never left browsing.
        .onChange(of: controller.listKeyboardRequests) { _, _ in
            if store.focus == .browsing { listHasKeyboard = true }
        }
        // A capture bar that goes away while it holds the keyboard, as when the Study view
        // is shown with the field holding it, hands it to the list, so `Return` and `Space`
        // reach the card.
        .onChange(of: controller.isCaptureBarHidden, initial: true) { _, hidden in
            if hidden { controller.leaveTheHiddenCaptureBar() }
        }
        .sheet(isPresented: Binding(get: { controller.sessionDraft != nil },
                                    set: { if !$0 { controller.cancelSessionDraft() } })) {
            SessionEditorSheet(controller: controller)
        }
        .alert(
            deleteQuestion,
            isPresented: Binding(get: { controller.pageToDelete != nil }, set: { if !$0 { controller.cancelDeletePage() } }),
            actions: {
                Button("Delete Page", role: .destructive) { controller.confirmDeletePage() }
                Button("Cancel", role: .cancel) { controller.cancelDeletePage() }
            },
            message: { Text(deleteMessage) }
        )
    }

    // MARK: Delete Page

    private var deleteQuestion: String {
        guard let tag = controller.pageToDelete else { return "" }
        return "Delete “\(Page.displayName(title: store.page(tag)?.title, tag: tag))”?"
    }

    /// Names what goes: the tasks only this page holds, and the tag the others lose.
    private var deleteMessage: String {
        guard let tag = controller.pageToDelete else { return "" }
        let tasks = store.tasks(inPage: tag)
        let only = tasks.filter { $0.tags.allSatisfy { $0 == tag } }.count
        let shared = tasks.count - only
        var lines: [String] = []
        if only > 0 { lines.append("\(only) \(only == 1 ? "task" : "tasks") will be deleted, done ones included.") }
        if shared > 0 {
            lines.append(shared == 1
                ? "1 task is also in another page; it stays there and loses #\(tag)."
                : "\(shared) tasks are also in other pages; they stay there and lose #\(tag).")
        }
        if lines.isEmpty { lines.append("It holds no tasks.") }
        return (lines + ["You can undo this."]).joined(separator: " ")
    }

    /// The capture bar, the list or the Study view, and the footer. The Study view has no
    /// capture bar.
    private var main: some View {
        VStack(spacing: 0) {
            if let message = controller.persistenceMessage {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.2))
                    .accessibilityIdentifier("persistence-status")
            }
            // The Study view lists no task, so it has no capture bar; a search opened there
            // shows the bar with its field, over its matches.
            if !controller.isCaptureBarHidden {
                CaptureBar(controller: controller)
                    .disabled(!controller.acceptsInput)
                hairline
            }
            // A search shows every list's tasks, so it has no page to head.
            if let tag = store.destination.pageTag, !store.isSearching {
                PageHeaderView(controller: controller, tag: tag)
                    .id(tag)
            }
            // The Study view stands in for the list, except while a search shows tasks.
            if store.destination == .study, !store.isSearching {
                StudyView(controller: controller)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .disabled(!controller.acceptsInput)
            } else {
                list
                    .disabled(!controller.acceptsInput)
            }
            // The sidebar shows how sync is doing; with it hidden, the footer does.
            FooterView(
                store: store, syncProblem: controller.isSidebarVisible ? nil : controller.syncProblem,
                updateLine: controller.updateLine, onUpdate: { controller.installUpdate?() })
        }
        .frame(minWidth: Theme.windowMinWidth)
    }

    // MARK: List

    private var list: some View {
        TaskListView(
            store: store,
            selection: Binding(
                get: { store.selectedTaskID },
                set: { store.selectedTaskID = $0 }
            ),
            focus: Binding(
                get: { store.focus },
                set: { controller.setFocus($0) }
            ),
            editor: inlineEditor,
            datePopover: datePopover,
            notesPopover: notesPopover,
            onSelectTag: { controller.openPage($0) },
            rowMenu: controller.rowMenuPresenter,
            onTickOff: { controller.tickOff($0) }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The date popover. It is presented by the row's date cell rather than here, so the
    /// arrow points at the control it is about; this is only where it is assembled.
    private var datePopover: RowPopoverPresenter {
        RowPopoverPresenter(
            targetID: controller.datePopoverTaskID,
            open: { controller.requestDatePopover(for: $0) },
            close: { controller.dismissDatePopover(on: $0) },
            content: {
                AnyView(
                    DatePopover(controller: controller)
                        .id(controller.datePopoverTaskID)
                )
            }
        )
    }

    /// The notes box. Presented by the row's title, assembled here like the date popover.
    private var notesPopover: RowPopoverPresenter {
        RowPopoverPresenter(
            targetID: controller.notesTaskID,
            open: { controller.requestNotes(for: $0) },
            close: { controller.closeNotes(on: $0) },
            content: {
                AnyView(
                    NotesPopover(controller: controller)
                        .id(controller.notesTaskID)
                )
            }
        )
    }

    /// The one inline-edit session, assembled here because this is the only place that
    /// holds both the controller and the list.
    private var inlineEditor: InlineEditor {
        InlineEditor(controller: controller)
    }

    // MARK: Chrome

    private var hairline: some View {
        Rectangle()
            .fill(Theme.separatorColor)
            .frame(height: Theme.separatorHeight)
    }
}

// MARK: - Window plumbing

/// Gives the SwiftUI window its minimum size and its frame autosave name, so the window
/// comes back where the user left it across launches.
///
/// Showing the sidebar raises the minimum width; a window narrower than that grows to it,
/// keeping its left edge and staying on its screen, so the list never gets narrower.
private struct WindowConfigurator: NSViewRepresentable {
    let autosaveName: String
    let minSize: CGSize

    func makeNSView(context: Context) -> NSView {
        let view = ConfiguringView()
        view.configure = { window in
            // AppKit restores the saved frame the moment the name is set.
            if window.frameAutosaveName != autosaveName {
                window.setFrameAutosaveName(autosaveName)
            }
            Self.apply(minSize, to: window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let window = nsView.window else { return }
        Self.apply(minSize, to: window)
    }

    private static func apply(_ minSize: CGSize, to window: NSWindow) {
        window.minSize = minSize
        guard window.frame.width < minSize.width else { return }
        var frame = window.frame
        frame.size.width = minSize.width
        if let visible = window.screen?.visibleFrame, frame.maxX > visible.maxX {
            frame.origin.x = max(visible.minX, visible.maxX - frame.width)
        }
        window.setFrame(frame, display: true, animate: false)
    }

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
