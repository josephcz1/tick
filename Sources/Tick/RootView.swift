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
                minSize: CGSize(width: Theme.windowMinWidth, height: Theme.windowMinHeight)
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
struct RootContent: View {
    let controller: AppController

    /// SwiftUI focus for the list. The focus machine decides its value; it never decides
    /// the focus machine's.
    @FocusState private var listHasKeyboard: Bool

    private var store: TaskStore { controller.store }

    var body: some View {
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
            CaptureBar(controller: controller)
                .disabled(!controller.acceptsInput)
            hairline
            list
                .disabled(!controller.acceptsInput)
            FooterView(
                store: store, syncProblem: controller.syncProblem, updateLine: controller.updateLine,
                onUpdate: { controller.installUpdate?() })
        }
        .shortcutSheet(controller)
        .frame(minWidth: Theme.windowMinWidth, minHeight: Theme.windowMinHeight)
        .focusable()
        .focusEffectDisabled()
        .focused($listHasKeyboard)
        .onKeyPress(phases: .down) { press in
            controller.handle(KeyChord(press)) ? .handled : .ignored
        }
        .onChange(of: store.focus, initial: true) { _, mode in
            listHasKeyboard = (mode == .browsing)
        }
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
            onSelectTag: { controller.showTag($0) },
            rowMenu: controller.rowMenuPresenter,
            onClearDone: { controller.perform(.clearDone) }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The date popover. It is presented by the row's date cell rather than here, so the
    /// arrow points at the control it is about; this is only where it is assembled.
    private var datePopover: RowPopoverPresenter {
        RowPopoverPresenter(
            targetID: controller.datePopoverTaskID,
            open: { controller.requestDatePopover(for: $0) },
            close: { controller.dismissDatePopover() },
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
            close: { controller.closeNotes() },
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
        InlineEditor(
            text: Binding(
                get: { controller.inlineEditText },
                set: { controller.inlineEditText = $0 }
            ),
            begin: { controller.beginInlineEdit(for: $0) },
            commit: { controller.perform(.commitInlineEdit) },
            cancel: { controller.perform(.cancelInlineEdit) }
        )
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
