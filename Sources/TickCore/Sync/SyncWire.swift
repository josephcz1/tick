import Foundation

/// The op log's line format: one JSON object per op, one op per line.
///
/// ```
/// {"count":0,"device":"9f2c…","field":"title","gen":"4b1e…","op":"set","seq":17,
///  "task":"6F9A…","v":3,"value":"buy milk","wall":1791234567123}
/// {"count":0,"device":"9f2c…","field":"title","gen":"4b1e…","op":"set","page":"school",
///  "seq":18,"subject":"page","v":3,"value":"School","wall":1791234567456}
/// {"count":0,"device":"9f2c…","field":"kind","gen":"4b1e…","op":"set","seq":19,
///  "session":"3C1D…","subject":"session","v":3,"value":"homework","wall":1791234567789}
/// ```
///
/// A line with no `subject` is about a task, named by `task`; format 1 wrote only those.
/// A page's line says `"subject":"page"` and names the page by its tag in `page`; a study
/// session's says `"subject":"session"` and names the session by its id in `session`.
///
/// Every line carries the format version `v`. A reader that meets a version, an op or a
/// field it does not know stops reading that device there, without skipping the line, so
/// nothing is lost while one Mac runs an older Tick; ``Line/unsupported(_:)`` says so. A
/// line no Tick could have written is ``Line/malformed(_:)``, and is skipped.
public enum SyncWire {
    /// The format this build writes, and the newest it reads.
    ///
    /// - 1: tasks.
    /// - 2: deadlines and steps (`deadlineAt`, `deadlineHasTime`, `parent`), and pages
    ///   (`title`, `createdAt`, delete and undelete).
    /// - 3: study sessions. Every file this build writes says 3, so a Tick that reads
    ///   only 2 stops reading this Mac rather than half understanding it; format 1 and 2
    ///   input still reads as before.
    public static let version = 3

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

    /// What a page's line says in its `subject` key. A task's line has none.
    static let pageSubject = "page"

    /// What a study session's line says in its `subject` key.
    static let sessionSubject = "session"

    /// What a line is about, as its `subject` key says.
    private enum Subject {
        case task, page, session

        /// The oldest format that has this subject.
        var format: Int {
            switch self {
            case .task: 1
            case .page: 2
            case .session: 3
            }
        }
    }

    /// `envelope` as one line, newline included.
    public static func encode(_ envelope: SyncEnvelope) throws -> Data {
        let stamp = envelope.entry.stamp
        var wire = WireLine(
            v: version,
            device: stamp.device.rawValue,
            gen: envelope.generation,
            seq: envelope.seq,
            wall: stamp.wall,
            count: stamp.counter,
            subject: nil,
            task: nil,
            page: nil,
            session: nil,
            op: "",
            field: nil,
            value: nil
        )
        guard wire.hasValidPosition else {
            throw EncodingFailure(description: "device, generation, seq or stamp")
        }
        switch envelope.entry {
        case .task(let op):
            wire.task = op.taskID.uuidString
            try fill(&wire, with: op.action)
        case .page(let op):
            guard Tags.isName(op.tag) else { throw EncodingFailure(description: "page \(op.tag) is not a tag") }
            wire.subject = pageSubject
            wire.page = op.tag
            try fill(&wire, with: op.action)
        case .session(let op):
            wire.subject = sessionSubject
            wire.session = op.sessionID.uuidString
            try fill(&wire, with: op.action)
        }
        var data = try encoder.encode(wire)
        data.append(UInt8(ascii: "\n"))
        return data
    }

