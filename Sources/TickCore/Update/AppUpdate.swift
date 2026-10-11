import CryptoKit
import Foundation
import Security

// MARK: - Builds

/// One Tick build as a Mac publishes it for the other to update from: the
/// `manifest.json` beside its `Tick.zip`.
///
/// ```
/// {"v":1,"build":131,"version":"0.1.0","format":1,"sha256":"9f2c…",
///  "minimumSystem":"14.0","architectures":["arm64","x86_64"]}
/// ```
public struct AppBuild: Hashable, Sendable {
    /// The build number, which only goes up along `main`: the first-parent commit count of
    /// the build's source.
    public var build: Int
    /// The version people see.
    public var version: String
    /// The sync format the build writes.
    public var format: Int
    /// The SHA-256 of `Tick.zip`, in lowercase hex.
    public var sha256: String
    /// The oldest macOS the build runs on, such as "14.0".
    public var minimumSystem: String
    /// The processor architectures the build's executable holds.
    public var architectures: [String]

    public init(build: Int, version: String, format: Int, sha256: String, minimumSystem: String, architectures: [String]) {
        self.build = build
        self.version = version
        self.format = format
        self.sha256 = sha256
        self.minimumSystem = minimumSystem
        self.architectures = architectures
    }

    /// The manifest format this Tick writes and reads.
    public static let manifestVersion = 1

    public func encoded() throws -> Data {
        try SyncJSON.encoder.encode(ManifestFile(
            v: Self.manifestVersion, build: build, version: version, format: format, sha256: sha256,
            minimumSystem: minimumSystem, architectures: architectures))
    }

    /// The build a manifest describes, or `nil` for one this Tick cannot read: written by a
    /// newer Tick, or not by Tick at all.
    public static func decode(_ data: Data) -> AppBuild? {
        guard let file = try? SyncJSON.decoder.decode(ManifestFile.self, from: data),
              file.v == manifestVersion, file.build > 0, file.sha256.count == 64
        else { return nil }
        return AppBuild(
            build: file.build, version: file.version, format: file.format, sha256: file.sha256,
            minimumSystem: file.minimumSystem, architectures: file.architectures)
    }

    private struct ManifestFile: Codable {
        var v: Int
        var build: Int
        var version: String
        var format: Int
        var sha256: String
        var minimumSystem: String
        var architectures: [String]
    }
}

/// The Tick that is running, as the updater needs to know it.
public struct RunningApp: Sendable {
    /// Where its bundle is: what an update replaces.
    public var bundleURL: URL
    public var build: Int
    public var version: String
    /// Whether this build may publish itself: a clean build of a commit on `main`.
    public var publishable: Bool
    /// The architecture it runs as.
    public var architecture: String
    /// The macOS it runs on.
    public var system: OperatingSystemVersion

    public init(bundleURL: URL, build: Int, version: String, publishable: Bool, architecture: String, system: OperatingSystemVersion) {
        self.bundleURL = bundleURL
        self.build = build
        self.version = version
        self.publishable = publishable
        self.architecture = architecture
        self.system = system
    }

    /// `true` when macOS runs this copy from a read-only App Translocation folder, as it
    /// does for a downloaded app opened where it landed. Such a copy cannot replace itself.
    public var isTranslocated: Bool {
        bundleURL.path.contains("/AppTranslocation/")
    }

    /// This process, or `nil` when it does not run from a Tick bundle with a build
    /// number, such as `swift run` or a test.
    public static func current(bundle: Bundle = .main) -> RunningApp? {
        guard bundle.bundleURL.pathExtension == "app",
              let build = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init)
        else { return nil }
        return RunningApp(
            bundleURL: bundle.bundleURL,
            build: build,
            version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            publishable: bundle.object(forInfoDictionaryKey: "TickPublishable") as? Bool ?? false,
            architecture: currentArchitecture,
            system: ProcessInfo.processInfo.operatingSystemVersion)
    }

    #if arch(arm64)
    public static let currentArchitecture = "arm64"
    #else
    public static let currentArchitecture = "x86_64"
    #endif

    /// Whether this Mac can run `build`: it has one of its architectures and at least
    /// its macOS.
    public func canRun(_ build: AppBuild) -> Bool {
        guard build.architectures.contains(architecture) else { return false }
        let parts = build.minimumSystem.split(separator: ".").map { Int($0) ?? 0 }
        let minimum = OperatingSystemVersion(
            majorVersion: parts.first ?? 0, minorVersion: parts.dropFirst().first ?? 0, patchVersion: parts.dropFirst(2).first ?? 0)
        return (system.majorVersion, system.minorVersion, system.patchVersion)
            >= (minimum.majorVersion, minimum.minorVersion, minimum.patchVersion)
    }
}

