import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// Check 13 through the real app wiring: one environment publishes its newer build when
/// sync starts, the other offers it in the footer once sync has nothing unsent, and a
/// click installs it and relaunches; a failure leaves the running app alone.
///
/// Each Mac's "installed app" is a real signed `Tick.app` in a temporary Applications
/// folder of its own; relaunching is recorded, not done.
@MainActor
final class SelfUpdateWiringTests: XCTestCase {
    typealias ManualScheduler = SyncAppWiringTests.ManualScheduler
    typealias ManualWatcher = SyncAppWiringTests.ManualWatcher

    @MainActor
    struct Mac {
        let environment: AppEnvironment
        let scheduler: ManualScheduler
        let watcher: ManualWatcher
        let app: URL
        let relaunched: Relaunches

        var store: TaskStore { environment.store }
        var controller: AppController { environment.controller }

        /// The folder changed under this Mac, and it looked for a newer build.
        func folderChanged() async {
            watcher.fire()
            await environment.syncRunner?.idle()
            await environment.updateChecked()
        }

        /// The delay for the last local change ran out.
        func publish() async {
            scheduler.runPending()
            await environment.syncRunner?.idle()
            await environment.updateChecked()
        }
    }

    final class Relaunches {
        var into: [URL] = []
    }

    private func makeMac(_ name: String, build: Int, root: URL, container: URL, relaunchFails: Bool = false) async throws -> Mac {
        let home = container.appendingPathComponent(name, isDirectory: true)
        let applications = home.appendingPathComponent("Applications", isDirectory: true)
        let app = try makeSignedTick(build: build, in: applications)
        let databaseURL = home.appendingPathComponent("Support/tasks.sqlite")
        try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let scheduler = ManualScheduler()
        let watcher = ManualWatcher()
        let relaunched = Relaunches()
        var configuration = try XCTUnwrap(AppSyncConfiguration.make(
            root: root, databaseURL: databaseURL, hardware: "hardware-\(name)", name: name, today: AppFixtures.now,
            makeWatcher: { _ in watcher }, scheduler: scheduler, quitTimer: ManualScheduler()))
        configuration.updates = AppUpdates(
            running: RunningApp(
                bundleURL: app, build: build, version: "0.1.\(build)", publishable: true,
                architecture: RunningApp.currentArchitecture,
                system: OperatingSystemVersion(majorVersion: 15, minorVersion: 1, patchVersion: 0)),
            relaunch: {
                if relaunchFails { throw CocoaError(.executableLoad) }
                relaunched.into.append($0)
            })
        let environment = AppEnvironment(openDatabase: { try TaskDatabase.open(at: databaseURL) }, session: nil, sync: configuration)
        environment.store.clock = AppFixtures.clock
        environment.store.lastSeenAt = AppFixtures.now
        await environment.load()
        await environment.syncStarted()
        await environment.syncRunner?.idle()
        await environment.updateChecked()
        return Mac(environment: environment, scheduler: scheduler, watcher: watcher, app: app, relaunched: relaunched)
    }

