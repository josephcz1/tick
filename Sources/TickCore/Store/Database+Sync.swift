import Foundation
import GRDB

/// A sync table holds something no Tick wrote. Only reachable if the file was edited
/// outside Tick.
enum SyncStorageError: Error, CustomStringConvertible {
    case malformedOutboxRow(Int64)
    case malformedRecord(String)

    var description: String {
        switch self {
        case .malformedOutboxRow(let id): "sync_outbox row \(id) is not an op"
        case .malformedRecord(let id): "sync_record for \(id) is not a record"
        }
    }
}

/// The sync tables, written only inside ``TaskDatabase/apply(_:sync:)``'s transaction
/// and read back when sync starts.
extension TaskDatabase {
    /// Keys in `sync_meta`.
    enum MetaKey {
        static let device = "device"
        static let clockWall = "clock.wall"
        static let clockCounter = "clock.counter"
        static let hardware = "hardware"
        static let tagColors = "tagColors"
    }

    /// A tag colour choice as `sync_meta` keeps it.
    struct StoredSlot: Codable {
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

        var stamped: Stamped<Int> {
            Stamped(value, stamp: SyncStamp(wall: wall, counter: count, device: SyncDeviceID(rawValue: device)))
        }
    }

    /// Every tag colour this Mac has chosen or heard of, with its stamp.
    public func loadTagColors() throws -> [String: Stamped<Int>] {
        try writer.read { db in
            guard let json = try String.fetchOne(db, sql: "SELECT value FROM \(Migrations.Sync.metaTable) WHERE key = ?", arguments: [MetaKey.tagColors]),
                  let stored = try? SyncJSON.decoder.decode([String: StoredSlot].self, from: Data(json.utf8))
            else { return [:] }
            return stored.mapValues(\.stamped)
        }
    }