// MARK: - Deciding

public enum AppUpdate {
    /// Whether `running` should publish itself: it may, and it is newer than every build
    /// already published, so a Mac never offers the other a downgrade.
    public static func shouldPublish(_ running: RunningApp, over published: [SyncDeviceID: AppBuild]) -> Bool {
        running.publishable && running.build > (published.values.map(\.build).max() ?? 0)
    }

    /// The newest published build `running` should be offered, with the Mac that
    /// published it: newer than it, runnable here, and only while no sync work is unsent,
    /// so nothing this Mac changed waits on the update.
    public static func offer(
        for running: RunningApp, from published: [SyncDeviceID: AppBuild], syncIsIdle: Bool
    ) -> (device: SyncDeviceID, build: AppBuild)? {
        guard syncIsIdle else { return nil }
        return candidates(for: running, from: published)
            .max { $0.value.build < $1.value.build }
            .map { (device: $0.key, build: $0.value) }
    }

    /// The published builds newer than `running` that this Mac can run: the ones whose
    /// zip is worth bringing here.
    public static func candidates(for running: RunningApp, from published: [SyncDeviceID: AppBuild]) -> [SyncDeviceID: AppBuild] {
        published.filter { $0.value.build > running.build && running.canRun($0.value) }
    }
}

// MARK: - Failing

/// Why an update was not installed. The running app is untouched by every one of them.
public enum AppUpdateError: Error, Equatable, CustomStringConvertible {
    case unreadable(String)
    case checksumMismatch
    case unpackFailed(String)
    case notSigned(String)
    case wrongApp(String)
    case wrongBuild(expected: Int, found: Int)
    case quarantined
    case installFailed(String)
    case syncWorkUnsent

    public var description: String {
        switch self {
        case .syncWorkUnsent: "changes are still waiting to go to the other Mac"
        case .unreadable(let why): "the update could not be read: \(why)"
        case .checksumMismatch: "the update's checksum does not match its manifest"
        case .unpackFailed(let why): "the update could not be unpacked: \(why)"
        case .notSigned(let why): "the update's code signature does not verify: \(why)"
        case .wrongApp(let id): "the update is not Tick but \(id)"
        case .wrongBuild(let expected, let found): "the update is build \(found), not \(expected)"
        case .quarantined: "the update carries a quarantine mark"
        case .installFailed(let why): "the update could not be put in place: \(why)"
        }
    }
}

/// An update unpacked and checked, waiting in a staging folder on the install's volume.
public struct PreparedUpdate: Sendable {
    /// The checked `Tick.app`.
    public let app: URL
    /// The folder it waits in, removed once it is installed or given up on.
    public let staging: URL

    public func discard() {
        try? FileManager.default.removeItem(at: staging)
    }
}

// MARK: - The shelf

/// Where Macs leave their Tick builds for each other: `Tick Sync/app/<device>/`, holding
/// `Tick.zip` and its `manifest.json`. Each Mac writes only its own folder, as with the
/// rest of sync, so no file ever has two writers.
///
/// The file work and `ditto` run on the shelf's own serial queue, never on the main
/// thread, as every read and write of the sync folder does.
public struct AppShelf: Sendable {
    /// `Tick Sync`.
    public let root: URL
    /// This Mac.
    public let device: SyncDeviceID
    /// Tick's bundle id; an update for any other app is refused.
    public let bundleIdentifier: String

    public init(root: URL, device: SyncDeviceID, bundleIdentifier: String = "com.josephchen.tick") {
        self.root = root
        self.device = device
        self.bundleIdentifier = bundleIdentifier
    }

    private var shelf: URL { root.appendingPathComponent("app", isDirectory: true) }

    private func folder(of owner: SyncDeviceID) -> URL {
        shelf.appendingPathComponent(owner.rawValue, isDirectory: true)
    }

    /// Every build a Mac has published that this Tick can read, by the Mac.
    public func published() async -> [SyncDeviceID: AppBuild] {
        (try? await Self.onQueue { readPublished() }) ?? [:]
    }

    /// Publish `running`'s bundle as this Mac's build: see ``writeBuild(_:format:)``.
    public func publish(_ running: RunningApp, format: Int = SyncWire.version) async throws -> AppBuild {
        try await Self.onQueue { try writeBuild(running, format: format) }
    }

