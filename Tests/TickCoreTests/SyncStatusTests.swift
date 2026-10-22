import Foundation
import os
import XCTest
@testable import TickCore

/// Done means check 9: the footer's sync line says nothing while sync works, and the
/// right thing when it does not.
///
/// Every Mac here is a real ``SyncEngine`` started the way the app starts it, over a
/// temporary folder standing in for iCloud Drive's own.
@MainActor
final class SyncStatusTests: XCTestCase {
    private var container: URL!
    private var root: URL!

    override func setUp() async throws {
        container = try makeTemporaryCloudDrive(for: self)
        root = container.appendingPathComponent("Tick Sync", isDirectory: true)
    }

    /// What iCloud says about uploading this Mac's files, set by the test.
    private final class UploadVerdict: Sendable {
        private let error = OSAllocatedUnfairLock<NSError?>(initialState: nil)

        func set(_ value: NSError?) {
            error.withLock { $0 = value }
        }

        func read(_ url: URL) -> (any Error)? {
            error.withLock { $0 }
        }
    }

    private func startMac(
        _ name: String, hardware: String, root: URL? = nil, uploads: UploadVerdict = UploadVerdict()
    ) async throws -> SyncEngine {
        let database = try TaskDatabase.inMemory()
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        try await store.load()
        let setup = SyncSetup(
            root: root ?? self.root, hardware: hardware, name: name,
            lockURL: container.appendingPathComponent("\(hardware).lock"),
            backupURL: container.appendingPathComponent("\(hardware)-backup.sqlite"),
            uploadError: uploads.read)
        let engine = try await SyncEngine.start(store: store, database: database, setup: setup)
        return try XCTUnwrap(engine)
    }

    /// Move a Mac's clock on, as time passing does.
    private func advance(_ engine: SyncEngine, days: Double) {
        guard let clock = engine.store.clock as? FixedClock else { return XCTFail("tests run on a fixed clock") }
        engine.store.clock = clock.advanced(by: days * 24 * 60 * 60)
    }

    private func ownFolder(of engine: SyncEngine) -> URL {
        root.appendingPathComponent("devices/\(engine.folder.device.rawValue)", isDirectory: true)
    }

    // MARK: - All well

    func testNothingIsSaidWhileSyncWorks() async throws {
        let a = try await startMac("Mac A", hardware: "HW-A")
        let b = try await startMac("Mac B", hardware: "HW-B")
        a.store.add(title: "from A")
        try await a.publish()
        try await b.pull()
        b.store.add(title: "from B")
        try await b.publish()
        try await a.pull()

        XCTAssertNil(a.problem)
        XCTAssertNil(b.problem)
        XCTAssertNotNil(a.store.tasks.first { $0.title == "from B" })
    }

    // MARK: - This Mac's own trouble

    func testICloudDriveOffIsSaidAndTickNeverCreatesItsFolder() async throws {
        let cloudDocs = container.appendingPathComponent("com~apple~CloudDocs", isDirectory: true)
        let a = try await startMac("Mac A", hardware: "HW-A", root: cloudDocs.appendingPathComponent("Tick Sync"))

        XCTAssertEqual(a.problem, .iCloudDriveOff)
        XCTAssertEqual(a.problem?.message, "iCloud Drive is off. Not syncing.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: cloudDocs.path), "Tick never creates iCloud Drive's folder")

        // Turned on again: the next publish proves the folder works.
        try FileManager.default.createDirectory(at: cloudDocs, withIntermediateDirectories: false)
        try await a.pull()
        XCTAssertTrue(a.wantsPublish, "a failed write is tried again without a local change")
        try await a.publish()
        XCTAssertNil(a.problem)
    }

    func testICloudDriveTurnedOffWhileTickRunsIsSaidAtTheNextPull() async throws {
        let a = try await startMac("Mac A", hardware: "HW-A")
        XCTAssertNil(a.problem)
        try FileManager.default.removeItem(at: container)

        try await a.pull()
        XCTAssertEqual(a.problem, .iCloudDriveOff)
    }

    func testAFolderThatCannotBeWrittenIsSaidUntilAWriteSucceeds() async throws {
        let a = try await startMac("Mac A", hardware: "HW-A")
        let folder = ownFolder(of: a)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        }

        a.store.add(title: "cannot go out yet")
        do {
            try await a.publish()
            XCTFail("the folder refuses the write")
        } catch {}
        XCTAssertEqual(a.problem, .cannotWrite)
        XCTAssertEqual(a.problem?.message, "Can't write to iCloud Drive. Not syncing.")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try await a.publish()
        XCTAssertNil(a.problem)
    }

