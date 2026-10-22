import Foundation
import XCTest
@testable import TickCore

/// The merge engine against a deliberately simple reference model of Joseph's rules.
///
/// Each seed generates a history of two Macs editing a handful of tasks and study
/// sessions: adding them, changing fields, deleting and undeleting, now and then reading
/// what the other Mac has written so far, with clocks that drift and jump. Every op of
/// that history is then delivered to fresh replicas the way iCloud Drive might: shuffled,
/// late, duplicated, interleaved, through the line format, and partly folded into
/// snapshots that are merged whole. Every replica must end with exactly what the
/// reference model says.
///
/// The reference model is the rules and nothing else: per field, the value with the
/// highest stamp wins; a subject exists if some field was set and its newest delete or
/// undelete is not a delete.
final class MergeConvergenceTests: XCTestCase {
    func testEveryDeliveryOrderMatchesTheReferenceModel() throws {
        for seed in 0..<1_200 as Range<UInt64> {
            var random = StoreRandom(seed: 0xC0FF_EE00_0000_0000 ^ seed)
            let history = MergeHistory.generate(using: &random)
            let expected = ReferenceModel(history.ops)

            let oneByOne = try deliverOneByOneThroughTheWire(history.ops, using: &random)
            assertMatches(oneByOne, expected, seed: seed, replica: "one by one through the wire")

            let throughSnapshots = try deliverInChunksAndSnapshots(history.ops, using: &random)
            assertMatches(throughSnapshots, expected, seed: seed, replica: "chunks and snapshots")

            XCTAssertEqual(oneByOne, throughSnapshots, "seed \(seed): the two replicas disagree")
        }
    }

    /// A replica that receives the ops one at a time, shuffled, with about a fifth of
    /// them delivered twice, each encoded to a line and decoded again on the way.
    private func deliverOneByOneThroughTheWire(_ ops: [SyncEntry], using random: inout StoreRandom) throws -> SyncState {
        var delivery = ops
        for op in ops where Int.random(in: 0..<5, using: &random) == 0 {
            delivery.append(op)
        }
        delivery.shuffle(using: &random)

        var state = SyncState()
        for (index, op) in delivery.enumerated() {
            let envelope = SyncEnvelope(entry: op, generation: "g", seq: Int64(index + 1))
            let line = try SyncWire.encode(envelope)
            XCTAssertEqual(line.last, UInt8(ascii: "\n"))
            guard case .op(let decoded) = SyncWire.decode(line.dropLast()) else {
                XCTFail("a line this build wrote did not decode: \(String(decoding: line, as: UTF8.self))")
                continue
            }
            XCTAssertEqual(decoded, envelope)
            state.apply(decoded.entry)
        }
        return state
    }

    /// A replica that receives the history in shuffled chunks, some applied op by op and
    /// some folded into a separate state first and merged whole, as a snapshot would be,
    /// through the snapshot file, with some chunks arriving twice and the last ones held
    /// back until the end.
    private func deliverInChunksAndSnapshots(_ ops: [SyncEntry], using random: inout StoreRandom) throws -> SyncState {
        var chunks: [[SyncEntry]] = []
        var remaining = ops.shuffled(using: &random)[...]
        while !remaining.isEmpty {
            let size = Int.random(in: 1...max(1, remaining.count / 3 + 1), using: &random)
            chunks.append(Array(remaining.prefix(size)))
            remaining = remaining.dropFirst(size)
        }
        for chunk in chunks where Int.random(in: 0..<4, using: &random) == 0 {
            chunks.insert(chunk, at: Int.random(in: 0...chunks.count, using: &random))
        }

        var state = SyncState()
        for chunk in chunks {
            if Bool.random(using: &random) {
                state.apply(chunk)
            } else {
                var folded = SyncState()
                folded.apply(chunk)
                // Sometimes the snapshot already holds part of what this replica has.
                if Bool.random(using: &random) { folded.merge(state) }
                let file = try SyncFiles.encode(SyncSnapshot(
                    device: SyncDeviceID(rawValue: "mac-a"), covers: [:], records: folded.records, pages: folded.pages,
                    sessions: folded.sessions))
                guard case .value(let snapshot) = SyncFiles.decodeSnapshot(file) else {
                    XCTFail("a snapshot this build wrote did not decode")
                    continue
                }
                state.merge(SyncState(records: snapshot.records, pages: snapshot.pages, sessions: snapshot.sessions))
            }
        }
        return state
    }

    private func assertMatches(_ state: SyncState, _ expected: ReferenceModel, seed: UInt64, replica: String) {
        let ids = Set(expected.tasks.keys).union(state.records.keys)
        for id in ids {
            let record = state[id]
            let reference = expected.tasks[id]
            XCTAssertEqual(record?.exists ?? false, reference?.exists ?? false,
                           "seed \(seed), \(replica): existence of \(id)")
            for field in SyncField.allCases {
                XCTAssertEqual(record?.fields[field]?.value, reference?.fields[field],
                               "seed \(seed), \(replica): \(field) of \(id)")
            }
        }
        for id in Set(expected.sessions.keys).union(state.sessions.keys) {
            let record = state[session: id]
            let reference = expected.sessions[id]
            XCTAssertEqual(record?.exists ?? false, reference?.exists ?? false,
                           "seed \(seed), \(replica): existence of session \(id)")
            for field in SessionField.allCases {
                XCTAssertEqual(record?.fields[field]?.value, reference?.fields[field],
                               "seed \(seed), \(replica): \(field) of session \(id)")
            }
        }
    }
}

