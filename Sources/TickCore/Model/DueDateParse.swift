import Foundation

/// A day plus whether the phrase that produced it carried a time.
///
/// Returned by the popover's text field, which resolves a date but never a title.
public struct ResolvedDate: Hashable, Sendable {
    /// The resolved instant. Start of day when ``hasTime`` is `false`.
    public var date: Date

    /// `true` when the input named an hour, so the row renders a time and can go red.
    public var hasTime: Bool

    public init(date: Date, hasTime: Bool) {
        self.date = date
        self.hasTime = hasTime
    }
}

/// The result of running the parser over a line of capture-bar input.
///
/// The parser's bias is always toward NOT matching: a task landing on the wrong day is a
/// five-second fix, a silently butchered title is a lost thought.
public struct DueDateParse: Hashable, Sendable {
    /// The input with the matched trailing date phrase removed and whitespace trimmed.
    /// Equal to the trimmed input when nothing matched.
    public var title: String

    /// The resolved due date, or `nil` when nothing matched (the capture bar then files it under Today).
    public var dueAt: Date?

    /// `true` when the matched phrase named a time of day.
    public var hasTime: Bool

    /// The range, in the *original* input, of the phrase that was consumed.
    ///
    /// `nil` when nothing matched. The capture bar uses it to render the parse-preview chip
    /// over the matched text.
    public var matchedRange: Range<String.Index>?

    public init(
        title: String,
        dueAt: Date? = nil,
        hasTime: Bool = false,
        matchedRange: Range<String.Index>? = nil
    ) {
        self.title = title
        self.dueAt = dueAt
        self.hasTime = hasTime
        self.matchedRange = matchedRange
    }

    /// A parse that matched nothing: the whole trimmed input is the title.
    ///
    /// This is what `Option-Return` (add verbatim, no parsing) produces.
    public static func verbatim(_ input: String) -> DueDateParse {
        DueDateParse(title: input.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// `true` when a date phrase was found.
    public var hasDate: Bool { dueAt != nil }

    /// The date and time-flag as a ``ResolvedDate``, or `nil` when nothing matched.
    public var resolved: ResolvedDate? {
        dueAt.map { ResolvedDate(date: $0, hasTime: hasTime) }
    }
}