    func testADatabaseErrorWhilePublishingIsNotAnICloudProblem() async throws {
        let a = try await startMac("Mac A", hardware: "HW-A")
        try await a.store.writeQueue?.shutdown()

        do {
            try await a.publish()
            XCTFail("the store cannot save")
        } catch {}
        XCTAssertNil(a.problem, "nothing was wrong with the folder")
    }

    func testICloudsQuotaErrorOnThisMacsFilesSaysStorageIsFull() async throws {
        let uploads = UploadVerdict()
        let a = try await startMac("Mac A", hardware: "HW-A", uploads: uploads)
        XCTAssertNil(a.problem)

        uploads.set(NSError(domain: NSCocoaErrorDomain, code: NSUbiquitousFileNotUploadedDueToQuotaError))
        try await a.pull()
        XCTAssertEqual(a.problem, .storageFull)
        XCTAssertEqual(a.problem?.message, "iCloud storage is full. Not syncing.")

        // CloudKit's own code, however deep it is wrapped.
        let cloudKit = NSError(domain: "CKErrorDomain", code: 25)
        uploads.set(NSError(domain: NSCocoaErrorDomain, code: NSUbiquitousFileUnavailableError, userInfo: [NSUnderlyingErrorKey: cloudKit]))
        try await a.publish()
        XCTAssertEqual(a.problem, .storageFull)

        // Any other upload trouble is iCloud's to retry, and not storage.
        uploads.set(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet))
        try await a.pull()
        XCTAssertNil(a.problem)

