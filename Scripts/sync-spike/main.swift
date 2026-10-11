// Tick Sync Spike: a throwaway probe of iCloud Drive, run on both Macs at once.
//
// Not part of Tick and not linked into it. It exists to answer, with timestamps, the
// questions slice 0 of docs/plans/2026-10-08-mac-sync.md asks before any sync code is
// built: delivery latency each way, whether a file watcher sees remote deliveries,
// how concurrent writes to one file are named, how to tell iCloud Drive is off,
// whether reading an evicted file blocks, and whether uncoordinated writes upload.
//
// It works only inside `iCloud Drive/Tick Sync Spike`, never the real `Tick Sync`.
// Its log goes to ~/Library/Application Support/Tick Sync Spike/, and each Mac copies
// the other Mac's log there too, so one Mac ends up holding both.
//
// Build with Scripts/sync-spike/make-spike.sh.

import AppKit
import CoreServices
import Foundation
import IOKit

// MARK: - Identity and paths

func hardwareUUID() -> String {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
    defer { IOObjectRelease(service) }
    let value = IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?
        .takeRetainedValue() as? String
    return value ?? "unknown"
}

func machineArch() -> String {
    var info = utsname()
    uname(&info)
    return withUnsafeBytes(of: &info.machine) { raw in
        String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
}

let computerName = Host.current().localizedName ?? "Mac"
let hardware = hardwareUUID()
let deviceID: String = {
    let safe = computerName.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" }
    return String(safe) + "-" + String(hardware.prefix(6))
}()

let home = FileManager.default.homeDirectoryForCurrentUser
let mobileDocuments = home.appendingPathComponent("Library/Mobile Documents", isDirectory: true)
let cloudDocs = mobileDocuments.appendingPathComponent("com~apple~CloudDocs", isDirectory: true)
let spikeRoot = cloudDocs.appendingPathComponent("Tick Sync Spike", isDirectory: true)
let devicesDir = spikeRoot.appendingPathComponent("devices", isDirectory: true)
let myDir = devicesDir.appendingPathComponent(deviceID, isDirectory: true)
let sharedDir = spikeRoot.appendingPathComponent("shared", isDirectory: true)
let logsDir = spikeRoot.appendingPathComponent("logs", isDirectory: true)
let localDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Tick Sync Spike", isDirectory: true)

let launchedAt = Date()
let work = DispatchQueue(label: "spike.work")

// MARK: - Log

let isoFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
}()

func millis(_ date: Date = Date()) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

final class Log {
    private let queue = DispatchQueue(label: "spike.log")
    private var handle: FileHandle?
    private(set) var fileURL: URL
    var onLine: ((String) -> Void)?

    init() {
        try? FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        fileURL = localDir.appendingPathComponent("\(deviceID).log")
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: fileURL)
        _ = try? handle?.seekToEnd()
    }

    func callAsFunction(_ message: String) {
        let line = "\(isoFormatter.string(from: Date())) [\(deviceID)] \(message)"
        queue.async {
            try? self.handle?.write(contentsOf: Data((line + "\n").utf8))
            let callback = self.onLine
            DispatchQueue.main.async { callback?(line) }
        }
    }

    func snapshot() -> Data {
        queue.sync { (try? Data(contentsOf: fileURL)) ?? Data() }
    }
}

let log = Log()

// MARK: - File helpers

struct SpikeError: Error, CustomStringConvertible {
    let description: String
}

func describe(_ error: any Error) -> String {
    let ns = error as NSError
    var text = "\(ns.domain) \(ns.code): \(ns.localizedDescription)"
    if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
        text += " (underlying \(underlying.domain) \(underlying.code))"
    }
    return text
}

/// Runs `body` inside a coordinated write and rethrows whichever error happened.
func coordinatedWrite(_ url: URL, options: NSFileCoordinator.WritingOptions, _ body: (URL) throws -> Void) throws {
    var coordinatorError: NSError?
    var bodyError: (any Error)?
    NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: options, error: &coordinatorError) { url in
        do { try body(url) } catch { bodyError = error }
    }
    if let error = coordinatorError ?? bodyError.map({ $0 as NSError }) { throw error }
}

