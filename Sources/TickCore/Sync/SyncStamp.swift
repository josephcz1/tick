import Foundation

/// One Mac's identity in the sync folder: a random id made the first time it syncs.
///
/// Every op a Mac writes carries it, and it breaks a tie between two stamps made in the
/// same millisecond on two Macs, so no two devices' stamps are ever equal.
public struct SyncDeviceID: RawRepresentable, Hashable, Comparable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// A fresh random id: sixteen lowercase hex digits.
    public static func random() -> SyncDeviceID {
        var generator = SystemRandomNumberGenerator()
        return random(using: &generator)
    }

    /// A random id from `generator`, for tests that need a reproducible one.
    public static func random(using generator: inout some RandomNumberGenerator) -> SyncDeviceID {
        SyncDeviceID(rawValue: String(format: "%016llx", generator.next() as UInt64))
    }

    public static func < (lhs: SyncDeviceID, rhs: SyncDeviceID) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// When a change was made, as a hybrid logical clock reading: wall time, a counter, and
/// the device that made it.
///
/// Stamps order every change two Macs ever make into one sequence. Wall time comes
/// first, so of two edits made far enough apart the later one is the higher stamp, which
/// is what "the later edit wins" means. The counter orders changes within one
/// millisecond and keeps the clock moving when the wall clock does not, and the device
/// breaks a tie between two Macs.
public struct SyncStamp: Hashable, Comparable, Sendable {
    /// Milliseconds since 1970, UTC.
    public var wall: Int64

    /// Orders stamps that share a ``wall``.
    public var counter: Int64

    /// The Mac that made the change.
    public var device: SyncDeviceID

    public init(wall: Int64, counter: Int64, device: SyncDeviceID) {
        self.wall = wall
        self.counter = counter
        self.device = device
    }

    public static func < (lhs: SyncStamp, rhs: SyncStamp) -> Bool {
        if lhs.wall != rhs.wall { return lhs.wall < rhs.wall }
        if lhs.counter != rhs.counter { return lhs.counter < rhs.counter }
        return lhs.device < rhs.device
    }
}

/// The hybrid logical clock that stamps this Mac's changes.
///
/// Its readings never go backwards, even when the wall clock does, and once it has seen
/// another Mac's stamp every later reading is higher. That second property is what makes
/// an edit made after seeing the other Mac's edit win, even when this Mac's clock runs a
/// few minutes slow.
///
/// A stamp from a clock running far ahead is merged as it is, but this clock adopts it
/// only up to ``maximumAdoptedLead`` ahead of local time, so one Mac's wrong clock cannot
/// drag the other's forward without limit.
///
/// Persisted with the sync state so a restart never goes backwards.
public struct HybridLogicalClock: Hashable, Sendable {
    /// How far ahead of local time a remote stamp can pull this clock: one day.
    public static let maximumAdoptedLead: Int64 = 24 * 60 * 60 * 1000

    /// The device this clock stamps for.
    public let device: SyncDeviceID

    /// The wall time of the last reading, in milliseconds since 1970.
    public private(set) var wall: Int64

    /// The counter of the last reading.
    public private(set) var counter: Int64

    /// - Parameters:
    ///   - wall: The last reading's wall time, as persisted. `0` for a new clock.
    ///   - counter: The last reading's counter, as persisted.
    public init(device: SyncDeviceID, wall: Int64 = 0, counter: Int64 = 0) {
        self.device = device
        self.wall = wall
        self.counter = counter
    }

    /// The last reading, or a reading below every real one for a new clock.
    public var last: SyncStamp {
        SyncStamp(wall: wall, counter: counter, device: device)
    }

    /// A new reading, higher than every earlier one and every stamp this clock has seen.
    public mutating func tick(now: Date) -> SyncStamp {
        let physical = Self.milliseconds(now)
        if physical > wall {
            wall = physical
            counter = 0
        } else {
            counter += 1
        }
        return last
    }

    /// Note a stamp from another Mac, so this clock's next reading is higher than it.
    ///
    /// A stamp more than ``maximumAdoptedLead`` ahead of local time moves this clock only
    /// that far. Its change still merges, and still wins over this Mac's edits to the same
    /// field until real time catches up; the plan accepts that.
    public mutating func observe(_ remote: SyncStamp, now: Date) {
        let ceiling = Self.milliseconds(now) + Self.maximumAdoptedLead
        let adopted = remote.wall > ceiling ? (wall: ceiling, counter: Int64(0)) : (wall: remote.wall, counter: remote.counter)
        if (adopted.wall, adopted.counter) > (wall, counter) {
            wall = adopted.wall
            counter = adopted.counter
        }
    }

    /// `date` as whole milliseconds since 1970, rounded down.
    public static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
    }
}
