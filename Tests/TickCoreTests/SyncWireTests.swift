import Foundation
import XCTest
@testable import TickCore

/// The op log's line format: every op survives a round trip bit for bit, a line from a
/// newer Tick stops the reader rather than being skipped, and a line no Tick wrote is
/// skipped.
final class SyncWireTests: XCTestCase {
    private let task = UUID(uuidString: "6F9A2C4E-0000-4000-8000-000000000001") ?? UUID()
    private let stamp = SyncStamp(wall: 1_790_000_000_123, counter: 2, device: SyncDeviceID(rawValue: "9f2c00aa11bb22cc"))

    private func envelope(_ action: SyncOp.Action, seq: Int64 = 1) -> SyncEnvelope {
        SyncEnvelope(op: SyncOp(taskID: task, action: action, stamp: stamp), generation: "4b1e", seq: seq)
    }

    private func roundTrip(_ envelope: SyncEnvelope, file: StaticString = #filePath, line: UInt = #line) throws {
        let encoded = try SyncWire.encode(envelope)
        XCTAssertEqual(encoded.last, UInt8(ascii: "\n"), file: file, line: line)
        XCTAssertEqual(encoded.filter { $0 == UInt8(ascii: "\n") }.count, 1, "one op is one line", file: file, line: line)
        XCTAssertEqual(SyncWire.decode(encoded.dropLast()), .op(envelope), file: file, line: line)
    }

    private func decode(_ json: String) -> SyncWire.Line {
        SyncWire.decode(Data(json.utf8))
    }

    // MARK: - Round trips

    func testEveryKindOfOpRoundTrips() throws {
        try roundTrip(envelope(.delete))
        try roundTrip(envelope(.undelete))
        try roundTrip(envelope(.set(.title, .text("math pset #pset"))))
        try roundTrip(envelope(.set(.notes, .null)))
        try roundTrip(envelope(.set(.notes, .text("https://example.com/a/b"))))
        try roundTrip(envelope(.set(.dueAt, .null)))
        try roundTrip(envelope(.set(.dueHasTime, .flag(true))))
        try roundTrip(envelope(.set(.dueHasTime, .flag(false))))
        try roundTrip(envelope(.set(.plannedFor, .number(1_790_000_000))))
        try roundTrip(envelope(.set(.completedAt, .number(1_790_000_000.25))))
        try roundTrip(envelope(.set(.sortKey, .number(-1024))))
        try roundTrip(envelope(.set(.createdAt, .number(0))))
    }

    func testATitleWithNewlinesQuotesAndEmojiStaysOneLine() throws {
        try roundTrip(envelope(.set(.title, .text("line one\nline two \"quoted\" \\ café ☕️ \u{2028}"))))
        try roundTrip(envelope(.set(.notes, .text("\r\n\t\u{0}"))))
    }

    func testEveryFiniteDoubleRoundTripsBitForBit() throws {
        var random = StoreRandom(seed: 0xD0B1_E000_0000_0001)
        var values: [Double] = [0, -0.0, 1, -1, .ulpOfOne, .leastNonzeroMagnitude, .leastNormalMagnitude,
                                .greatestFiniteMagnitude, -.greatestFiniteMagnitude, 1_790_000_000.123456,
                                1e-4, 1024.0000001, 0.1 + 0.2]
        for _ in 0..<5_000 {
            let candidate = Double(bitPattern: random.next())
            if candidate.isFinite { values.append(candidate) }
        }
        for value in values {
            let encoded = try SyncWire.encode(envelope(.set(.sortKey, .number(value))))
            guard case .op(let decoded) = SyncWire.decode(encoded.dropLast()),
                  case .set(_, .number(let back))? = decoded.entry.taskOp?.action
            else {
                XCTFail("\(value) did not decode")
                continue
            }
            XCTAssertEqual(back.bitPattern, value.bitPattern, "\(value) came back as \(back)")
        }
    }

    func testANonFiniteNumberIsRefusedRatherThanWritten() {
        XCTAssertThrowsError(try SyncWire.encode(envelope(.set(.sortKey, .number(.infinity)))))
        XCTAssertThrowsError(try SyncWire.encode(envelope(.set(.sortKey, .number(.nan)))))
    }

    func testAValueItsFieldCannotHoldIsRefusedRatherThanWritten() {
        for (field, value) in [(SyncField.title, SyncValue.null), (.title, .number(3)), (.dueHasTime, .number(1)),
                               (.sortKey, .text("7")), (.createdAt, .null), (.dueAt, .flag(true))] {
            XCTAssertThrowsError(try SyncWire.encode(envelope(.set(field, value))), "\(field) with \(value)")
        }
    }

