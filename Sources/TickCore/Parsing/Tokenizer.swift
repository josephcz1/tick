import Foundation

/// One lexical unit of capture-bar input, with its range in the original string.
public struct Token: Hashable, Sendable {
    /// What the token is.
    public enum Kind: Hashable, Sendable {
        /// A run of letters, lowercased. `"Friday"` becomes `.word("friday")`.
        case word(String)

        /// A run of digits, parsed. `"15"` becomes `.integer(15)`.
        /// Digit runs too long to fit in `Int` are emitted as ``word(_:)``.
        case integer(Int)

        /// A single non-alphanumeric, non-whitespace character, e.g. `/`, `:`, `@`.
        case symbol(Character)
    }

    public let kind: Kind

    /// The token's extent in the string it was scanned from.
    /// Used to compute ``DueDateParse/matchedRange`` and to cut the title.
    public let range: Range<String.Index>

    public init(kind: Kind, range: Range<String.Index>) {
        self.kind = kind
        self.range = range
    }

    /// The lowercased text when this is a ``Kind/word(_:)``, else `nil`.
    public var word: String? {
        if case .word(let value) = kind { return value }
        return nil
    }

    /// The value when this is an ``Kind/integer(_:)``, else `nil`.
    public var integer: Int? {
        if case .integer(let value) = kind { return value }
        return nil
    }

    /// The character when this is a ``Kind/symbol(_:)``, else `nil`.
    public var symbol: Character? {
        if case .symbol(let value) = kind { return value }
        return nil
    }
}

/// A hand-written scanner over capture-bar input.
///
/// Backward scanning avoids tokenizing the whole title. The parser requests extra
/// lookback beyond its accepted suffix to avoid stripping only part of a date phrase.
public enum Tokenizer {
    /// The accepted capture suffix width and the default trailing scan limit.
    public static let maximumTrailingTokens = 6

    /// Every token in `input`, in source order.
    ///
    /// Whitespace separates tokens and is not itself emitted. Letters and digits never
    /// share a token: `"3pm"` tokenizes as `.integer(3)`, `.word("pm")`.
    public static func tokens(in input: String) -> [Token] {
        leadingTokens(in: input, limit: .max)
    }

    /// The first `limit` tokens of `input`, in source order, for a date phrase at the start
    /// of a capture. The scan stops as soon as `limit` tokens exist, as
    /// ``trailingTokens(in:limit:)`` does from the other end.
    public static func leadingTokens(in input: String, limit: Int) -> [Token] {
        var result: [Token] = []
        var index = input.startIndex
        while index < input.endIndex, result.count < limit {
            let character = input[index]
            if character.isWhitespace || character.isNewline {
                index = input.index(after: index)
                continue
            }
            if isDigit(character) || character.isLetter {
                let digits = isDigit(character)
                var end = input.index(after: index)
                while end < input.endIndex, matches(input[end], digits: digits) {
                    end = input.index(after: end)
                }
                result.append(token(in: input, range: index..<end, digits: digits))
                index = end
            } else {
                let end = input.index(after: index)
                result.append(Token(kind: .symbol(character), range: index..<end))
                index = end
            }
        }
        return result
    }

    /// The last `limit` tokens of `input`, in source order.
    ///
    /// Fewer than `limit` tokens are returned when the input is short.
    /// Used for capture input; standalone date phrases use ``tokens(in:)``.
    ///
    /// The scan runs backwards from the end of the string and stops as soon as `limit`
    /// tokens exist, so the cost is bounded by the length of the trailing phrase rather
    /// than by the length of the whole title.
    public static func trailingTokens(in input: String, limit: Int = Tokenizer.maximumTrailingTokens) -> [Token] {
        guard limit > 0 else { return [] }
        var reversed: [Token] = []
        reversed.reserveCapacity(limit)
        var end = input.endIndex
        while end > input.startIndex, reversed.count < limit {
            let last = input.index(before: end)
            let character = input[last]
            if character.isWhitespace || character.isNewline {
                end = last
                continue
            }
            if isDigit(character) || character.isLetter {
                let digits = isDigit(character)
                var start = last
                while start > input.startIndex, matches(input[input.index(before: start)], digits: digits) {
                    start = input.index(before: start)
                }
                reversed.append(token(in: input, range: start..<end, digits: digits))
                end = start
            } else {
                reversed.append(Token(kind: .symbol(character), range: last..<end))
                end = last
            }
        }
        return reversed.reversed()
    }

    /// ASCII digits only. An Arabic-Indic digit is neither a numeral nor a letter here,
    /// so it becomes a symbol and can never be read as a date.
    private static func isDigit(_ character: Character) -> Bool {
        character.isASCII && character.isNumber
    }

    private static func matches(_ character: Character, digits: Bool) -> Bool {
        digits ? isDigit(character) : character.isLetter
    }

    private static func token(in input: String, range: Range<String.Index>, digits: Bool) -> Token {
        let text = String(input[range])
        if digits {
            if let value = Int(text) {
                return Token(kind: .integer(value), range: range)
            }
            return Token(kind: .word(text), range: range)
        }
        return Token(kind: .word(text.lowercased()), range: range)
    }
}
