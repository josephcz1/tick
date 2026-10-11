import Foundation
import os

/// What a read of the sync folder found beyond the positions it was given.
public struct SyncFolderRead: Hashable, Sendable {
    /// Every op found past the positions, from every device but this Mac's current log.
    /// Some may already be known: ops are idempotent, so reading one twice is harmless.
    public var ops: [SyncOp] = []

    /// How far each log has now been read without a gap.
    public var positions: [SyncLogPosition: Int64] = [:]

    /// Devices whose logs hold a line this build cannot read, with what it was. Reading
    /// stopped there without skipping it: a newer Tick on that Mac wrote it.
    public var stopped: [SyncDeviceID: String] = [:]

    /// Files or lines that could not be read and were skipped, for the log.
    public var problems: [String] = []

    /// Files whose iCloud conflict versions were all read to the end, with the file, and
    /// the versions read, to resolve once what they held is saved.
    public var resolvable: [URL: Set<URL>] = [:]
}

/// A log file's contents and those of its unresolved iCloud conflict versions.
struct SyncLogContents {
    /// The file's contents, then each conflict version's.
    var data: [Data] = []

    /// The conflict versions read, or nil when one could not be or ends in a half line:
    /// only a file whose every version was read whole may have them resolved.
    var versions: Set<URL>? = []

    /// What could not be read, for the log.
    var problems: [String] = []
}

/// A sync folder that cannot be used.
public enum SyncFolderError: Error, Equatable, CustomStringConvertible {
    /// The folder that should hold the sync folder does not exist: iCloud Drive is off.
    /// Tick never creates it.
    case containerMissing(String)

    public var description: String {
        switch self {
        case .containerMissing(let path): "no folder at \(path)"
        }
    }
}

