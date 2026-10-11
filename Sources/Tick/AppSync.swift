import Foundation
import IOKit
import TickCore

/// How the app syncs: where the folder is, who this Mac is, and what watches the folder
/// and schedules publishing. An app built without one does not sync at all.
///
/// Tests build one around a temporary folder with a hand-fired watcher and a scheduler
/// they run themselves; only ``iCloudDrive(databaseURL:)`` points at the real folder,
/// and only ``AppEnvironment/shared`` uses it.
@MainActor
struct AppSyncConfiguration {
    var setup: SyncSetup
    var makeWatcher: @MainActor (URL) -> any SyncWatcher
    var scheduler: any SyncScheduler

    /// A configuration syncing through `root`, or `nil` when the database would live
    /// inside the sync folder, which sync must never do: SQLite's write-ahead log cannot
    /// survive a sync daemon copying files under it.
    ///
    /// `today` names the backup written before the first sync.
    static func make(
        root: URL,
        databaseURL: URL,
        hardware: String,
        name: String,
        today: Date,
        makeWatcher: @escaping @MainActor (URL) -> any SyncWatcher,
        scheduler: any SyncScheduler
    ) -> AppSyncConfiguration? {
        // Compared without case, as the Mac's own volumes are: a near miss counts as inside.
        let folder = root.standardizedFileURL.resolvingSymlinksInPath().path.lowercased() + "/"
        let database = databaseURL.standardizedFileURL.resolvingSymlinksInPath().path
        guard !database.lowercased().hasPrefix(folder) else {
            TickLog.sync.error("the database at \(database, privacy: .public) is inside the sync folder; not syncing")
            return nil
        }
        let support = databaseURL.deletingLastPathComponent()
        let day = ISO8601DateFormatter.string(from: today, timeZone: .current, formatOptions: [.withFullDate])
        return AppSyncConfiguration(
            setup: SyncSetup(
                root: root,
                hardware: hardware,
                name: name,
                lockURL: support.appendingPathComponent("sync.lock"),
                backupURL: support.appendingPathComponent("tasks-backup-presync-\(day).sqlite")),
            makeWatcher: makeWatcher,
            scheduler: scheduler)
    }

    /// The `Tick Sync` folder in Joseph's iCloud Drive, for the installed app.
    ///
    /// `com~apple~CloudDocs` is iCloud Drive's own folder: Tick never creates it, and
    /// its absence means iCloud Drive is off.
    static func iCloudDrive(databaseURL: URL) -> AppSyncConfiguration? {
        // Without its own hardware id this Mac could not tell itself from another, or
        // notice a Migration Assistant copy; it does not sync rather than guess.
        guard let hardware = hardwareUUID() else {
            TickLog.sync.error("could not read this Mac's hardware UUID; not syncing")
            return nil
        }
        return make(
            root: iCloudDriveRoot(home: FileManager.default.homeDirectoryForCurrentUser),
            databaseURL: databaseURL,
            hardware: hardware,
            name: Host.current().localizedName ?? "Mac",
            today: Date(),
            makeWatcher: { FolderWatcher(folder: $0) },
            scheduler: DelayScheduler())
    }

    /// The real `Tick Sync` folder under `home`. Only names the path; touches nothing.
    static func iCloudDriveRoot(home: URL) -> URL {
        home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Tick Sync", isDirectory: true)
    }

    /// This Mac's hardware UUID, which a Migration Assistant copy does not carry over.
    static func hardwareUUID() -> String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
        return value.flatMap { $0.isEmpty ? nil : $0 }
    }
}