    private static func fill<Field: SyncFieldKind>(_ wire: inout WireLine, with action: SyncAction<Field>) throws {
        switch action {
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
        // A subject this build does not know, an op or a field: a newer Tick wrote it.
        let subject: Subject
        switch opProbe.subject {
        case nil: subject = .task
        case pageSubject?: subject = .page
        case sessionSubject?: subject = .session
        case let other?: return .unsupported("subject \(other)")
        }
        switch opProbe.op {
        case "set":
            if let rawField = opProbe.field {
                let known = switch subject {
                case .task: SyncField(rawValue: rawField) != nil
                case .page: PageField(rawValue: rawField) != nil
                case .session: SessionField(rawValue: rawField) != nil
                }
                if !known { return .unsupported("field \(rawField)") }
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
        guard wire.hasValidPosition else {
            return .malformed("device, generation, seq or stamp")
        }
        let stamp = SyncStamp(wall: wire.wall, counter: wire.count, device: SyncDeviceID(rawValue: wire.device))
        // No Tick wrote a subject into a line of a format older than the subject.
        guard wire.v >= subject.format else { return .malformed("a \(opProbe.subject ?? "task") in a format \(wire.v) line") }
        let entry: SyncEntry
        switch subject {
        case .page:
            guard wire.task == nil, wire.session == nil, let tag = wire.page, Tags.isName(tag) else {
                return .malformed("page \(wire.page ?? "missing")")
            }
            switch action(PageField.self, wire) {
            case .success(let action): entry = .page(PageOp(tag: tag, action: action, stamp: stamp))
            case .failure(let refusal): return refusal.line
            }
        case .session:
            guard wire.task == nil, wire.page == nil, let rawID = wire.session, let sessionID = UUID(uuidString: rawID) else {
                return .malformed("session id \(wire.session ?? "missing")")
            }
            switch action(SessionField.self, wire) {
            case .success(let action): entry = .session(SessionOp(sessionID: sessionID, action: action, stamp: stamp))
            case .failure(let refusal): return refusal.line
            }
        case .task:
            guard wire.page == nil, wire.session == nil, let rawID = wire.task, let taskID = UUID(uuidString: rawID) else {
                return .malformed("task id \(wire.task ?? "missing")")
            }
            switch action(SyncField.self, wire) {
            case .success(let action):
                // No Tick wrote a field into a line of a format older than the field.
                if case .set(let field, _) = action, field.format > wire.v {
                    return .malformed("\(field.rawValue) in a format \(wire.v) line")
                }
                entry = .task(SyncOp(taskID: taskID, action: action, stamp: stamp))
            case .failure(let refusal): return refusal.line
            }
        }
        return .op(SyncEnvelope(entry: entry, generation: wire.gen, seq: wire.seq))
    }

    /// Why a line's action could not be read.
    private struct Refusal: Error {
        let line: Line
    }

    private static func action<Field: SyncFieldKind>(_ kind: Field.Type, _ wire: WireLine) -> Result<SyncAction<Field>, Refusal> {
        switch wire.op {
        case "set":
            guard let rawField = wire.field, let field = Field(rawValue: rawField) else {
                return .failure(Refusal(line: .malformed("set without a field")))
            }
            guard let value = wire.value else { return .failure(Refusal(line: .malformed("set of \(rawField) without a value"))) }
            guard field.accepts(value) else { return .failure(Refusal(line: .malformed("\(rawField) cannot hold \(value)"))) }
            return .success(.set(field, value))
        case "delete":
            return .success(.delete)
        case "undelete":
            return .success(.undelete)
        default:
            return .failure(Refusal(line: .unsupported("op \(wire.op)")))
        }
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
        let subject: String?

        private enum CodingKeys: String, CodingKey {
            case op, field, subject
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            op = try container.decode(String.self, forKey: .op)
            field = (try? container.decodeIfPresent(String.self, forKey: .field)) ?? nil
            subject = try container.decodeIfPresent(String.self, forKey: .subject)
        }
    }

    private struct WireLine: Codable {
        var v: Int
        var device: String
        var gen: String
        var seq: Int64
        var wall: Int64
        var count: Int64
        /// Absent on a task's line; `page` on a page's, `session` on a study session's.
        var subject: String?
        /// The task's id, on a task's line.
        var task: String?
        /// The page's tag, on a page's line.
        var page: String?
        /// The study session's id, on a study session's line.
        var session: String?
        var op: String
        var field: String?
        /// Present, possibly as `null`, exactly when ``op`` is `set`.
        var value: SyncValue?

        enum CodingKeys: String, CodingKey {
            case v, device, gen, seq, wall, count, subject, task, page, session, op, field, value
        }

        init(
            v: Int, device: String, gen: String, seq: Int64, wall: Int64, count: Int64,
            subject: String?, task: String?, page: String?, session: String?, op: String, field: String?, value: SyncValue?
        ) {
            self.v = v
            self.device = device
            self.gen = gen
            self.seq = seq
            self.wall = wall
            self.count = count
            self.subject = subject
            self.task = task
            self.page = page
            self.session = session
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
            subject = try container.decodeIfPresent(String.self, forKey: .subject)
            task = try container.decodeIfPresent(String.self, forKey: .task)
            page = try container.decodeIfPresent(String.self, forKey: .page)
            session = try container.decodeIfPresent(String.self, forKey: .session)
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
            try container.encodeIfPresent(subject, forKey: .subject)
            try container.encodeIfPresent(task, forKey: .task)
            try container.encodeIfPresent(page, forKey: .page)
            try container.encodeIfPresent(session, forKey: .session)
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