func coordinatedRead(_ url: URL) throws -> Data {
    var coordinatorError: NSError?
    var result: Result<Data, any Error> = .failure(SpikeError(description: "coordinator never ran the reader"))
    NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinatorError) { url in
        result = Result { try Data(contentsOf: url) }
    }
    if let coordinatorError { throw coordinatorError }
    return try result.get()
}

func appendRaw(_ data: Data, to url: URL) throws {
    if !FileManager.default.fileExists(atPath: url.path) {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw SpikeError(description: "could not create \(url.lastPathComponent)")
        }
    }
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: data)
}

func appendCoordinated(_ data: Data, to url: URL) throws {
    try coordinatedWrite(url, options: .forMerging) { try appendRaw(data, to: $0) }
}

var loggedReplacementDirectory = false

/// A coordinated replacing write whose temporary file lives in the system's
/// item-replacement directory, never in the synced folder.
func replaceCoordinated(_ data: Data, at url: URL) throws {
    try coordinatedWrite(url, options: .forReplacing) { url in
        let temporaryDir = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? FileManager.default.removeItem(at: temporaryDir) }
        if !loggedReplacementDirectory {
            loggedReplacementDirectory = true
            log("PROBE item replacement directory for the sync folder: \(temporaryDir.path)")
        }
        let temporary = temporaryDir.appendingPathComponent(url.lastPathComponent)
        try data.write(to: temporary)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: url)
        }
    }
}

func isDataless(_ url: URL) -> Bool {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { return false }
    return (info.st_flags & UInt32(0x4000_0000)) != 0  // SF_DATALESS
}

let listingKeys: [URLResourceKey] = [
    .fileSizeKey, .contentModificationDateKey, .isDirectoryKey,
    .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey,
    .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey, .ubiquitousItemHasUnresolvedConflictsKey,
]

func status(of url: URL) -> String {
    guard let values = try? url.resourceValues(forKeys: Set(listingKeys)) else { return "no-values" }
    var parts: [String] = []
    if let size = values.fileSize { parts.append("size=\(size)") }
    parts.append("ubiq=\(values.isUbiquitousItem.map(String.init) ?? "nil")")
    parts.append("dl=\(values.ubiquitousItemDownloadingStatus?.rawValue.replacingOccurrences(of: "NSURLUbiquitousItemDownloadingStatus", with: "") ?? "nil")")
    if values.ubiquitousItemIsDownloading == true { parts.append("downloading") }
    if values.ubiquitousItemIsUploaded == false { parts.append("not-uploaded") }
    if values.ubiquitousItemIsUploading == true { parts.append("uploading") }
    if values.ubiquitousItemHasUnresolvedConflicts == true { parts.append("CONFLICTS") }
    if isDataless(url) { parts.append("dataless") }
    return parts.joined(separator: " ")
}

// MARK: - Probes of whether iCloud Drive is on

func probeICloudState(label: String) {
    var isDirectory: ObjCBool = false
    let mobileExists = FileManager.default.fileExists(atPath: mobileDocuments.path, isDirectory: &isDirectory)
    let cloudExists = FileManager.default.fileExists(atPath: cloudDocs.path, isDirectory: &isDirectory)
    log("PROBE \(label): Mobile Documents exists=\(mobileExists) com~apple~CloudDocs exists=\(cloudExists)")
    do {
        let names = try FileManager.default.contentsOfDirectory(atPath: cloudDocs.path)
        log("PROBE \(label): listing com~apple~CloudDocs works, \(names.count) entries")
    } catch {
        log("PROBE \(label): listing com~apple~CloudDocs FAILED: \(describe(error))")
    }
    log("PROBE \(label): ubiquityIdentityToken present=\(FileManager.default.ubiquityIdentityToken != nil)")
    if let values = try? cloudDocs.resourceValues(forKeys: [.isUbiquitousItemKey]) {
        log("PROBE \(label): com~apple~CloudDocs isUbiquitousItem=\(values.isUbiquitousItem.map(String.init) ?? "nil")")
    }
    if let accounts = CFPreferencesCopyAppValue("Accounts" as CFString, "MobileMeAccounts" as CFString) as? [[String: Any]] {
        for account in accounts {
            let services = account["Services"] as? [[String: Any]] ?? []
            let drive = services.first { ($0["Name"] as? String) == "MOBILE_DOCUMENTS" }
            log("PROBE \(label): MobileMeAccounts MOBILE_DOCUMENTS enabled=\(drive?["Enabled"].map { "\($0)" } ?? "absent")")
        }
    } else {
        log("PROBE \(label): MobileMeAccounts unreadable or no accounts")
    }
}