    /// The builds in `builds` whose zip is whole on this Mac and matches its manifest:
    /// see ``zipIsHere(_:from:)``.
    public func downloaded(_ builds: [SyncDeviceID: AppBuild]) async -> [SyncDeviceID: AppBuild] {
        (try? await Self.onQueue { builds.filter { zipIsHere($0.value, from: $0.key) } }) ?? [:]
    }

    /// Unpack and check `build`: see ``unpack(_:from:replacing:)``.
    public func prepare(_ build: AppBuild, from owner: SyncDeviceID, replacing installed: URL) async throws -> PreparedUpdate {
        try await Self.onQueue { try unpack(build, from: owner, replacing: installed) }
    }

    /// Swap `prepared` in for `installed` in one step: see ``swap(_:over:)``.
    public static func install(_ prepared: PreparedUpdate, over installed: URL) async throws {
        try await onQueue { try swap(prepared, over: installed) }
    }

    private static let queue = DispatchQueue(label: "com.josephchen.tick.app-shelf", qos: .utility)

    /// The zips already found to match their manifest, as they were when checked. Touched
    /// only on ``queue``.
    nonisolated(unsafe) private static var verifiedZips: [URL: ZipStamp] = [:]

    private struct ZipStamp: Equatable {
        var sha256: String
        var size: Int
        var modified: Date
    }

