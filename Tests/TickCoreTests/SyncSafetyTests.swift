import Foundation
import GRDB
import XCTest
@testable import TickCore

/// Done means check 5: sync never loses or corrupts anything, whatever the folder holds.
///
/// Slice 3a's cases - appends, recovery, partial lines, conflict copies, unreadable
/// files, newer formats, restores, gaps, a missing iCloud Drive, a full disk - through
/// real files in a temporary folder. Snapshots, the single-instance lock, the pre-sync
/// backup and republishing a deleted folder arrive with slice 3b.
@MainActor
final class SyncSafetyTests: XCTestCase {
    private var container: URL!
    private var root: URL { container.appendingPathComponent("Tick Sync", isDirectory: true) }

    override func setUp() async throws {
        container = try makeTemporaryCloudDrive(for: self)
    }

    private func mac(_ name: String, database: TaskDatabase? = nil) async throws -> SimulatedMac {
        try await SimulatedMac(name, folder: root, database: database)
    }

    private func logFiles(of device: String) throws -> [URL] {
        let folder = root.appendingPathComponent("devices/\(device)", isDirectory: true)
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("ops-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// One line of `device`'s log, as its Tick would write it.
    private func line(_ action: SyncOp.Action, task: UUID, device: String, generation: String = "aaaa", seq: Int64, wall: Int64 = 1_790_000_000_000) throws -> Data {
        let stamp = SyncStamp(wall: wall, counter: seq, device: SyncDeviceID(rawValue: device))
        return try SyncWire.encode(SyncEnvelope(op: SyncOp(taskID: task, action: action, stamp: stamp), generation: generation, seq: seq))
    }

    /// Every line a new task needs, numbered from `seq`.
    private func newTask(_ id: UUID, title: String, device: String, generation: String = "aaaa", from seq: Int64 = 1) throws -> Data {
        var task = Fixtures.task(id: id, title: title)
        task.sortKey = 1
        var data = Data()
        for (offset, field) in SyncField.allCases.enumerated() {
            data += try line(.set(field, field.value(of: task)), task: id, device: device, generation: generation, seq: seq + Int64(offset))
        }
        return data
    }

    private func write(_ data: Data, toLog name: String, of device: String) throws {
        let folder = root.appendingPathComponent("devices/\(device)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent(name))
    }

    // MARK: - Partial lines

    func testAHalfWrittenLineFromTheOtherMacIsIgnoredUntilItIsCompleteThenApplied() async throws {
        let a = try await mac("mac-a")
        let id = UUID()
        let whole = try newTask(id, title: "buy milk", device: "mac-b")
        try write(whole.dropLast(20), toLog: "ops-aaaa-1.jsonl", of: "mac-b")

        try await a.engine?.pull()
        XCTAssertNil(a.store.task(id: id), "seven of its eight fields are not a task yet")

        try write(whole, toLog: "ops-aaaa-1.jsonl", of: "mac-b")
        try await a.engine?.pull()
        XCTAssertEqual(a.store.task(id: id)?.title, "buy milk")
    }

    func testThisMacRecoversFromItsOwnHalfWrittenTailWithoutGluingAnythingOntoIt() async throws {
        let database = try TaskDatabase.inMemory()
        let first = try await mac("mac-a", database: database)
        let before = first.store.add(title: "written before the crash")
        try await first.publish()
        let oldLog = try XCTUnwrap(try logFiles(of: "mac-a").first)
        // The crash: half a line left at the end of this Mac's own log.
        let handle = try FileHandle(forWritingTo: oldLog)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"count":0,"device":"mac-a","gen"#.utf8))
        try handle.close()
        let tail = try Data(contentsOf: oldLog)

        let relaunched = try await mac("mac-a", database: database)
        relaunched.store.add(title: "written after the crash")
        try await relaunched.publish()

        XCTAssertEqual(try Data(contentsOf: oldLog), tail, "nothing was ever appended after the half line")
        XCTAssertEqual(try logFiles(of: "mac-a").count, 2, "the relaunch wrote a new file of its own")

        let b = try await mac("mac-b")
        try await b.engine?.pull()
        XCTAssertEqual(Set(b.store.tasks.map(\.title)), ["written before the crash", "written after the crash"])
        XCTAssertNotNil(b.store.task(id: before.id))
    }

    // MARK: - What is read

    func testAConflictCopyIsReadAndTemporaryFilesAreNot() async throws {
        let a = try await mac("mac-a")
        let original = UUID()
        let inTheCopy = UUID()
        let inTemporaryFiles = UUID()
        try write(try newTask(original, title: "in the log", device: "mac-b"), toLog: "ops-aaaa-1.jsonl", of: "mac-b")
        try write(try newTask(inTheCopy, title: "in the conflict copy", device: "mac-b", from: 9), toLog: "ops-aaaa-1 2.jsonl", of: "mac-b")
        for temporary in ["ops-aaaa-1.jsonl.tmp", ".ops-aaaa-2.jsonl.icloud", "~ops-aaaa-2.jsonl", "ops-aaaa-2.jsonl.sb-1234", "Ops-AAAA-2.jsonl"] {
            try write(try newTask(inTemporaryFiles, title: "in a temporary file", device: "mac-b", from: 17), toLog: temporary, of: "mac-b")
        }

        try await a.engine?.pull()
        XCTAssertEqual(a.store.task(id: original)?.title, "in the log")
        XCTAssertEqual(a.store.task(id: inTheCopy)?.title, "in the conflict copy")
        XCTAssertNil(a.store.task(id: inTemporaryFiles))
    }

    func testOnlyTheNamesTickWritesAreRead() {
        XCTAssertEqual(SyncFileName("ops-0123abcd-1.jsonl"), .log(generation: "0123abcd", number: 1, copy: 0))
        XCTAssertEqual(SyncFileName("ops-0123abcd-12 2.jsonl"), .log(generation: "0123abcd", number: 12, copy: 2))
        XCTAssertEqual(SyncFileName("snapshot.json"), .snapshot(copy: 0))
        XCTAssertEqual(SyncFileName("snapshot 3.json"), .snapshot(copy: 3))
        XCTAssertEqual(SyncFileName("device.json"), .device(copy: 0))
        for ignored in ["ops-0123abcd-1.json", "ops--1.jsonl", "ops-XYZ-1.jsonl", "ops-0123-0.jsonl", "ops-0123-x.jsonl",
                        ".snapshot.json.icloud", "snapshot.json.tmp", "snapshot 0.json", "snapshot x.json", "notes.txt", "ops-0123-1 .jsonl", "ops-０１-1.jsonl", "ops-01-１.jsonl"] {
            XCTAssertNil(SyncFileName(ignored), ignored)
        }
    }

    func testAnUnreadableOrGarbageFileIsSkippedAndTheListIsUntouched() async throws {
        let a = try await mac("mac-a")
        let mine = a.store.add(title: "mine")
        let good = UUID()
        try write(Data([0xFF, 0xFE, 0x00, 0x13, 0x37]) + Data("\nnot json at all\n{\"v\":1}\n".utf8), toLog: "ops-bbbb-1.jsonl", of: "mac-b")
        try write(try newTask(good, title: "readable", device: "mac-b"), toLog: "ops-aaaa-1.jsonl", of: "mac-b")
        try write(try newTask(UUID(), title: "locked away", device: "mac-b", generation: "cccc"), toLog: "ops-cccc-1.jsonl", of: "mac-b")
        let locked = root.appendingPathComponent("devices/mac-b/ops-cccc-1.jsonl")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }

        let read = try await XCTUnwrap(a.engine).pull()
        XCTAssertFalse(read.problems.isEmpty, "the garbage and the unreadable file are logged")
        XCTAssertEqual(Set(a.store.tasks.map(\.title)), ["mine", "readable"])
        XCTAssertEqual(a.store.task(id: mine.id)?.title, "mine")
    }

    func testALineSignedByAnotherDeviceInsideADevicesFolderIsRejected() async throws {
        let a = try await mac("mac-a")
        let forged = UUID()
        try write(try newTask(forged, title: "forged", device: "mac-c"), toLog: "ops-aaaa-1.jsonl", of: "mac-b")
        let read = try await XCTUnwrap(a.engine).pull()
        XCTAssertNil(a.store.task(id: forged))
        XCTAssertFalse(read.problems.isEmpty)
    }

    // MARK: - Newer formats

    func testALineFromANewerTickStopsThatDeviceWithoutSkippingAndIsAppliedOnceReadable() async throws {
        let a = try await mac("mac-a")
        let id = UUID()
        let newer = Data(#"{"v":2,"device":"mac-b","gen":"aaaa","seq":9,"op":"set","field":"colour","value":"teal"}"#.utf8) + Data("\n".utf8)
        let rename = try line(.set(.title, .text("renamed after the newer line")), task: id, device: "mac-b", seq: 10, wall: 1_790_000_009_000)
        try write(try newTask(id, title: "buy milk", device: "mac-b") + newer + rename, toLog: "ops-aaaa-1.jsonl", of: "mac-b")

        let read = try await XCTUnwrap(a.engine).pull()
        XCTAssertEqual(read.stopped[SyncDeviceID(rawValue: "mac-b")], "format version 2")
        XCTAssertEqual(a.store.task(id: id)?.title, "buy milk", "everything before the newer line is applied")
        try await a.store.flush()
        XCTAssertEqual(try a.database.loadPositions()[SyncLogPosition(device: SyncDeviceID(rawValue: "mac-b"), generation: "aaaa")], 8,
                       "and the position stops before it")

        // The Mac that wrote it later writes what this Tick can read in its place, as an
        // update of this Mac's Tick would make it readable: reading resumes there.
        let readable = try line(.set(.notes, .text("now readable")), task: id, device: "mac-b", seq: 9, wall: 1_790_000_008_500)
        try write(try newTask(id, title: "buy milk", device: "mac-b") + readable + rename, toLog: "ops-aaaa-1.jsonl", of: "mac-b")
        let resumed = try await XCTUnwrap(a.engine).pull()
        XCTAssertTrue(resumed.stopped.isEmpty)
        XCTAssertEqual(a.store.task(id: id)?.notes, "now readable")
        XCTAssertEqual(a.store.task(id: id)?.title, "renamed after the newer line")
    }

    /// iCloud conflict versions cannot be made in a temporary folder, so each file's
    /// contents, versions included, are handed to the reader directly.
    func testConflictVersionsStayUnresolvedWhenALineFromANewerTickStopsTheirDevice() throws {
        let owner = SyncDeviceID(rawValue: "mac-b")
        let newer = Data(#"{"v":2,"device":"mac-b","gen":"aaaa","seq":99,"op":"set","field":"colour","value":"teal"}"#.utf8) + Data("\n".utf8)
        let folder = root.appendingPathComponent("devices/mac-b", isDirectory: true)
        let files = (1...3).map { (number: $0, copy: 0, url: folder.appendingPathComponent("ops-aaaa-\($0).jsonl")) }
        let versions = files.map { Set([container.appendingPathComponent("versions/\($0.number)")]) }
        let lines = try files.map { try newTask(UUID(), title: "in file \($0.number)", device: "mac-b", from: Int64($0.number) * 100) }

        func read(_ contents: [SyncLogContents]) -> SyncFolderRead {
            var result = SyncFolderRead()
            SyncFolder.readLogs(of: owner, ["aaaa": files], after: [:], into: &result) { url in
                contents[files.firstIndex { $0.url == url } ?? 0]
            }
            return result
        }
        func clean(_ index: Int) -> SyncLogContents {
            SyncLogContents(data: [lines[index], lines[index]], versions: versions[index])
        }

        let stoppedInFile = read([clean(0), SyncLogContents(data: [newer, lines[1]], versions: versions[1]), clean(2)])
        XCTAssertEqual(stoppedInFile.stopped[owner], "format version 2")
        XCTAssertEqual(stoppedInFile.resolvable, [files[0].url: versions[0]],
                       "a stop in the file itself leaves its versions, and every later file's, unresolved")

        let stoppedInVersion = read([clean(0), SyncLogContents(data: [lines[1], newer + lines[1]], versions: versions[1]), clean(2)])
        XCTAssertEqual(stoppedInVersion.stopped[owner], "format version 2")
        XCTAssertEqual(stoppedInVersion.resolvable, [files[0].url: versions[0]],
                       "so does a stop in one of its conflict versions")

        let unreadVersion = read([clean(0), SyncLogContents(data: [lines[1]], versions: nil, problems: ["a conflict version"]), clean(2)])
        XCTAssertTrue(unreadVersion.stopped.isEmpty)
        XCTAssertEqual(unreadVersion.resolvable, [files[0].url: versions[0], files[2].url: versions[2]],
                       "a version that could not be read keeps only its own file's versions")
        XCTAssertEqual(unreadVersion.problems, ["a conflict version"])
        XCTAssertEqual(Set(unreadVersion.ops.map(\.taskID)).count, 3, "and what it did read is still applied")
    }

    // MARK: - Gaps, restores

    func testALogFileThatArrivesLateIsStillReadWhenItComes() async throws {
        let a = try await mac("mac-a")
        let early = UUID()
        let late = UUID()
        // File 2 arrives before file 1.
        try write(try newTask(late, title: "in file two", device: "mac-b", from: 9), toLog: "ops-aaaa-2.jsonl", of: "mac-b")
        try await a.engine?.pull()
        XCTAssertEqual(a.store.task(id: late)?.title, "in file two")
        try await a.store.flush()
        XCTAssertNil(try a.database.loadPositions()[SyncLogPosition(device: SyncDeviceID(rawValue: "mac-b"), generation: "aaaa")],
                     "the position does not jump the gap")

        try write(try newTask(early, title: "in file one", device: "mac-b"), toLog: "ops-aaaa-1.jsonl", of: "mac-b")
        try await a.engine?.pull()
        XCTAssertEqual(a.store.task(id: early)?.title, "in file one")
        try await a.store.flush()
        XCTAssertEqual(try a.database.loadPositions()[SyncLogPosition(device: SyncDeviceID(rawValue: "mac-b"), generation: "aaaa")], 16)
    }

    func testARestoredDatabaseNeitherReusesFileNamesNorCorruptsTheOtherMacsReads() async throws {
        let database = try DatabaseQueue(configuration: TaskDatabase.configuration())
        try Migrations.migrate(database)
        let a = try await mac("mac-a", database: TaskDatabase(writer: database))
        a.store.add(title: "before the backup")
        try await a.publish()
        let backup = try DatabaseQueue(configuration: TaskDatabase.configuration())
        try database.backup(to: backup)

        a.store.add(title: "after the backup")
        try await a.publish()
        let b = try await mac("mac-b")
        try await b.engine?.pull()
        let namesBefore = Set(try logFiles(of: "mac-a").map(\.lastPathComponent))

        // The Mac's disk is restored from the backup: its sync state, clock and outbox go
        // back in time with it.
        let restored = try await mac("mac-a", database: TaskDatabase(writer: backup))
        try await restored.engine?.pull()
        XCTAssertNotNil(restored.task("after the backup"), "it reads back what it wrote after the backup")
        restored.store.add(title: "after the restore")
        try await restored.publish()

        let namesAfter = Set(try logFiles(of: "mac-a").map(\.lastPathComponent))
        XCTAssertTrue(namesBefore.isSubset(of: namesAfter), "no file was replaced")
        XCTAssertGreaterThan(namesAfter.count, namesBefore.count, "the restored Mac wrote new names")
        try await b.engine?.pull()
        XCTAssertEqual(Set(b.store.tasks.map(\.title)), ["before the backup", "after the backup", "after the restore"])
    }

    // MARK: - The folder itself

    func testWithICloudDriveOffNothingIsCreatedAndTheChangesWait() async throws {
        let missing = container.appendingPathComponent("com~apple~CloudDocs", isDirectory: true)
        let a = try await SimulatedMac("mac-a", folder: missing.appendingPathComponent("Tick Sync", isDirectory: true))
        a.store.add(title: "made while iCloud Drive is off")
        do {
            try await a.publish()
            XCTFail("publishing should fail with iCloud Drive off")
        } catch let error as SyncFolderError {
            XCTAssertEqual(error, .containerMissing(missing.path))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path), "Tick never creates iCloud Drive's folder")
        XCTAssertEqual(try a.database.loadOutbox().count, SyncField.allCases.count, "the change waits in the outbox")
    }

    func testAWriteThatFailsLeavesLocalDataIntactAndARetryWritesANewFile() async throws {
        let a = try await mac("mac-a")
        a.store.add(title: "first")
        try await a.publish()
        let folder = root.appendingPathComponent("devices/mac-a", isDirectory: true)
        let firstLog = try XCTUnwrap(try logFiles(of: "mac-a").first)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: firstLog.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: firstLog.path)
        }

        let second = a.store.add(title: "second, written while the folder refuses writes")
        do {
            try await a.publish()
            XCTFail("the write should fail")
        } catch {
            // Expected: the folder cannot be written.
        }
        XCTAssertEqual(a.store.task(id: second.id)?.title, "second, written while the folder refuses writes")
        XCTAssertEqual(try a.database.loadOutbox().count, SyncField.allCases.count, "its ops wait in the outbox")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try await a.publish()
        XCTAssertEqual(try a.database.loadOutbox().count, 0)
        XCTAssertEqual(try logFiles(of: "mac-a").count, 2, "the retry went to a new file, never after a failed write")
        let b = try await mac("mac-b")
        try await b.engine?.pull()
        XCTAssertEqual(Set(b.store.tasks.map(\.title)), ["first", "second, written while the folder refuses writes"])
    }

    func testALogRotatesBeforeItGrowsPastItsSize() async throws {
        let a = try await mac("mac-a")
        let long = String(repeating: "a long title to fill the log ", count: 400)
        for index in 0..<30 {
            a.store.add(title: "\(index) \(long)")
            try await a.publish()
        }
        let files = try logFiles(of: "mac-a")
        XCTAssertGreaterThan(files.count, 1)
        for file in files.dropLast() {
            let size = try XCTUnwrap(file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            XCTAssertLessThan(size, SyncFolder.rotationSize + 20_000, file.lastPathComponent)
        }
        let b = try await mac("mac-b")
        try await b.engine?.pull()
        XCTAssertEqual(b.store.tasks.count, 30)
    }

    func testFileWorkIsOffTheMainActor() async throws {
        let a = try await mac("mac-a")
        let b = try await mac("mac-b")
        a.store.add(title: "buy milk")
        try await a.publish()
        try await b.engine?.pull()
        XCTAssertEqual(b.store.tasks.count, 1)
        XCTAssertFalse(SyncFolder.anyFileWorkOnMainThread, "every coordinated read and write ran off the main thread")
    }
}
