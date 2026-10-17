import Foundation

/// The op log's line format: one JSON object per op, one op per line.
///
/// ```
/// {"count":0,"device":"9f2c…","field":"title","gen":"4b1e…","op":"set","seq":17,
///  "task":"6F9A…","v":2,"value":"buy milk","wall":1791234567123}
/// ```
///
/// Every line carries the format version `v`. A reader that meets a version, an op or a
/// field it does not know stops reading that device there, without skipping the line, so
/// nothing is lost while one Mac runs an older Tick; ``Line/unsupported(_:)`` says so. A
/// line no Tick could have written is ``Line/malformed(_:)``, and is skipped.
public enum SyncWire {
    /// The format this build writes, and the newest it reads.
    ///
    /// - 1: tasks.
    /// - 2: deadlines and steps (`deadlineAt`, `deadlineHasTime`, `parent`). Every
    ///   file this build writes says 2, so a Tick that reads only 1 stops reading this
    ///   Mac rather than half understanding it; format 1 input still reads as before.
    public static let version = 2

    /// What one line turned out to be.
    public enum Line: Hashable, Sendable {
        case op(SyncEnvelope)
        /// Written by a newer Tick. The reader must stop reading this device here.
        case unsupported(String)
        /// Not a line any Tick writes. The reader skips it and logs why.
        case malformed(String)
    }

    /// Something that cannot be written as a line: a value its field cannot hold, a value
    /// JSON cannot hold such as an infinite `sortKey`, or a position or stamp no reader
    /// would accept. Whatever this writes, ``decode(_:)`` reads back as the same op.
    public struct EncodingFailure: Error, CustomStringConvertible {
        public let description: String
    }

    /// `envelope` as one line, newline included.
    public static func encode(_ envelope: SyncEnvelope) throws -> Data {
        let op = envelope.op
        var wire = WireLine(
            v: version,
            device: op.stamp.device.rawValue,
            gen: envelope.generation,
            seq: envelope.seq,
            wall: op.stamp.wall,
            count: op.stamp.counter,
            task: op.taskID.uuidString,
            op: "",
            field: nil,
            value: nil
        )
        guard wire.hasValidPosition else {
            throw EncodingFailure(description: "device, generation, seq or stamp")
        }
        switch op.action {
        case .set(let field, let value):
            guard field.accepts(value) else {
                throw EncodingFailure(description: "\(field.rawValue) cannot hold \(value)")
            }
            if case .number(let number) = value, !number.isFinite {
                throw EncodingFailure(description: "\(field.rawValue) is not a finite number")
            }
            wire.op = "set"
            wire.field = field.rawValue
            wire.value = value
        case .delete:
            wire.op = "delete"
        case .undelete:
            wire.op = "undelete"
        }
        var data = try encoder.encode(wire)
        data.append(UInt8(ascii: "\n"))
        return data
    }

    /// One line, without its newline.
    public static func decode(_ line: Data) -> Line {
        let probe: VersionProbe
        do {
            probe = try decoder.decode(VersionProbe.self, from: line)
        } catch {
            return .malformed("not a JSON object with a version")
        }
        guard probe.v >= 1 else { return .malformed("version \(probe.v)") }
        guard probe.v <= version else { return .unsupported("format version \(probe.v)") }

        let opProbe: OpProbe
        do {
            opProbe = try decoder.decode(OpProbe.self, from: line)
        } catch {
            return .malformed("missing or mistyped op")
        }
        switch opProbe.op {
        case "set":
            if let rawField = opProbe.field, SyncField(rawValue: rawField) == nil {
                return .unsupported("field \(rawField)")
            }
        case "delete", "undelete":
            break
        default:
            return .unsupported("op \(opProbe.op)")
        }

        let wire: WireLine
        do {
            wire = try decoder.decode(WireLine.self, from: line)
        } catch {
            return .malformed("missing or mistyped keys")
        }
        guard let taskID = UUID(uuidString: wire.task) else { return .malformed("task id \(wire.task)") }
        guard wire.hasValidPosition else {
            return .malformed("device, generation, seq or stamp")
        }
        let action: SyncOp.Action
        switch wire.op {
        case "set":
            guard let rawField = wire.field, let field = SyncField(rawValue: rawField) else {
                return .malformed("set without a field")
            }
            guard let value = wire.value else { return .malformed("set of \(rawField) without a value") }
            guard field.accepts(value) else { return .malformed("\(rawField) cannot hold \(value)") }
            // No Tick wrote a field into a line of a format older than the field.
            guard field.format <= wire.v else { return .malformed("\(rawField) in a format \(wire.v) line") }
            action = .set(field, value)
        case "delete":
            action = .delete
        case "undelete":
            action = .undelete
        default:
            return .unsupported("op \(wire.op)")
        }
        let stamp = SyncStamp(wall: wire.wall, counter: wire.count, device: SyncDeviceID(rawValue: wire.device))
        return .op(SyncEnvelope(op: SyncOp(taskID: taskID, action: action, stamp: stamp), generation: wire.gen, seq: wire.seq))
    }

