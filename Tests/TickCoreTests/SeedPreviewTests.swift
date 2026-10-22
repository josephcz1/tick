import Foundation
import GRDB
import XCTest
@testable import TickCore

/// `Scripts/seed-preview.swift`, run as `make-app.sh --preview --seed` runs it, on fixture
/// databases in a temporary folder: the copy forgets what sync knew and which sessions the
/// real Tick's timer is timing, and keeps every other row and column as it was.
///
/// Never touches either Tick's own database or defaults: the source, the copy and both
/// defaults domains are the test's own, removed by its teardown.
@MainActor
final class SeedPreviewTests: XCTestCase {
    private var repository: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tick-seed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// A defaults domain of the test's own, removed with its file afterwards.
    private func defaultsDomain(_ name: String) -> String {
        let domain = "tick-seed-preview-test.\(name).\(UUID().uuidString)"
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: domain)
            let file = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Preferences/\(domain).plist")
            try? FileManager.default.removeItem(at: file)
        }
        return domain
    }

    /// Runs the script from `source` into `destination`, and returns what it wrote to
    /// standard error.
    private func seed(_ source: URL, into destination: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["swift", repository.appendingPathComponent("Scripts/seed-preview.swift").path,
                             source.path, destination.path, defaultsDomain("source"), defaultsDomain("preview")]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, said)
        return said
    }

    /// Every row of `table`, each column as text, ordered by its first column.
    private func rows(_ table: String, in url: URL) throws -> [[String: String]] {
        try DatabaseQueue(path: url.path).read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY 1").map { row in
                Dictionary(uniqueKeysWithValues: row.columnNames.map { ($0, (row[$0] as DatabaseValue).description) })
            }
        }
    }

    /// A session running on the real Mac would otherwise be the preview's own running
    /// timer, which no Stop in the preview should end on the real Mac's behalf, and the
    /// copy would claim to be timing it. Each session is copied whole but for
    /// `timed_here`, which is cleared; tasks and pages are copied whole; sync forgets all
    /// it knew but the tag colours.
    func testTheCopyForgetsWhichSessionsTheRealTimerIsTiming() throws {
        let folder = try temporaryFolder()
        let source = folder.appendingPathComponent("tasks.sqlite")
        let database = try TaskDatabase.open(at: source, now: Fixtures.now)
        let start = Fixtures.now.addingTimeInterval(-3_600)
        let running = StudySession(pageTag: "history", kind: .study, startedAt: start, createdAt: start, updatedAt: start,
                                   timedHere: true)
        let ended = StudySession(pageTag: "math", kind: .homework, startedAt: start.addingTimeInterval(-7_200),
                                 endedAt: start.addingTimeInterval(-3_600), createdAt: start, updatedAt: start, timedHere: true)
        let added = StudySession(kind: .study, startedAt: start.addingTimeInterval(-86_400),
                                 endedAt: start.addingTimeInterval(-82_800), createdAt: start, updatedAt: start)
        let task = Task(title: "history essay #history", createdAt: start, updatedAt: start)
        let replica = SyncReplica(device: SyncDeviceID(rawValue: "real-mac"))
        try database.apply([.upsert(task, .local), .upsertSession(running, .local), .upsertSession(ended, .local),
                            .upsertSession(added, .local)],
                           sync: replica.export([.upsertSession(running, .user(Set(SessionField.allCases)))], now: Fixtures.now))
        try database.close()
        XCTAssertFalse(try rows("sync_outbox", in: source).isEmpty, "the source has sync to forget")

        let preview = folder.appendingPathComponent("Preview/tasks.sqlite")
        _ = try seed(source, into: preview)

        let before = try rows("study_session", in: source)
        let after = try rows("study_session", in: preview)
        XCTAssertEqual(before.filter { $0["timed_here"] == "1" }.count, 2, "the real Mac times two of them")
        XCTAssertEqual(after.map { $0["timed_here"] }, Array(repeating: "0", count: 3), "the copy times none")
        XCTAssertEqual(after.map { $0.filter { $0.key != "timed_here" } }, before.map { $0.filter { $0.key != "timed_here" } },
                       "every other column copied as it was")
        XCTAssertEqual(try rows(Migrations.taskTableName, in: preview), try rows(Migrations.taskTableName, in: source))
        for table in ["sync_record", "sync_outbox", "sync_position"] {
            XCTAssertEqual(try rows(table, in: preview), [], table)
        }
        XCTAssertTrue(try rows("sync_meta", in: preview).allSatisfy { $0["key"] == "tagColors" })

        // The copy opens as the preview would, its sessions none of its timer's.
        let opened = try TaskDatabase.open(at: preview, now: Fixtures.now)
        XCTAssertEqual(Set(try opened.loadSessions().map(\.id)), [running.id, ended.id, added.id])
        XCTAssertTrue(try opened.loadSessions().allSatisfy { !$0.timedHere })
        try opened.close()
    }

    /// The real Tick may still be from before the study timer, its database with no
    /// `study_session` table: the copy is made as before.
    func testADatabaseFromBeforeTheTimerIsCopiedAsBefore() throws {
        let folder = try temporaryFolder()
        let source = folder.appendingPathComponent("tasks.sqlite")
        try FileManager.default.copyItem(at: repository.appendingPathComponent("Tests/Fixtures/format2/tasks.sqlite"), to: source)
        XCTAssertFalse(try DatabaseQueue(path: source.path).read { try $0.tableExists("study_session") })

        let preview = folder.appendingPathComponent("Preview/tasks.sqlite")
        _ = try seed(source, into: preview)
        XCTAssertEqual(try rows(Migrations.taskTableName, in: preview), try rows(Migrations.taskTableName, in: source))
        XCTAssertFalse(try DatabaseQueue(path: preview.path).read { try $0.tableExists("study_session") })
        XCTAssertEqual(try rows("sync_record", in: preview), [])
    }
}
