#!/usr/bin/env swift
//
// Seed Tick Preview with a copy of the real Tick's list, so a branch can be tried on real
// data without any chance of writing to it.
//
// Usage: swift Scripts/seed-preview.swift <source.sqlite> <preview.sqlite> \
//            <source defaults domain> <preview defaults domain> [--fresh]
//
// The source is opened read-only (`file:...?mode=ro`) and copied with SQLite's backup
// API, which takes a consistent snapshot even while the real Tick has the file open.
// The copy then forgets everything sync knew: its records, outbox, read positions and
// device identity, keeping only the tag colour choices. The preview never syncs, and a
// copy carrying the real Mac's device id must never be able to speak for it.
// It also forgets which study sessions the real Tick's timer is timing (`timed_here`), so a
// session running there is not the preview's own running timer: in the preview it runs
// with no Mac timing it, marked, as a copy of a database should. Every other column of
// every row is copied as it is.
//
// Only the tag colours are copied from the real Tick's defaults; window frames, the list
// on screen and `lastSeenAt` stay the preview's own.
//
// Refuses to replace an existing preview database unless `--fresh` is given.

import Foundation
import SQLite3

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("seed-preview: \(message)\n".utf8))
    exit(1)
}

var arguments = Array(CommandLine.arguments.dropFirst())
let fresh = arguments.contains("--fresh")
arguments.removeAll { $0 == "--fresh" }
guard arguments.count == 4 else {
    fail("usage: seed-preview.swift <source.sqlite> <preview.sqlite> <source domain> <preview domain> [--fresh]")
}
let source = URL(fileURLWithPath: arguments[0]).standardizedFileURL
let destination = URL(fileURLWithPath: arguments[1]).standardizedFileURL
let sourceDomain = arguments[2]
let destinationDomain = arguments[3]

guard source.path != destination.path, sourceDomain != destinationDomain else {
    fail("the source and the preview must differ")
}
guard FileManager.default.fileExists(atPath: source.path) else {
    fail("no database at \(source.path)")
}

// MARK: The database

let fileManager = FileManager.default
let sidecars = ["", "-wal", "-shm"].map { URL(fileURLWithPath: destination.path + $0) }
if fileManager.fileExists(atPath: destination.path), !fresh {
    fail("a preview database already exists at \(destination.path); pass --fresh to replace it")
}
do {
    try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
} catch {
    fail("could not create \(destination.deletingLastPathComponent().path): \(error)")
}

// The copy is made beside the preview's list and swapped in only once it is whole, so a
// copy that fails leaves the old preview list as it was.
let staging = URL(fileURLWithPath: destination.path + ".seeding")
for file in ["", "-journal", "-wal", "-shm"].map({ URL(fileURLWithPath: staging.path + $0) })
where fileManager.fileExists(atPath: file.path) {
    do { try fileManager.removeItem(at: file) } catch { fail("could not remove \(file.path): \(error)") }
}

var components = URLComponents()
components.scheme = "file"
components.path = source.path
components.queryItems = [URLQueryItem(name: "mode", value: "ro")]
guard let sourceURI = components.string else { fail("could not name \(source.path) as a URI") }

var sourceHandle: OpaquePointer?
guard sqlite3_open_v2(sourceURI, &sourceHandle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
    fail("could not open \(source.path) read-only: \(String(cString: sqlite3_errmsg(sourceHandle)))")
}

var stagingHandle: OpaquePointer?
guard sqlite3_open_v2(staging.path, &stagingHandle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
    fail("could not create \(staging.path): \(String(cString: sqlite3_errmsg(stagingHandle)))")
}

guard let backup = sqlite3_backup_init(stagingHandle, "main", sourceHandle, "main") else {
    fail("could not start the copy: \(String(cString: sqlite3_errmsg(stagingHandle)))")
}
let stepped = sqlite3_backup_step(backup, -1)
let finished = sqlite3_backup_finish(backup)
sqlite3_close(sourceHandle)
guard stepped == SQLITE_DONE, finished == SQLITE_OK else {
    fail("the copy failed: \(String(cString: sqlite3_errmsg(stagingHandle)))")
}

// A database from before the study timer has no `study_session` table to clear.
var probe: OpaquePointer?
let sessionsQuery = "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'study_session'"
guard sqlite3_prepare_v2(stagingHandle, sessionsQuery, -1, &probe, nil) == SQLITE_OK else {
    fail("could not read the copy's tables: \(String(cString: sqlite3_errmsg(stagingHandle)))")
}
let hasSessions = sqlite3_step(probe) == SQLITE_ROW
sqlite3_finalize(probe)

// One file with nothing pending beside it, so the swap below moves the whole list.
let forget = """
    BEGIN;
    DELETE FROM sync_record;
    DELETE FROM sync_outbox;
    DELETE FROM sync_position;
    DELETE FROM sync_meta WHERE key <> 'tagColors';
    \(hasSessions ? "UPDATE study_session SET timed_here = 0;" : "")
    COMMIT;
    PRAGMA journal_mode = DELETE;
    """
var message: UnsafeMutablePointer<CChar>?
guard sqlite3_exec(stagingHandle, forget, nil, nil, &message) == SQLITE_OK else {
    let reason = message.map { String(cString: $0) } ?? "unknown"
    sqlite3_free(message)
    fail("could not clear the copy's sync state: \(reason)")
}
guard sqlite3_close(stagingHandle) == SQLITE_OK else { fail("could not close \(staging.path)") }

for file in sidecars where fileManager.fileExists(atPath: file.path) {
    do { try fileManager.removeItem(at: file) } catch { fail("could not remove \(file.path): \(error)") }
}
do {
    try fileManager.moveItem(at: staging, to: destination)
} catch {
    fail("could not move the copy into place: \(error)")
}

// MARK: The defaults

guard let sourceDefaults = UserDefaults(suiteName: sourceDomain),
      let destinationDefaults = UserDefaults(suiteName: destinationDomain)
else { fail("could not open the defaults domains") }
for key in ["tick.tagColors"] {
    if let value = sourceDefaults.object(forKey: key) {
        destinationDefaults.set(value, forKey: key)
    } else {
        destinationDefaults.removeObject(forKey: key)
    }
}
guard CFPreferencesAppSynchronize(destinationDomain as CFString) else {
    fail("could not save the preview's defaults")
}

print("seeded \(destination.path) from \(source.path)")
