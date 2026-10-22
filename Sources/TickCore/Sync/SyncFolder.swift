import Foundation
import os

/// What a read of the sync folder found beyond the positions it was given.
public struct SyncFolderRead: Hashable, Sendable {
    /// Every task op found past the positions, from every device but this Mac's current
    /// log. Some may already be known: ops are idempotent, so reading one twice is
    /// harmless.
    public var ops: [SyncOp] = []

    /// Every page op found past the positions, likewise.
    public var pageOps: [PageOp] = []

    /// Every study session op found past the positions, likewise.
    public var sessionOps: [SessionOp] = []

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
///   devices/<device-id>/snapshot.json
///   devices/<device-id>/device.json
/// ```
///
/// Every file has exactly one writer, the device whose folder it is in, so no two Macs
/// ever write the same file. Each launch starts a new generation, and files within one
/// are numbered and rotated at about 256 KB, so a file name is never reused: a database
/// restored from a backup, or a crash that left half a line at the end of a file, can
/// never make this Mac write after a line it does not know the end of.
///
/// Every read and write is coordinated with `NSFileCoordinator`, which is how iCloud
/// Drive's daemon learns of them and keeps a reader from seeing half a write. The
/// blocking file work runs on the folder's own serial queue, never on the main actor and
/// never on a thread of the concurrency pool, since a read can wait for iCloud to
/// download an evicted file. Writes run one at a time, so a sequence number is never
/// handed out twice or skipped.
public actor SyncFolder {
    /// The size past which this Mac starts a new log file.
    public static let rotationSize = 256 * 1024

    /// `Tick Sync`.
    public nonisolated let root: URL

    /// This Mac.
    public nonisolated let device: SyncDeviceID

    /// This launch's generation: a random id, so this run's file names are new.
    public nonisolated let generation: String

    private var fileNumber = 1
    private var nextSeq: Int64 = 1

    /// Bytes appended to this Mac's log since its last snapshot.
    public private(set) var bytesSinceSnapshot = 0

    /// Each snapshot as it was when last read, so an unchanged one is not parsed again.
    private var seenSnapshots: [SyncDeviceID: [FileStamp]] = [:]

    /// What went wrong with the last write to this Mac's folder, or `nil` once one
    /// succeeds. A pull that finds iCloud Drive's own folder gone also sets it.
    public private(set) var writeProblem: SyncProblem?

    /// Reads iCloud's upload error for one of this Mac's files. Injected, as no test can
    /// fill an iCloud account.
    private let uploadError: @Sendable (URL) -> (any Error)?

    private let queue = DispatchQueue(label: "com.josephchen.tick.sync-files", qos: .utility)
    private var writing = false
    private var waitingWriters: [CheckedContinuation<Void, Never>] = []

    /// Whether any coordinated read or write of a sync file has ever run on the main
    /// thread in this process. For the test that checks none does.
    public static var anyFileWorkOnMainThread: Bool {
        fileWorkOnMainThread.withLock { $0 }
    }

    /// - Parameter root: The `Tick Sync` folder. Its parent must exist; it is never
    ///   created, because in iCloud Drive the parent missing means iCloud Drive is off.
    /// - Parameter uploadError: iCloud's upload error for a file of this Mac's, if any.
    public init(
        root: URL,
        device: SyncDeviceID,
        generation: String = SyncFolder.newGeneration(),
        uploadError: @escaping @Sendable (URL) -> (any Error)? = SyncFolder.uploadingError(of:)
    ) {
        self.root = root
        self.device = device
        self.generation = generation
        self.uploadError = uploadError
    }

    /// What iCloud last said when it could not upload `url`, or `nil`.
    public static func uploadingError(of url: URL) -> (any Error)? {
        (try? url.resourceValues(forKeys: [.ubiquitousItemUploadingErrorKey]))?.ubiquitousItemUploadingError
    }

    /// A fresh generation id: sixteen lowercase hex digits.
    public static func newGeneration() -> String {
        var generator = SystemRandomNumberGenerator()
        return String(format: "%016llx", generator.next() as UInt64)
    }

    /// The seq of the last op this launch wrote, or 0 before any.
    public var lastSeq: Int64 { nextSeq - 1 }

    // MARK: - Writing

    /// Append `ops` to the end of this Mac's log, numbering them on from the last.
    ///
    /// A write that fails part way moves on to a new file, so nothing is ever appended
    /// after what may be half a line; the ops it held are written again there, and a
    /// reader that sees them twice changes nothing.
    public func append(_ ops: [SyncEntry]) async throws {
        guard !ops.isEmpty else { return }
        await beginWriting()
        defer { endWriting() }
        var data = Data()
        for (offset, op) in ops.enumerated() {
            data += try SyncWire.encode(SyncEnvelope(entry: op, generation: generation, seq: nextSeq + Int64(offset)))
        }
        let (root, device, generation, number, payload) = (root, device, generation, fileNumber, data)
        // The file actually written to comes back whether or not the write failed: after
        // a rotation it is not the one this append started from.
        let (target, failure) = try await onQueue { () -> (Int, (any Error)?) in
            var number = number
            do {
                let directory = try Self.deviceDirectory(root: root, of: device, creating: true)
                let current = directory.appendingPathComponent(Self.logName(generation, number))
                if let size = try? current.resourceValues(forKeys: [.fileSizeKey]).fileSize, size >= Self.rotationSize {
                    number += 1
                }
                let file = directory.appendingPathComponent(Self.logName(generation, number))
                try coordinatedWrite(file, options: .forMerging) { url in
                    if !FileManager.default.fileExists(atPath: url.path) {
                        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
                        }
                    }
                    let handle = try FileHandle(forWritingTo: url)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: payload)
                    try handle.synchronize()
                }
                return (number, nil)
            } catch {
                return (number, error)
            }
        }
        if let failure {
            fileNumber = target + 1
            writeProblem = .writing(failure)
            throw failure
        }
        writeProblem = nil
        fileNumber = target
        nextSeq += Int64(ops.count)
        bytesSinceSnapshot += data.count
    }

    /// Replace this Mac's snapshot with `snapshot`, then delete every log file of this
    /// Mac's that it covers.
    ///
    /// Written with a coordinated replacing write whose temporary file lives in the
    /// system's item-replacement directory, never in the sync folder. A file is deleted
    /// only when every op in it is at or below what the snapshot covers for its
    /// generation, so a reader that missed it finds all of it in the snapshot.
    public func writeSnapshot(_ snapshot: SyncSnapshot) async throws {
        await beginWriting()
        defer { endWriting() }
        let data = try SyncFiles.encode(snapshot)
        let (root, device) = (root, device)
        let stamp = try await recordingWrite {
            let directory = try Self.deviceDirectory(root: root, of: device, creating: true)
            let file = directory.appendingPathComponent("snapshot.json")
            try replaceCoordinated(file, with: data)
            for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                guard case .log(let generation, _, _) = SyncFileName(url.lastPathComponent),
                      let covered = snapshot.covers[generation],
                      let highest = Self.highestSeq(in: url), highest <= covered
                else { continue }
                try coordinatedWrite(url, options: .forDeleting) { url in
                    try FileManager.default.removeItem(at: url)
                }
            }
            return [FileStamp(of: file)]
        }
        bytesSinceSnapshot = 0
        seenSnapshots[device] = stamp
    }

    /// Replace this Mac's `device.json`.
    public func writeDevice(_ info: SyncDeviceInfo) async throws {
        await beginWriting()
        defer { endWriting() }
        let data = try SyncFiles.encode(info)
        let (root, device) = (root, device)
        try await recordingWrite {
            let directory = try Self.deviceDirectory(root: root, of: device, creating: true)
            try replaceCoordinated(directory.appendingPathComponent("device.json"), with: data)
        }
    }

    /// Count every log byte of this Mac's already in the folder as written since the last
    /// snapshot, at launch: the logs of earlier launches are not covered until a snapshot
    /// covers them, and a Mac that restarts often must still reach the threshold.
    public func countOwnLogs() async {
        let folder = root.appendingPathComponent("devices/\(device.rawValue)", isDirectory: true)
        let bytes = (try? await onQueue {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            return files.reduce(0) { total, url in
                guard case .log = SyncFileName(url.lastPathComponent) else { return total }
                return total + ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }) ?? 0
        bytesSinceSnapshot = max(bytesSinceSnapshot, bytes)
    }

    /// `true` while this Mac's snapshot is in the folder. `false` means it never wrote
    /// one or someone deleted the folder, and it must publish everything again.
    public func hasOwnSnapshot() async -> Bool {
        let file = root.appendingPathComponent("devices/\(device.rawValue)/snapshot.json")
        return (try? await onQueue { FileManager.default.fileExists(atPath: file.path) }) ?? false
    }

    /// `true` once this Mac's snapshot may be replaced: the folder holds none, or this
    /// launch has read or written it. One no launch has read yet may hold what a restored
    /// database lost, so it is read before it is replaced.
    public func mayReplaceOwnSnapshot() async -> Bool {
        if seenSnapshots[device] != nil { return true }
        return !(await hasOwnSnapshot())
    }

    // MARK: - Reading

    /// Read every device's log past `positions`, except this launch's own.
    ///
    /// This Mac's earlier generations are read too: after a restore from a backup they
    /// hold changes the database no longer has. Within one device's log, a line this
    /// build cannot read stops that device there; a line no Tick wrote is skipped.
    ///
    /// - Parameter stopped: Devices whose snapshot or `device.json` only a newer Tick
    ///   reads: none of their logs is read.
    public func read(after positions: [SyncLogPosition: Int64], stopped: Set<SyncDeviceID> = []) async -> SyncFolderRead {
        let (root, device, generation) = (root, device, generation)
        return (try? await onQueue {
            Self.readLogs(root: root, skipping: device, generation, stopped: stopped, after: positions)
        }) ?? SyncFolderRead()
    }

    /// Every device's snapshot that changed since this folder last read or wrote it.
    ///
    /// This Mac's own is included the first time: after a restore from a backup it holds
    /// what the database lost.
    ///
    /// A snapshot counts as read only when every copy of it could be loaded, whatever it
    /// held. One that could not be, such as an evicted file while offline, is read again
    /// next time, and until then this Mac's own may not be replaced.
    ///
    /// - Parameter stopped: Devices whose `device.json` only a newer Tick reads: their
    ///   snapshots are neither read nor marked read, so they are read once readable.
    public func readSnapshots(stopped: Set<SyncDeviceID> = []) async -> [SyncDeviceID: SyncFiles.Decoded<SyncSnapshot>] {
        let (root, seen) = (root, seenSnapshots)
        guard let found = try? await onQueue({ Self.readChangedSnapshots(root: root, seen: seen, stopped: stopped) }) else { return [:] }
        var decoded: [SyncDeviceID: SyncFiles.Decoded<SyncSnapshot>] = [:]
        for (owner, entry) in found {
            decoded[owner] = entry.decoded
            for failure in entry.unloaded {
                TickLog.sync.error("could not load \(owner.rawValue, privacy: .public)'s snapshot, reading it again next time: \(failure, privacy: .public)")
            }
            // A snapshot this build cannot read is read again next time, in case a newer
            // reader runs by then; one it read is not.
            if case .unsupported? = entry.decoded { continue }
            guard entry.unloaded.isEmpty else { continue }
            seenSnapshots[owner] = entry.stamp
        }
        return decoded
    }

    /// Every device's `device.json`.
    public func readDevices() async -> [SyncDeviceID: SyncFiles.Decoded<SyncDeviceInfo>] {
        let root = root
        return (try? await onQueue { Self.readDeviceFiles(root: root) }) ?? [:]
    }

    /// The hardware UUID each of `owners`' `device.json` names, even one only a newer Tick
    /// reads, when it can be found there.
    public func readHardware(of owners: Set<SyncDeviceID>) async -> [SyncDeviceID: String] {
        let root = root
        return (try? await onQueue {
            owners.reduce(into: [SyncDeviceID: String]()) { found, owner in
                let url = root.appendingPathComponent("devices/\(owner.rawValue)/device.json")
                guard let data = try? coordinatedRead(url) else { return }
                found[owner] = SyncFiles.hardware(inDevice: data)
            }
        }) ?? [:]
    }

    /// Mark resolved the conflict versions that were read, once what they held is saved,
    /// and remove old versions only when no unresolved one is left: a version that
    /// appeared since the read has not been read, and waits for the next.
    public func resolveConflicts(in files: [URL: Set<URL>]) async {
        try? await onQueue {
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
    }

    // MARK: - Reading, on the queue

    private static func deviceFolders(root: URL) -> [URL] {
        let devices = root.appendingPathComponent("devices", isDirectory: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: devices, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return folders.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// A folder's files, after asking iCloud to start downloading any that are evicted,
    /// so the coordinated reads that follow wait for them together rather than one by one.
    private static func files(in folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.ubiquitousItemDownloadingStatusKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        for url in files where SyncFileName(url.lastPathComponent) != nil {
            if let status = try? url.resourceValues(forKeys: Set(keys)).ubiquitousItemDownloadingStatus, status != .current {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            }
        }
        return files
    }

    private static func readLogs(
        root: URL, skipping device: SyncDeviceID, _ generation: String, stopped: Set<SyncDeviceID>,
        after positions: [SyncLogPosition: Int64]
    ) -> SyncFolderRead {
        var result = SyncFolderRead()
        for folder in deviceFolders(root: root) {
            let owner = SyncDeviceID(rawValue: folder.lastPathComponent)
            guard !stopped.contains(owner) else { continue }
            var logs: [String: [(number: Int, copy: Int, url: URL)]] = [:]
            for url in files(in: folder) {
                guard case .log(let logGeneration, let number, let copy) = SyncFileName(url.lastPathComponent) else { continue }
                if owner == device, logGeneration == generation { continue }
                logs[logGeneration, default: []].append((number, copy, url))
            }
            readLogs(of: owner, logs, after: positions, into: &result, contents: contents(of:))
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
                            switch envelope.entry {
                            case .task(let op): result.ops.append(op)
                            case .page(let op): result.pageOps.append(op)
                            case .session(let op): result.sessionOps.append(op)
                            }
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

    /// Each device's snapshot, merged with any conflict copy of it, when any of those
    /// files changed since `seen`.
    ///
    /// A snapshot that holds something this build does not know stops that device; one
    /// that holds no Tick snapshot is reported for the log. A copy that could not be
    /// loaded at all is listed in `unloaded`, apart from what the others held.
    private static func readChangedSnapshots(
        root: URL, seen: [SyncDeviceID: [FileStamp]], stopped: Set<SyncDeviceID>
    ) -> [SyncDeviceID: SnapshotRead] {
        var found: [SyncDeviceID: SnapshotRead] = [:]
        for folder in deviceFolders(root: root) {
            let owner = SyncDeviceID(rawValue: folder.lastPathComponent)
            guard !stopped.contains(owner) else { continue }
            // The snapshot and any conflict copy of it, all merged: records merge
            // idempotently, so no copy has to win.
            let snapshots = files(in: folder)
                .filter { if case .snapshot = SyncFileName($0.lastPathComponent) { true } else { false } }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard !snapshots.isEmpty else { continue }
            let stamp = snapshots.map(FileStamp.init(of:))
            if seen[owner] == stamp { continue }
            var merged: SyncSnapshot?
            var problems: [String] = []
            var unloaded: [String] = []
            var unsupported: String?
            for url in snapshots {
                let data: Data
                do {
                    data = try coordinatedRead(url)
                } catch {
                    unloaded.append("\(url.lastPathComponent): \(error.localizedDescription)")
                    continue
                }
                switch SyncFiles.decodeSnapshot(data) {
                case .value(let snapshot) where snapshot.device != owner:
                    problems.append("\(url.lastPathComponent): a snapshot of \(snapshot.device.rawValue)")
                case .value(let snapshot):
                    guard var into = merged else {
                        merged = snapshot
                        continue
                    }
                    for (id, record) in snapshot.records {
                        into.records[id, default: SyncRecord()].merge(record)
                    }
                    for (tag, record) in snapshot.pages {
                        into.pages[tag, default: PageRecord()].merge(record)
                    }
                    for (id, record) in snapshot.sessions {
                        into.sessions[id, default: SessionRecord()].merge(record)
                    }
                    into.covers.merge(snapshot.covers) { max($0, $1) }
                    merged = into
                case .unsupported(let reason):
                    unsupported = reason
                case .malformed(let reason):
                    problems.append("\(url.lastPathComponent): \(reason)")
                }
                if unsupported != nil { break }
            }
            if let unsupported {
                found[owner] = SnapshotRead(stamp: stamp, decoded: .unsupported(unsupported), unloaded: unloaded)
            } else if let merged {
                found[owner] = SnapshotRead(stamp: stamp, decoded: .value(merged), unloaded: unloaded)
            } else if !problems.isEmpty {
                found[owner] = SnapshotRead(stamp: stamp, decoded: .malformed(problems.joined(separator: "; ")), unloaded: unloaded)
            } else if !unloaded.isEmpty {
                found[owner] = SnapshotRead(stamp: stamp, decoded: nil, unloaded: unloaded)
            }
        }
        return found
    }

    private static func readDeviceFiles(root: URL) -> [SyncDeviceID: SyncFiles.Decoded<SyncDeviceInfo>] {
        var found: [SyncDeviceID: SyncFiles.Decoded<SyncDeviceInfo>] = [:]
        for folder in deviceFolders(root: root) {
            let owner = SyncDeviceID(rawValue: folder.lastPathComponent)
            let url = folder.appendingPathComponent("device.json")
            guard FileManager.default.fileExists(atPath: url.path), let data = try? coordinatedRead(url) else { continue }
            let decoded = SyncFiles.decodeDevice(data)
            if case .value(let info) = decoded, info.device != owner { continue }
            found[owner] = decoded
        }
        return found
    }

    /// The highest seq in one of this Mac's own log files, or `nil` when it cannot be
    /// read whole, in which case it is kept.
    private static func highestSeq(in url: URL) -> Int64? {
        guard let data = try? coordinatedRead(url) else { return nil }
        var highest: Int64 = 0
        for line in SyncWire.lines(in: data).complete {
            guard case .op(let envelope) = SyncWire.decode(line) else { return nil }
            highest = max(highest, envelope.seq)
        }
        return highest
    }

    // MARK: - Folders

    /// `devices/<device>`, created (with `Tick Sync` and `devices`) when `creating`.
    /// Never creates the folder `Tick Sync` lives in.
    private static func deviceDirectory(root: URL, of owner: SyncDeviceID, creating: Bool) throws -> URL {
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

    private static func logName(_ generation: String, _ number: Int) -> String {
        "ops-\(generation)-\(number).jsonl"
    }

    // MARK: - Health

    /// Note that iCloud Drive is off when the folder `Tick Sync` lives in is gone. Only a
    /// write that succeeds says it is back, as it is the write that matters.
    public func checkContainer() async {
        let container = root.deletingLastPathComponent()
        let exists = (try? await onQueue {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: container.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }) ?? true
        if !exists { writeProblem = .iCloudDriveOff }
    }

    /// `true` only when `owner`'s folder is certainly gone: `devices` is there and it is
    /// not. A folder that merely cannot be listed is not gone.
    public func isGone(_ owner: SyncDeviceID) async -> Bool {
        let devices = root.appendingPathComponent("devices", isDirectory: true)
        return (try? await onQueue {
            FileManager.default.fileExists(atPath: devices.path)
                && !FileManager.default.fileExists(atPath: devices.appendingPathComponent(owner.rawValue).path)
        }) ?? false
    }

    /// The first upload error iCloud reports for any of this Mac's files, or `nil`.
    public func ownUploadError() async -> (any Error)? {
        let (folder, uploadError) = (root.appendingPathComponent("devices/\(device.rawValue)", isDirectory: true), uploadError)
        return try? await onQueue { () -> (any Error)? in
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            return files.lazy.compactMap(uploadError).first
        }
    }

    // MARK: - Running file work

    /// Run a write to this Mac's folder on the folder's queue, and remember how it went.
    private func recordingWrite<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        do {
            let result = try await onQueue(work)
            writeProblem = nil
            return result
        } catch {
            writeProblem = .writing(error)
            throw error
        }
    }

    /// Run blocking file work on the folder's own queue.
    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try work() })
            }
        }
    }

    /// Wait for any other write to finish: writes run one at a time.
    private func beginWriting() async {
        guard writing else {
            writing = true
            return
        }
        await withCheckedContinuation { waitingWriters.append($0) }
    }

    private func endWriting() {
        if waitingWriters.isEmpty {
            writing = false
        } else {
            waitingWriters.removeFirst().resume()
        }
    }
}

/// What reading one device's snapshot and its conflict copies found.
struct SnapshotRead: Sendable {
    /// The files as they were when read.
    var stamp: [FileStamp]
    /// What the copies that loaded held, or `nil` when none loaded.
    var decoded: SyncFiles.Decoded<SyncSnapshot>?
    /// The copies that could not be loaded at all, with why: the snapshot does not count
    /// as read until they are.
    var unloaded: [String]
}

/// A file's modification date and size, enough to tell that it changed.
struct FileStamp: Hashable, Sendable {
    var modified: Date?
    var size: Int?

    init(of url: URL) {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        modified = values?.contentModificationDate
        size = values?.fileSize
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

/// Replace `url`'s contents with `data` in one coordinated replacing write, through a
/// temporary file in the system's item-replacement directory, so a reader sees the old
/// file or the new one and never part of either.
func replaceCoordinated(_ url: URL, with data: Data) throws {
    try coordinatedWrite(url, options: .forReplacing) { url in
        let temporaryDirectory = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let temporary = temporaryDirectory.appendingPathComponent(url.lastPathComponent)
        try data.write(to: temporary)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: url)
        }
    }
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