        uploads.set(nil)
        try await a.pull()
        XCTAssertNil(a.problem)
    }

    // MARK: - The other Mac

    func testANewerTickOnTheOtherMacAsksToUpdateThisOneAndAFailedListingDoesNotFlickerIt() async throws {
        let a = try await startMac("Mac A", hardware: "HW-A")
        let b = try await startMac("Mac B", hardware: "HW-B")
        try await a.pull()
        let newer = ownFolder(of: b).appendingPathComponent("ops-ffffffffffffffff-1.jsonl")
        let line = #"{"v":\#(newerSyncFormat),"device":"\#(b.folder.device.rawValue)","gen":"ffffffffffffffff","seq":1,"op":"set","field":"colour","value":"teal"}"#
        try Data((line + "\n").utf8).write(to: newer)

        try await a.pull()
        XCTAssertEqual(a.problem, .updateThisMac)
        XCTAssertEqual(a.problem?.message, "Update Tick on this Mac to sync.", "B runs a newer Tick: this one is behind")

        // A pull that cannot list B's folder reads nothing of B's, and so changes nothing.
        let folderOfB = ownFolder(of: b)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folderOfB.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folderOfB.path)
        }
        try await a.pull()
        XCTAssertEqual(a.problem, .updateThisMac, "still there, not flickering away")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folderOfB.path)
        try FileManager.default.removeItem(at: newer)
        try await a.pull()
        XCTAssertNil(a.problem, "gone once everything of B's is readable")
    }

    func testATornDeviceFileDoesNotFlickerAnUpdateRequestAway() async throws {
        let a = try await startMac("Mac A", hardware: "HW-A")
        let b = try await startMac("Mac B", hardware: "HW-B")
        try await a.pull()
        let newer = ownFolder(of: b).appendingPathComponent("ops-ffffffffffffffff-1.jsonl")
        let line = #"{"v":\#(newerSyncFormat),"device":"\#(b.folder.device.rawValue)","gen":"ffffffffffffffff","seq":1,"op":"set","field":"colour","value":"teal"}"#
        try Data((line + "\n").utf8).write(to: newer)
        try await a.pull()
        XCTAssertEqual(a.problem, .updateThisMac)

        // B's device.json caught half written, and its log not readable this pull.
        let deviceFile = ownFolder(of: b).appendingPathComponent("device.json")
        try Data(#"{"v":1,"devi"#.utf8).write(to: deviceFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: newer.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: newer.path)
        }
        try await a.pull()
        XCTAssertEqual(a.problem, .updateThisMac, "a torn device.json is not a clean read")

        try FileManager.default.removeItem(at: newer)
        try await b.writeDeviceFile()
        try await a.pull()
        XCTAssertNil(a.problem, "gone once B's device.json reads cleanly and nothing of B's is too new")
    }

    func testAnOtherMacThatCannotReadThisOnesFormatIsNamedForAnUpdate() async throws {
        let a = try await startMac("Mac A", hardware: "HW-A")
        _ = try await startMac("Mac B", hardware: "HW-B")
        try await a.pull()
        XCTAssertNil(a.problem, "both read what the other writes")

        // A stands in for a newer Tick writing a format B's Tick says it does not read.
        a.writesFormat = SyncWire.version + 1
        XCTAssertEqual(a.problem, .updateTick(on: "Mac B"))
        XCTAssertEqual(a.problem?.message, "Update Tick on Mac B to sync.")
    }

    func testADeviceFileFromBeforeTickSaidWhatItReadsReadsAsTheFirstFormat() {
        let data = Data(#"{"v":1,"device":"0123456789abcdef","name":"Mac B","hardware":"HW-B","heartbeat":0}"#.utf8)
        guard case .value(let info) = SyncFiles.decodeDevice(data) else { return XCTFail("a 4b device.json still reads") }
        XCTAssertEqual(info.reads, 1)

        let written = try? SyncFiles.encode(SyncDeviceInfo(device: info.device, name: "Mac B", hardware: "HW-B"))
        guard let written, case .value(let back) = SyncFiles.decodeDevice(written) else { return XCTFail("round trip") }
        XCTAssertEqual(back.reads, SyncWire.version, "this Tick says what it reads")
    }

    func testAnUnreadableDeviceFileAsksToUpdateThisMac() async throws {
        let a = try await startMac("Mac A", hardware: "HW-A")
        let other = root.appendingPathComponent("devices/0123456789abcdef", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data(#"{"v":\#(newerSyncFormat),"device":"0123456789abcdef"}"#.utf8).write(to: other.appendingPathComponent("device.json"))

        try await a.pull()
        XCTAssertEqual(a.problem, .updateThisMac)
    }

    func testAnOtherMacSilentForMoreThanSevenDaysIsSaid() async throws {
        let a = try await startMac("Mac A", hardware: "HW-A")
        _ = try await startMac("Mac B", hardware: "HW-B")

        advance(a, days: 7.9)
        try await a.pull()
        XCTAssertNil(a.problem, "seven whole days is still quiet")

        advance(a, days: 0.2)
        try await a.pull()
        XCTAssertEqual(a.problem, .silent(name: "Mac B", days: 8))
        XCTAssertEqual(a.problem?.message, "Haven't heard from Mac B in 8 days.")
    }

    func testAnOtherMacThatRunsWithoutEditingKeepsItsHeartbeat() async throws {
        let a = try await startMac("Mac A", hardware: "HW-A")
        let b = try await startMac("Mac B", hardware: "HW-B")

        // Ten days of B running with no edits at all: each new day, B looks at the
        // folder, as the day change makes it, and owes only its heartbeat.
        for _ in 1...10 {
            advance(a, days: 1)
            advance(b, days: 1)
            try await b.pull()
            XCTAssertTrue(b.wantsPublish, "a day on, B's heartbeat is due")
            try await b.publish()
            XCTAssertFalse(b.wantsPublish)
            try await a.pull()
            XCTAssertNil(a.problem)
        }
    }

    func testTheHeartbeatIsDueEachNewCalendarDayHoweverLateTheLastOne() async throws {
        let b = try await startMac("Mac B", hardware: "HW-B")
        let calendar = b.store.calendar
        let midnight = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: b.store.now)))

        b.store.clock = FixedClock(now: midnight.addingTimeInterval(-60), calendar: calendar)
        XCTAssertFalse(b.wantsPublish, "written today already")
        try await b.publish()

        b.store.clock = FixedClock(now: midnight.addingTimeInterval(60), calendar: calendar)
        XCTAssertTrue(b.wantsPublish, "a heartbeat written a minute before midnight is due a minute after it")
    }

    func testAnUpdateRequestForAMacWhoseFolderIsGoneLeaves() async throws {
        let a = try await startMac("Mac A", hardware: "HW-A")
        let b = try await startMac("Mac B", hardware: "HW-B")
        let line = #"{"v":\#(newerSyncFormat),"device":"\#(b.folder.device.rawValue)","gen":"ffffffffffffffff","seq":1,"op":"set","field":"colour","value":"teal"}"#
        try Data((line + "\n").utf8).write(to: ownFolder(of: b).appendingPathComponent("ops-ffffffffffffffff-1.jsonl"))
        try await a.pull()
        XCTAssertEqual(a.problem, .updateThisMac)

        try FileManager.default.removeItem(at: ownFolder(of: b))
        try await a.pull()
        XCTAssertNil(a.problem, "nothing of B's is left to read")
    }

    func testFoldersFromThisMacsOwnPastAreNeverWarnedAbout() async throws {
        let a = try await startMac("Mac A", hardware: "HW-A")
        let past = SyncFolder(root: root, device: SyncDeviceID(rawValue: "00000000000000aa"))
        let longAgo = HybridLogicalClock.milliseconds(Fixtures.clock.now.addingTimeInterval(-60 * 24 * 60 * 60))
        try await past.writeDevice(SyncDeviceInfo(device: past.device, name: "Mac A", hardware: "HW-A", heartbeat: longAgo))
        let line = #"{"v":\#(newerSyncFormat),"device":"00000000000000aa","gen":"aaaaaaaaaaaaaaaa","seq":1,"op":"set","field":"colour","value":"teal"}"#
        try Data((line + "\n").utf8).write(to: root.appendingPathComponent("devices/00000000000000aa/ops-aaaaaaaaaaaaaaaa-1.jsonl"))

        try await a.pull()
        XCTAssertNil(a.problem, "neither silent nor too new: it is this Mac's own past")
    }

    func testAnOlderFolderOfThisMacWithANewerDeviceFileIsStillItsOwnPast() async throws {
        let a = try await startMac("Mac A", hardware: "HW-A")
        let past = root.appendingPathComponent("devices/00000000000000aa", isDirectory: true)
        try FileManager.default.createDirectory(at: past, withIntermediateDirectories: true)
        let deviceFile = #"{"v":\#(newerSyncFormat),"device":"00000000000000aa","name":"Mac A","hardware":"HW-A","heartbeat":0}"#
        try Data(deviceFile.utf8).write(to: past.appendingPathComponent("device.json"))

        try await a.pull()
        XCTAssertNotNil(a.stopped[SyncDeviceID(rawValue: "00000000000000aa")], "still not read")
        XCTAssertNil(a.problem, "its hardware says it is this Mac's own past")
    }

    func testANewerLineInThisMacsOwnEarlierLogIsNeverWarnedAbout() async throws {
        let a = try await startMac("Mac A", hardware: "HW-A")
        let own = a.folder.device
        let earlier = ownFolder(of: a).appendingPathComponent("ops-ffffffffffffffff-1.jsonl")
        let line = #"{"v":\#(newerSyncFormat),"device":"\#(own.rawValue)","gen":"ffffffffffffffff","seq":1,"op":"set","field":"colour","value":"teal"}"#
        try Data((line + "\n").utf8).write(to: earlier)

        try await a.pull()
        XCTAssertEqual(a.stopped[own], "format version \(newerSyncFormat)", "reading this Mac's own past still stops there")
        XCTAssertNil(a.problem)

        try FileManager.default.removeItem(at: earlier)
        try await a.pull()
        XCTAssertNil(a.stopped[own], "never carried over")
        XCTAssertNil(a.problem)
    }

    func testANewerSnapshotOfThisMacsOwnIsNeverWarnedAbout() async throws {
        let a = try await startMac("Mac A", hardware: "HW-A")
        let own = a.folder.device
        let snapshot = ownFolder(of: a).appendingPathComponent("snapshot.json")
        try Data(#"{"v":\#(newerSyncFormat),"device":"\#(own.rawValue)","covers":{},"records":{}}"#.utf8).write(to: snapshot)

        try await a.pull()
        XCTAssertEqual(a.stopped[own], "format version \(newerSyncFormat)", "reading this Mac's own snapshot still stops there")
        XCTAssertNil(a.problem)

        try FileManager.default.removeItem(at: snapshot)
        try await a.pull()
        XCTAssertNil(a.stopped[own], "never carried over")
        XCTAssertNil(a.problem)
    }

    func testAnOtherMacsOlderFolderDoesNotMakeItLookSilent() async throws {
        let a = try await startMac("Mac A", hardware: "HW-A")
        _ = try await startMac("Mac B", hardware: "HW-B")
        let older = SyncFolder(root: root, device: SyncDeviceID(rawValue: "00000000000000bb"))
        let longAgo = HybridLogicalClock.milliseconds(Fixtures.clock.now.addingTimeInterval(-60 * 24 * 60 * 60))
        try await older.writeDevice(SyncDeviceInfo(device: older.device, name: "Mac B", hardware: "HW-B", heartbeat: longAgo))

        try await a.pull()
        XCTAssertNil(a.problem, "Mac B's newest heartbeat counts")
    }
}
