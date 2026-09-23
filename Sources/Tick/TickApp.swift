import SwiftUI
import TickCore

/// The app entry point.
///
/// One window, one list. This target stays thin: every rule lives in `TickCore`.
///
/// - Note: `TickCore.Task` shadows `_Concurrency.Task` in every file that imports
///   `TickCore`. Spell the concurrency type `_Concurrency.Task` here.
@main
struct TickApp: App {
    /// The single store, created once for the process lifetime.
    @State private var store = TaskStore(clock: SystemClock())

    var body: some Scene {
        Window("Tick", id: "tick-main") {
            RootView(store: store)
                .frame(minWidth: 420, minHeight: 640)
        }
        .defaultSize(width: 420, height: 640)
        .windowResizability(.contentMinSize)
    }
}

/// Placeholder root view. The list, capture bar and footer replace this.
struct RootView: View {
    let store: TaskStore

    var body: some View {
        VStack(spacing: 0) {
            Text("Tick")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("^[\(store.tasks.count) task](inflect: true)")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