// MARK: - Watchers

final class FolderPresenter: NSObject, NSFilePresenter {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    let onEvent: (String, URL?) -> Void

    init(url: URL, onEvent: @escaping (String, URL?) -> Void) {
        presentedItemURL = url
        self.onEvent = onEvent
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
    }

    func presentedItemDidChange() { onEvent("presenter.itemDidChange", presentedItemURL) }
    func presentedSubitemDidChange(at url: URL) { onEvent("presenter.subitemDidChange", url) }
    func presentedSubitemDidAppear(at url: URL) { onEvent("presenter.subitemDidAppear", url) }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { onEvent("presenter.subitemMoved", newURL) }
    func presentedSubitem(at url: URL, didGain version: NSFileVersion) { onEvent("presenter.subitemGainedVersion", url) }
    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping ((any Error)?) -> Void) {
        onEvent("presenter.subitemDeleted", url)
        completionHandler(nil)
    }
}

// MARK: - The spike

struct Received {
    var latencies: [Double] = []
    var byTrigger: [String: Int] = [:]
    var lastSeq = 0
}

final class Spike {
    var seq = 0
    var tick = 0
    var stream: FSEventStreamRef?
    var presenter: FolderPresenter?
    var received: [String: Received] = [:]  // "<device>/<file>"
    var lastListing: [String: String] = [:]
    var lastPartialSize: [String: Int] = [:]
    var lastConflictContent = ""
    var lastConflictVersions: [String: Int] = [:]
    var lastLogSize: [String: Int] = [:]
    var attributesLogged: Set<String> = []

    /// Logs the extended attributes of a file the other Mac wrote, once. The question is
    /// whether iCloud Drive marks delivered files with `com.apple.quarantine`, which is
    /// what makes Gatekeeper ask for Open Anyway: if it does not, Tick can update itself
    /// from a build the other Mac put in iCloud Drive without that prompt.
    func logAttributesOnce(_ url: URL, key: String) {
        guard !attributesLogged.contains(key) else { return }
        attributesLogged.insert(key)
        let size = listxattr(url.path, nil, 0, 0)
        if size < 0 {
            log("XATTR \(key): error reading attributes: \(String(cString: strerror(errno)))")
            return
        }
        guard size > 0 else {
            log("XATTR \(key): none (no quarantine mark)")
            return
        }
        var buffer = [CChar](repeating: 0, count: size)
        _ = listxattr(url.path, &buffer, size, 0)
        let names = buffer.split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
        let quarantined = names.contains("com.apple.quarantine")
        log("XATTR \(key): \(names.joined(separator: ", "))\(quarantined ? " QUARANTINED" : " (no quarantine mark)")")
    }
    var cloudDocsExisted: Bool?
    var watcherEvents = 0
    var remoteWatcherEvents = 0
    var scanScheduled = false
    var evictionRuns = 0
    var summaryWritten = false
    var otherMacSeen = false
    var timers: [any DispatchSourceTimer] = []