    /// `data` split into its complete lines, and the number of bytes after the last
    /// newline.
    ///
    /// Those trailing bytes are a line still being written, by this Mac before a crash or
    /// by the other Mac mid-delivery. They are never read as an op until their newline
    /// arrives, and this Mac never appends after them. Empty lines are dropped.
    public static func lines(in data: Data) -> (complete: [Data], partialTailLength: Int) {
        var complete: [Data] = []
        var start = data.startIndex
        var index = data.startIndex
        while index < data.endIndex {
            if data[index] == UInt8(ascii: "\n") {
                if index > start { complete.append(data[start..<index]) }
                start = data.index(after: index)
            }
            index = data.index(after: index)
        }
        return (complete, data.distance(from: start, to: data.endIndex))
    }

    // MARK: - JSON

    private static var encoder: JSONEncoder { SyncJSON.encoder }

    private static var decoder: JSONDecoder { SyncJSON.decoder }

    private struct VersionProbe: Decodable {
        let v: Int
    }

    /// Just enough of a line to tell whether a newer Tick wrote it, before the keys and
    /// value shapes this build expects are required.
    ///
    /// `field` is read leniently: a newer op may give it any shape, and only a `set`'s
    /// field is checked here.
    private struct OpProbe: Decodable {
        let op: String
        let field: String?

        private enum CodingKeys: String, CodingKey {
            case op, field
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            op = try container.decode(String.self, forKey: .op)
            field = (try? container.decodeIfPresent(String.self, forKey: .field)) ?? nil
        }
    }

    private struct WireLine: Codable {
        var v: Int
        var device: String
        var gen: String
        var seq: Int64
        var wall: Int64
        var count: Int64
        var task: String
        var op: String
        var field: String?
        /// Present, possibly as `null`, exactly when ``op`` is `set`.
        var value: SyncValue?

        enum CodingKeys: String, CodingKey {
            case v, device, gen, seq, wall, count, task, op, field, value
        }

        init(
            v: Int, device: String, gen: String, seq: Int64, wall: Int64, count: Int64,
            task: String, op: String, field: String?, value: SyncValue?
        ) {
            self.v = v
            self.device = device
            self.gen = gen
            self.seq = seq
            self.wall = wall
            self.count = count
            self.task = task
            self.op = op
            self.field = field
            self.value = value
        }

        /// `true` when the device, generation, seq and stamp are ones a reader accepts.
        var hasValidPosition: Bool {
            !device.isEmpty && !gen.isEmpty && seq >= 1 && wall >= 0 && count >= 0
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            v = try container.decode(Int.self, forKey: .v)
            device = try container.decode(String.self, forKey: .device)
            gen = try container.decode(String.self, forKey: .gen)
            seq = try container.decode(Int64.self, forKey: .seq)
            wall = try container.decode(Int64.self, forKey: .wall)
            count = try container.decode(Int64.self, forKey: .count)
            task = try container.decode(String.self, forKey: .task)
            op = try container.decode(String.self, forKey: .op)
            field = try container.decodeIfPresent(String.self, forKey: .field)
            // A JSON `null` is a value (no notes, no date); only a missing key is no value.
            value = container.contains(.value) ? try container.decode(SyncValue.self, forKey: .value) : nil
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(v, forKey: .v)
            try container.encode(device, forKey: .device)
            try container.encode(gen, forKey: .gen)
            try container.encode(seq, forKey: .seq)
            try container.encode(wall, forKey: .wall)
            try container.encode(count, forKey: .count)
            try container.encode(task, forKey: .task)
            try container.encode(op, forKey: .op)
            try container.encodeIfPresent(field, forKey: .field)
            if let value { try container.encode(value, forKey: .value) }
        }
    }
}

extension SyncValue: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let flag = try? container.decode(Bool.self) {
            self = .flag(flag)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else {
            self = .text(try container.decode(String.self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .flag(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}
