import Foundation
import os

/// The package's loggers. There is no `print` anywhere in Tick.
public enum TickLog {
    /// Reverse-DNS subsystem shared by every logger and every signpost.
    public static let subsystem = "com.josephchen.tick"

    /// Store mutations, commands and undo.
    public static let store = Logger(subsystem: subsystem, category: "store")

    /// SQLite open, migration and write-queue activity.
    public static let database = Logger(subsystem: subsystem, category: "database")

    /// Tokenizer and date parser.
    public static let parsing = Logger(subsystem: subsystem, category: "parsing")

    /// The midnight roll and its notification observers.
    public static let boundary = Logger(subsystem: subsystem, category: "boundary")

    /// App lifecycle, window and focus.
    public static let app = Logger(subsystem: subsystem, category: "app")

    /// Sync between Macs: the folder, the outbox and what arrives from the other Mac.
    public static let sync = Logger(subsystem: subsystem, category: "sync")

    /// Signpost log for the interaction budgets in the performance contract.
    public static let signposts = OSLog(subsystem: subsystem, category: "signposts")
}
