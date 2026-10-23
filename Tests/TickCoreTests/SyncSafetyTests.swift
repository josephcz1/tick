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

    /// How many lines ``newTask(_:title:device:generation:from:)`` writes.
    private let linesPerTask = Int64(SyncField.allCases.count)

    /// Every line a new task needs, numbered from `seq`: the optional format 2 fields
    /// first, so the last line is one a task cannot exist without.
    private func newTask(_ id: UUID, title: String, device: String, generation: String = "aaaa", from seq: Int64 = 1) throws -> Data {
        var task = Fixtures.task(id: id, title: title)
        task.sortKey = 1
        var data = Data()
        let fields = SyncField.allCases.filter { !SyncField.formatOne.contains($0) } + SyncField.allCases.filter(SyncField.formatOne.contains)
        for (offset, field) in fields.enumerated() {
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
        XCTAssertNil(a.store.task(id: id), "a task missing one of its format 1 fields is not a task yet")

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
        let newer = Data(#"{"v":\#(newerSyncFormat),"device":"mac-b","gen":"aaaa","seq":\#(linesPerTask + 1),"op":"set","field":"colour","value":"teal"}"#.utf8) + Data("\n".utf8)
        let rename = try line(.set(.title, .text("renamed after the newer line")), task: id, device: "mac-b", seq: linesPerTask + 2, wall: 1_790_000_009_000)
        try write(try newTask(id, title: "buy milk", device: "mac-b") + newer + rename, toLog: "ops-aaaa-1.jsonl", of: "mac-b")

        let read = try await XCTUnwrap(a.engine).pull()
        XCTAssertEqual(read.stopped[SyncDeviceID(rawValue: "mac-b")], "format version \(newerSyncFormat)")
        XCTAssertEqual(a.store.task(id: id)?.title, "buy milk", "everything before the newer line is applied")
        try await a.store.flush()
        XCTAssertEqual(try a.database.loadPositions()[SyncLogPosition(device: SyncDeviceID(rawValue: "mac-b"), generation: "aaaa")], linesPerTask,
                       "and the position stops before it")

        // The Mac that wrote it later writes what this Tick can read in its place, as an
        // update of this Mac's Tick would make it readable: reading resumes there.
        let readable = try line(.set(.notes, .text("now readable")), task: id, device: "mac-b", seq: linesPerTask + 1, wall: 1_790_000_008_500)
        try write(try newTask(id, title: "buy milk", device: "mac-b") + readable + rename, toLog: "ops-aaaa-1.jsonl", of: "mac-b")
        let resumed = try await XCTUnwrap(a.engine).pull()
        XCTAssertTrue(resumed.stopped.isEmpty)
        XCTAssertEqual(a.store.task(id: id)?.notes, "now readable")
        XCTAssertEqual(a.store.task(id: id)?.title, "renamed after the newer line")
    }

    func testADeviceFileFromANewerTickStopsReadingThatMacUntilItIsReadable() async throws {
        try await assertAFileFromANewerTickStopsReadingItsMac("device.json")
    }

    func testASnapshotFromANewerTickStopsReadingThatMacUntilItIsReadable() async throws {
        try await assertAFileFromANewerTickStopsReadingItsMac("snapshot.json")
    }

    /// B's snapshot, log and device file each hold something readable; then `file` is
    /// replaced by what a newer Tick writes. Nothing of B's is read until it is readable.
    private func assertAFileFromANewerTickStopsReadingItsMac(_ file: String, line: UInt = #line) async throws {
        let b = try await mac("mac-b")
        let inSnapshot = b.store.add(title: "stretch #gym")
        try await b.publish()
        try await XCTUnwrap(b.engine).writeSnapshot()
        let inLog = b.store.add(title: "water the fern #home")
        try await b.publish()
        XCTAssertEqual(try logFiles(of: "mac-b").count, 1, line: line)
        XCTAssertEqual(Set(b.replica.tagColors.keys), ["gym", "home"], line: line)
        let url = root.appendingPathComponent("devices/mac-b/\(file)")
        let readable = try Data(contentsOf: url)
        try Data(#"{"v":\#(newerSyncFormat),"device":"mac-b"}"#.utf8).write(to: url)

        let a = try await mac("mac-a")
        let engine = try XCTUnwrap(a.engine)
        try await engine.pull()
        try await a.store.flush()
        XCTAssertEqual(engine.stopped[b.device], "format version \(newerSyncFormat)", line: line)
        XCTAssertNil(a.store.task(id: inSnapshot.id), "nothing from B's snapshot", line: line)
        XCTAssertNil(a.store.task(id: inLog.id), "nor from its log", line: line)
        XCTAssertTrue(a.replica.tagColors.isEmpty, "nor its tag colours", line: line)
        XCTAssertFalse(try a.database.loadPositions().keys.contains { $0.device == b.device }, "and no position moved", line: line)

        try readable.write(to: url)
        try await engine.pull()
        try await a.store.flush()
        XCTAssertTrue(engine.stopped.isEmpty, line: line)
        XCTAssertNotNil(a.store.task(id: inSnapshot.id), "once readable, all of it is read", line: line)
        XCTAssertNotNil(a.store.task(id: inLog.id), line: line)
        XCTAssertEqual(a.replica.tagColors, b.replica.tagColors, line: line)
    }

    /// iCloud conflict versions cannot be made in a temporary folder, so each file's
    /// contents, versions included, are handed to the reader directly.
    func testConflictVersionsStayUnresolvedWhenALineFromANewerTickStopsTheirDevice() throws {
        let owner = SyncDeviceID(rawValue: "mac-b")
        let newer = Data(#"{"v":\#(newerSyncFormat),"device":"mac-b","gen":"aaaa","seq":99,"op":"set","field":"colour","value":"teal"}"#.utf8) + Data("\n".utf8)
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
        XCTAssertEqual(stoppedInFile.stopped[owner], "format version \(newerSyncFormat)")
        XCTAssertEqual(stoppedInFile.resolvable, [files[0].url: versions[0]],
                       "a stop in the file itself leaves its versions, and every later file's, unresolved")

        let stoppedInVersion = read([clean(0), SyncLogContents(data: [lines[1], newer + lines[1]], versions: versions[1]), clean(2)])
        XCTAssertEqual(stoppedInVersion.stopped[owner], "format version \(newerSyncFormat)")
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
        try write(try newTask(late, title: "in file two", device: "mac-b", from: linesPerTask + 1), toLog: "ops-aaaa-2.jsonl", of: "mac-b")
        try await a.engine?.pull()
        XCTAssertEqual(a.store.task(id: late)?.title, "in file two")
        try await a.store.flush()
        XCTAssertNil(try a.database.loadPositions()[SyncLogPosition(device: SyncDeviceID(rawValue: "mac-b"), generation: "aaaa")],
                     "the position does not jump the gap")

        try write(try newTask(early, title: "in file one", device: "mac-b"), toLog: "ops-aaaa-1.jsonl", of: "mac-b")
        try await a.engine?.pull()
        XCTAssertEqual(a.store.task(id: early)?.title, "in file one")
        try await a.store.flush()
        XCTAssertEqual(try a.database.loadPositions()[SyncLogPosition(device: SyncDeviceID(rawValue: "mac-b"), generation: "aaaa")], linesPerTask * 2)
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

    func testAFailedWriteToARotatedFileMovesPastItSoNothingFollowsAHalfLine() async throws {
        let a = try await mac("mac-a")
        let generation = try XCTUnwrap(a.engine).folder.generation
        let long = String(repeating: "a long title to fill the log ", count: 400)
        for index in 0..<25 {
            a.store.add(title: "\(index) \(long)")
        }
        try await a.publish()
        let folder = root.appendingPathComponent("devices/mac-a", isDirectory: true)
        let full = folder.appendingPathComponent("ops-\(generation)-1.jsonl")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(full.resourceValues(forKeys: [.fileSizeKey]).fileSize), SyncFolder.rotationSize,
                                    "the next append rotates")

        // The file the append rotates to ends in half a line, as a write that failed part
        // way leaves it, and refuses this write too.
        let rotated = folder.appendingPathComponent("ops-\(generation)-2.jsonl")
        let halfLine = Data(#"{"v":1,"device":"mac-a","gen":""#.utf8)
        try halfLine.write(to: rotated)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: rotated.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: rotated.path)
        }
        let late = a.store.add(title: "written after the failed write")
        do {
            try await a.publish()
            XCTFail("the write should fail")
        } catch {
            // Expected: the rotated file cannot be written.
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: rotated.path)
        try await a.publish()
        XCTAssertEqual(try Data(contentsOf: rotated), halfLine, "nothing was appended after the half line")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("ops-\(generation)-3.jsonl").path),
                      "the retry went to a fresh file")
        let b = try await mac("mac-b")
        try await b.engine?.pull()
        XCTAssertEqual(b.store.tasks.count, 26)
        XCTAssertNotNil(b.store.task(id: late.id))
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

    // MARK: - Snapshots

    func testANewMacStartingEmptyPicksUpTheWholeListHiddenHistoryIncluded() async throws {
        let longAgo = Fixtures.date(2026, 9, 10, 9, 0)
        let history = Fixtures.task(title: "finished long ago", completedAt: longAgo, createdAt: longAgo, updatedAt: longAgo)
        let open = Fixtures.task(title: "still to do", dueAt: Fixtures.date(2026, 9, 25), plannedFor: Fixtures.date(2026, 9, 25))
        let a = try await SimulatedMac("mac-a", rows: [history, open], folder: root)
        try await XCTUnwrap(a.engine).bootstrap()
        XCTAssertNil(a.store.task(id: history.id), "A keeps it on disk but does not show it")
        XCTAssertTrue(try logFiles(of: "mac-a").isEmpty, "the list went out as a snapshot, not as ops")

        let b = try await mac("mac-b")
        try await b.engine?.pull()
        try await b.store.flush()
        XCTAssertEqual(b.store.task(id: open.id)?.title, "still to do")
        XCTAssertNil(b.store.task(id: history.id), "the old history stays hidden on the new Mac")
        XCTAssertEqual(try b.rowsOnDisk()[history.id]?.title, "finished long ago", "and on its disk, so nothing is lost")
    }

    func testASnapshotDeletesTheLogsItCoversAndAMacThatMissedThemLosesNothing() async throws {
        let a = try await mac("mac-a")
        let ids = (0..<20).map { a.store.add(title: "task \($0)").id }
        try await a.publish()
        a.store.toggleComplete(ids[0])
        a.store.delete(ids[1])
        try await a.publish()
        XCTAssertFalse(try logFiles(of: "mac-a").isEmpty)

        try await XCTUnwrap(a.engine).writeSnapshot()
        XCTAssertTrue(try logFiles(of: "mac-a").isEmpty, "every log the snapshot covers is gone")

        a.store.editTitle(ids[2], to: "renamed after the snapshot", reparse: false)
        try await a.publish()
        let b = try await mac("mac-b")
        try await b.engine?.pull()
        XCTAssertEqual(b.store.tasks.count, 19)
        XCTAssertTrue(b.store.task(id: ids[0])?.isCompleted ?? false)
        XCTAssertNil(b.store.task(id: ids[1]))
        XCTAssertEqual(b.store.task(id: ids[2])?.title, "renamed after the snapshot")
        XCTAssertEqual(b.replica.state, a.replica.state)
    }

    func testCompactionKeepsEachDeviceFolderSmallAtFiveThousandTasks() async throws {
        let friday = Fixtures.date(2026, 9, 25)
        let rows = (0..<5_000).map { index in
            Fixtures.task(title: "task \(index) #batch\(index % 9)", dueAt: index.isMultiple(of: 3) ? friday : nil,
                          plannedFor: index.isMultiple(of: 3) ? friday : nil, sortKey: Double(index) * SortKey.gap)
        }
        let a = try await SimulatedMac("mac-a", rows: rows, folder: root)
        try await XCTUnwrap(a.engine).bootstrap()
        // Long notes on a thousand tasks, twice: each round alone is past the threshold, so
        // publishing has to snapshot and delete logs to stay small.
        let long = String(repeating: "a long note about the task ", count: 60)
        for round in 0..<2 {
            for task in a.store.tasks.prefix(1_000) {
                a.store.editNotes(task.id, to: "\(round) \(long)")
            }
            try await a.publish()
        }

        let folder = root.appendingPathComponent("devices/mac-a", isDirectory: true)
        let logBytes = try logFiles(of: "mac-a").map { try XCTUnwrap($0.resourceValues(forKeys: [.fileSizeKey]).fileSize) }.reduce(0, +)
        XCTAssertLessThan(logBytes, SyncEngine.snapshotThreshold + SyncFolder.rotationSize, "the logs a snapshot covers were deleted")
        let sizes = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
            .map { try XCTUnwrap($0.resourceValues(forKeys: [.fileSizeKey]).fileSize) }
        let snapshot = try Data(contentsOf: folder.appendingPathComponent("snapshot.json")).count
        XCTAssertLessThan(sizes.reduce(0, +), snapshot + SyncEngine.snapshotThreshold + SyncFolder.rotationSize,
                          "the folder holds the snapshot and at most one threshold of log")
        XCTAssertLessThan(snapshot, 12_000_000, "5,000 tasks fit in a snapshot of a few megabytes")

        let b = try await mac("mac-b")
        try await b.engine?.pull()
        XCTAssertEqual(b.store.tasks.count, 5_000)
    }

    func testDeletingTheWholeSyncFolderMakesTickPublishEverythingAgain() async throws {
        let a = try await mac("mac-a")
        let before = a.store.add(title: "before the folder was deleted")
        try await a.publish()
        try FileManager.default.removeItem(at: root)

        let after = a.store.add(title: "after the folder was deleted")
        try await a.publish()

        let b = try await mac("mac-b")
        try await b.engine?.pull()
        XCTAssertNotNil(b.store.task(id: before.id), "republished")
        XCTAssertNotNil(b.store.task(id: after.id))
    }

    func testASnapshotPutOffWhileChangesAreHeldIsWrittenByTheNextPull() async throws {
        let a = try await mac("mac-a")
        let task = a.store.add(title: "buy milk")
        try await a.publish()
        let b = try await mac("mac-b")
        let engine = try XCTUnwrap(b.engine)

        b.store.holdsRemoteChanges = true
        try await engine.pull()
        XCTAssertNil(b.store.task(id: task.id), "held under the popover")
        let putOff = await engine.folder.hasOwnSnapshot()
        XCTAssertFalse(putOff, "a snapshot written now would miss the held change")

        b.store.holdsRemoteChanges = false
        XCTAssertEqual(b.store.task(id: task.id)?.title, "buy milk")
        try await engine.pull()
        let written = await engine.folder.hasOwnSnapshot()
        let logged = await engine.folder.bytesSinceSnapshot
        XCTAssertTrue(written, "the next pull writes it, with no local edit needed")
        XCTAssertEqual(logged, 0)
    }

    // MARK: - Turning sync on

    private func setup(hardware: String = "HW-1", lock: String = "sync.lock") -> SyncSetup {
        SyncSetup(
            root: root, hardware: hardware, name: "Test Mac",
            lockURL: container.appendingPathComponent(lock), backupURL: container.appendingPathComponent("tasks-backup-presync.sqlite"))
    }

    private func loadedStore(_ database: TaskDatabase) async throws -> TaskStore {
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        try await store.load()
        return store
    }

    func testAStartThatOutlastsTheQuitSavesNoIdentityAndTheNextLaunchSeedsAgain() async throws {
        let database = try TaskDatabase.inMemory()
        let made = Fixtures.task(title: "made before sync")
        try database.apply([.upsert(made, .created)])
        let store = try await loadedStore(database)
        // Quitting wrote for the last time while the start was still reading the folder.
        try await store.writeQueue?.shutdown()

        do {
            _ = try await SyncEngine.start(store: store, database: database, setup: setup())
            XCTFail("the seed cannot reach the disk, so the start fails")
        } catch {}
        XCTAssertNil(try database.loadIdentity(), "no identity without the seed on disk")

        let relaunched = try await SyncEngine.start(store: try await loadedStore(database), database: database, setup: setup())
        XCTAssertNotNil(relaunched)
        XCTAssertNotNil(try database.loadSyncState()[made.id], "the next launch is the first sync again, and seeds")
        XCTAssertNotNil(try database.loadIdentity())
    }

    // MARK: - An import that fails

    /// Done means check 5: an import that fails at any step (rows, field clocks and
    /// shadow, the clock, read positions) leaves the database exactly as before, and the
    /// next launch completes it.
    func testAnImportThatFailsAtAnyStepLeavesTheDatabaseAsItWasAndTheNextLaunchCompletesIt() async throws {
        let steps = [
            Migrations.taskTableName, Migrations.Sync.recordTable, Migrations.Sync.metaTable, Migrations.Sync.positionTable,
        ]
        for table in steps {
            let drive = container.appendingPathComponent("drive-\(table)", isDirectory: true)
            try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
            let folder = drive.appendingPathComponent("Tick Sync", isDirectory: true)
            let a = try await SimulatedMac("mac-a", folder: folder)
            let path = drive.appendingPathComponent("mac-b.sqlite")
            let b = try await SimulatedMac("mac-b", folder: folder, database: try TaskDatabase.open(at: path))
            a.store.add(title: "renew passport #errands")
            a.store.add(title: "call the dentist")
            try await a.publish()
            let before = try contents(of: b.database)

            // The disk refuses this one step of the import's transaction.
            try await b.database.writer.write { db in
                try db.execute(sql: "CREATE TRIGGER refuse_insert BEFORE INSERT ON \(table) BEGIN SELECT RAISE(ABORT, 'refused'); END")
                try db.execute(sql: "CREATE TRIGGER refuse_update BEFORE UPDATE ON \(table) BEGIN SELECT RAISE(ABORT, 'refused'); END")
            }
            try await XCTUnwrap(b.engine).pull()
            XCTAssertEqual(b.store.tasks.count, 2, "\(table): the list shows the import")
            do {
                try await b.store.flush()
                XCTFail("\(table): the import's write is refused")
            } catch {}
            XCTAssertEqual(try contents(of: b.database), before, "\(table): nothing of the import reached the disk")

            // Tick quits without saving it; the disk works again by the next launch.
            try await b.database.writer.write { db in
                try db.execute(sql: "DROP TRIGGER refuse_insert")
                try db.execute(sql: "DROP TRIGGER refuse_update")
            }
            try b.database.close()
            let relaunched = try await SimulatedMac("mac-b", folder: folder, database: try TaskDatabase.open(at: path))
            try await XCTUnwrap(relaunched.engine).pull()
            try await relaunched.store.flush()

            XCTAssertEqual(Set(try relaunched.rowsOnDisk().values.map(\.title)), ["renew passport #errands", "call the dentist"],
                           "\(table): the next launch completed the import")
            XCTAssertEqual(try relaunched.database.loadSyncState(), a.replica.state, "\(table): with every field's clock")
            XCTAssertFalse(try relaunched.database.loadPositions().isEmpty, "\(table): and where it read to")
        }
    }

    /// Every row of every table an import writes, for comparing a database before and
    /// after.
    private func contents(of database: TaskDatabase) throws -> [String: [Row]] {
        try database.writer.read { db in
            var tables: [String: [Row]] = [:]
            for table in [Migrations.taskTableName, Migrations.Sync.recordTable, Migrations.Sync.metaTable,
                          Migrations.Sync.positionTable, Migrations.Sync.outboxTable] {
                tables[table] = try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY rowid")
            }
            return tables
        }
    }

    func testTheDatabaseIsBackedUpBeforeTheFirstSyncEverRunsAndOnlyThen() async throws {
        let path = container.appendingPathComponent("tasks.sqlite")
        let database = try TaskDatabase.open(at: path)
        try database.apply([.upsert(Fixtures.task(title: "made before sync"), .created)])
        let store = try await loadedStore(database)

        var engine = try await SyncEngine.start(store: store, database: database, setup: setup())
        XCTAssertNotNil(engine)
        let backup = setup().backupURL
        let copy = try TaskDatabase.open(at: backup)
        XCTAssertEqual(try copy.loadAll().map(\.title), ["made before sync"])
        XCTAssertNil(try copy.loadClock(), "the backup is from before sync touched anything")
        try copy.close()
        let written = try FileManager.default.attributesOfItem(atPath: backup.path)[.modificationDate] as? Date

        engine = nil
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: backup.path)
        _ = try await SyncEngine.start(store: try await loadedStore(database), database: database, setup: setup())
        XCTAssertNotEqual(try FileManager.default.attributesOfItem(atPath: backup.path)[.modificationDate] as? Date, written)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: backup.path)[.modificationDate] as? Date,
                       Date(timeIntervalSince1970: 0), "a later start leaves the first backup alone")
        XCTAssertFalse(path.path.hasPrefix(root.path), "the live database is never in the sync folder")
    }

    func testASecondTickProcessOnThisMacDoesNotSync() async throws {
        // Two Ticks on one Mac share its database file and its lock.
        let database = try TaskDatabase.open(at: container.appendingPathComponent("tasks.sqlite"))
        let first = try await SyncEngine.start(store: try await loadedStore(database), database: database, setup: setup())
        XCTAssertNotNil(first)
        let store = try await loadedStore(database)
        let second = try await SyncEngine.start(store: store, database: database, setup: setup())
        XCTAssertNil(second, "the lock is held, so the second runs without sync")
        XCTAssertNil(store.syncReplica)
        withExtendedLifetime(first) {}
    }

    func testALockFileThatCannotBeOpenedIsNotMistakenForAnotherTick() {
        let unreachable = container.appendingPathComponent("no-such-folder/sync.lock")
        guard case .unavailable = SyncInstanceLock.acquire(at: unreachable) else {
            return XCTFail("an unopenable lock path is unavailable, not held by someone else")
        }
    }

    func testLogsFromEarlierLaunchesCountTowardsTheNextSnapshot() async throws {
        let database = try TaskDatabase.inMemory()
        let long = String(repeating: "a long note about the task ", count: 60)
        // Two launches, each publishing a little over half the threshold: neither alone
        // reaches it, together they do.
        for launch in 0..<2 {
            let mac = try await SimulatedMac("mac-a", folder: root, database: database)
            try await XCTUnwrap(mac.engine).bootstrap()
            for index in 0..<250 {
                mac.store.add(title: "launch \(launch) task \(index)", notes: long)
            }
            try await mac.publish()
        }
        let logBytes = try logFiles(of: "mac-a").map { try XCTUnwrap($0.resourceValues(forKeys: [.fileSizeKey]).fileSize) }.reduce(0, +)
        XCTAssertLessThan(logBytes, SyncEngine.snapshotThreshold, "the second launch counted the first one's logs and compacted them")

        let b = try await mac("mac-b")
        try await b.engine?.pull()
        XCTAssertEqual(b.store.tasks.count, 500)
    }

    /// A Mac whose snapshot alone holds a task, with more than the threshold of log a
    /// crashed launch left, and its database restored from a backup that never heard of
    /// the task.
    private func restoredMacWithLogsPastTheThreshold() async throws -> (database: TaskDatabase, device: SyncDeviceID, lost: TickTask) {
        let live = try DatabaseQueue(configuration: TaskDatabase.configuration())
        try Migrations.migrate(live)
        let backup = try DatabaseQueue(configuration: TaskDatabase.configuration())
        let device: SyncDeviceID
        let lost: TickTask
        do {
            let database = TaskDatabase(writer: live)
            let store = try await loadedStore(database)
            let started = try await SyncEngine.start(store: store, database: database, setup: setup())
            let engine = try XCTUnwrap(started)
            device = engine.folder.device
            store.add(title: "before the backup")
            try await engine.publish()
            try live.backup(to: backup)

            lost = store.add(title: "only in the snapshot")
            try await engine.publish()
            try await engine.writeSnapshot()
            XCTAssertTrue(try logFiles(of: device.rawValue).isEmpty, "the snapshot alone holds it")
        }

        // A launch that crashed before its snapshot left more than the threshold of log.
        let crashed = SyncFolder(root: root, device: device)
        let long = String(repeating: "a long note about the task ", count: 60)
        let wall = HybridLogicalClock.milliseconds(Fixtures.now)
        try await crashed.append((0..<800).map { index in
            .task(SyncOp(taskID: lost.id, action: .set(.notes, .text("\(index) \(long)")),
                         stamp: SyncStamp(wall: wall, counter: Int64(index), device: device)))
        })
        let logged = await crashed.bytesSinceSnapshot
        XCTAssertGreaterThan(logged, SyncEngine.snapshotThreshold)
        return (TaskDatabase(writer: backup), device, lost)
    }

    func testAStartAfterARestoreReadsItsOwnSnapshotBeforeReplacingIt() async throws {
        let (database, device, lost) = try await restoredMacWithLogsPastTheThreshold()
        let store = try await loadedStore(database)
        XCTAssertNil(store.task(id: lost.id))
        let started = try await SyncEngine.start(store: store, database: database, setup: setup())
        let restored = try XCTUnwrap(started)
        XCTAssertEqual(restored.folder.device, device)
        try await restored.pull()
        XCTAssertEqual(store.task(id: lost.id)?.title, "only in the snapshot", "read back from its own snapshot")
        XCTAssertTrue(try logFiles(of: device.rawValue).isEmpty, "and the start still compacted the logs")

        let b = try await mac("mac-b")
        try await b.engine?.pull()
        XCTAssertEqual(b.store.task(id: lost.id)?.title, "only in the snapshot", "the new snapshot kept it")
    }

    func testAnOwnSnapshotThatCannotBeLoadedIsNeverReplacedUntilItIsRead() async throws {
        let (database, device, lost) = try await restoredMacWithLogsPastTheThreshold()
        // Evicted and offline, as far as reading it goes: it cannot be loaded.
        let snapshot = root.appendingPathComponent("devices/\(device.rawValue)/snapshot.json")
        let old = try Data(contentsOf: snapshot)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: snapshot.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: snapshot.path)
        }

        let store = try await loadedStore(database)
        let started = try await SyncEngine.start(store: store, database: database, setup: setup())
        let restored = try XCTUnwrap(started)
        try await restored.pull()
        try await restored.publish()
        XCTAssertNil(store.task(id: lost.id))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: snapshot.path)
        XCTAssertEqual(try Data(contentsOf: snapshot), old, "past the threshold, but the snapshot it could not read is kept")
        XCTAssertFalse(try logFiles(of: device.rawValue).isEmpty, "and so are the logs")

        try await restored.publish()
        XCTAssertEqual(try Data(contentsOf: snapshot), old, "readable now, but not read yet")

        try await restored.pull()
        XCTAssertEqual(store.task(id: lost.id)?.title, "only in the snapshot", "read once it loads")
        try await restored.publish()
        XCTAssertNotEqual(try Data(contentsOf: snapshot), old, "and only then replaced")
        XCTAssertTrue(try logFiles(of: device.rawValue).isEmpty)
        let b = try await mac("mac-b")
        try await b.engine?.pull()
        XCTAssertEqual(b.store.task(id: lost.id)?.title, "only in the snapshot", "the new snapshot kept it")
    }

    func testColoursFromBeforeSyncBecomeChoicesOnTheFirstStartOnlyAndALentColourNever() async throws {
        let database = try TaskDatabase.inMemory()
        try database.apply([.upsert(Fixtures.task(title: "math pset #pset"), .created)])
        var engine = try await SyncEngine.start(store: try await loadedStore(database), database: database, setup: setup())
        let first = try XCTUnwrap(engine).store
        XCTAssertNotNil(first.syncReplica?.tagColors["pset"], "a colour from before sync is this Mac's choice")

        // A tag arrives in a row from the other Mac before its colour does: it is lent one.
        let other = SyncDeviceID(rawValue: "mac-b")
        let lentID = UUID()
        let lentTask = Fixtures.task(id: lentID, title: "stretch #gym", sortKey: 5)
        first.receive(SyncIncoming(ops: SyncField.allCases.enumerated().map { offset, field in
            SyncOp(taskID: lentID, action: .set(field, field.value(of: lentTask)),
                   stamp: SyncStamp(wall: HybridLogicalClock.milliseconds(Fixtures.now) + 1_000, counter: Int64(offset), device: other))
        }))
        try await first.flush()
        XCTAssertNotNil(first.tagColors.slot(for: "gym"))
        XCTAssertNil(first.syncReplica?.tagColors["gym"])
        engine = nil

        // Relaunched before the other Mac's colour arrived: still lent, still no choice.
        engine = try await SyncEngine.start(store: try await loadedStore(database), database: database, setup: setup())
        let relaunched = try XCTUnwrap(engine).store
        XCTAssertNotNil(relaunched.tagColors.slot(for: "gym"), "it still shows a colour")
        XCTAssertNil(relaunched.syncReplica?.tagColors["gym"], "and a relaunch never turns it into this Mac's choice")
        XCTAssertNotNil(relaunched.syncReplica?.tagColors["pset"])
    }

    func testAFirstStartThatFailsBeforeSavingTheIdentityStillSeedsColoursFromBeforeSyncNextTime() async throws {
        let database = try TaskDatabase.inMemory()
        try database.apply([.upsert(Fixtures.task(title: "math pset #pset"), .created)])
        try await database.writer.write { db in
            try db.execute(sql: """
                CREATE TRIGGER refuse_identity BEFORE INSERT ON \(Migrations.Sync.metaTable)
                WHEN NEW.key = 'hardware' BEGIN SELECT RAISE(ABORT, 'refused'); END
                """)
        }
        do {
            _ = try await SyncEngine.start(store: try await loadedStore(database), database: database, setup: setup())
            XCTFail("the identity could not be saved, so the start fails")
        } catch {}
        XCTAssertNil(try database.loadIdentity())
        XCTAssertNotNil(try database.loadTagColors()["pset"], "the seed reached the disk before the identity was tried")

        // Without sync meanwhile, a new tag gets a colour; the next start is still the first sync.
        try database.apply([.upsert(Fixtures.task(title: "draft the essay #essay"), .created)])
        try await database.writer.write { db in try db.execute(sql: "DROP TRIGGER refuse_identity") }
        let engine = try await SyncEngine.start(store: try await loadedStore(database), database: database, setup: setup())
        let store = try XCTUnwrap(engine).store
        XCTAssertNotNil(try database.loadIdentity())
        let device = try XCTUnwrap(engine).folder.device
        XCTAssertTrue(try database.loadOutbox(limit: .max).allSatisfy { $0.op.stamp.device == device }, "no op under the unsaved id")
        XCTAssertNotNil(store.syncReplica?.tagColors["pset"])
        XCTAssertNotNil(store.syncReplica?.tagColors["essay"], "a colour from before sync becomes a choice on the start that succeeds")
    }

    func testADatabaseCopiedToAnotherMacBecomesANewDeviceAndARelaunchKeepsItsId() async throws {
        let database = try TaskDatabase.inMemory()
        var engine = try await SyncEngine.start(store: try await loadedStore(database), database: database, setup: setup(hardware: "HW-1"))
        let original = try XCTUnwrap(engine).folder.device
        engine = nil

        // The same Mac relaunches, and queues a change it never gets to publish.
        let relaunched = try await loadedStore(database)
        engine = try await SyncEngine.start(store: relaunched, database: database, setup: setup(hardware: "HW-1"))
        XCTAssertEqual(try XCTUnwrap(engine).folder.device, original, "the same Mac keeps its id")
        let queued = relaunched.add(title: "queued but not yet published")
        try await relaunched.flush()
        XCTAssertFalse(try database.loadOutbox().isEmpty)
        let before = try XCTUnwrap(try database.loadClock())
        engine = nil

        // Migration Assistant copies the database to a Mac with other hardware.
        let copied = try await loadedStore(database)
        engine = try await SyncEngine.start(store: copied, database: database, setup: setup(hardware: "HW-2"))
        XCTAssertNotEqual(try XCTUnwrap(engine).folder.device, original, "a copy on new hardware is a new device")
        let after = try XCTUnwrap(copied.syncReplica).clock
        XCTAssertTrue((after.wall, after.counter) >= (before.wall, before.counter),
                      "the clock keeps its reading under the new id, so it never goes back")
        XCTAssertEqual(try database.loadOutbox(), [], "ops queued under the old id are dropped")
        XCTAssertEqual(copied.task(id: queued.id)?.title, "queued but not yet published", "the task itself is kept")
        XCTAssertTrue(copied.syncReplica?.state[queued.id]?.exists ?? false, "and its record, which the new device's snapshot publishes")
    }
}