    private static func onQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    private func readPublished() -> [SyncDeviceID: AppBuild] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: shelf, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        var found: [SyncDeviceID: AppBuild] = [:]
        for folder in folders {
            let manifest = folder.appendingPathComponent("manifest.json")
            guard FileManager.default.fileExists(atPath: manifest.path),
                  let data = try? coordinatedRead(manifest), let build = AppBuild.decode(data)
            else { continue }
            found[SyncDeviceID(rawValue: folder.lastPathComponent)] = build
        }
        return found
    }

    /// Whether `owner`'s `Tick.zip` is whole on this Mac and is the zip `build` names.
    ///
    /// A zip iCloud has not finished bringing here is asked for and not offered yet; the
    /// pull that follows its arrival looks again. A zip already found to match is not
    /// hashed again while its size and modification date stay the same.
    private func zipIsHere(_ build: AppBuild, from owner: SyncDeviceID) -> Bool {
        let zip = folder(of: owner).appendingPathComponent("Tick.zip")
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .fileSizeKey, .contentModificationDateKey]
        guard let values = try? zip.resourceValues(forKeys: keys),
              values.isUbiquitousItem != true || values.ubiquitousItemDownloadingStatus == .current
        else {
            try? FileManager.default.startDownloadingUbiquitousItem(at: zip)
            return false
        }
        guard let size = values.fileSize, let modified = values.contentModificationDate else { return false }
        let stamp = ZipStamp(sha256: build.sha256, size: size, modified: modified)
        if Self.verifiedZips[zip] == stamp { return true }
        guard let data = try? coordinatedRead(zip), Self.sha256(data) == build.sha256 else { return false }
        Self.verifiedZips[zip] = stamp
        return true
    }

    /// Publish `running`'s bundle as this Mac's build: the zip first, then the manifest
    /// that names it, each in one coordinated replacing write, so a reader that finds a
    /// manifest finds its zip whole.
    ///
    /// - Parameter format: The sync format the build writes.
    private func writeBuild(_ running: RunningApp, format: Int) throws -> AppBuild {
        let work = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: running.bundleURL, create: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let zip = work.appendingPathComponent("Tick.zip")
        // No extended attributes and no quarantine mark: the copy that arrives must not
        // carry what this one may (an AirDropped first install does).
        try Self.ditto(["-c", "-k", "--norsrc", "--noextattr", "--noqtn", "--keepParent", running.bundleURL.path, zip.path])
        let data = try Data(contentsOf: zip)
        let info = Bundle(url: running.bundleURL)
        let build = AppBuild(
            build: running.build,
            version: running.version,
            format: format,
            sha256: Self.sha256(data),
            minimumSystem: info?.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String ?? "14.0",
            architectures: Self.architectures(of: running.bundleURL))
        let mine = folder(of: device)
        try createFolders(down: mine)
        try replaceCoordinated(mine.appendingPathComponent("Tick.zip"), with: data)
        try replaceCoordinated(mine.appendingPathComponent("manifest.json"), with: try build.encoded())
        return build
    }

    /// Unpack and check `build` from `owner`'s folder, ready to replace `installed`.
    ///
    /// The copy is unpacked into a staging folder on `installed`'s volume, so the swap is
    /// one rename. It must match the manifest's checksum, hold exactly one app, whatever
    /// either Mac named it, carry a valid code signature, be Tick by bundle id, be the
    /// build the manifest names, and carry no quarantine mark.
    private func unpack(_ build: AppBuild, from owner: SyncDeviceID, replacing installed: URL) throws -> PreparedUpdate {
        let zip = folder(of: owner).appendingPathComponent("Tick.zip")
        let data: Data
        do {
            data = try coordinatedRead(zip)
        } catch {
            throw AppUpdateError.unreadable(error.localizedDescription)
        }
        guard Self.sha256(data) == build.sha256 else { throw AppUpdateError.checksumMismatch }

        let staging = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: installed, create: true)
        let unpacked = staging.appendingPathComponent("unpacked", isDirectory: true)
        let local = staging.appendingPathComponent("Tick.zip")
        do {
            try data.write(to: local)
            try Self.ditto(["-x", "-k", "--norsrc", "--noextattr", "--noqtn", local.path, unpacked.path])
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw AppUpdateError.unpackFailed("\(error)")
        }
        do {
            let app = try Self.onlyApp(in: unpacked)
            try check(app, isBuild: build.build)
            return PreparedUpdate(app: app, staging: staging)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    /// Swap `prepared` in for `installed` in one step: either the new bundle is in place
    /// or the old one still is. The staging folder goes either way.
    private static func swap(_ prepared: PreparedUpdate, over installed: URL) throws {
        defer { prepared.discard() }
        do {
            _ = try FileManager.default.replaceItemAt(installed, withItemAt: prepared.app, backupItemName: nil, options: [])
        } catch {
            throw AppUpdateError.installFailed(error.localizedDescription)
        }
    }

    // MARK: Checks

    /// The one app bundle at the top of `folder`.
    private static func onlyApp(in folder: URL) throws -> URL {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let apps = items.filter {
            $0.pathExtension == "app" && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        guard apps.count == 1, let app = apps.first else {
            throw AppUpdateError.unpackFailed("\(apps.count) apps inside, not one")
        }
        return app
    }

    private func check(_ app: URL, isBuild expected: Int) throws {
        try Self.verifySignature(of: app)
        // Read from the file, not through `Bundle`, which keeps what it first read of a path.
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let identifier = info?["CFBundleIdentifier"] as? String ?? ""
        guard identifier == bundleIdentifier else { throw AppUpdateError.wrongApp(identifier) }
        let found = (info?["CFBundleVersion"] as? String).flatMap(Int.init) ?? 0
        guard found == expected else { throw AppUpdateError.wrongBuild(expected: expected, found: found) }
        guard !Self.isQuarantined(app) else { throw AppUpdateError.quarantined }
    }

    static func verifySignature(of app: URL) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw AppUpdateError.notSigned("no code at \(app.lastPathComponent)")
        }
        var error: Unmanaged<CFError>?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidityWithErrors(code, flags, nil, &error) == errSecSuccess else {
            throw AppUpdateError.notSigned(error.map { "\($0.takeRetainedValue())" } ?? "invalid")
        }
    }

    /// `true` when the bundle itself carries `com.apple.quarantine`.
    static func isQuarantined(_ app: URL) -> Bool {
        getxattr(app.path, "com.apple.quarantine", nil, 0, 0, 0) >= 0
    }

    // MARK: Tools

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func architectures(of app: URL) -> [String] {
        let types = Bundle(url: app)?.executableArchitectures?.map(\.intValue) ?? []
        return types.compactMap { type in
            switch type {
            case NSBundleExecutableArchitectureARM64: "arm64"
            case NSBundleExecutableArchitectureX86_64: "x86_64"
            default: nil
            }
        }.sorted()
    }

    private static func ditto(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        // Read before waiting: a full pipe would otherwise keep ditto from ever exiting.
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw AppUpdateError.unpackFailed("ditto exited \(process.terminationStatus): \(message)")
        }
    }

    /// Create `Tick Sync/app/<device>` as needed, never the folder `Tick Sync` is in.
    private func createFolders(down folder: URL) throws {
        let container = root.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: container.path) else {
            throw SyncFolderError.containerMissing(container.path)
        }
        for url in [root, shelf, folder] where !FileManager.default.fileExists(atPath: url.path) {
            try coordinatedWrite(url, options: .forMerging) { url in
                guard !FileManager.default.fileExists(atPath: url.path) else { return }
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            }
        }
    }
}
