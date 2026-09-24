import Foundation
import XCTest
@testable import TickCore

/// The tokenizer is the parser's only view of the input, so its ranges and its backwards
/// scan are pinned here rather than inferred from parser behaviour.
final class TokenizerTests: XCTestCase {
    private func kinds(_ input: String) -> [Token.Kind] {
        Tokenizer.tokens(in: input).map(\.kind)
    }

    private func trailingKinds(_ input: String, limit: Int = Tokenizer.maximumTrailingTokens) -> [Token.Kind] {
        Tokenizer.trailingTokens(in: input, limit: limit).map(\.kind)
    }

    // MARK: - Shape

    func testWordsIntegersAndSymbols() {
        XCTAssertEqual(kinds("ship the deck by friday 3pm"), [
            .word("ship"), .word("the"), .word("deck"), .word("by"), .word("friday"),
            .integer(3), .word("pm"),
        ])
    }

    func testLettersAndDigitsNeverShareAToken() {
        XCTAssertEqual(kinds("3pm"), [.integer(3), .word("pm")])
        XCTAssertEqual(kinds("15th"), [.integer(15), .word("th")])
        XCTAssertEqual(kinds("2w"), [.integer(2), .word("w")])
        XCTAssertEqual(kinds("a1b2"), [.word("a"), .integer(1), .word("b"), .integer(2)])
    }

    func testSymbolsAreSingleCharacterTokens() {
        XCTAssertEqual(kinds("23/9"), [.integer(23), .symbol("/"), .integer(9)])
        XCTAssertEqual(kinds("3:30"), [.integer(3), .symbol(":"), .integer(30)])
        XCTAssertEqual(kinds("@3pm"), [.symbol("@"), .integer(3), .word("pm")])
        XCTAssertEqual(kinds("oct 15, 2027"), [.word("oct"), .integer(15), .symbol(","), .integer(2027)])
        XCTAssertEqual(kinds("--"), [.symbol("-"), .symbol("-")])
    }

    func testWordsAreLowercased() {
        XCTAssertEqual(kinds("FRIDAY Oct PM"), [.word("friday"), .word("oct"), .word("pm")])
    }

    func testWhitespaceIsNeverEmitted() {
        XCTAssertEqual(kinds("  a\tb\nc  "), [.word("a"), .word("b"), .word("c")])
        XCTAssertEqual(kinds("a   b"), [.word("a"), .word("b")])
    }

    func testEmptyAndBlankInput() {
        XCTAssertTrue(Tokenizer.tokens(in: "").isEmpty)
        XCTAssertTrue(Tokenizer.tokens(in: "   \t\n ").isEmpty)
        XCTAssertTrue(Tokenizer.trailingTokens(in: "").isEmpty)
        XCTAssertTrue(Tokenizer.trailingTokens(in: "   ").isEmpty)
    }

    func testLeadingZerosAndHugeDigitRuns() {
        XCTAssertEqual(kinds("007"), [.integer(7)])
        let huge = String(repeating: "9", count: 40)
        XCTAssertEqual(kinds(huge), [.word(huge)])
        XCTAssertEqual(trailingKinds(huge), [.word(huge)])
    }

    func testNonAsciiInput() {
        XCTAssertEqual(kinds("café friday"), [.word("café"), .word("friday")])
        XCTAssertEqual(kinds("ship it 🚀"), [.word("ship"), .word("it"), .symbol("🚀")])
        // Only ASCII digits are numerals, so nothing else can ever be read as a date.
        XCTAssertEqual(kinds("٣"), [.symbol("٣")])
        XCTAssertEqual(kinds("ship it ٣"), [.word("ship"), .word("it"), .symbol("٣")])
    }

    // MARK: - Ranges

    func testRangesPointBackIntoTheInput() {
        let input = "ship the deck by friday 3pm"
        for token in Tokenizer.tokens(in: input) {
            let text = String(input[token.range])
            switch token.kind {
            case .word(let word):
                XCTAssertEqual(text.lowercased(), word)
            case .integer(let value):
                XCTAssertEqual(Int(text), value)
            case .symbol(let symbol):
                XCTAssertEqual(text, String(symbol))
            }
        }
    }