    func start() {
        log("START \(computerName) device=\(deviceID) hardwareUUID=\(hardware) arch=\(machineArch()) macOS=\(ProcessInfo.processInfo.operatingSystemVersionString)")
        log("START spike folder: \(spikeRoot.path)")
        log("START local log: \(log.fileURL.path)")
        probeICloudState(label: "launch")
        if let token = FileManager.default.url(forUbiquityContainerIdentifier: nil) {
            log("PROBE url(forUbiquityContainerIdentifier: nil) = \(token.path)")
        } else {
            log("PROBE url(forUbiquityContainerIdentifier: nil) = nil")
        }

        // Tick must never create iCloud Drive's own folder: its absence is how Tick tells
        // that iCloud Drive is off. So the spike does not create it either.
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: cloudDocs.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            log("STOP com~apple~CloudDocs does not exist: iCloud Drive looks off on this Mac. Turn it on and reopen the spike.")
            DispatchQueue.main.async { statusLabel.stringValue = "iCloud Drive looks off on this Mac. Turn it on, then reopen." }
            return
        }
        do {
            for dir in [spikeRoot, devicesDir, myDir, sharedDir, logsDir] {
                try coordinatedWrite(dir, options: .forMerging) { url in
                    // No intermediate directories: every parent is created by this loop
                    // or must already exist.
                    guard !FileManager.default.fileExists(atPath: url.path) else { return }
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                }
            }
            log("OK created the spike folders (coordinated)")
        } catch {
            log("FAIL creating the spike folders: \(describe(error)). Tick cannot use iCloud Drive this way; stop here.")
            return
        }

        startFSEvents()
        let presenter = FolderPresenter(url: spikeRoot) { [weak self] kind, url in
            work.async { self?.watcherEvent(kind: kind, path: url?.path ?? "?") }
        }
        NSFileCoordinator.addFilePresenter(presenter)
        self.presenter = presenter
        log("OK watching with FSEvents and an NSFilePresenter")

