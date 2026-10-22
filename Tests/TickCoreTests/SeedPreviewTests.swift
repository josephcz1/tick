import Foundation
import GRDB
import XCTest
@testable import TickCore

/// `Scripts/seed-preview.swift`, run as `make-app.sh --preview --seed` runs it, on fixture
/// databases in a temporary folder: the copy forgets what sync knew and which sessions the
/// real Tick's timer is timing, and keeps every other row and column as it was.
///
/// Never touches either Tick's own database or defaults: the source, the copy and both
/// defaults domains are the test's own, removed by its teardown, which runs however the
/// test ends; a run killed before its teardown leaves its domains behind, and the next
/// run removes them.
@MainActor
final class SeedPreviewTests: XCTestCase {
    /// How long the script may take, compiling included, before the test gives up on it:
    /// it takes a few seconds, so this is reached only by a script that hangs.
    nonisolated private static let scriptTimeout: TimeInterval = 120

    /// The start of every defaults domain these tests make.
    nonisolated private static let domainPrefix = "tick-seed-preview-test."

    private var repository: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    nonisolated private static var preferences: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences", isDirectory: true)
    }

    /// Remove the defaults files an earlier run left behind, when it was killed before its
    /// teardown ran: only these tests' own, and only ones too old to belong to a run still
    /// going.
    override func setUpWithError() throws {
        try super.setUpWithError()
        let files = (try? FileManager.default.contentsOfDirectory(
            at: Self.preferences, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let old = Date().addingTimeInterval(-10 * Self.scriptTimeout)
        for file in files where file.lastPathComponent.hasPrefix(Self.domainPrefix) && file.pathExtension == "plist" {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            guard modified < old else { continue }
            UserDefaults.standard.removePersistentDomain(forName: file.deletingPathExtension().lastPathComponent)
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tick-seed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// A defaults domain of the test's own, removed with its file afterwards, however the
    /// test ends: the teardown is registered before anything can fail.
    private func defaultsDomain(_ name: String) -> String {
        let domain = "\(Self.domainPrefix)\(name).\(UUID().uuidString)"
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: Self.preferences.appendingPathComponent("\(domain).plist"))
        }
        return domain
    }

    /// Runs the script from `source` into `destination`, as `make-app.sh` does, and returns
    /// what it wrote to standard error. A script still running after ``scriptTimeout`` is
    /// stopped and the test fails saying so, rather than hang the run.
    private func seed(_ source: URL, into destination: URL) throws -> String {
        let script = repository.appendingPathComponent("Scripts/seed-preview.swift").path
        let arguments = ["swift", script, source.path, destination.path, defaultsDomain("source"), defaultsDomain("preview")]
        let run = try ChildProcess.run(URL(fileURLWithPath: "/usr/bin/xcrun"), arguments, timeout: Self.scriptTimeout)
        XCTAssertEqual(run.status, 0, run.errors)
        return run.errors
    }

    /// The bound itself: a child that outlives it is stopped with everything it started,
    /// as `xcrun` starts `swift-frontend`, even a grandchild that ignores `SIGTERM`, and
    /// the run throws saying how long it waited, what ran and what it had said, in about
    /// the bound's time.
    func testAScriptThatHangsIsStoppedAndFailsSayingSo() throws {
        let started = Date()
        let script = "(trap '' TERM; exec sleep 60) & echo grandchild $! >&2; echo still going >&2; wait"
        var grandchild: pid_t?
        XCTAssertThrowsError(try ChildProcess.run(URL(fileURLWithPath: "/bin/sh"), ["-c", script], timeout: 1)) { error in
            let message = String(describing: error)
            XCTAssertTrue(message.contains("still running after 1 s, so it was stopped"), message)
            XCTAssertTrue(message.contains("/bin/sh"), message)
            XCTAssertTrue(message.contains("still going"), message)
            // The command names `grandchild` too; what the script said comes last.
            let words = message.components(separatedBy: .whitespacesAndNewlines)
            grandchild = words.lastIndex(of: "grandchild").flatMap { words.indices.contains($0 + 1) ? pid_t(words[$0 + 1]) : nil }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 4, "stopped, not waited out")

        let pid = try XCTUnwrap(grandchild, "the script said which process it started")
        let deadline = Date().addingTimeInterval(5)
        while kill(pid, 0) == 0, Date() < deadline { usleep(20_000) }
        let gone = kill(pid, 0) == -1 && errno == ESRCH
        if !gone { kill(pid, SIGKILL) }
        XCTAssertTrue(gone, "the grandchild was stopped with the script")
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

/// A child process run to its end, or stopped once it has run longer than its bound.
///
/// The child leads a process group of its own, so a timeout stops everything it started
/// too: `xcrun swift` runs the script through `swift-frontend`, a grandchild that would
/// otherwise outlive a stopped `xcrun` and go on compiling or hanging.
private enum ChildProcess {
    struct TimedOut: Error, CustomStringConvertible {
        let command: String
        let timeout: TimeInterval
        let said: String

        var description: String {
            "\(command) was still running after \(Int(timeout)) s, so it was stopped. It had said: \(said)"
        }
    }

    struct SpawnFailed: Error, CustomStringConvertible {
        let command: String
        let code: Int32

        var description: String {
            "\(command) could not be started: \(String(cString: strerror(code)))"
        }
    }

    /// What a child wrote to a pipe, gathered on another thread so a full pipe never
    /// blocks the child.
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        let finished = DispatchSemaphore(value: 0)

        func append(_ more: Data) {
            lock.withLock { data += more }
        }

        var text: String {
            lock.withLock { String(decoding: data, as: UTF8.self) }
        }
    }

    /// Run `executable` with `arguments`, its standard output discarded, and return its
    /// exit status and what it wrote to standard error; or, when it is still running after
    /// `timeout`, stop its whole process group (`SIGTERM`, then `SIGKILL` for anything
    /// left) and throw.
    static func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval) throws -> (status: Int32, errors: String) {
        let command = ([executable.path] + arguments).joined(separator: " ")
        let pipe = Pipe()
        let pid = try spawn(executable, arguments, errors: pipe.fileHandleForWriting.fileDescriptor, command: command)
        try pipe.fileHandleForWriting.close()

        let output = Output()
        let reader = pipe.fileHandleForReading
        Thread.detachNewThread {
            while case let more = reader.availableData, !more.isEmpty { output.append(more) }
            output.finished.signal()
        }
        // Told when the child has exited, which leaves it unreaped, so its process group's
        // id names no other process until this function reaps it.
        let exited = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            var info = siginfo_t()
            while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
            exited.signal()
        }

        guard exited.wait(timeout: .now() + timeout) == .success else {
            kill(-pid, SIGTERM)
            let stopped = exited.wait(timeout: .now() + 5) == .success
            // Whatever ignored SIGTERM, the child itself or anything it started, goes now.
            kill(-pid, SIGKILL)
            if !stopped { _ = exited.wait(timeout: .now() + 5) }
            _ = reap(pid)
            // What it said so far: every process that held the pipe is gone, so it ends.
            _ = output.finished.wait(timeout: .now() + 5)
            throw TimedOut(command: command, timeout: timeout, said: output.text)
        }
        let status = reap(pid)
        _ = output.finished.wait(timeout: .now() + 5)
        return (status, output.text)
    }

    /// Start `executable` as the leader of a new process group, its standard input and
    /// output `/dev/null`, its standard error `errors`, and no other descriptor of this
    /// process's open in it.
    private static func spawn(_ executable: URL, _ arguments: [String], errors: Int32, command: String) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, errors, 2)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)

        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        defer { for argument in argv { free(argument) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, executable.path, &actions, &attributes, argv, environ)
        guard code == 0 else { throw SpawnFailed(command: command, code: code) }
        return pid
    }

    /// Reap the exited `pid` and return its exit status, or 128 plus the signal that
    /// ended it.
    private static func reap(_ pid: pid_t) -> Int32 {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1, errno == EINTR {}
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }
}