    private func build(of app: URL) -> Int? {
        (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleVersion"] as? String).flatMap(Int.init)
    }

    private func roots() throws -> (container: URL, root: URL) {
        let container = try makeTemporaryCloudDrive(for: self)
        return (container, container.appendingPathComponent("Tick Sync", isDirectory: true))
    }

    func testANewerBuildPublishedByOneMacIsOfferedOnTheOtherAndAClickInstallsIt() async throws {
        let (container, root) = try roots()
        let newer = try await makeMac("mac-a", build: 8, root: root, container: container)
        let older = try await makeMac("mac-b", build: 7, root: root, container: container)
        XCTAssertNil(newer.controller.updateLine, "nothing newer than build 8")

        await older.folderChanged()
        guard case .ready(let offered, _)? = older.controller.updateLine else {
            return XCTFail("B offers A's build, has \(String(describing: older.controller.updateLine))")
        }
        XCTAssertEqual(offered.build, 8)
        XCTAssertEqual(FooterView(store: older.store, updateLine: older.controller.updateLine).status, "A new Tick is ready. Click to update.")
        XCTAssertTrue(FooterView(store: older.store, updateLine: older.controller.updateLine).offersUpdate)

        older.controller.installUpdate?()
        XCTAssertEqual(older.controller.updateLine, .installing)
        await older.environment.updateInstalled()

        XCTAssertEqual(build(of: older.app), 8, "B's installed Tick is now A's build")
        XCTAssertEqual(older.relaunched.into, [older.app], "and B relaunches into it")
        XCTAssertTrue(newer.relaunched.into.isEmpty)
    }

    func testAnOlderMacNeverPublishesOverANewerBuild() async throws {
        let (container, root) = try roots()
        _ = try await makeMac("mac-a", build: 8, root: root, container: container)
        let older = try await makeMac("mac-b", build: 7, root: root, container: container)
        let device = try XCTUnwrap(older.environment.syncRunner?.engine.folder.device)

        let onShelf = await AppShelf(root: root, device: device).published()
        XCTAssertEqual(onShelf.count, 1, "only A's build")
        XCTAssertNil(onShelf[device])
    }

    func testNothingIsOfferedWhileThisMacsChangesWaitToGoOut() async throws {
        let (container, root) = try roots()
        _ = try await makeMac("mac-a", build: 8, root: root, container: container)
        let older = try await makeMac("mac-b", build: 7, root: root, container: container)

        older.store.add(title: "not sent yet")
        await older.folderChanged()
        XCTAssertNil(older.controller.updateLine, "an edit waits in the outbox")

        await older.publish()
        guard case .ready? = older.controller.updateLine else { return XCTFail("offered once the edit went out") }
    }

    func testABuildIsOfferedOnlyOnceItsZipIsHereAndMatches() async throws {
        let (container, root) = try roots()
        let newer = try await makeMac("mac-a", build: 8, root: root, container: container)
        let device = try XCTUnwrap(newer.environment.syncRunner?.engine.folder.device)
        let zip = root.appendingPathComponent("app/\(device.rawValue)/Tick.zip")
        let right = try Data(contentsOf: zip)
        try FileManager.default.removeItem(at: zip)

        let older = try await makeMac("mac-b", build: 7, root: root, container: container)
        XCTAssertNil(older.controller.updateLine, "the manifest is here, its zip is not")

        var wrong = right
        wrong[wrong.count / 2] ^= 0xFF
        try wrong.write(to: zip)
        await older.folderChanged()
        XCTAssertNil(older.controller.updateLine, "a zip that does not match its manifest")

        try right.write(to: zip)
        await older.folderChanged()
        guard case .ready(let offered, _)? = older.controller.updateLine else {
            return XCTFail("offered once the right zip arrived, has \(String(describing: older.controller.updateLine))")
        }
        XCTAssertEqual(offered.build, 8)
    }

    func testAFailedUpdateLeavesTheRunningTickAndSaysSo() async throws {
        let (container, root) = try roots()
        _ = try await makeMac("mac-a", build: 8, root: root, container: container)
        let older = try await makeMac("mac-b", build: 7, root: root, container: container)
        await older.folderChanged()
        // macOS refuses the swap, as a read-only Applications folder would.
        let applications = older.app.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: applications.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: applications.path) }

        older.controller.installUpdate?()
        await older.environment.updateInstalled()

        guard case .failed? = older.controller.updateLine else { return XCTFail("the footer says it failed") }
        XCTAssertEqual(FooterView(store: older.store, updateLine: older.controller.updateLine).status, "Couldn't update Tick. Click to try again.")
        XCTAssertEqual(build(of: older.app), 7, "the running Tick is untouched")
        XCTAssertTrue(older.relaunched.into.isEmpty, "and keeps running")

