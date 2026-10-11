import Foundation

/// What is wrong with sync, for the footer's one quiet line. While sync works there is
/// none, and the footer says nothing about it.
public enum SyncProblem: Hashable, Sendable {
    /// The folder iCloud Drive keeps its files in does not exist.
    case iCloudDriveOff
    /// Writing to this Mac's sync folder failed.
    case cannotWrite
    /// iCloud refuses this Mac's sync files for lack of storage. The local writes still
    /// succeed, so nothing else would ever say the other Mac is not getting changes.
    case storageFull
    /// The other Mac writes a format only a newer Tick reads; it is not read until then.
    case updateTick(on: String)
    /// The other Mac's daily heartbeat is more than ``silentAfterDays`` days old.
    case silent(name: String, days: Int)

    /// How many whole days without the other Mac's heartbeat are still quiet.
    public static let silentAfterDays = 7

    /// The name used for a Mac whose `device.json` this Tick cannot read.
    public static let unknownMacName = "your other Mac"

    public var message: String {
        switch self {
        case .iCloudDriveOff: "iCloud Drive is off. Not syncing."
        case .cannotWrite: "Can't write to iCloud Drive. Not syncing."
        case .storageFull: "iCloud storage is full. Not syncing."
        case .updateTick(let name): "Update Tick on \(name) to sync."
        case .silent(let name, let days): "Haven't heard from \(name) in \(days) days."
        }
    }

    /// What a failed write to the sync folder means.
    static func writing(_ error: any Error) -> SyncProblem {
        if case SyncFolderError.containerMissing = error { return .iCloudDriveOff }
        return .cannotWrite
    }

    /// `true` when iCloud reports an upload refused for lack of storage: Foundation's
    /// `NSUbiquitousFileNotUploadedDueToQuotaError`, or CloudKit's quota exceeded (25)
    /// underneath any error.
    static func isQuotaExceeded(_ error: any Error) -> Bool {
        var next: NSError? = error as NSError
        while let error = next {
            switch (error.domain, error.code) {
            case (NSCocoaErrorDomain, NSUbiquitousFileNotUploadedDueToQuotaError), ("CKErrorDomain", 25):
                return true
            default:
                next = error.userInfo[NSUnderlyingErrorKey] as? NSError
            }
        }
        return false
    }
}