/// The rules, as plainly as they can be written, with no shared code with the engine.
struct ReferenceModel {
    struct SubjectState<Field: SyncFieldKind> {
        var fields: [Field: SyncValue] = [:]
        var exists = false
    }

    typealias TaskState = SubjectState<SyncField>

    let tasks: [UUID: SubjectState<SyncField>]
    let pages: [String: SubjectState<PageField>]
    let sessions: [UUID: SubjectState<SessionField>]

    init(_ ops: [SyncOp]) {
        self.init(ops.map(SyncEntry.task))
    }

    init(_ entries: [SyncEntry]) {
        var tasks: [UUID: SubjectState<SyncField>] = [:]
        let taskOps = entries.compactMap(\.taskOp)
        for id in Set(taskOps.map(\.taskID)) {
            tasks[id] = Self.fold(taskOps.filter { $0.taskID == id }.map { ($0.stamp, $0.action) })
        }
        var pages: [String: SubjectState<PageField>] = [:]
        let pageOps = entries.compactMap(\.pageOp)
        for tag in Set(pageOps.map(\.tag)) {
            pages[tag] = Self.fold(pageOps.filter { $0.tag == tag }.map { ($0.stamp, $0.action) })
        }
        var sessions: [UUID: SubjectState<SessionField>] = [:]
        let sessionOps = entries.compactMap(\.sessionOp)
        for id in Set(sessionOps.map(\.sessionID)) {
            sessions[id] = Self.fold(sessionOps.filter { $0.sessionID == id }.map { ($0.stamp, $0.action) })
        }
        self.tasks = tasks
        self.pages = pages
        self.sessions = sessions
    }

    /// Per field, the value with the highest stamp; existing if some field was set and the
    /// newest delete or undelete is not a delete.
    private static func fold<Field>(_ mine: [(stamp: SyncStamp, action: SyncAction<Field>)]) -> SubjectState<Field> {
        var state = SubjectState<Field>()
        for field in Field.allCases {
            let sets = mine.compactMap { op -> (SyncStamp, SyncValue)? in
                guard case .set(field, let value) = op.action else { return nil }
                return (op.stamp, value)
            }
            state.fields[field] = sets.max { $0.0 < $1.0 }?.1
        }
        let hasSet = mine.contains { if case .set = $0.action { true } else { false } }
        let newestExistence = mine
            .filter { $0.action == .delete || $0.action == .undelete }
            .max { $0.stamp < $1.stamp }
        state.exists = hasSet && newestExistence?.action != .delete
        return state
    }
}

/// Two Macs' edit history, generated from a seed.
struct MergeHistory {
    var ops: [SyncEntry]

    /// What an op is about: a task or a study session, each by id.
    private enum Subject: Equatable {
        case task(UUID)
        case session(UUID)
    }

    /// One simulated Mac.
    private struct Device {
        var clock: HybridLogicalClock
        /// How far this Mac's wall clock is off, in seconds.
        var skew: TimeInterval
        /// Tasks and sessions this Mac knows about.
        var known: [Subject] = []
        /// How many of the other Mac's ops it has read.
        var read = 0
        var written: [SyncEntry] = []
    }