        // A pull that finds the same build keeps saying it failed, rather than offering it
        // as if new.
        await older.folderChanged()
        guard case .failed? = older.controller.updateLine else { return XCTFail("still the failure") }
    }

    func testTheUpdateLineComesAfterAwayAndBeforeASyncProblem() throws {
        let build = AppBuild(build: 9, version: "0.1.9", format: 1, sha256: String(repeating: "0", count: 64), minimumSystem: "14.0", architectures: ["arm64"])
        let ready = UpdateLine.ready(build, from: SyncDeviceID(rawValue: "a"))

        let (away, _) = AppFixtures.store(tasks: [AppFixtures.task("old", dueAt: AppFixtures.now.addingTimeInterval(-3 * 86_400))])
        away.lastSeenAt = AppFixtures.now.addingTimeInterval(-3 * 86_400)
        away.rollDayForwardIfNeeded()
        let summary = try XCTUnwrap(away.awaySummary)
        let footer = FooterView(store: away, syncProblem: .updateThisMac, updateLine: ready)
        XCTAssertEqual(footer.status, "Away \(summary.days) days · \(summary.carried) carried", "Away first")
        XCTAssertFalse(footer.offersUpdate, "and nothing to click under it")

        let (store, _) = AppFixtures.store()
        XCTAssertEqual(FooterView(store: store, syncProblem: .updateThisMac, updateLine: ready).status, "A new Tick is ready. Click to update.")
        XCTAssertTrue(FooterView(store: store, syncProblem: .updateThisMac, updateLine: ready).offersUpdate)
        XCTAssertEqual(FooterView(store: store, syncProblem: .updateThisMac).status, "Update Tick on this Mac to sync.")
        XCTAssertFalse(FooterView(store: store, updateLine: .installing).offersUpdate, "nothing to click while it installs")
        XCTAssertFalse(FooterView(store: store, updateLine: .moveToApplications).offersUpdate)
    }

    func testATranslocatedTickAsksToBeMovedRatherThanFailingToUpdate() {
        let translocated = RunningApp(
            bundleURL: URL(fileURLWithPath: "/private/var/folders/xy/T/AppTranslocation/1234/d/Tick.app"), build: 7, version: "0.1.7",
            publishable: false, architecture: RunningApp.currentArchitecture,
            system: OperatingSystemVersion(majorVersion: 15, minorVersion: 1, patchVersion: 0))
        XCTAssertTrue(translocated.isTranslocated)
        XCTAssertEqual(UpdateLine.moveToApplications.message, "Move Tick to Applications to update it.")
        XCTAssertFalse(RunningApp(
            bundleURL: URL(fileURLWithPath: "/Applications/Tick.app"), build: 7, version: "", publishable: false,
            architecture: "arm64", system: OperatingSystemVersion(majorVersion: 15, minorVersion: 1, patchVersion: 0)).isTranslocated)
    }

    func testARelaunchThatCannotBeArrangedKeepsTickRunningAndSaysSo() async throws {
        let (container, root) = try roots()
        _ = try await makeMac("mac-a", build: 8, root: root, container: container)
        let older = try await makeMac("mac-b", build: 7, root: root, container: container, relaunchFails: true)
        await older.folderChanged()

        older.controller.installUpdate?()
        await older.environment.updateInstalled()

        guard case .failed? = older.controller.updateLine else { return XCTFail("the footer says it did not finish") }
    }
}

/// A real ad-hoc signed `Tick.app` of `build` in `folder`: a system executable inside, as
/// `make-app.sh` signs Tick.
func makeSignedTick(build: Int, in folder: URL) throws -> URL {
    let app = folder.appendingPathComponent("Tick.app", isDirectory: true)
    let macOS = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
    try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: macOS.appendingPathComponent("Tick"))
    let info: [String: Any] = [
        "CFBundleIdentifier": "com.josephchen.tick",
        "CFBundleExecutable": "Tick",
        "CFBundlePackageType": "APPL",
        "CFBundleVersion": "\(build)",
        "CFBundleShortVersionString": "0.1.\(build)",
        "LSMinimumSystemVersion": "14.0",
    ]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: app.appendingPathComponent("Contents/Info.plist"))
    let codesign = Process()
    codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    codesign.arguments = ["--force", "--sign", "-", "--timestamp=none", app.path]
    codesign.standardError = FileHandle.nullDevice
    try codesign.run()
    codesign.waitUntilExit()
    guard codesign.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
    return app
}