    func testAPositionOrStampNoReaderAcceptsIsRefusedRatherThanWritten() {
        let device = SyncDeviceID(rawValue: "d")
        let refused = [
            SyncEnvelope(op: SyncOp(taskID: task, action: .delete, stamp: stamp), generation: "g", seq: 0),
            SyncEnvelope(op: SyncOp(taskID: task, action: .delete, stamp: stamp), generation: "g", seq: -1),
            SyncEnvelope(op: SyncOp(taskID: task, action: .delete, stamp: stamp), generation: "", seq: 1),
            SyncEnvelope(op: SyncOp(taskID: task, action: .delete, stamp: SyncStamp(wall: 1, counter: 0, device: SyncDeviceID(rawValue: ""))),
                         generation: "g", seq: 1),
            SyncEnvelope(op: SyncOp(taskID: task, action: .delete, stamp: SyncStamp(wall: -1, counter: 0, device: device)), generation: "g", seq: 1),
            SyncEnvelope(op: SyncOp(taskID: task, action: .delete, stamp: SyncStamp(wall: 1, counter: -1, device: device)), generation: "g", seq: 1),
        ]
        for envelope in refused {
            XCTAssertThrowsError(try SyncWire.encode(envelope), "\(envelope)")
        }
    }

    // MARK: - Lines from a newer Tick

    func testANewerFormatVersionStopsTheReader() {
        let line = #"{"count":0,"device":"d","gen":"g","op":"set","seq":1,"task":"6F9A2C4E-0000-4000-8000-000000000001","v":\#(newerSyncFormat),"wall":1,"field":"title","value":"x"}"#
        XCTAssertEqual(decode(line), .unsupported("format version \(newerSyncFormat)"))
    }

    func testAFormatOneLineCarryingAFormatTwoFieldIsNoLineAnyTickWrote() {
        let line = #"{"count":0,"device":"d","gen":"g","op":"set","seq":1,"task":"6F9A2C4E-0000-4000-8000-000000000001","v":1,"wall":1,"field":"deadlineAt","value":5}"#
        XCTAssertEqual(decode(line), .malformed("deadlineAt in a format 1 line"))
        let current = #"{"count":0,"device":"d","gen":"g","op":"set","seq":1,"task":"6F9A2C4E-0000-4000-8000-000000000001","v":2,"wall":1,"field":"deadlineAt","value":5}"#
        guard case .op = decode(current) else { return XCTFail("a format 2 line with a format 2 field did not read") }
    }