    static func generate(using random: inout StoreRandom) -> MergeHistory {
        // Sometimes one Mac's clock is minutes off, and sometimes days ahead, which the
        // clock adopts only a day of.
        let skews: [TimeInterval] = [0, 0, 90, -300, 600, 3 * 86_400]
        var devices = [
            Device(clock: HybridLogicalClock(device: SyncDeviceID(rawValue: "mac-a")), skew: 0),
            Device(clock: HybridLogicalClock(device: SyncDeviceID(rawValue: "mac-b")),
                   skew: skews[Int.random(in: 0..<skews.count, using: &random)]),
        ]
        var realTime = Date(timeIntervalSince1970: 1_790_000_000)
        let steps = Int.random(in: 5...60, using: &random)

        for _ in 0..<steps {
            realTime += TimeInterval(Int.random(in: 0...4_000, using: &random)) / 1000
            let me = Int.random(in: 0..<2, using: &random)
            let other = 1 - me
            // A clock that now and then jumps back a little, as NTP corrections do.
            let jitter: TimeInterval = Int.random(in: 0..<8, using: &random) == 0 ? -2 : 0
            let localNow = realTime + devices[me].skew + jitter

            if Int.random(in: 0..<4, using: &random) == 0 {
                // Read some of what the other Mac has written so far.
                let available = devices[other].written.count
                let upTo = Int.random(in: devices[me].read...available, using: &random)
                for op in devices[other].written[devices[me].read..<upTo] {
                    devices[me].clock.observe(op.stamp, now: localNow)
                    let subject: Subject
                    switch op {
                    case .task(let op): subject = .task(op.taskID)
                    case .session(let op): subject = .session(op.sessionID)
                    case .page: continue
                    }
                    if !devices[me].known.contains(subject) { devices[me].known.append(subject) }
                }
                devices[me].read = upTo
            }

            var made: [SyncEntry] = []
            func stamp() -> SyncStamp { devices[me].clock.tick(now: localNow) }
            func randomID() -> UUID {
                UUID(uuidString: String(format: "00000000-0000-0000-0000-%012llx", random.next() % 1_000_000_000)) ?? UUID()
            }

            let roll = Int.random(in: 0..<10, using: &random)
            if devices[me].known.isEmpty || roll < 3 {
                // A new task, or now and then a new study session, whole.
                if Int.random(in: 0..<3, using: &random) == 0 {
                    let id = randomID()
                    for field in SessionField.allCases {
                        made.append(.session(SessionOp(sessionID: id, action: .set(field, randomValue(for: field, using: &random)), stamp: stamp())))
                    }
                    devices[me].known.append(.session(id))
                } else {
                    let id = randomID()
                    for field in SyncField.allCases {
                        made.append(.task(SyncOp(taskID: id, action: .set(field, randomValue(for: field, using: &random)), stamp: stamp())))
                    }
                    devices[me].known.append(.task(id))
                }
            } else {
                let subject = devices[me].known[Int.random(in: 0..<devices[me].known.count, using: &random)]
                switch (roll, subject) {
                case (3...7, .task(let id)):
                    for _ in 0..<Int.random(in: 1...3, using: &random) {
                        let field = SyncField.allCases[Int.random(in: 0..<SyncField.allCases.count, using: &random)]
                        made.append(.task(SyncOp(taskID: id, action: .set(field, randomValue(for: field, using: &random)), stamp: stamp())))
                    }
                case (3...7, .session(let id)):
                    for _ in 0..<Int.random(in: 1...3, using: &random) {
                        let field = SessionField.allCases[Int.random(in: 0..<SessionField.allCases.count, using: &random)]
                        made.append(.session(SessionOp(sessionID: id, action: .set(field, randomValue(for: field, using: &random)), stamp: stamp())))
                    }
                case (8, .task(let id)):
                    made.append(.task(SyncOp(taskID: id, action: .delete, stamp: stamp())))
                case (8, .session(let id)):
                    made.append(.session(SessionOp(sessionID: id, action: .delete, stamp: stamp())))
                case (_, .task(let id)):
                    made.append(.task(SyncOp(taskID: id, action: .undelete, stamp: stamp())))
                case (_, .session(let id)):
                    made.append(.session(SessionOp(sessionID: id, action: .undelete, stamp: stamp())))
                }
            }
            devices[me].written += made
        }
        return MergeHistory(ops: devices[0].written + devices[1].written)
    }

    /// A value of the right shape for `field`, from small pools so the two Macs often
    /// write the same value as well as different ones.
    static func randomValue(for field: SyncField, using random: inout StoreRandom) -> SyncValue {
        let titles = ["buy milk", "math pset #pset", "email Dieter #email", "call mom", "ship the deck", "café ☕️ \"quoted\"\nline"]
        switch field {
        case .title:
            return .text(titles[Int.random(in: 0..<titles.count, using: &random)])
        case .notes:
            return Bool.random(using: &random) ? .null : .text(titles[Int.random(in: 0..<titles.count, using: &random)])
        case .dueAt, .plannedFor, .completedAt, .deadlineAt:
            return Bool.random(using: &random) ? .null : someDate(using: &random)
        case .dueHasTime, .deadlineHasTime:
            return .flag(Bool.random(using: &random))
        case .parent:
            let parents = ["6F9A2C4E-0000-4000-8000-000000000001", "6F9A2C4E-0000-4000-8000-000000000002"]
            return Bool.random(using: &random) ? .null : .text(parents[Int.random(in: 0..<parents.count, using: &random)])
        case .sortKey:
            return .number(Double(Int.random(in: -4_096...4_096, using: &random)) / 3)
        case .createdAt:
            return someDate(using: &random)
        }
    }

    /// A value of the right shape for a study session's `field`.
    static func randomValue(for field: SessionField, using random: inout StoreRandom) -> SyncValue {
        let classes = ["history", "math", "japan-trip"]
        switch field {
        case .page:
            return Bool.random(using: &random) ? .null : .text(classes[Int.random(in: 0..<classes.count, using: &random)])
        case .kind:
            return .text(StudySession.Kind.allCases[Int.random(in: 0..<StudySession.Kind.allCases.count, using: &random)].rawValue)
        case .endedAt:
            // Running, or ended.
            return Bool.random(using: &random) ? .null : someDate(using: &random)
        case .startedAt, .createdAt:
            return someDate(using: &random)
        }
    }

    private static func someDate(using random: inout StoreRandom) -> SyncValue {
        .number(1_790_000_000 + Double(Int.random(in: -500_000...500_000, using: &random)) + Double(Int.random(in: 0..<1000, using: &random)) / 1000)
    }
}