    func testRangesSurviveTheBackwardsScan() {
        let input = "  Taxes   OCT 15, 2027!  "
        let forward = Tokenizer.tokens(in: input)
        let backward = Tokenizer.trailingTokens(in: input, limit: forward.count)
        XCTAssertEqual(forward.map(\.range), backward.map(\.range))
        XCTAssertEqual(forward, backward)
    }

    // MARK: - Accessors

    func testAccessors() {
        let tokens = Tokenizer.tokens(in: "oct 15 /")
        XCTAssertEqual(tokens[0].word, "oct")
        XCTAssertNil(tokens[0].integer)
        XCTAssertNil(tokens[0].symbol)
        XCTAssertEqual(tokens[1].integer, 15)
        XCTAssertNil(tokens[1].word)
        XCTAssertEqual(tokens[2].symbol, "/")
        XCTAssertNil(tokens[2].integer)
    }

    // MARK: - Trailing scan

    func testTrailingTokensReturnsTheLastTokensInSourceOrder() {
        let input = "one two three four five six seven eight"
        XCTAssertEqual(trailingKinds(input), [
            .word("three"), .word("four"), .word("five"), .word("six"), .word("seven"), .word("eight"),
        ])
        XCTAssertEqual(trailingKinds(input, limit: 2), [.word("seven"), .word("eight")])
        XCTAssertEqual(trailingKinds(input, limit: 1), [.word("eight")])
    }

    func testTrailingTokensStopsAtTheStartOfShortInput() {
        XCTAssertEqual(trailingKinds("oct 15"), [.word("oct"), .integer(15)])
        XCTAssertEqual(trailingKinds("oct 15", limit: 10), [.word("oct"), .integer(15)])
    }

    func testTrailingTokensWithNoRoom() {
        XCTAssertTrue(Tokenizer.trailingTokens(in: "oct 15", limit: 0).isEmpty)
        XCTAssertTrue(Tokenizer.trailingTokens(in: "oct 15", limit: -3).isEmpty)
    }

    func testTrailingTokensAlwaysMatchTheForwardSuffix() {
        let inputs = [
            "ship the deck by friday 3pm",
            "taxes oct 15, 2027",
            "dentist on 23/9",
            "read chapter 5",
            "  padded   input  ",
            "trailing punctuation!!!",
            "@3pm",
            "a",
            "1",
            "/",
            String(repeating: "alpha beta 3pm ", count: 30),
        ]
        for input in inputs {
            let forward = Tokenizer.tokens(in: input)
            for limit in 1...8 {
                let expected = Array(forward.suffix(limit))
                XCTAssertEqual(
                    Tokenizer.trailingTokens(in: input, limit: limit),
                    expected,
                    "limit \(limit) of [\(input)]"
                )
            }
        }
    }

    func testMaximumTrailingTokensIsSix() {
        XCTAssertEqual(Tokenizer.maximumTrailingTokens, 6)
        XCTAssertEqual(Tokenizer.trailingTokens(in: "one two three four five six seven").count, 6)
    }

    // MARK: - Cost

    /// The backwards scan must not walk the whole title: a very long prefix costs the
    /// same as a short one.
    func testTrailingScanCostDoesNotGrowWithTitleLength() {
        let short = "alpha beta by friday 3pm"
        let long = String(repeating: "alpha beta ", count: 2_000) + "by friday 3pm"
        XCTAssertEqual(trailingKinds(short), trailingKinds(long))

        let iterations = 500
        let shortStart = ContinuousClock.now
        for _ in 0..<iterations { _ = Tokenizer.trailingTokens(in: short) }
        let shortElapsed = ContinuousClock.now - shortStart

        let longStart = ContinuousClock.now
        for _ in 0..<iterations { _ = Tokenizer.trailingTokens(in: long) }
        let longElapsed = ContinuousClock.now - longStart

        XCTAssertLessThan(
            longElapsed,
            shortElapsed * 20,
            "a 22,000-character title took \(longElapsed) against \(shortElapsed) for a short one"
        )
    }
}