    /// This Mac's sync device id and the hardware it was made on, or `nil` until a start
    /// of sync has saved them. A device id the clock saved alone, from a start that failed
    /// before it saved its identity, is not an identity.
    public func loadIdentity() throws -> (device: SyncDeviceID, hardware: String)? {
        try writer.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT key, value FROM \(Migrations.Sync.metaTable) WHERE key IN (?, ?)",
                                        arguments: [MetaKey.device, MetaKey.hardware])
            var meta: [String: String] = [:]
            for row in rows { meta[row["key"]] = row["value"] }
            guard let device = meta[MetaKey.device], let hardware = meta[MetaKey.hardware] else { return nil }
            return (SyncDeviceID(rawValue: device), hardware)
        }
    }

    /// Remember this Mac's sync device id and the hardware it belongs to.
    public func saveIdentity(device: SyncDeviceID, hardware: String) throws {
        try writer.write { db in
            for (key, value) in [(MetaKey.device, device.rawValue), (MetaKey.hardware, hardware)] {
                try db.execute(sql: "INSERT OR REPLACE INTO \(Migrations.Sync.metaTable) (key, value) VALUES (?, ?)", arguments: [key, value])
            }
        }
    }

    /// Copy the whole database to `url` with `VACUUM INTO`: the backup taken before the
    /// first sync ever runs, and before a migration an older Tick cannot follow. Does
    /// nothing if `url` exists.
    ///
    /// The copy is written under a temporary name and moved into place once whole, so a
    /// crash part way never leaves a partial file that a later launch would keep.
    public func backUp(to url: URL) throws {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: url.path) else { return }
        let partial = URL(fileURLWithPath: url.path + ".partial")
        if fileManager.fileExists(atPath: partial.path) { try fileManager.removeItem(at: partial) }
        try writer.writeWithoutTransaction { db in
            try db.execute(sql: "VACUUM INTO ?", arguments: [partial.path])
        }
        try fileManager.moveItem(at: partial, to: url)
    }

    /// Every op still waiting in the outbox, oldest first.
    public func loadOutbox() throws -> [SyncOp] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM \(Migrations.Sync.outboxTable) ORDER BY id").map(Self.op(from:))
        }
    }

    /// The oldest `limit` ops in the outbox, each with its row id, for publishing.
    public func loadOutbox(limit: Int) throws -> [(id: Int64, op: SyncOp)] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM \(Migrations.Sync.outboxTable) ORDER BY id LIMIT ?", arguments: [limit])
                .map { row in (id: row["id"], op: try Self.op(from: row)) }
        }
    }

    /// Remove every outbox row up to and including `id`, once their ops are in this Mac's
    /// log. A crash before this runs only publishes them again, which changes nothing.
    public func removeOutbox(through id: Int64) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM \(Migrations.Sync.outboxTable) WHERE id <= ?", arguments: [id])
        }
    }

    /// Empty the outbox. For a database that has become a new device: its queued ops are
    /// stamped with the old device's id, which the new device's folder may not carry, and
    /// they are all in the merged state its first snapshot publishes.
    public func clearOutbox() throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM \(Migrations.Sync.outboxTable)")
        }
    }

    /// Every task's merged sync record.
    public func loadSyncState() throws -> SyncState {
        try writer.read { db in
            var records: [UUID: SyncRecord] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT task_id, record FROM \(Migrations.Sync.recordTable)") {
                let rawID: String = row["task_id"]
                let json: String = row["record"]
                guard let id = UUID(uuidString: rawID),
                      let record = try? SyncJSON.decoder.decode(SyncRecord.self, from: Data(json.utf8))
                else { throw SyncStorageError.malformedRecord(rawID) }
                records[id] = record
            }
            return SyncState(records: records)
        }
    }

    /// How far each other device's log has been read.
    public func loadPositions() throws -> [SyncLogPosition: Int64] {
        try writer.read { db in
            var positions: [SyncLogPosition: Int64] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT device, generation, seq FROM \(Migrations.Sync.positionTable)") {
                positions[SyncLogPosition(device: SyncDeviceID(rawValue: row["device"]), generation: row["generation"])] = row["seq"]
            }
            return positions
        }
    }

    /// This Mac's device id and clock as last saved, or `nil` before sync ever ran.
    public func loadClock() throws -> HybridLogicalClock? {
        try writer.read { db in
            let meta = try Dictionary(
                Row.fetchAll(db, sql: "SELECT key, value FROM \(Migrations.Sync.metaTable)")
                    .map { (row: Row) -> (String, String) in (row["key"], row["value"]) },
                uniquingKeysWith: { _, last in last })
            guard let device = meta[MetaKey.device] else { return nil }
            return HybridLogicalClock(
                device: SyncDeviceID(rawValue: device),
                wall: meta[MetaKey.clockWall].flatMap { Int64($0) } ?? 0,
                counter: meta[MetaKey.clockCounter].flatMap { Int64($0) } ?? 0)
        }
    }

    // MARK: - Writing, inside apply's transaction

    static func write(_ sync: SyncWrite, in db: GRDB.Database) throws {
        for op in sync.ops {
            try insert(op, in: db)
        }
        for (id, record) in sync.records {
            let json = String(decoding: try SyncJSON.encoder.encode(record), as: UTF8.self)
            try db.execute(
                sql: "INSERT OR REPLACE INTO \(Migrations.Sync.recordTable) (task_id, record) VALUES (?, ?)",
                arguments: [id.uuidString, json])
        }
        for (position, seq) in sync.positions {
            // Positions only move forward, whatever order two writes land in.
            try db.execute(
                sql: """
                    INSERT INTO \(Migrations.Sync.positionTable) (device, generation, seq) VALUES (?, ?, ?)
                    ON CONFLICT (device, generation) DO UPDATE SET seq = MAX(seq, excluded.seq)
                    """,
                arguments: [position.device.rawValue, position.generation, seq])
        }
        if let tagColors = sync.tagColors {
            let json = String(decoding: try SyncJSON.encoder.encode(tagColors.mapValues(StoredSlot.init)), as: UTF8.self)
            try db.execute(
                sql: "INSERT OR REPLACE INTO \(Migrations.Sync.metaTable) (key, value) VALUES (?, ?)",
                arguments: [MetaKey.tagColors, json])
        }
        if let clock = sync.clock {
            for (key, value) in [
                (MetaKey.device, clock.device.rawValue),
                (MetaKey.clockWall, String(clock.wall)),
                (MetaKey.clockCounter, String(clock.counter)),
            ] {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO \(Migrations.Sync.metaTable) (key, value) VALUES (?, ?)",
                    arguments: [key, value])
            }
        }
    }

    private static func insert(_ op: SyncOp, in db: GRDB.Database) throws {
        var action = ""
        var field: String?
        var value: String?
        switch op.action {
        case .set(let setField, let setValue):
            action = "set"
            field = setField.rawValue
            value = String(decoding: try SyncJSON.encoder.encode(setValue), as: UTF8.self)
        case .delete:
            action = "delete"
        case .undelete:
            action = "undelete"
        }
        try db.execute(
            sql: """
                INSERT INTO \(Migrations.Sync.outboxTable) (task_id, action, field, value, wall, counter, device)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [op.taskID.uuidString, action, field, value, op.stamp.wall, op.stamp.counter, op.stamp.device.rawValue])
    }

    private static func op(from row: Row) throws -> SyncOp {
        let rowID: Int64 = row["id"]
        let rawID: String = row["task_id"]
        let rawAction: String = row["action"]
        let rawField: String? = row["field"]
        let rawValue: String? = row["value"]
        guard let taskID = UUID(uuidString: rawID) else { throw SyncStorageError.malformedOutboxRow(rowID) }
        let action: SyncOp.Action
        switch rawAction {
        case "set":
            guard let rawField, let field = SyncField(rawValue: rawField), let rawValue,
                  let value = try? SyncJSON.decoder.decode(SyncValue.self, from: Data(rawValue.utf8)),
                  field.accepts(value)
            else { throw SyncStorageError.malformedOutboxRow(rowID) }
            action = .set(field, value)
        case "delete":
            action = .delete
        case "undelete":
            action = .undelete
        default:
            throw SyncStorageError.malformedOutboxRow(rowID)
        }
        let stamp = SyncStamp(wall: row["wall"], counter: row["counter"], device: SyncDeviceID(rawValue: row["device"]))
        return SyncOp(taskID: taskID, action: action, stamp: stamp)
    }
}
