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

/// What the date popover's text field reads: a date, and whether `by`, `due` or `before`
/// made it a deadline.
public struct DatePhrase: Hashable, Sendable {
    public var date: ResolvedDate
    public var isDeadline: Bool

    public init(date: ResolvedDate, isDeadline: Bool) {
        self.date = date
        self.isDeadline = isDeadline
    }
}

/// The result of running the parser over a line of capture-bar input.
///
/// The parser's non-match policy is documented in `docs/PLAN.md`.
public struct DueDateParse: Hashable, Sendable {
    /// The input with the matched trailing date phrase removed and whitespace trimmed.
    /// Equal to the trimmed input when nothing matched.
    public var title: String

    /// The resolved due date, or `nil` when nothing matched. Caller scheduling policy
    /// is separate; see `docs/PLAN.md` under Keyboard.
    public var dueAt: Date?

    /// `true` when the matched phrase named a time of day.
    public var hasTime: Bool

    /// The deadline a phrase introduced by `by`, `due` or `before` named, or `nil`. Such a
    /// phrase leaves ``dueAt`` `nil`: a deadline is not the day to do the task.
    public var deadline: ResolvedDate?

    /// The range, in the *original* input, of the phrase that was consumed.
    ///
    /// `nil` when nothing matched; this range does not determine the capture destination.
    public var matchedRange: Range<String.Index>?

    public init(
        title: String,
        dueAt: Date? = nil,
        hasTime: Bool = false,
        deadline: ResolvedDate? = nil,
        matchedRange: Range<String.Index>? = nil
    ) {
        self.title = title
        self.dueAt = dueAt
        self.hasTime = hasTime
        self.deadline = deadline
        self.matchedRange = matchedRange
    }

    /// A parse that matched nothing: the whole trimmed input is the title.
    ///
    /// This is what `Option-Return` (add verbatim, no parsing) produces.
    public static func verbatim(_ input: String) -> DueDateParse {
        DueDateParse(title: input.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// `true` when a date phrase was found: a day to do it or a deadline.
    public var hasDate: Bool { dueAt != nil || deadline != nil }

    /// The day to do it and its time-flag as a ``ResolvedDate``, or `nil` when the input
    /// named none.
    public var resolved: ResolvedDate? {
        dueAt.map { ResolvedDate(date: $0, hasTime: hasTime) }
    }
}