    func testANewerFormatVersionStopsTheReaderEvenWhenEverythingElseIsUnreadable() {
        XCTAssertEqual(decode(#"{"v":7,"shape":"entirely new"}"#), .unsupported("format version 7"))
    }

    func testAnUnknownOpStopsTheReader() {
        let line = #"{"count":0,"device":"d","gen":"g","op":"archive","seq":1,"task":"6F9A2C4E-0000-4000-8000-000000000001","v":1,"wall":1}"#
        XCTAssertEqual(decode(line), .unsupported("op archive"))
    }

    func testAnUnknownFieldStopsTheReader() {
        let line = #"{"count":0,"device":"d","gen":"g","op":"set","seq":1,"task":"6F9A2C4E-0000-4000-8000-000000000001","v":1,"wall":1,"field":"priority","value":3}"#
        XCTAssertEqual(decode(line), .unsupported("field priority"))
    }

    func testAnUnknownOpWithoutATaskStopsTheReader() {
        let line = #"{"count":0,"device":"d","gen":"g","op":"tagColor","seq":1,"v":1,"wall":1,"tag":"pset","value":{"hue":210}}"#
        XCTAssertEqual(decode(line), .unsupported("op tagColor"))
        XCTAssertEqual(decode(#"{"v":1,"op":"archive"}"#), .unsupported("op archive"))
        XCTAssertEqual(decode(#"{"v":1,"op":"archive","field":5}"#), .unsupported("op archive"),
                       "a newer op may give field any shape")
    }

    func testASetWithAFieldThatIsNotTextIsMalformed() {
        let line = #"{"count":0,"device":"d","gen":"g","op":"set","seq":1,"task":"6F9A2C4E-0000-4000-8000-000000000001","v":1,"wall":1,"field":5,"value":"x"}"#
        guard case .malformed = decode(line) else { return XCTFail("expected malformed, got \(decode(line))") }
    }

    func testAnUnknownFieldStopsTheReaderWhateverShapeItsValueHas() {
        let base = #"{"count":0,"device":"d","gen":"g","op":"set","seq":1,"task":"6F9A2C4E-0000-4000-8000-000000000001","v":1,"wall":1,"field":"tags","value":"#
        XCTAssertEqual(decode(base + #"["a","b"]}"#), .unsupported("field tags"))
        XCTAssertEqual(decode(base + #"{"name":"a"}}"#), .unsupported("field tags"))
        XCTAssertEqual(decode(#"{"v":1,"op":"set","field":"tags","value":[1]}"#), .unsupported("field tags"))
    }

    func testKeysANewerTickAddsAtTheSameVersionAreIgnored() {
        let line = #"{"count":0,"device":"d","gen":"g","op":"delete","seq":3,"task":"6F9A2C4E-0000-4000-8000-000000000001","v":1,"wall":5,"hint":"extra"}"#
        guard case .op(let decoded) = decode(line) else { return XCTFail("expected an op") }
        XCTAssertEqual(decoded.entry.taskOp?.action, .delete)
        XCTAssertEqual(decoded.seq, 3)
        XCTAssertEqual(decoded.device, SyncDeviceID(rawValue: "d"))
    }

    // MARK: - Lines no Tick wrote

    func testGarbageIsMalformed() {
        for garbage in ["", "not json", "[1,2,3]", "{}", #"{"v":"one"}"#, #"{"v":0}"#, "\u{FEFF}{"] {
            guard case .malformed = decode(garbage) else {
                XCTFail("\(garbage.debugDescription) should be malformed, got \(decode(garbage))")
                continue
            }
        }
    }

    func testAValueOfTheWrongShapeIsMalformed() {
        let base = #"{"count":0,"device":"d","gen":"g","op":"set","seq":1,"task":"6F9A2C4E-0000-4000-8000-000000000001","v":1,"wall":1,"#
        for tail in [#""field":"title","value":3}"#, #""field":"title","value":null}"#, #""field":"dueHasTime","value":1}"#,
                     #""field":"sortKey","value":"7"}"#, #""field":"createdAt","value":null}"#, #""field":"dueAt","value":true}"#,
                     #""field":"title"}"#, #""value":"x"}"#] {
            guard case .malformed = decode(base + tail) else {
                XCTFail("\(tail) should be malformed, got \(decode(base + tail))")
                continue
            }
        }
    }

    func testABadTaskIdOrPositionIsMalformed() {
        let lines = [
            #"{"count":0,"device":"d","gen":"g","op":"delete","seq":1,"task":"nope","v":1,"wall":1}"#,
            #"{"count":0,"device":"d","gen":"g","op":"delete","seq":0,"task":"6F9A2C4E-0000-4000-8000-000000000001","v":1,"wall":1}"#,
            #"{"count":0,"device":"","gen":"g","op":"delete","seq":1,"task":"6F9A2C4E-0000-4000-8000-000000000001","v":1,"wall":1}"#,
            #"{"count":0,"device":"d","gen":"g","op":"delete","seq":1,"task":"6F9A2C4E-0000-4000-8000-000000000001","v":1,"wall":-1}"#,
            #"{"count":-3,"device":"d","gen":"g","op":"delete","seq":1,"task":"6F9A2C4E-0000-4000-8000-000000000001","v":1,"wall":1}"#,
        ]
        for line in lines {
            guard case .malformed = decode(line) else {
                XCTFail("\(line) should be malformed")
                continue
            }
        }
    }

    // MARK: - Splitting a file into lines

    func testAPartialLastLineIsHeldBackUntilItsNewlineArrives() throws {
        let first = try SyncWire.encode(envelope(.delete, seq: 1))
        let second = try SyncWire.encode(envelope(.undelete, seq: 2))
        let halfOfSecond = second.prefix(second.count / 2)

        let cut = SyncWire.lines(in: first + halfOfSecond)
        XCTAssertEqual(cut.complete, [first.dropLast()])
        XCTAssertEqual(cut.partialTailLength, halfOfSecond.count)

        let whole = SyncWire.lines(in: first + second)
        XCTAssertEqual(whole.complete.map(SyncWire.decode), [.op(envelope(.delete, seq: 1)), .op(envelope(.undelete, seq: 2))])
        XCTAssertEqual(whole.partialTailLength, 0)
    }

    func testEmptyLinesAndAnEmptyFileHaveNoOps() {
        XCTAssertEqual(SyncWire.lines(in: Data()).complete, [])
        XCTAssertEqual(SyncWire.lines(in: Data("\n\n".utf8)).complete, [])
        XCTAssertEqual(SyncWire.lines(in: Data("\n\n".utf8)).partialTailLength, 0)
    }
}
