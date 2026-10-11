import Foundation
import XCTest
@testable import TickCore

/// The app's real watcher: FSEvents on a temporary folder, not the hand-fired one the
/// wiring tests use. A file the other Mac's log gains deep in the folder reaches it, and
/// a stopped watcher hears nothing more.
@MainActor
final class FolderWatcherTests: XCTestCase {
    func testAFileWrittenDeepInTheFolderReachesTheWatcher() async throws {
        let root = try makeTemporaryCloudDrive(for: self).appendingPathComponent("Tick Sync", isDirectory: true)
        let device = root.appendingPathComponent("devices/other-mac", isDirectory: true)
        try FileManager.default.createDirectory(at: device, withIntermediateDirectories: true)
        let watcher = FolderWatcher(folder: root)
        defer { watcher.stop() }

        let changed = expectation(description: "the watcher hears the write")
        changed.assertForOverFulfill = false
        watcher.start { changed.fulfill() }
        try Data("{}\n".utf8).write(to: device.appendingPathComponent("ops-1.jsonl"))

        await fulfillment(of: [changed], timeout: 10)
    }

    func testAStoppedWatcherHearsNothingMore() async throws {
        let root = try makeTemporaryCloudDrive(for: self).appendingPathComponent("Tick Sync", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let stopped = FolderWatcher(folder: root)
        var stoppedHeard = 0
        stopped.start { stoppedHeard += 1 }
        stopped.stop()

        // A second watcher on the same folder says when the write has been delivered,
        // so the test waits on an event rather than a clock.
        let running = FolderWatcher(folder: root)
        defer { running.stop() }
        let changed = expectation(description: "the running watcher hears the write")
        changed.assertForOverFulfill = false
        running.start { changed.fulfill() }
        try Data("{}\n".utf8).write(to: root.appendingPathComponent("device.json"))

        await fulfillment(of: [changed], timeout: 10)
        XCTAssertEqual(stoppedHeard, 0, "a stopped watcher hears nothing")
    }
}