        repeating(every: 10) { self.writeTick() }
        // A slow backstop scan, only in the spike: it tells us whether the watchers
        // missed anything, which decides whether Tick can do without a timer.
        repeating(every: 30) { self.scan(trigger: "backstop-timer") }
        repeating(every: 30) { self.uploadLog() }
        scheduleConcurrentWrite()
        work.async { self.scan(trigger: "launch") }
    }

    /// The timed tests start when the other Mac's folder first appears, so it does not
    /// matter which Mac was opened first.
    func otherMacArrived(_ name: String) {
        guard !otherMacSeen else { return }
        otherMacSeen = true
        log("ARRIVED the other Mac's folder \(name); eviction tests in 3 and 6 minutes, summary in 10")
        for minutes in [3.0, 6.0] {
            work.asyncAfter(deadline: .now() + minutes * 60) { self.evictionTest() }
        }
        work.asyncAfter(deadline: .now() + 10 * 60) { self.summary(final: false) }
        DispatchQueue.main.async { statusLabel.stringValue = "The other Mac is here. Keep both open for about 10 more minutes." }
    }

    func repeating(every seconds: Double, _ body: @escaping () -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: work)
        timer.schedule(deadline: .now() + seconds, repeating: seconds, leeway: .milliseconds(100))
        timer.setEventHandler(handler: body)
        timer.resume()
        timers.append(timer)
    }

    // MARK: Writing

    func writeTick() {
        tick += 1
        seq += 1
        let now = millis()
        let line = Data("{\"dev\":\"\(deviceID)\",\"seq\":\(seq),\"t\":\(now)}\n".utf8)
        do {
            if tick == 20 || tick == 40 {
                // Write half a line now and the rest five seconds later, to see whether the
                // other Mac ever reads a partial line.
                let text = String(decoding: line, as: UTF8.self)
                let cut = text.index(text.startIndex, offsetBy: text.count / 2)
                try appendCoordinated(Data(text[..<cut].utf8), to: myDir.appendingPathComponent("coord.jsonl"))
                log("WRITE coord.jsonl seq=\(seq) first half only (partial-line test)")
                work.asyncAfter(deadline: .now() + 5) {
                    do {
                        try appendCoordinated(Data(text[cut...].utf8), to: myDir.appendingPathComponent("coord.jsonl"))
                        log("WRITE coord.jsonl seq=\(self.seq) second half")
                    } catch {
                        log("FAIL coordinated append (second half): \(describe(error))")
                    }
                }
            } else {
                try appendCoordinated(line, to: myDir.appendingPathComponent("coord.jsonl"))
            }
        } catch {
            log("FAIL coordinated append: \(describe(error))")
        }
        do {
            try appendRaw(line, to: myDir.appendingPathComponent("raw.jsonl"))
        } catch {
            log("FAIL uncoordinated append: \(describe(error))")
        }
        if tick % 3 == 0 {
            do {
                try replaceCoordinated(Data("{\"dev\":\"\(deviceID)\",\"seq\":\(seq),\"t\":\(now)}".utf8),
                                       at: myDir.appendingPathComponent("state.json"))
            } catch {
                log("FAIL coordinated replacing write: \(describe(error))")
            }
        }
        if tick % 6 == 0 { log("WRITE heartbeat seq=\(seq) (coord.jsonl, raw.jsonl, state.json)") }
    }

    /// Both Macs write the same file at every even minute, to see how iCloud names
    /// the losing copy.
    func scheduleConcurrentWrite() {
        let now = Date().timeIntervalSince1970
        let next = (floor(now / 120) + 1) * 120
        work.asyncAfter(wallDeadline: .now() + (next - now)) {
            let body = Data("{\"dev\":\"\(deviceID)\",\"t\":\(millis())}".utf8)
            do {
                try replaceCoordinated(body, at: sharedDir.appendingPathComponent("conflict.json"))
                try appendCoordinated(body + Data("\n".utf8), to: sharedDir.appendingPathComponent("conflict-append.jsonl"))
                log("WRITE shared/conflict.json and shared/conflict-append.jsonl at the even minute")
            } catch {
                log("FAIL concurrent write: \(describe(error))")
            }
            self.scheduleConcurrentWrite()
        }
    }

    func uploadLog() {
        do {
            try replaceCoordinated(log.snapshot(), at: logsDir.appendingPathComponent("\(deviceID).log"))
        } catch {
            log("FAIL uploading the log: \(describe(error))")
        }
    }

    // MARK: Watching

    func startFSEvents() {
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let spike = Unmanaged<Spike>.fromOpaque(info).takeUnretainedValue()
            let array = unsafeBitCast(paths, to: NSArray.self)
            for index in 0..<count {
                let path = array[index] as? String ?? "?"
                spike.watcherEvent(kind: "fsevents[\(describeFlags(flags[index]))]", path: path)
            }
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, [spikeRoot.resolvingSymlinksInPath().path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags)
        else {
            log("FAIL creating the FSEvents stream")
            return
        }
        FSEventStreamSetDispatchQueue(stream, work)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    /// Runs on `work`.
    func watcherEvent(kind: String, path: String) {
        watcherEvents += 1
        let isOwn = path.contains("/devices/\(deviceID)") || path.hasSuffix("/logs/\(deviceID).log")
        if !isOwn {
            remoteWatcherEvents += 1
            let short = path.replacingOccurrences(of: spikeRoot.resolvingSymlinksInPath().path, with: "")
                .replacingOccurrences(of: spikeRoot.path, with: "")
            log("WATCH \(kind) \(short)")
        }
        guard !scanScheduled else { return }
        scanScheduled = true
        work.asyncAfter(deadline: .now() + 0.3) {
            self.scanScheduled = false
            self.scan(trigger: kind.hasPrefix("fsevents") ? "fsevents" : "presenter")
        }
    }

    // MARK: Reading

    func scan(trigger: String) {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: cloudDocs.path, isDirectory: &isDirectory)
        if cloudDocsExisted != exists {
            if cloudDocsExisted != nil { log("CHANGE com~apple~CloudDocs exists=\(exists)") }
            cloudDocsExisted = exists
            if cloudDocsExisted == false { probeICloudState(label: "after change") }
        }
        logListingChanges()
        let others = ((try? FileManager.default.contentsOfDirectory(at: devicesDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent != deviceID && !$0.lastPathComponent.hasPrefix(".") }
        if let first = others.first { otherMacArrived(first.lastPathComponent) }
        for dir in others {
            for name in ["coord.jsonl", "raw.jsonl"] {
                readLog(dir.appendingPathComponent(name), device: dir.lastPathComponent, trigger: trigger)
            }
            readState(dir.appendingPathComponent("state.json"), device: dir.lastPathComponent, trigger: trigger)
        }
        readShared()
        mirrorOtherLogs()
    }

    func logListingChanges() {
        var listing: [String: String] = [:]
        let enumerator = FileManager.default.enumerator(at: spikeRoot, includingPropertiesForKeys: listingKeys, options: [])
        while let url = enumerator?.nextObject() as? URL {
            let relative = url.path.replacingOccurrences(of: spikeRoot.path, with: "")
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
            // Sizes change on every append; record name, eviction and conflict state only.
            let state = status(of: url).split(separator: " ").filter { !$0.hasPrefix("size=") }.joined(separator: " ")
            listing[relative] = state
        }
        for (name, state) in listing.sorted(by: { $0.key < $1.key }) where lastListing[name] != state {
            log("LIST \(lastListing[name] == nil ? "added" : "changed") \(name): \(state)")
        }
        for name in lastListing.keys.sorted() where listing[name] == nil {
            log("LIST removed \(name)")
        }
        lastListing = listing
    }

    func readLog(_ url: URL, device: String, trigger: String) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        logAttributesOnce(url, key: "\(device)/\(url.lastPathComponent)")
        let started = Date()
        let data: Data
        do { data = try coordinatedRead(url) } catch {
            log("FAIL reading \(device)/\(url.lastPathComponent): \(describe(error))")
            return
        }
        let elapsed = Date().timeIntervalSince(started)
        if elapsed > 0.2 { log("SLOW coordinated read of \(device)/\(url.lastPathComponent) took \(String(format: "%.2f", elapsed)) s") }
        let key = "\(device)/\(url.lastPathComponent)"
        var text = String(decoding: data, as: UTF8.self)
        if !text.isEmpty, !text.hasSuffix("\n") {
            let tail = text.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
            if lastPartialSize[key] != data.count {
                lastPartialSize[key] = data.count
                log("PARTIAL \(key) ends in an incomplete line (\(tail.utf8.count) bytes): \(tail)")
            }
            text = String(text.dropLast(tail.count))
        }
        var entry = received[key] ?? Received()
        for line in text.split(separator: "\n") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let lineSeq = object["seq"] as? Int, let written = object["t"] as? Int64
            else {
                log("GARBAGE line in \(key): \(line)")
                continue
            }
            guard lineSeq > entry.lastSeq else { continue }
            if lineSeq != entry.lastSeq + 1, entry.lastSeq != 0 {
                log("GAP \(key) jumped from seq \(entry.lastSeq) to \(lineSeq)")
            }
            let latency = Double(millis() - written) / 1000
            entry.lastSeq = lineSeq
            entry.latencies.append(latency)
            entry.byTrigger[trigger, default: 0] += 1
            log("RECV \(key) seq=\(lineSeq) latency=\(String(format: "%.1f", latency)) s via=\(trigger)")
        }
        received[key] = entry
    }

    func readState(_ url: URL, device: String, trigger: String) {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? coordinatedRead(url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stateSeq = object["seq"] as? Int, let written = object["t"] as? Int64
        else { return }
        let key = "\(device)/state.json"
        var entry = received[key] ?? Received()
        guard stateSeq > entry.lastSeq else { return }
        let latency = Double(millis() - written) / 1000
        entry.lastSeq = stateSeq
        entry.latencies.append(latency)
        entry.byTrigger[trigger, default: 0] += 1
        received[key] = entry
        log("RECV \(key) seq=\(stateSeq) latency=\(String(format: "%.1f", latency)) s via=\(trigger) (replacing write)")
    }

    func readShared() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: sharedDir.path)) ?? []
        var contents: [String] = []
        for name in names.sorted() where name.hasPrefix("conflict") && name.hasSuffix(".json") {
            let url = sharedDir.appendingPathComponent(name)
            let body = (try? coordinatedRead(url)).map { String(decoding: $0, as: UTF8.self) } ?? "unreadable"
            contents.append("\(name)=\(body)")
        }
        let joined = contents.joined(separator: " | ")
        if joined != lastConflictContent {
            lastConflictContent = joined
            log("SHARED \(joined)")
        }
        for name in ["conflict.json", "conflict-append.jsonl"] {
            let url = sharedDir.appendingPathComponent(name)
            let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url)?.count ?? 0
            if versions != lastConflictVersions[name, default: 0] {
                lastConflictVersions[name] = versions
                let others = NSFileVersion.otherVersionsOfItem(at: url)?.count ?? 0
                log("CONFLICT-VERSIONS shared/\(name) unresolved=\(versions) otherVersions=\(others)")
            }
        }
    }

    func mirrorOtherLogs() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: logsDir.path)) ?? []
        for name in names where name.hasSuffix(".log") && name != "\(deviceID).log" {
            guard let data = try? coordinatedRead(logsDir.appendingPathComponent(name)),
                  data.count != lastLogSize[name] else { continue }
            lastLogSize[name] = data.count
            try? data.write(to: localDir.appendingPathComponent("from-\(name)"))
        }
    }

    // MARK: Eviction

    func evictionTest() {
        evictionRuns += 1
        let others = ((try? FileManager.default.contentsOfDirectory(at: devicesDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent != deviceID && !$0.lastPathComponent.hasPrefix(".") }
        guard let other = others.first else {
            log("EVICT run \(evictionRuns) skipped: no other Mac's folder has arrived yet")
            return
        }
        let coordinated = other.appendingPathComponent("coord.jsonl")
        let plain = other.appendingPathComponent("raw.jsonl")
        let downloaded = other.appendingPathComponent("state.json")
        for url in [coordinated, plain, downloaded] {
            do {
                try FileManager.default.evictUbiquitousItem(at: url)
                log("EVICT \(url.lastPathComponent) ok, now: \(status(of: url))")
            } catch {
                log("EVICT \(url.lastPathComponent) FAILED: \(describe(error))")
            }
        }
        work.asyncAfter(deadline: .now() + 5) {
            for url in [coordinated, plain, downloaded] {
                log("EVICT after 5 s \(url.lastPathComponent): \(self.evictedStatus(url))")
            }
            var started = Date()
            do {
                let data = try coordinatedRead(coordinated)
                log("EVICT coordinated read of evicted coord.jsonl took \(String(format: "%.2f", Date().timeIntervalSince(started))) s, \(data.count) bytes, now: \(status(of: coordinated))")
            } catch {
                log("EVICT coordinated read of evicted coord.jsonl FAILED after \(String(format: "%.2f", Date().timeIntervalSince(started))) s: \(describe(error))")
            }
            started = Date()
            do {
                let data = try Data(contentsOf: plain)
                log("EVICT plain read of evicted raw.jsonl took \(String(format: "%.2f", Date().timeIntervalSince(started))) s, \(data.count) bytes, now: \(status(of: plain))")
            } catch {
                log("EVICT plain read of evicted raw.jsonl FAILED after \(String(format: "%.2f", Date().timeIntervalSince(started))) s: \(describe(error))")
            }
            started = Date()
            do {
                try FileManager.default.startDownloadingUbiquitousItem(at: downloaded)
                log("EVICT startDownloadingUbiquitousItem(state.json) returned in \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
            } catch {
                log("EVICT startDownloadingUbiquitousItem(state.json) FAILED: \(describe(error))")
            }
            self.waitForDownload(downloaded, started: started, attempt: 0)
        }
    }

    func evictedStatus(_ url: URL) -> String {
        let placeholder = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        let hasPlaceholder = FileManager.default.fileExists(atPath: placeholder.path)
        return "\(status(of: url)) placeholder(.icloud)=\(hasPlaceholder)"
    }

    func waitForDownload(_ url: URL, started: Date, attempt: Int) {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let downloadStatus = (try? fresh.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus
        if downloadStatus == .current || (downloadStatus == nil && !isDataless(url)) {
            log("EVICT state.json downloaded again after \(String(format: "%.1f", Date().timeIntervalSince(started))) s without a read (status \(downloadStatus?.rawValue ?? "nil"))")
            return
        }
        guard attempt < 120 else {
            log("EVICT state.json still not downloaded after 60 s: \(status(of: url))")
            return
        }
        work.asyncAfter(deadline: .now() + 0.5) { self.waitForDownload(url, started: started, attempt: attempt + 1) }
    }

    // MARK: Summary

    func summary(final: Bool) {
        log("SUMMARY \(final ? "at quit" : "10 minutes after the other Mac arrived"): watcher events \(watcherEvents) (\(remoteWatcherEvents) about the other Mac's files)")
        for (key, entry) in received.sorted(by: { $0.key < $1.key }) {
            let sorted = entry.latencies.sorted()
            guard !sorted.isEmpty else { continue }
            let median = sorted[sorted.count / 2]
            let triggers = entry.byTrigger.sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            log("SUMMARY \(key): \(sorted.count) received, latency min \(String(format: "%.1f", sorted[0])) median \(String(format: "%.1f", median)) max \(String(format: "%.1f", sorted[sorted.count - 1])) s; first seen via \(triggers)")
        }
        if received.isEmpty { log("SUMMARY nothing arrived from another Mac") }
        uploadLog()
        if !final {
            summaryWritten = true
            DispatchQueue.main.async { statusLabel.stringValue = "Done. Leave it open until the other Mac also says Done, then quit with Cmd-Q." }
        }
    }
}

func describeFlags(_ flags: FSEventStreamEventFlags) -> String {
    let names: [(Int, String)] = [
        (kFSEventStreamEventFlagItemCreated, "created"), (kFSEventStreamEventFlagItemRemoved, "removed"),
        (kFSEventStreamEventFlagItemRenamed, "renamed"), (kFSEventStreamEventFlagItemModified, "modified"),
        (kFSEventStreamEventFlagItemInodeMetaMod, "inode"), (kFSEventStreamEventFlagItemXattrMod, "xattr"),
        (kFSEventStreamEventFlagItemChangeOwner, "owner"), (kFSEventStreamEventFlagItemFinderInfoMod, "finderinfo"),
        (kFSEventStreamEventFlagMustScanSubDirs, "MUST-SCAN"), (kFSEventStreamEventFlagItemIsDir, "dir"),
    ]
    return names.filter { Int(flags) & $0.0 != 0 }.map(\.1).joined(separator: ",")
}

// MARK: - Window

let app = NSApplication.shared
app.setActivationPolicy(.regular)

let mainMenu = NSMenu()
let appItem = NSMenuItem()
mainMenu.addItem(appItem)
let appMenu = NSMenu()
appMenu.addItem(withTitle: "Quit Tick Sync Spike", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
appItem.submenu = appMenu
let editItem = NSMenuItem()
mainMenu.addItem(editItem)
let editMenu = NSMenu(title: "Edit")
editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
editItem.submenu = editMenu
app.mainMenu = mainMenu

let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
window.title = "Tick Sync Spike - \(computerName)"
let statusLabel = NSTextField(labelWithString: "Running. Waiting for the other Mac to open its copy.")
statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
let scroll = NSTextView.scrollableTextView()
let textView = scroll.documentView as! NSTextView
textView.isEditable = false
textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
let stack = NSStackView(views: [statusLabel, scroll])
stack.orientation = .vertical
stack.alignment = .leading
stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
scroll.translatesAutoresizingMaskIntoConstraints = false
window.contentView = stack
NSLayoutConstraint.activate([
    scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24),
])
window.center()
window.makeKeyAndOrderFront(nil)

log.onLine = { line in
    textView.textStorage?.append(NSAttributedString(
        string: line + "\n",
        attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.textColor]))
    textView.scrollToEndOfDocument(nil)
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let spike = Spike()
    func applicationDidFinishLaunching(_ notification: Notification) {
        app.activate(ignoringOtherApps: true)
        work.async { self.spike.start() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        work.sync { self.spike.summary(final: true) }
        log("QUIT after \(Int(Date().timeIntervalSince(launchedAt))) s")
        Thread.sleep(forTimeInterval: 0.2)
    }
}

let delegate = AppDelegate()
app.delegate = delegate
app.run()