/// One Mac's view of the shared sync folder: it appends to its own log and reads every
/// other device's.
///
/// ```
/// Tick Sync/
///   devices/<device-id>/ops-<generation>-<n>.jsonl
/// ```
///
/// Every file has exactly one writer, the device whose folder it is in, so no two Macs
/// ever write the same file. Each launch starts a new generation, and files within one
/// are numbered and rotated at about 256 KB, so a file name is never reused: a database
/// restored from a backup, or a crash that left half a line at the end of a file, can
/// never make this Mac write after a line it does not know the end of.
///
/// Every read and write is coordinated with `NSFileCoordinator`, which is how iCloud
/// Drive's daemon learns of them and keeps a reader from seeing half a write. An actor,
/// so none of this runs on the main actor.
public actor SyncFolder {
    /// The size past which this Mac starts a new log file.
    public static let rotationSize = 256 * 1024

    /// `Tick Sync`.
    public let root: URL

    /// This Mac.
    public let device: SyncDeviceID

    /// This launch's generation: a random id, so this run's file names are new.
    public let generation: String

    private var fileNumber = 1
    private var nextSeq: Int64 = 1

    /// Whether any coordinated read or write of a sync file has ever run on the main
    /// thread in this process. For the test that checks none does.
    public static var anyFileWorkOnMainThread: Bool {
        fileWorkOnMainThread.withLock { $0 }
    }

    /// - Parameter root: The `Tick Sync` folder. Its parent must exist; it is never
    ///   created, because in iCloud Drive the parent missing means iCloud Drive is off.
    public init(root: URL, device: SyncDeviceID, generation: String = SyncFolder.newGeneration()) {
        self.root = root
        self.device = device
        self.generation = generation
    }

    /// A fresh generation id: sixteen lowercase hex digits.
    public static func newGeneration() -> String {
        var generator = SystemRandomNumberGenerator()
        return String(format: "%016llx", generator.next() as UInt64)
    }

    // MARK: - Writing

    /// Append `ops` to the end of this Mac's log, numbering them on from the last.
    ///
    /// A write that fails part way moves on to a new file, so nothing is ever appended
    /// after what may be half a line; the ops it held are written again there, and a
    /// reader that sees them twice changes nothing.
    public func append(_ ops: [SyncOp]) throws {
        guard !ops.isEmpty else { return }
        noteThread()
        let directory = try deviceDirectory(of: device, creating: true)
        var file = directory.appendingPathComponent(logName(generation: generation, number: fileNumber))
        if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size >= Self.rotationSize {
            fileNumber += 1
            file = directory.appendingPathComponent(logName(generation: generation, number: fileNumber))
        }
        var data = Data()
        for (offset, op) in ops.enumerated() {
            data += try SyncWire.encode(SyncEnvelope(op: op, generation: generation, seq: nextSeq + Int64(offset)))
        }
        do {
            try coordinatedWrite(file, options: .forMerging) { url in
                if !FileManager.default.fileExists(atPath: url.path) {
                    guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                        throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
                    }
                }
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                try handle.synchronize()
            }
        } catch {
            fileNumber += 1
            throw error
        }
        nextSeq += Int64(ops.count)
    }

    // MARK: - Reading

    /// Read every device's log past `positions`, except this launch's own.
    ///
    /// This Mac's earlier generations are read too: after a restore from a backup they
    /// hold changes the database no longer has. Within one device's log, a line this
    /// build cannot read stops that device there; a line no Tick wrote is skipped.
    public func read(after positions: [SyncLogPosition: Int64]) -> SyncFolderRead {
        noteThread()
        var result = SyncFolderRead()
        let devicesURL = root.appendingPathComponent("devices", isDirectory: true)
        guard let folders = try? FileManager.default.contentsOfDirectory(
            at: devicesURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return result }

        for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let owner = SyncDeviceID(rawValue: folder.lastPathComponent)
            var logs: [String: [(number: Int, copy: Int, url: URL)]] = [:]
            for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                guard case .log(let generation, let number, let copy) = SyncFileName(url.lastPathComponent) else { continue }
                if owner == device, generation == self.generation { continue }
                logs[generation, default: []].append((number, copy, url))
            }
            Self.readLogs(of: owner, logs, after: positions, into: &result, contents: Self.contents(of:))
        }
        return result
    }

    /// Read one device's logs, each file through `contents`.
    ///
    /// A file's conflict versions become resolvable only once every line of the file and
    /// of each version was read: a line that stops the device leaves them, and those of
    /// every file after it, unresolved, since what they hold past it is not saved yet.
    static func readLogs(
        of owner: SyncDeviceID,
        _ logs: [String: [(number: Int, copy: Int, url: URL)]],
        after positions: [SyncLogPosition: Int64],
        into result: inout SyncFolderRead,
        contents: (URL) -> SyncLogContents
    ) {
        for (generation, files) in logs.sorted(by: { $0.key < $1.key }) {
            let position = SyncLogPosition(device: owner, generation: generation)
            let start = positions[position] ?? 0
            var seen: Set<Int64> = []
            for file in files.sorted(by: { ($0.number, $0.copy) < ($1.number, $1.copy) }) {
                let found = contents(file.url)
                result.problems += found.problems
                for data in found.data {
                    for line in SyncWire.lines(in: data).complete {
                        switch SyncWire.decode(line) {
                        case .op(let envelope):
                            guard envelope.device == owner, envelope.generation == generation else {
                                result.problems.append("\(file.url.lastPathComponent): a line from \(envelope.device.rawValue) in \(owner.rawValue)'s log")
                                continue
                            }
                            guard envelope.seq > start else { continue }
                            seen.insert(envelope.seq)
                            result.ops.append(envelope.op)
                        case .unsupported(let reason):
                            result.stopped[owner] = reason
                            result.positions[position] = Self.contiguous(from: start, seen)
                            return
                        case .malformed(let reason):
                            result.problems.append("\(file.url.lastPathComponent): \(reason)")
                        }
                    }
                }
                if let versions = found.versions, !versions.isEmpty { result.resolvable[file.url] = versions }
            }
            let reached = Self.contiguous(from: start, seen)
            if reached > start { result.positions[position] = reached }
        }
    }

    /// The highest seq reached from `start` with no gap: a later file iCloud has not
    /// delivered yet must not be skipped when it arrives.
    static func contiguous(from start: Int64, _ seen: Set<Int64>) -> Int64 {
        var reached = start
        while seen.contains(reached + 1) { reached += 1 }
        return reached
    }

    /// A file's contents, then those of any unresolved conflict versions iCloud keeps of
    /// it, which no listing shows.
    ///
    /// Conflict versions are left in place here. Only ``resolveConflicts(in:)``, run once
    /// the store has saved what was read, removes them: until then they are the only copy
    /// of the ops they hold.
    private static func contents(of url: URL) -> SyncLogContents {
        var found = SyncLogContents()
        do {
            found.data.append(try coordinatedRead(url))
        } catch {
            found.problems.append("\(url.lastPathComponent): \(error.localizedDescription)")
            found.versions = nil
            return found
        }
        for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] {
            do {
                let data = try coordinatedRead(version.url)
                found.data.append(data)
                // A version is a frozen copy: a half line at its end is never completed
                // there, so a version holding one is never resolved and deleted.
                if SyncWire.lines(in: data).partialTailLength == 0 {
                    found.versions?.insert(version.url)
                } else {
                    found.versions = nil
                }
            } catch {
                found.problems.append("\(url.lastPathComponent), a conflict version: \(error.localizedDescription)")
                found.versions = nil
            }
        }
        return found
    }

    /// Mark resolved the conflict versions that were read, once what they held is saved,
    /// and remove old versions only when no unresolved one is left: a version that
    /// appeared since the read has not been read, and waits for the next.
    public func resolveConflicts(in files: [URL: Set<URL>]) {
        noteThread()
        for (url, read) in files {
            guard let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !conflicts.isEmpty else { continue }
            do {
                try coordinatedWrite(url, options: []) { url in
                    for version in conflicts where read.contains(version.url) { version.isResolved = true }
                    guard NSFileVersion.unresolvedConflictVersionsOfItem(at: url)?.isEmpty ?? true else { return }
                    try NSFileVersion.removeOtherVersionsOfItem(at: url)
                }
            } catch {
                TickLog.sync.error("could not resolve conflict versions of \(url.lastPathComponent, privacy: .public): \(error, privacy: .public)")
            }
        }
    }

    // MARK: - Folders

    /// `devices/<device>`, created (with `Tick Sync` and `devices`) when `creating`.
    /// Never creates the folder `Tick Sync` lives in.
    private func deviceDirectory(of owner: SyncDeviceID, creating: Bool) throws -> URL {
        let container = root.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: container.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SyncFolderError.containerMissing(container.path)
        }
        let devices = root.appendingPathComponent("devices", isDirectory: true)
        let directory = devices.appendingPathComponent(owner.rawValue, isDirectory: true)
        guard creating else { return directory }
        for folder in [root, devices, directory] where !FileManager.default.fileExists(atPath: folder.path) {
            try coordinatedWrite(folder, options: .forMerging) { url in
                guard !FileManager.default.fileExists(atPath: url.path) else { return }
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            }
        }
        return directory
    }

    private func logName(generation: String, number: Int) -> String {
        "ops-\(generation)-\(number).jsonl"
    }

    private func noteThread() {
        noteFileWorkThread()
    }
}

