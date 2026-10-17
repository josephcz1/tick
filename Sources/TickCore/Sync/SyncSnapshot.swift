import Foundation

/// One device's whole merged state, as `devices/<id>/snapshot.json`.
///
/// ```
/// {"v":2,"device":"9f2c…","covers":{"4b1e…":120},
///  "records":{"6F9A…":{"fields":{…},"deletion":{…}}},
///  "pages":{"school":{"fields":{…}}}}
/// ```
///
/// `records` are tasks'; `pages`, which format 1 never wrote, are pages' by tag.
///
/// A new Mac starts from it instead of every op ever written, and once it is written the
/// log files it covers are deleted, so the folder stays small. Every record is kept,
/// deleted ones included, so a late edit can never resurrect what it deleted.
///
/// `covers` says how far the writing device's own logs are included, per generation: a
/// reader that merges the snapshot can start reading those logs from there.
public struct SyncSnapshot: Hashable, Sendable {
    public var device: SyncDeviceID
    public var covers: [String: Int64]
    public var records: [UUID: SyncRecord]
    public var pages: [String: PageRecord]

    public init(device: SyncDeviceID, covers: [String: Int64], records: [UUID: SyncRecord], pages: [String: PageRecord] = [:]) {
        self.device = device
        self.covers = covers
        self.records = records
        self.pages = pages
    }
}

/// `devices/<id>/device.json`: who a device is, and the tag colours it holds.
///
/// ```
/// {"v":2,"device":"9f2c…","name":"Joseph's MacBook Air","hardware":"FEB554…",
///  "tagColors":{"pset":{"value":3,"wall":1791234567123,"count":0,"device":"9f2c…"}},
///  "heartbeat":1791234567123,"reads":2}
/// ```
public struct SyncDeviceInfo: Hashable, Sendable {
    public var device: SyncDeviceID
    /// The Mac's name, for the status line.
    public var name: String
    /// The Mac's hardware UUID, so a Mac recognises folders it wrote under an older id.
    public var hardware: String
    /// Each tag's colour slot, with the stamp it was chosen under.
    public var tagColors: [String: Stamped<Int>]
    /// When this device last said it was alive, in milliseconds since 1970.
    public var heartbeat: Int64
    /// The highest sync format this device's Tick reads. A file written before Tick said
    /// so reads as 1, the only format there was.
    public var reads: Int

    public init(
        device: SyncDeviceID, name: String, hardware: String, tagColors: [String: Stamped<Int>] = [:], heartbeat: Int64 = 0,
        reads: Int = SyncWire.version
    ) {
        self.device = device
        self.name = name
        self.hardware = hardware
        self.tagColors = tagColors
        self.heartbeat = heartbeat
        self.reads = reads
    }
}

/// Reading and writing ``SyncSnapshot`` and ``SyncDeviceInfo``, with the same rule as a
/// log line: a newer format, or anything this build does not know, stops reading that
/// device rather than being half understood.
public enum SyncFiles {
    public enum Decoded<Value: Sendable>: Sendable {
        case value(Value)
        /// Written by a newer Tick: reading that device stops here.
        case unsupported(String)
        /// Not something any Tick wrote: skipped.
        case malformed(String)
    }

    public static func encode(_ snapshot: SyncSnapshot) throws -> Data {
        var records: [String: SyncRecord] = [:]
        for (id, record) in snapshot.records {
            records[id.uuidString] = record
        }
        for tag in snapshot.pages.keys where !Tags.isName(tag) {
            throw SyncWire.EncodingFailure(description: "page \(tag) is not a tag")
        }
        return try SyncJSON.encoder.encode(SnapshotFile(
            v: SyncWire.version, device: snapshot.device.rawValue, covers: snapshot.covers, records: records,
            pages: snapshot.pages.isEmpty ? nil : snapshot.pages))
    }

