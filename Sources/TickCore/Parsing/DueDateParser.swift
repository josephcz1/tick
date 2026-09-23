import Foundation

/// Turns `ship the deck by friday 3pm` into a title and a due date.
///
/// Grammar, matched over the trailing tokens only:
///
/// ```
/// PHRASE   := PREP? ( RELDAY | WEEKDAY | MONTHDAY | OFFSET ) TIME?
///           | PREP? TIME
///
/// PREP     := "by" | "on" | "at" | "due" | "before" | "@"
/// RELDAY   := "today" | "tod" | "tonight" | "tomorrow" | "tmr" | "tom"
/// WEEKDAY  := ("next" | "this")? ( "mon".."sun", 3-letter or full )
/// MONTHDAY := MONTH INT | INT MONTH | INT "/" INT
/// OFFSET   := "in" INT UNIT
/// UNIT     := "min"|"h"|"hr"|"hour"|"d"|"day"|"w"|"week"|"mo"|"month"
/// TIME     := INT (":" INT)? MERIDIEM? | "noon" | "midnight" | "morning" | "afternoon" | "evening"
/// MERIDIEM := "am" | "pm" | "a" | "p"
/// ```
///
/// Three rules decide everything ambiguous:
///
/// - The bias is toward NOT matching. Someday is a five-second fix; a butchered title is
///   a lost thought.
/// - A bare integer becomes a time **only** when a preposition introduced it. This single
///   rule is what keeps `read chapter 5` and `buy 2 tickets` intact.
/// - A bare hour in `1...7` with no meridiem means the evening, because nobody schedules
///   "at 6" for 6am.
///
/// If the scanner finds nothing, `NSDataDetector` gets exactly one pass at the trailing
/// half of the string. It is looser and far slower, so it never goes first.
///
/// Used in three places: the capture bar, the date popover's text field, and inline
/// title editing.
public struct DueDateParser: Sendable {
    /// The calendar every resolution runs through. Injected, never `.current`.
    public let calendar: Calendar

    public init(calendar: Calendar) {
        self.calendar = calendar
    }

    /// Parse a full line of input into a title and an optional due date.
    ///
    /// - Parameters:
    ///   - input: The raw capture-bar text. Not trimmed by the caller.
    ///   - now: The instant relative words resolve against.
    /// - Returns: A parse whose ``DueDateParse/dueAt`` is `nil` when nothing matched.
    ///   Never throws and never returns an empty title for non-empty input: if removing
    ///   the matched phrase would empty the title, the phrase is treated as the title
    ///   and no date is produced.
    public func parse(_ input: String, now: Date) -> DueDateParse {
        fatalError("unimplemented")
    }

    /// Parse input that is *only* a date phrase, for the date popover's text field.
    ///
    /// Unlike ``parse(_:now:)`` this requires the whole input to be consumed by the
    /// phrase, and returns `nil` rather than falling back to a title.
    public func parsePhrase(_ input: String, now: Date) -> ResolvedDate? {
        fatalError("unimplemented")
    }

    /// The coming Saturday, for the `W` shortcut and the "This weekend" preset.
    /// Returns the next Saturday strictly after `now`'s day.
    public func thisWeekend(from now: Date) -> Date {
        fatalError("unimplemented")
    }

    /// The coming Monday, for the `N` shortcut and the "Next week" preset.
    /// Returns the next Monday strictly after `now`'s day.
    public func nextWeek(from now: Date) -> Date {
        fatalError("unimplemented")
    }
}