/// Set once any coordinated file work runs on the main thread.
private let fileWorkOnMainThread = OSAllocatedUnfairLock(initialState: false)

private func noteFileWorkThread() {
    if Thread.isMainThread { fileWorkOnMainThread.withLock { $0 = true } }
}

// MARK: - Coordination

/// Runs `body` inside a coordinated write and rethrows whichever error happened.
func coordinatedWrite(_ url: URL, options: NSFileCoordinator.WritingOptions, _ body: (URL) throws -> Void) throws {
    var coordinatorError: NSError?
    var bodyError: (any Error)?
    NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: options, error: &coordinatorError) { url in
        noteFileWorkThread()
        do { try body(url) } catch { bodyError = error }
    }
    if let coordinatorError { throw coordinatorError }
    if let bodyError { throw bodyError }
}

/// The file's contents, read inside a coordinated read: an evicted iCloud file is
/// downloaded first, and a read never sees half of a coordinated write.
func coordinatedRead(_ url: URL) throws -> Data {
    var coordinatorError: NSError?
    var result: Result<Data, any Error> = .failure(CocoaError(.fileReadUnknown))
    NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinatorError) { url in
        noteFileWorkThread()
        result = Result { try Data(contentsOf: url) }
    }
    if let coordinatorError { throw coordinatorError }
    return try result.get()
}

/// A file name in a device folder, and the only names readers consider: anything else,
/// such as a temporary file, an iCloud placeholder or a file another app left, is ignored.
///
/// `^(ops-<generation>-<n>|snapshot|device)( <k>)?\.(jsonl|json)$`, where ` <k>` is the
/// form older iCloud Drive gave a conflict copy, read like any other file.
enum SyncFileName: Equatable {
    case log(generation: String, number: Int, copy: Int)
    case snapshot(copy: Int)
    case device(copy: Int)

    init?(_ name: String) {
        let parts: (stem: Substring, ext: Substring)
        if name.hasSuffix(".jsonl") {
            parts = (name.dropLast(6), "jsonl")
        } else if name.hasSuffix(".json") {
            parts = (name.dropLast(5), "json")
        } else {
            return nil
        }
        var stem = parts.stem
        var copy = 0
        if let space = stem.lastIndex(of: " ") {
            guard let number = Int(stem[stem.index(after: space)...]), number > 0 else { return nil }
            copy = number
            stem = stem[..<space]
        }
        switch (stem, parts.ext) {
        case ("snapshot", "json"):
            self = .snapshot(copy: copy)
        case ("device", "json"):
            self = .device(copy: copy)
        case (_, "jsonl") where stem.hasPrefix("ops-"):
            let rest = stem.dropFirst(4)
            guard let dash = rest.lastIndex(of: "-") else { return nil }
            let generation = rest[..<dash]
            let numberText = rest[rest.index(after: dash)...]
            // ASCII only, as the regex above: `Character.isHexDigit` would also take
            // full-width digits.
            guard !generation.isEmpty, generation.allSatisfy({ "0123456789abcdef-".contains($0) }),
                  let number = Int(numberText), number > 0, numberText.allSatisfy({ "0123456789".contains($0) })
            else { return nil }
            self = .log(generation: String(generation), number: number, copy: copy)
        default:
            return nil
        }
    }
}
