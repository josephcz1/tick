import Carbon.HIToolbox
import Foundation
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// A preview Tick runs beside the real one on the same Mac, so everything that could let
/// it touch the real list, the real sync folder or the real Quick Capture key has to come
/// from its flavor. These tests build the app environment the way a launch does.
@MainActor
final class AppFlavorTests: XCTestCase {
    private func makeSupportFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("tick-flavor-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// A sync factory that records what it was asked for and hands back a configuration
    /// around a temporary folder, so whether a flavor syncs never depends on whether
    /// this Mac has iCloud Drive.
    private final class SyncFactory {
        var asked: [URL] = []
        let root: URL

        init(root: URL) { self.root = root }

        @MainActor
        func make(_ databaseURL: URL) -> AppSyncConfiguration? {
            asked.append(databaseURL)
            return AppSyncConfiguration.make(
                root: root, databaseURL: databaseURL, hardware: "hardware", name: "Mac", today: AppFixtures.now,
                makeWatcher: { _ in SyncAppWiringTests.ManualWatcher() },
                scheduler: SyncAppWiringTests.ManualScheduler(), quitTimer: SyncAppWiringTests.ManualScheduler())
        }
    }

    // MARK: The preview

    func testThePreviewKeepsItsDatabaseInItsOwnFolderAndNeverResolvesTheRealOne() async throws {
        let support = try makeSupportFolder()
        let environment = AppEnvironment.launching(.preview, support: { support }, session: nil)
        await environment.load()

        let path = try XCTUnwrap(environment.store.database?.path)
        XCTAssertEqual(
            URL(fileURLWithPath: path).resolvingSymlinksInPath(),
            support.appendingPathComponent("Tick Preview/tasks.sqlite").resolvingSymlinksInPath())
        XCTAssertTrue(environment.controller.isPersistenceReady)
        let created = try FileManager.default.contentsOfDirectory(atPath: support.path)
        XCTAssertEqual(created, ["Tick Preview"], "the preview created or opened something outside its own folder")
        try environment.store.database?.close()
    }

    /// Self-update rides on the sync configuration, so a preview that is never handed
    /// one can neither sync nor update.
    func testThePreviewNeverAsksForSyncSoItNeitherSyncsNorUpdates() async throws {
        let support = try makeSupportFolder()
        let factory = SyncFactory(root: support.appendingPathComponent("Tick Sync"))
        let environment = AppEnvironment.launching(.preview, support: { support }, session: nil, makeSync: factory.make)
        XCTAssertEqual(factory.asked, [], "the preview asked for a sync configuration")
        XCTAssertNil(environment.syncConfiguration)
        XCTAssertFalse(AppFlavor.preview.syncs)

        await environment.load()
        await environment.syncStarted()
        XCTAssertNil(environment.syncRunner)
        XCTAssertFalse(FileManager.default.fileExists(atPath: factory.root.path), "the preview touched a sync folder")
        try environment.store.database?.close()
    }

    func testThePreviewQuickCaptureChordIsControlOptionYEverywhereItIsShown() throws {
        let support = try makeSupportFolder()
        let environment = AppEnvironment.launching(.preview, support: { support }, session: nil)

        // What Carbon registers.
        XCTAssertEqual(environment.quickCaptureCombo.keyCode, UInt32(kVK_ANSI_Y))
        XCTAssertEqual(environment.quickCaptureCombo.modifiers, UInt32(controlKey | optionKey))

        // What the File menu shows.
        let commands = TickCommands(controller: environment.controller) {}
        XCTAssertEqual(commands.quickCaptureShortcut, KeyboardShortcut("y", modifiers: [.control, .option]))

        // What the shortcut sheet shows.
        let systemWide = ShortcutGuide.entries(for: environment.controller.flavor).flatMap(\.bindings).filter(\.isSystemWide)
        XCTAssertEqual(systemWide.map(\.chord.capLabel), ["⌃⌥Y"])
        let listed = ShortcutGuide.entries(in: .adding, for: environment.controller.flavor).flatMap(\.bindings).filter(\.isSystemWide)
        XCTAssertEqual(listed.map(\.chord.capLabel), ["⌃⌥Y"])
    }

    func testThePreviewWindowSaysTickPreview() {
        XCTAssertEqual(AppFlavor.preview.displayName, "Tick Preview")
    }

    // MARK: The standard Tick is unchanged

    func testTheStandardFlavorIsTheTickJosephAlreadyHas() throws {
        let support = try makeSupportFolder()
        let factory = SyncFactory(root: support.appendingPathComponent("Tick Sync"))
        let environment = AppEnvironment.launching(.standard, support: { support }, session: nil, makeSync: factory.make)
        XCTAssertEqual(environment.flavor, .standard)
        XCTAssertEqual(AppFlavor.standard.displayName, "Tick")
        XCTAssertEqual(AppFlavor.standard.dataFolderName, "Tick")
        XCTAssertTrue(AppFlavor.standard.syncs)
        XCTAssertEqual(environment.quickCaptureCombo.keyCode, UInt32(kVK_ANSI_T))
        XCTAssertEqual(environment.quickCaptureCombo.modifiers, UInt32(controlKey | optionKey))
        XCTAssertEqual(TickCommands(controller: environment.controller) {}.quickCaptureShortcut,
                       KeyboardShortcut("t", modifiers: [.control, .option]))
        XCTAssertEqual(ShortcutGuide.entries.flatMap(\.bindings).filter(\.isSystemWide).map(\.chord.capLabel), ["⌃⌥T"])
        // It asks for sync for its own database, and keeps what it gets. Never started.
        XCTAssertEqual(factory.asked.map { $0.resolvingSymlinksInPath() },
                       [support.appendingPathComponent("Tick/tasks.sqlite").resolvingSymlinksInPath()])
        let sync = try XCTUnwrap(environment.syncConfiguration)
        XCTAssertEqual(sync.setup.root, factory.root)
        XCTAssertEqual(sync.setup.lockURL.resolvingSymlinksInPath(),
                       support.appendingPathComponent("Tick/sync.lock").resolvingSymlinksInPath())
    }

    // MARK: Reading the flavor from the bundle

    func testTheFlavorComesFromTheBundlesInfoPlist() throws {
        let folder = try makeSupportFolder()
        func bundle(_ info: [String: Any]) throws -> Bundle {
            let app = folder.appendingPathComponent("\(UUID().uuidString).app/Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: app.appendingPathComponent("Info.plist"))
            return try XCTUnwrap(Bundle(url: app.deletingLastPathComponent()))
        }
        XCTAssertEqual(AppFlavor.current(bundle: try bundle(["CFBundleIdentifier": "a", "TickFlavor": "preview"])), .preview)
        XCTAssertEqual(AppFlavor.current(bundle: try bundle(["CFBundleIdentifier": "b"])), .standard)
        XCTAssertEqual(AppFlavor.current(bundle: try bundle(["CFBundleIdentifier": "c", "TickFlavor": "nonsense"])), .standard)
    }
}