    public static func decodeSnapshot(_ data: Data) -> Decoded<SyncSnapshot> {
        switch versionCheck(data) {
        case .some(let refusal): return refusal.cast()
        case .none: break
        }
        do {
            let file = try SyncJSON.decoder.decode(SnapshotFile.self, from: data)
            var records: [UUID: SyncRecord] = [:]
            for (rawID, record) in file.records {
                guard let id = UUID(uuidString: rawID) else { return .malformed("task id \(rawID)") }
                records[id] = record
            }
            guard !file.device.isEmpty, file.covers.values.allSatisfy({ $0 >= 0 }) else { return .malformed("device or covers") }
            let pages = file.pages ?? [:]
            if let bad = pages.keys.first(where: { !Tags.isName($0) }) { return .malformed("page \(bad)") }
            if file.v < 2, !pages.isEmpty { return .malformed("pages in a format \(file.v) snapshot") }
            return .value(SyncSnapshot(device: SyncDeviceID(rawValue: file.device), covers: file.covers, records: records, pages: pages))
        } catch let error as DecodingError {
            // A record with a field this build does not know: a newer Tick wrote it.
            if case .dataCorrupted(let context) = error, context.debugDescription.hasPrefix("unknown field") {
                return .unsupported(context.debugDescription)
            }
            return .malformed("snapshot: \(error)")
        } catch {
            return .malformed("snapshot: \(error)")
        }
    }

    public static func encode(_ info: SyncDeviceInfo) throws -> Data {
        var colors: [String: StampedSlot] = [:]
        for (tag, stamped) in info.tagColors {
            colors[tag] = StampedSlot(stamped)
        }
        return try SyncJSON.encoder.encode(DeviceFile(
            v: SyncWire.version, device: info.device.rawValue, name: info.name, hardware: info.hardware,
            tagColors: colors, heartbeat: info.heartbeat, reads: info.reads))
    }

    public static func decodeDevice(_ data: Data) -> Decoded<SyncDeviceInfo> {
        switch versionCheck(data) {
        case .some(let refusal): return refusal.cast()
        case .none: break
        }
        guard let file = try? SyncJSON.decoder.decode(DeviceFile.self, from: data), (file.reads ?? 1) >= 1 else { return .malformed("device.json") }
        var colors: [String: Stamped<Int>] = [:]
        for (tag, slot) in file.tagColors ?? [:] {
            guard (0..<TagColors.slotCount).contains(slot.value), slot.wall >= 0, slot.count >= 0, !slot.device.isEmpty else {
                return .malformed("tag colour of \(tag)")
            }
            colors[tag] = Stamped(slot.value, stamp: SyncStamp(wall: slot.wall, counter: slot.count, device: SyncDeviceID(rawValue: slot.device)))
        }
        return .value(SyncDeviceInfo(
            device: SyncDeviceID(rawValue: file.device), name: file.name, hardware: file.hardware,
            tagColors: colors, heartbeat: file.heartbeat, reads: file.reads ?? 1))
    }

    /// The hardware UUID a `device.json` names, from any version that still says it as
    /// this one does, or `nil`.
    public static func hardware(inDevice data: Data) -> String? {
        guard let probe = try? SyncJSON.decoder.decode(HardwareProbe.self, from: data), !probe.hardware.isEmpty else { return nil }
        return probe.hardware
    }

    // MARK: - Shapes

    private struct VersionProbe: Decodable {
        let v: Int
    }

    private struct HardwareProbe: Decodable {
        let hardware: String
    }

    /// `nil` when the file is at a version this build reads.
    private static func versionCheck(_ data: Data) -> Refusal? {
        guard let probe = try? SyncJSON.decoder.decode(VersionProbe.self, from: data) else { return .malformed("no version") }
        if probe.v < 1 { return .malformed("version \(probe.v)") }
        if probe.v > SyncWire.version { return .unsupported("format version \(probe.v)") }
        return nil
    }

    private enum Refusal {
        case unsupported(String)
        case malformed(String)

        func cast<Value>() -> Decoded<Value> {
            switch self {
            case .unsupported(let reason): .unsupported(reason)
            case .malformed(let reason): .malformed(reason)
            }
        }
    }

    private struct SnapshotFile: Codable {
        var v: Int
        var device: String
        var covers: [String: Int64]
        var records: [String: SyncRecord]
        /// Absent when there are none, as format 1 always had.
        var pages: [String: PageRecord]?
    }

    private struct DeviceFile: Codable {
        var v: Int
        var device: String
        var name: String
        var hardware: String
        var tagColors: [String: StampedSlot]?
        var heartbeat: Int64
        var reads: Int?
    }

    private struct StampedSlot: Codable {
        var value: Int
        var wall: Int64
        var count: Int64
        var device: String

        init(_ stamped: Stamped<Int>) {
            value = stamped.value
            wall = stamped.stamp.wall
            count = stamped.stamp.counter
            device = stamped.stamp.device.rawValue
        }
    }
}
