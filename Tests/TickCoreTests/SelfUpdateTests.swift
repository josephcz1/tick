import Foundation
import XCTest
@testable import TickCore

/// Done means check 13: Tick updates itself through the sync folder, and only ever with a
/// newer, whole, signed Tick.
///
/// Every bundle here is real: a `Tick.app` around a copy of a system executable, ad-hoc
/// signed with `codesign` exactly as `make-app.sh` signs Tick, published into a temporary
/// sync folder and installed into a temporary Applications folder.
final class SelfUpdateTests: XCTestCase {
    private var container: URL!
    private var root: URL!
    private var applications: URL!

    override func setUp() async throws {
        container = FileManager.default.temporaryDirectory
            .appendingPathComponent("tick-self-update-\(UUID().uuidString)", isDirectory: true)
        root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        applications = container.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: applications.path)
        try? FileManager.default.removeItem(at: container)
    }

    private let macA = SyncDeviceID(rawValue: "aaaaaaaaaaaaaaaa")
    private let macB = SyncDeviceID(rawValue: "bbbbbbbbbbbbbbbb")

    // MARK: - Bundles

    /// A signed `Tick.app` of `build` in `folder`, or one named `name`.
    @discardableResult
    private func makeBundle(
        build: Int, in folder: URL, name: String = "Tick.app", identifier: String = "com.josephchen.tick", signed: Bool = true
    ) throws -> URL {
        let app = folder.appendingPathComponent(name, isDirectory: true)
        let macOS = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: macOS.appendingPathComponent("Tick"))
        let info: [String: Any] = [
            "CFBundleIdentifier": identifier,
            "CFBundleExecutable": "Tick",
            "CFBundlePackageType": "APPL",
            "CFBundleVersion": "\(build)",
            "CFBundleShortVersionString": "0.1.\(build)",
            "LSMinimumSystemVersion": "14.0",
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: app.appendingPathComponent("Contents/Info.plist"))
        if signed { try run("/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", app.path) }
        return app
    }

    private func running(_ app: URL, build: Int, publishable: Bool = true) -> RunningApp {
        RunningApp(
            bundleURL: app, build: build, version: "0.1.\(build)", publishable: publishable,
            architecture: RunningApp.currentArchitecture,
            system: OperatingSystemVersion(majorVersion: 15, minorVersion: 1, patchVersion: 0))
    }

    /// Read from the file, not through `Bundle`, which keeps what it first read of a path.
    private func installedBuild(_ app: URL) -> Int? {
        (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleVersion"] as? String).flatMap(Int.init)
    }

    private func run(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "\(tool) \(arguments.joined(separator: " "))")
    }

    /// `XCTAssertThrowsError` for an async body.
    private func assertThrows<T>(
        _ body: () async throws -> T, file: StaticString = #filePath, line: UInt = #line, _ check: (any Error) -> Void = { _ in }
    ) async {
        do {
            _ = try await body()
            XCTFail("expected an error", file: file, line: line)
        } catch {
            check(error)
        }
    }

    /// Mac A publishes `build`, from a bundle of its own.
    @discardableResult
    private func publishFromA(build: Int) async throws -> AppBuild {
        let folder = container.appendingPathComponent("mac-a-\(build)", isDirectory: true)
        let app = try makeBundle(build: build, in: folder)
        return try await AppShelf(root: root, device: macA).publish(running(app, build: build))
    }

    // MARK: - Publishing

    func testAMacPublishesOnlyWhenNewerThanEveryPublishedBuild() async throws {
        let published = try await publishFromA(build: 7)
        let onShelf = await AppShelf(root: root, device: macB).published()
        XCTAssertEqual(onShelf, [macA: published])
        XCTAssertEqual(published.build, 7)
        XCTAssertEqual(published.architectures, AppShelf.architectures(of: container.appendingPathComponent("mac-a-7/Tick.app")))
        XCTAssertFalse(published.architectures.isEmpty)

        let app = container.appendingPathComponent("mac-a-7/Tick.app")
        XCTAssertFalse(AppUpdate.shouldPublish(running(app, build: 6), over: onShelf), "never a downgrade")
        XCTAssertFalse(AppUpdate.shouldPublish(running(app, build: 7), over: onShelf), "nothing new")
        XCTAssertTrue(AppUpdate.shouldPublish(running(app, build: 8), over: onShelf))
        XCTAssertFalse(AppUpdate.shouldPublish(running(app, build: 8, publishable: false), over: onShelf),
                       "a feature-branch or uncommitted build never leaves this Mac")
        XCTAssertTrue(AppUpdate.shouldPublish(running(app, build: 1), over: [:]), "the first build published")
    }

    func testTheZipIsWrittenBeforeItsManifestAndOnlyInThisMacsOwnFolder() async throws {
        try await publishFromA(build: 7)
        let mine = root.appendingPathComponent("app/\(macA.rawValue)")
        let names = try FileManager.default.contentsOfDirectory(atPath: mine.path).sorted()
        XCTAssertEqual(names, ["Tick.zip", "manifest.json"])
        let zip = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: mine.appendingPathComponent("Tick.zip").path)[.modificationDate] as? Date)
        let manifest = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: mine.appendingPathComponent("manifest.json").path)[.modificationDate] as? Date)
        XCTAssertLessThanOrEqual(zip, manifest)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("app").path), [macA.rawValue])
    }

    func testPublishingNeverCreatesICloudDrivesOwnFolder() async throws {
        let missing = container.appendingPathComponent("com~apple~CloudDocs/Tick Sync", isDirectory: true)
        let app = try makeBundle(build: 3, in: container.appendingPathComponent("mac-a", isDirectory: true))
        await assertThrows { try await AppShelf(root: missing, device: macA).publish(running(app, build: 3)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.deletingLastPathComponent().path))
    }

    // MARK: - Offering

    func testOnlyANewerBuildThisMacCanRunIsOfferedAndOnlyWhileSyncIsIdle() async throws {
        let installed = try makeBundle(build: 6, in: applications)
        let me = running(installed, build: 6)
        func build(_ number: Int, architectures: [String] = [RunningApp.currentArchitecture], minimum: String = "14.0") -> AppBuild {
            AppBuild(build: number, version: "0.1.\(number)", format: 1, sha256: String(repeating: "0", count: 64),
                     minimumSystem: minimum, architectures: architectures)
        }

        XCTAssertNil(AppUpdate.offer(for: me, from: [macA: build(5)], syncIsIdle: true), "older")
        XCTAssertNil(AppUpdate.offer(for: me, from: [macA: build(6)], syncIsIdle: true), "the same")
        XCTAssertNil(AppUpdate.offer(for: me, from: [macA: build(9, architectures: ["ppc"])], syncIsIdle: true), "another chip")
        XCTAssertNil(AppUpdate.offer(for: me, from: [macA: build(9, minimum: "99.0")], syncIsIdle: true), "a newer macOS")
        XCTAssertNil(AppUpdate.offer(for: me, from: [macA: build(9)], syncIsIdle: false), "sync work unsent")

        let offered = AppUpdate.offer(for: me, from: [macA: build(8), macB: build(9)], syncIsIdle: true)
        XCTAssertEqual(offered?.device, macB)
        XCTAssertEqual(offered?.build.build, 9, "the newest")
    }

    func testOnlyABuildWhoseZipIsWholeHereAndMatchesItsManifestIsDownloaded() async throws {
        let published = try await publishFromA(build: 7)
        let shelf = AppShelf(root: root, device: macB)
        let zip = root.appendingPathComponent("app/\(macA.rawValue)/Tick.zip")
        let right = try Data(contentsOf: zip)
        let downloaded = await shelf.downloaded([macA: published])
        XCTAssertEqual(downloaded, [macA: published])

        try FileManager.default.removeItem(at: zip)
        let missing = await shelf.downloaded([macA: published])
        XCTAssertTrue(missing.isEmpty, "the manifest arrived before its zip")

        var wrong = right
        wrong.append(0)
        try wrong.write(to: zip)
        let mismatched = await shelf.downloaded([macA: published])
        XCTAssertTrue(mismatched.isEmpty, "an older or partial zip than the manifest names")

        try right.write(to: zip)
        let arrived = await shelf.downloaded([macA: published])
        XCTAssertEqual(arrived, [macA: published], "offered once the right zip is here")

        try wrong.write(to: zip)
        let changed = await shelf.downloaded([macA: published])
        XCTAssertTrue(changed.isEmpty, "a zip checked before is checked again once it changes")
    }

    func testOnlyNewerBuildsThisMacCanRunAreWorthDownloading() throws {
        let installed = try makeBundle(build: 6, in: applications)
        func build(_ number: Int, architectures: [String] = [RunningApp.currentArchitecture]) -> AppBuild {
            AppBuild(build: number, version: "0.1.\(number)", format: 1, sha256: String(repeating: "0", count: 64),
                     minimumSystem: "14.0", architectures: architectures)
        }
        let candidates = AppUpdate.candidates(
            for: running(installed, build: 6), from: [macA: build(9), macB: build(5), SyncDeviceID(rawValue: "c"): build(9, architectures: ["ppc"])])
        XCTAssertEqual(candidates, [macA: build(9)])
    }

    func testAManifestOnlyANewerTickReadsIsNotOffered() async throws {
        let published = try await publishFromA(build: 7)
        let manifest = root.appendingPathComponent("app/\(macA.rawValue)/manifest.json")
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        json["v"] = AppBuild.manifestVersion + 1
        try JSONSerialization.data(withJSONObject: json).write(to: manifest)

        let onShelf = await AppShelf(root: root, device: macB).published()
        XCTAssertTrue(onShelf.isEmpty, "a manifest it cannot read is not a build it can run")
        XCTAssertEqual(published.build, 7)
        XCTAssertNil(AppBuild.decode(Data("not json".utf8)))
    }

    // MARK: - Installing

    func testANewerBuildIsUnpackedCheckedAndSwappedIn() async throws {
        let published = try await publishFromA(build: 7)
        let installed = try makeBundle(build: 6, in: applications)
        let shelf = AppShelf(root: root, device: macB)

        let prepared = try await shelf.prepare(published, from: macA, replacing: installed)
        XCTAssertEqual(installedBuild(installed), 6, "nothing changes until the swap")
        try await AppShelf.install(prepared, over: installed)

        XCTAssertEqual(installedBuild(installed), 7)
        XCTAssertNoThrow(try AppShelf.verifySignature(of: installed))
        XCTAssertFalse(AppShelf.isQuarantined(installed))
        XCTAssertFalse(FileManager.default.fileExists(atPath: prepared.staging.path), "the staging folder is gone")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: applications.path), ["Tick.app"], "nothing left beside it")
    }

    func testATickInstalledUnderAnotherNameIsUpdatedInPlace() async throws {
        let published = try await publishFromA(build: 7)
        // A duplicate saved as "Tick 2.app" and then moved to Applications.
        let installed = try makeBundle(build: 6, in: applications, name: "Tick 2.app")

        let prepared = try await AppShelf(root: root, device: macB).prepare(published, from: macA, replacing: installed)
        try await AppShelf.install(prepared, over: installed)

        XCTAssertEqual(installedBuild(installed), 7)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: applications.path), ["Tick 2.app"], "under the name it had")
    }

    func testAZipThatDoesNotHoldExactlyOneAppIsRefused() async throws {
        let two = container.appendingPathComponent("two", isDirectory: true)
        try makeBundle(build: 7, in: two)
        try makeBundle(build: 7, in: two, name: "Tick 2.app")
        let mine = root.appendingPathComponent("app/\(macA.rawValue)", isDirectory: true)
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        let zip = mine.appendingPathComponent("Tick.zip")
        try run("/usr/bin/ditto", "-c", "-k", two.path, zip.path)
        let build = AppBuild(
            build: 7, version: "0.1.7", format: 1, sha256: AppShelf.sha256(try Data(contentsOf: zip)),
            minimumSystem: "14.0", architectures: [RunningApp.currentArchitecture])
        let installed = try makeBundle(build: 6, in: applications)

        await assertThrows({ try await AppShelf(root: root, device: macB).prepare(build, from: macA, replacing: installed) }) {
            guard case .unpackFailed? = $0 as? AppUpdateError else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(installedBuild(installed), 6)
    }

    func testAQuarantinedPublisherPassesNoQuarantineOn() async throws {
        let folder = container.appendingPathComponent("airdropped", isDirectory: true)
        let app = try makeBundle(build: 7, in: folder)
        // As an AirDropped first install carries it.
        try run("/usr/bin/xattr", "-w", "com.apple.quarantine", "0081;00000000;Sharing;", app.path)
        try run("/usr/bin/xattr", "-w", "com.apple.quarantine", "0081;00000000;Sharing;", app.appendingPathComponent("Contents/MacOS/Tick").path)
        XCTAssertTrue(AppShelf.isQuarantined(app))
        let published = try await AppShelf(root: root, device: macA).publish(running(app, build: 7))

        let installed = try makeBundle(build: 6, in: applications)
        let prepared = try await AppShelf(root: root, device: macB).prepare(published, from: macA, replacing: installed)
        XCTAssertFalse(AppShelf.isQuarantined(prepared.app))
        XCTAssertEqual(getxattr(prepared.app.appendingPathComponent("Contents/MacOS/Tick").path, "com.apple.quarantine", nil, 0, 0, 0), -1)
        try await AppShelf.install(prepared, over: installed)
        XCTAssertFalse(AppShelf.isQuarantined(installed))
    }

    func testAZipThatDoesNotMatchItsChecksumIsRefusedAndNothingChanges() async throws {
        let published = try await publishFromA(build: 7)
        let zip = root.appendingPathComponent("app/\(macA.rawValue)/Tick.zip")
        var bytes = try Data(contentsOf: zip)
        bytes[bytes.count / 2] ^= 0xFF
        try bytes.write(to: zip)
        let installed = try makeBundle(build: 6, in: applications)

        await assertThrows({ try await AppShelf(root: root, device: macB).prepare(published, from: macA, replacing: installed) }) {
            XCTAssertEqual($0 as? AppUpdateError, .checksumMismatch)
        }
        XCTAssertEqual(installedBuild(installed), 6)
    }

    func testABundleWhoseSignatureDoesNotVerifyIsRefused() async throws {
        let folder = container.appendingPathComponent("tampered", isDirectory: true)
        let app = try makeBundle(build: 7, in: folder)
        // Changed after signing, as a corrupted copy would be.
        try Data("tampered".utf8).write(to: app.appendingPathComponent("Contents/Resources-extra.txt"))
        var info = try XCTUnwrap(NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any])
        info["NSHumanReadableCopyright"] = "changed"
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let published = try await AppShelf(root: root, device: macA).publish(running(app, build: 7))
        let installed = try makeBundle(build: 6, in: applications)

        await assertThrows({ try await AppShelf(root: root, device: macB).prepare(published, from: macA, replacing: installed) }) {
            guard case .notSigned? = $0 as? AppUpdateError else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(installedBuild(installed), 6)
    }

    func testAnotherAppsBundleIsRefused() async throws {
        let folder = container.appendingPathComponent("other", isDirectory: true)
        let app = try makeBundle(build: 7, in: folder, identifier: "com.example.notTick")
        let published = try await AppShelf(root: root, device: macA).publish(running(app, build: 7))
        let installed = try makeBundle(build: 6, in: applications)

        await assertThrows({ try await AppShelf(root: root, device: macB).prepare(published, from: macA, replacing: installed) }) {
            XCTAssertEqual($0 as? AppUpdateError, .wrongApp("com.example.notTick"))
        }
        XCTAssertEqual(installedBuild(installed), 6)
    }

    func testABundleThatIsNotTheBuildItsManifestNamesIsRefused() async throws {
        let published = try await publishFromA(build: 7)
        var claimed = published
        claimed.build = 8
        let installed = try makeBundle(build: 6, in: applications)

        await assertThrows({ try await AppShelf(root: root, device: macB).prepare(claimed, from: macA, replacing: installed) }) {
            XCTAssertEqual($0 as? AppUpdateError, .wrongBuild(expected: 8, found: 7))
        }
        XCTAssertEqual(installedBuild(installed), 6)
    }

    /// The real thing: Tick's own universal bundle from `make-app.sh --no-install`,
    /// published, checked and swapped into a temporary Applications folder. Opt in with
    /// `TICK_REAL_BUNDLE=<path to Tick.app>`; nothing is launched.
    func testTheRealTickBundleSurvivesTheTrip() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_REAL_BUNDLE"] else {
            throw XCTSkip("Set TICK_REAL_BUNDLE to a built Tick.app")
        }
        let real = URL(fileURLWithPath: path)
        let build = try XCTUnwrap(installedBuild(real))
        let published = try await AppShelf(root: root, device: macA).publish(running(real, build: build))
        XCTAssertEqual(Set(published.architectures), ["arm64", "x86_64"], "universal")
        let installed = try makeBundle(build: build - 1, in: applications)

        let prepared = try await AppShelf(root: root, device: macB).prepare(published, from: macA, replacing: installed)
        try await AppShelf.install(prepared, over: installed)

        XCTAssertEqual(installedBuild(installed), build)
        XCTAssertNoThrow(try AppShelf.verifySignature(of: installed))
        XCTAssertTrue(FileManager.default.fileExists(atPath: installed.appendingPathComponent("Contents/Resources/AppIcon.icns").path))
        XCTAssertFalse(AppShelf.isQuarantined(installed))
    }

    func testASwapThatFailsLeavesTheRunningAppInPlace() async throws {
        let published = try await publishFromA(build: 7)
        let installed = try makeBundle(build: 6, in: applications)
        let prepared = try await AppShelf(root: root, device: macB).prepare(published, from: macA, replacing: installed)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: applications.path)

        await assertThrows({ try await AppShelf.install(prepared, over: installed) }) {
            guard case .installFailed? = $0 as? AppUpdateError else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(installedBuild(installed), 6, "the old app is whole and in place")
        XCTAssertNoThrow(try AppShelf.verifySignature(of: installed))
    }
}
