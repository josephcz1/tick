import Foundation

/// Turns `call mom tomorrow at 6` into a title and the day to do it, and
/// `ship the deck by friday 3pm` into a title and a deadline.
///
/// The core trailing-phrase grammar and usage examples are in `docs/PLAN.md`. A phrase
/// introduced by `by`, `due` or `before` names a deadline and leaves the day to do it
/// alone; any other phrase names the day to do it. `before` names the day before the one
/// it says (see ``dayBefore(_:hasTime:now:)``).
///
/// Three rules decide everything ambiguous:
///
/// - The non-match policy and its title-preservation rationale are in `docs/PLAN.md`.
/// - A bare integer becomes a time **only** when a preposition introduced it. This single
///   rule is what keeps `read chapter 5` and `buy 2 tickets` intact.
/// - A bare hour in `1...7` with no meridiem means the evening, because nobody schedules
///   "at 6" for 6am.
///
/// The same phrase may open the line instead, `today call mom`, when the end of it names
/// nothing; the start is held to more than the end is (see ``leadingMatch(in:now:)``).
///
/// If the scanner finds nothing, `NSDataDetector` gets exactly one pass at the trailing
/// half of the string. It is looser and far slower, so it never goes first, and its
/// result is only accepted when the matched text carries an explicit four-digit year.
/// That keeps the fallback to the absolute formats the scanner does not cover
/// (`2026-10-15`, `October 15, 2026`) and keeps it independent of the real wall clock,
/// which `NSDataDetector` would otherwise resolve relative words against.
///
/// Used in three places: the capture bar, the date popover's text field, and inline
/// title editing.
public struct DueDateParser: Sendable {
    /// The calendar every resolution runs through. Injected, never `.current`.
    public let calendar: Calendar

    public init(calendar: Calendar) {
        self.calendar = calendar
    }

    // MARK: - Entry points

    /// Parse a full line of input into a title and an optional due date.
    ///
    /// - Parameters:
    ///   - input: The raw capture-bar text. Not trimmed by the caller.
    ///   - now: The instant relative words resolve against.
    /// - Returns: A parse whose ``DueDateParse/dueAt`` is `nil` when nothing matched.
    ///   Never throws and never returns an empty title for non-empty input: if removing
    ///   the matched phrase would empty the title, the phrase is treated as the title
    ///   and no date is produced.
    ///
    /// `#tags` at the end of the input are stepped over: `math pset tomorrow #school`
    /// reads `tomorrow` and keeps `math pset #school` as the title. A tag is never read
    /// as a date, so `call mom #tomorrow` stays exactly that. See ``Tags``.
    public func parse(_ input: String, now: Date) -> DueDateParse {
        let fallbackTitle = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fallbackTitle.isEmpty else { return DueDateParse(title: "") }
        guard let tagsStart = Tags.trailingRunStart(in: input) else {
            return parseUntagged(input, now: now)
        }

        let body = String(input[..<tagsStart])
        var parsed = parseUntagged(body, now: now)
        guard parsed.hasDate, let matched = parsed.matchedRange else { return DueDateParse(title: fallbackTitle) }
        let tags = input[tagsStart...].trimmingCharacters(in: .whitespacesAndNewlines)
        // `body` is a prefix of `input`, so the same UTF-8 offsets locate the phrase in both.
        func original(_ index: String.Index) -> String.Index {
            input.utf8.index(input.startIndex, offsetBy: body.utf8.distance(from: body.startIndex, to: index))
        }
        parsed.title += " " + tags
        parsed.matchedRange = original(matched.lowerBound)..<original(matched.upperBound)
        return parsed
    }

    /// ``parse(_:now:)`` for input that does not end with a tag.
    private func parseUntagged(_ input: String, now: Date) -> DueDateParse {
        let fallbackTitle = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fallbackTitle.isEmpty else { return DueDateParse(title: "") }

        let tokens = Tokenizer.trailingTokens(in: input, limit: Self.maximumPhraseTokens + 1)
        // A line that is one phrase from end to end, `friday noon`, is a title: the start of
        // it is not then a day for the rest of it.
        var isOnePhrase = false
        if let match = scan(tokens: tokens, now: now) {
            let prefix = tokens.prefix { $0.range.lowerBound < match.range.lowerBound }
            if tokens.count == Self.maximumPhraseTokens + 1,
               !prefix.isEmpty, prefix.allSatisfy(isDatePhraseFragment) {
                return DueDateParse(title: fallbackTitle)
            }
            let retained = tokens.suffix(Tokenizer.maximumTrailingTokens)
            if let first = retained.first, match.range.lowerBound < first.range.lowerBound {
                return DueDateParse(title: fallbackTitle)
            }
            if let parse = titled(input, match) { return parse }
            isOnePhrase = trimTitle(String(input[..<match.range.lowerBound])).isEmpty
        }
        if let match = detect(in: input, from: trailingHalfIndex(of: input), anchoredToStart: false, now: now),
           let parse = titled(input, withLeadingPreposition(match, in: input, now: now)) {
            return parse
        }
        if !isOnePhrase, let match = leadingMatch(in: input, now: now), let parse = titled(input, match, leading: true) {
            return parse
        }
        return DueDateParse(title: fallbackTitle)
    }

    /// Parse input that is *only* a date phrase, for the date popover's text field.
    ///
    /// Unlike ``parse(_:now:)`` this requires the whole input to be consumed by the
    /// phrase, and returns `nil` rather than falling back to a title.
    public func parsePhrase(_ input: String, now: Date) -> DatePhrase? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let tokens = trimTrailingNoise(Tokenizer.tokens(in: trimmed))
        if tokens.count <= Self.maximumPhraseTokens,
           let phrase = matchPhrase(tokens, from: 0, now: now, standalone: true) {
            return DatePhrase(date: ResolvedDate(date: phrase.date, hasTime: phrase.hasTime), isDeadline: phrase.isDeadline)
        }
        // `by October 1, 2026`: the detector reads the date, the preposition says what it is.
        let words = Tokenizer.tokens(in: trimmed)
        let leading = words.first.flatMap { isPreposition($0) ? $0 : nil }
        let rest = leading.map { String(trimmed[$0.range.upperBound...]) } ?? trimmed
        if let match = detect(in: rest, from: rest.startIndex, anchoredToStart: true, now: now) {
            let date = leading?.word == "before" ? dayBefore(match.date, hasTime: match.hasTime, now: now) : match.date
            return DatePhrase(date: ResolvedDate(date: date, hasTime: match.hasTime),
                              isDeadline: leading.map(isDeadlinePreposition) ?? false)
        }
        return nil
    }

    /// The coming Saturday, for the `W` shortcut and the "This weekend" preset.
    /// Returns the next Saturday strictly after `now`'s day.
    public func thisWeekend(from now: Date) -> Date {
        next(weekday: Self.saturday, after: now, includingToday: false)
    }

    /// The coming Monday, for the `N` shortcut and the "Next week" preset.
    /// Returns the next Monday strictly after `now`'s day.
    public func nextWeek(from now: Date) -> Date {
        next(weekday: Self.monday, after: now, includingToday: false)
    }

    // MARK: - Scanning

    /// A resolved phrase and the extent it occupied in the original input.
    private struct Match {
        var range: Range<String.Index>
        var date: Date
        var hasTime: Bool
        var isDeadline = false
    }

    /// A resolved phrase with no extent yet.
    private struct Phrase {
        var date: Date
        var hasTime: Bool
        /// `true` when `by`, `due` or `before` introduced it.
        var isDeadline = false
    }

    /// Longest-match-wins over the trailing tokens: every start position is tried from
    /// the earliest, and the phrase must run to the end of the input.
    private func scan(tokens: [Token], now: Date) -> Match? {
        let candidates = trimTrailingNoise(tokens)
        guard let last = candidates.last else { return nil }
        for start in candidates.indices {
            // Never start inside a run of glued numbers: `5/5/5` must not yield the `5/5`
            // in its tail and leave `5/` behind in the title.
            if start > 0,
               candidates[start].integer != nil,
               let glue = candidates[start - 1].symbol,
               Self.numericGlue.contains(glue) {
                continue
            }
            guard let phrase = matchPhrase(candidates, from: start, now: now) else { continue }
            let range = candidates[start].range.lowerBound..<last.range.upperBound
            return Match(range: range, date: phrase.date, hasTime: phrase.hasTime, isDeadline: phrase.isDeadline)
        }
        return nil
    }

    /// A phrase at the start of the line, for a capture that says when before what:
    /// `today call mom`, `tomorrow at 6 call mom`, `by friday essay`. Longest match wins,
    /// and the title is what follows it.
    ///
    /// Only tried when the end of the line names nothing, and held to more than a phrase at
    /// the end is, because a title starts with ordinary words far more often than it ends
    /// with them (``opensALine(_:)``). The phrase must stand apart from the title, by a
    /// space or by `,` `;` `:` `-` and a space, so `today's list` and `10:30-11 standup`
    /// stay whole. A phrase followed by `night` is a name, as in `friday night lights`.
    private func leadingMatch(in input: String, now: Date) -> Match? {
        let tokens = Tokenizer.leadingTokens(in: input, limit: Self.maximumPhraseTokens + 1)
        guard let first = tokens.first, opensALine(tokens, in: input) else { return nil }
        for end in stride(from: min(tokens.count - 1, Self.maximumPhraseTokens), through: 1, by: -1) {
            // `tomorrow at the gym` is tomorrow, not tomorrow at a time still being typed.
            guard !isPreposition(tokens[end - 1]), tokens[end].word != "night",
                  standsApart(input, from: tokens[end - 1].range.upperBound),
                  let phrase = matchPhrase(Array(tokens[..<end]), from: 0, now: now) else { continue }
            return Match(range: first.range.lowerBound..<tokens[end - 1].range.upperBound,
                         date: phrase.date, hasTime: phrase.hasTime, isDeadline: phrase.isDeadline)
        }
        return nil
    }

    /// Whether the line starts the way a date does rather than the way a title might.
    ///
    /// A preposition says a date follows, and so do `today`, `tonight`, `tomorrow`, `tmr`,
    /// `tmrw`, a weekday spelled out, `next` and `this`, a month (which the grammar still
    /// holds to a day after it), `in` (an offset) and a number that reads as a day or a time
    /// (``numberOpensAPhrase(_:at:in:allowingSlash:)``). What is left out is what a title
    /// opens with: `tom` and `tod` (names), `sat`, `sun` and `wed` (`sat exam prep`), `noon`
    /// and `midnight` (`midnight snack`), slashes (`1/2 cup flour`), `5 a day`, `1:1 with sam`
    /// and a bare number after a preposition (`before 5 things`).
    private func opensALine(_ tokens: [Token], in input: String) -> Bool {
        guard let first = tokens.first else { return false }
        if isPreposition(first) {
            // `before 5 things`, `due 2 reviews`: a number after it must still read as a day
            // or a time, though a slash may then say a day, as in `on 23/9`.
            guard tokens.count > 1, tokens[1].integer != nil else { return true }
            return numberOpensAPhrase(tokens, at: 1, in: input, allowingSlash: true)
        }
        if let word = first.word {
            // A weekday spelled out ends in `day`; its abbreviations are what titles open with.
            return ["today", "tonight", "tomorrow", "tmr", "tmrw", "next", "this", "in"].contains(word)
                || (Self.weekday(for: word) != nil && word.hasSuffix("day"))
                || Self.month(for: word) != nil
        }
        return numberOpensAPhrase(tokens, at: 0, in: input, allowingSlash: false)
    }

    /// Whether the number at `index` reads as a day or a time at the start of a line: a
    /// month, an ordinal, `am` or `pm` follows it, or a colon and two digits, or with
    /// `allowingSlash` a slash.
    private func numberOpensAPhrase(_ tokens: [Token], at index: Int, in input: String, allowingSlash: Bool) -> Bool {
        guard tokens[index].integer != nil, index + 1 < tokens.count else { return false }
        let next = tokens[index + 1]
        if next.symbol == ":" {
            guard index + 2 < tokens.count, tokens[index + 2].integer != nil else { return false }
            return input[tokens[index + 2].range].count == 2
        }
        if next.symbol == "/" { return allowingSlash }
        guard let word = next.word else { return false }
        return Self.month(for: word) != nil || Self.isOrdinalSuffix(word) || word == "am" || word == "pm"
    }

    /// Whether the text after `index` sets a leading phrase apart from its title: a space,
    /// or a `,` `;` `:` or `-` and then a space.
    private func standsApart(_ input: String, from index: String.Index) -> Bool {
        guard index < input.endIndex else { return false }
        let next = input[index]
        if next.isWhitespace { return true }
        guard Self.titleTrailers.contains(next) else { return false }
        let after = input.index(after: index)
        return after < input.endIndex && input[after].isWhitespace
    }

    /// `PREP? DATE PREP? TIME?` or `PREP? TIME`, consuming every token from `start`. The
    /// leading preposition decides whether it names a deadline, and `before` moves it to
    /// the day before.
    private func matchPhrase(_ tokens: [Token], from start: Int, now: Date, standalone: Bool = false) -> Phrase? {
        guard var phrase = matchUnkindedPhrase(tokens, from: start, now: now, standalone: standalone) else { return nil }
        phrase.isDeadline = start < tokens.count && isDeadlinePreposition(tokens[start])
        if start < tokens.count, tokens[start].word == "before" {
            phrase.date = dayBefore(phrase.date, hasTime: phrase.hasTime, now: now)
        }
        return phrase
    }

    /// The deadline `before` names: the last day before the day it says, so
    /// `before thursday` is due Wednesday and `before oct 15` is due 14 October. Never
    /// earlier than today, so `before today` and `before tomorrow` are both due today
    /// rather than missed already. A phrase with a time keeps it as the deadline's time,
    /// since the time already says when: `before 5pm` is due at 5 PM today, and
    /// `before friday 3pm` at 3 PM on Friday.
    private func dayBefore(_ date: Date, hasTime: Bool, now: Date) -> Date {
        guard !hasTime else { return date }
        return max(calendar.startOfDay(for: now), adding(days: -1, to: calendar.startOfDay(for: date)))
    }

    private func matchUnkindedPhrase(_ tokens: [Token], from start: Int, now: Date, standalone: Bool) -> Phrase? {
        var index = start
        var sawPreposition = false
        if index < tokens.count, isPreposition(tokens[index]) {
            sawPreposition = true
            index += 1
        }
        guard index < tokens.count else { return nil }

        if let day = matchDay(tokens, at: index, now: now) {
            switch day.kind {
            case .instant(let date):
                // "in 30 min" already names an instant; a trailing time would contradict it.
                guard day.end == tokens.count else { return nil }
                return Phrase(date: date, hasTime: true)

            case .day(let start, let defaultTime, let eveningBias):
                var cursor = day.end
                var timePreposition = false
                if cursor < tokens.count, isPreposition(tokens[cursor]) {
                    timePreposition = true
                    cursor += 1
                }
                // A dangling preposition is consumed: `see her friday at` keeps a stable
                // preview while the hour is still being typed.
                if cursor == tokens.count {
                    return resolve(day: start, time: defaultTime)
                }
                guard let time = matchTime(
                    tokens,
                    at: cursor,
                    allowBareInteger: timePreposition,
                    allowVagueNamedTime: true,
                    eveningBias: eveningBias
                ), time.end == tokens.count else { return nil }
                return resolve(day: start, time: time.value)
            }
        }

        // `this evening`, `this afternoon`: a qualifier the grammar only spells for weekdays.
        var cursor = index
        var sawQualifier = false
        if tokens[cursor].word == "this",
           cursor + 1 < tokens.count,
           let word = tokens[cursor + 1].word,
           TimeOfDay.named(word) != nil {
            sawQualifier = true
            cursor += 1
        }
        guard let time = matchTime(
            tokens,
            at: cursor,
            allowBareInteger: sawPreposition,
            allowVagueNamedTime: standalone || sawPreposition || sawQualifier,
            eveningBias: false
        ), time.end == tokens.count else { return nil }
        return resolve(day: calendar.startOfDay(for: now), time: time.value)
    }

    private func resolve(day: Date, time: TimeOfDay?) -> Phrase {
        guard let time else { return Phrase(date: day, hasTime: false) }
        // A wall-clock time a spring-forward skips degrades to an all-day task rather
        // than throwing the whole phrase back into the title.
        guard let dated = time.applied(to: day, calendar: calendar) else {
            return Phrase(date: day, hasTime: false)
        }
        return Phrase(date: dated, hasTime: true)
    }

    // MARK: - Date part

    private enum DayKind {
        /// A calendar day at its start, an optional default time of day the word implies,
        /// and whether a bare hour in that context should be read as the evening.
        case day(Date, TimeOfDay?, Bool)
        /// An exact instant, from a minute or hour offset.
        case instant(Date)
    }

    private struct DayMatch {
        var kind: DayKind
        var end: Int
    }

    private func matchDay(_ tokens: [Token], at index: Int, now: Date) -> DayMatch? {
        guard index < tokens.count else { return nil }
        let today = calendar.startOfDay(for: now)

        if let word = tokens[index].word {
            switch word {
            case "today", "tod":
                return DayMatch(kind: .day(today, nil, false), end: index + 1)
            case "tonight":
                return DayMatch(kind: .day(today, .tonight, true), end: index + 1)
            case "tomorrow", "tmr", "tmrw", "tom":
                return DayMatch(kind: .day(adding(days: 1, to: today), nil, false), end: index + 1)
            default:
                break
            }

            if word == "next" || word == "this", index + 1 < tokens.count, let second = tokens[index + 1].word {
                if second == "week", word == "next" {
                    return DayMatch(kind: .day(nextWeek(from: now), nil, false), end: index + 2)
                }
                if second == "weekend" {
                    let saturday = thisWeekend(from: now)
                    let day = word == "next" ? adding(days: 7, to: saturday) : saturday
                    return DayMatch(kind: .day(day, nil, false), end: index + 2)
                }
                if let weekday = Self.weekday(for: second) {
                    let day = word == "next"
                        ? weekdayOfNextWeek(weekday, now: now)
                        : next(weekday: weekday, after: now, includingToday: true)
                    return DayMatch(kind: .day(day, nil, false), end: index + 2)
                }
            }

            if let weekday = Self.weekday(for: word) {
                let day = next(weekday: weekday, after: now, includingToday: false)
                return DayMatch(kind: .day(day, nil, false), end: index + 1)
            }

            if let month = Self.month(for: word), index + 1 < tokens.count, let dayOfMonth = tokens[index + 1].integer {
                var end = index + 2
                if end < tokens.count, let suffix = tokens[end].word, Self.isOrdinalSuffix(suffix) {
                    end += 1
                }
                if let year = year(in: tokens, at: end) {
                    guard let day = date(month: month, day: dayOfMonth, year: year.value) else { return nil }
                    return DayMatch(kind: .day(day, nil, false), end: year.end)
                }
                guard let day = date(month: month, day: dayOfMonth, onOrAfter: now) else { return nil }
                return DayMatch(kind: .day(day, nil, false), end: end)
            }

            if word == "in",
               index + 2 < tokens.count,
               let amount = tokens[index + 1].integer,
               let unit = tokens[index + 2].word,
               let component = Self.unit(for: unit) {
                return offset(amount: amount, component: component, now: now, end: index + 3)
            }

            return nil
        }

        if let dayOfMonth = tokens[index].integer {
            var cursor = index + 1
            if cursor < tokens.count, let suffix = tokens[cursor].word, Self.isOrdinalSuffix(suffix) {
                cursor += 1
            }
            if cursor < tokens.count, let word = tokens[cursor].word, let month = Self.month(for: word) {
                if let year = year(in: tokens, at: cursor + 1) {
                    guard let day = date(month: month, day: dayOfMonth, year: year.value) else { return nil }
                    return DayMatch(kind: .day(day, nil, false), end: year.end)
                }
                guard let day = date(month: month, day: dayOfMonth, onOrAfter: now) else { return nil }
                return DayMatch(kind: .day(day, nil, false), end: cursor + 1)
            }
            if index + 2 < tokens.count, tokens[index + 1].symbol == "/", let second = tokens[index + 2].integer {
                if index + 4 < tokens.count,
                   tokens[index + 3].symbol == "/",
                   let third = tokens[index + 4].integer,
                   Self.isYear(third) {
                    guard let day = slashDate(first: dayOfMonth, second: second, year: third) else { return nil }
                    return DayMatch(kind: .day(day, nil, false), end: index + 5)
                }
                guard let day = slashDate(first: dayOfMonth, second: second, now: now) else { return nil }
                return DayMatch(kind: .day(day, nil, false), end: index + 3)
            }
        }

        return nil
    }

    private func offset(amount: Int, component: Calendar.Component, now: Date, end: Int) -> DayMatch? {
        guard (0...Self.maximumOffset).contains(amount) else { return nil }
        switch component {
        case .minute, .hour:
            guard let date = calendar.date(byAdding: component, value: amount, to: now) else { return nil }
            return DayMatch(kind: .instant(minuteAligned(date)), end: end)
        default:
            let today = calendar.startOfDay(for: now)
            guard let date = calendar.date(byAdding: component, value: amount, to: today) else { return nil }
            return DayMatch(kind: .day(calendar.startOfDay(for: date), nil, false), end: end)
        }
    }

    // MARK: - Time part

    private struct TimeMatch {
        var value: TimeOfDay
        var end: Int
    }

    private func matchTime(
        _ tokens: [Token],
        at index: Int,
        allowBareInteger: Bool,
        allowVagueNamedTime: Bool,
        eveningBias: Bool
    ) -> TimeMatch? {
        guard index < tokens.count else { return nil }
        if let word = tokens[index].word {
            guard let named = TimeOfDay.named(word) else { return nil }
            // `morning`, `afternoon` and `evening` are ordinary English words. They only
            // name a time when something introduced them, which is what keeps the title
            // of `in the morning` whole. `noon` and `midnight` carry no such risk.
            guard allowVagueNamedTime || !Self.vagueNamedTimes.contains(word) else { return nil }
            return TimeMatch(value: named, end: index + 1)
        }
        guard var hour = tokens[index].integer else { return nil }
        var end = index + 1
        var minute = 0
        var hasMinutes = false

        if end + 1 < tokens.count, tokens[end].symbol == ":", let value = tokens[end + 1].integer {
            guard (0...59).contains(value) else { return nil }
            minute = value
            hasMinutes = true
            end += 2
        }

        var meridiem: Meridiem?
        if end < tokens.count, let word = tokens[end].word, let value = Meridiem(word) {
            meridiem = value
            end += 1
        }

        if let meridiem {
            guard (1...12).contains(hour) else { return nil }
            switch meridiem {
            case .am: if hour == 12 { hour = 0 }
            case .pm: if hour != 12 { hour += 12 }
            }
        } else {
            // The whole point of the rule: a bare integer is only ever a time when a
            // preposition introduced it, or when a colon made it unambiguous.
            guard allowBareInteger || hasMinutes else { return nil }
            guard (0...23).contains(hour) else { return nil }
            let eveningCeiling = eveningBias ? 11 : 7
            if (1...eveningCeiling).contains(hour) { hour += 12 }
        }

        guard let value = TimeOfDay(hour: hour, minute: minute) else { return nil }
        return TimeMatch(value: value, end: end)
    }

    private static let vagueNamedTimes: Set<String> = ["morning", "afternoon", "evening"]

    private enum Meridiem {
        case am
        case pm

        init?(_ word: String) {
            switch word {
            case "am", "a": self = .am
            case "pm", "p": self = .pm
            default: return nil
            }
        }
    }

    // MARK: - Calendar arithmetic

    private static let sunday = 1
    private static let monday = 2
    private static let saturday = 7
    private static let maximumOffset = 9_999
    private static let maximumPhraseTokens = 8
    /// How many years forward a bare month and day may look, so `feb 29` finds a leap year.
    private static let yearSearchSpan = 4

    /// Seconds are noise on a due date: `in 30 min` at 10:00:47 is due at 10:30, flat.
    private func minuteAligned(_ date: Date) -> Date {
        var components = calendar.dateComponents([.era, .year, .month, .day, .hour, .minute], from: date)
        components.second = 0
        components.nanosecond = 0
        return calendar.date(from: components) ?? date
    }

    private func adding(days: Int, to day: Date) -> Date {
        guard let moved = calendar.date(byAdding: .day, value: days, to: day) else { return day }
        return calendar.startOfDay(for: moved)
    }

    /// The next occurrence of a Gregorian `weekday` (Sunday is 1), at the start of its day.
    private func next(weekday: Int, after day: Date, includingToday: Bool) -> Date {
        let start = calendar.startOfDay(for: day)
        let current = calendar.component(.weekday, from: start)
        var delta = (weekday - current + 7) % 7
        if delta == 0, !includingToday { delta = 7 }
        return adding(days: delta, to: start)
    }

    /// `next thu` means the Thursday of the week that starts on the coming Monday, so it
    /// agrees with the `N` shortcut: `next monday` and "next week" are the same day.
    private func weekdayOfNextWeek(_ weekday: Int, now: Date) -> Date {
        let monday = nextWeek(from: now)
        let offset = (weekday - Self.monday + 7) % 7
        return adding(days: offset, to: monday)
    }

    /// A month and day in the soonest year that has not already gone by.
    private func date(month: Int, day: Int, onOrAfter now: Date) -> Date? {
        let today = calendar.startOfDay(for: now)
        let thisYear = calendar.component(.year, from: today)
        // The span reaches four years out so `feb 29` finds its leap year.
        for year in thisYear...(thisYear + Self.yearSearchSpan) {
            guard let candidate = date(month: month, day: day, year: year) else { continue }
            if candidate >= today { return candidate }
        }
        return nil
    }

    /// An exact calendar day, or `nil` when the components name no such day.
    private func date(month: Int, day: Int, year: Int) -> Date? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard let candidate = calendar.date(from: components) else { return nil }
        let resolved = calendar.dateComponents([.month, .day], from: candidate)
        // `Calendar` rolls 31 February into March; only an exact match counts.
        guard resolved.month == month, resolved.day == day else { return nil }
        return calendar.startOfDay(for: candidate)
    }

    /// `23/9` is unambiguous, `3/4` is not: the calendar's locale breaks the tie.
    private func monthAndDay(first: Int, second: Int) -> (month: Int, day: Int)? {
        switch (first > 12, second > 12) {
        case (true, true): return nil
        case (true, false): return (month: second, day: first)
        case (false, true): return (month: first, day: second)
        case (false, false): return prefersMonthFirst ? (month: first, day: second) : (month: second, day: first)
        }
    }

    private func slashDate(first: Int, second: Int, now: Date) -> Date? {
        guard let parts = monthAndDay(first: first, second: second) else { return nil }
        return date(month: parts.month, day: parts.day, onOrAfter: now)
    }

    private func slashDate(first: Int, second: Int, year: Int) -> Date? {
        guard let parts = monthAndDay(first: first, second: second) else { return nil }
        return date(month: parts.month, day: parts.day, year: year)
    }

    /// An explicit four-digit year, optionally introduced by a comma: `Dec 25, 2027`.
    private func year(in tokens: [Token], at index: Int) -> (value: Int, end: Int)? {
        var cursor = index
        if cursor < tokens.count, tokens[cursor].symbol == "," { cursor += 1 }
        guard cursor < tokens.count, let value = tokens[cursor].integer, Self.isYear(value) else { return nil }
        return (value: value, end: cursor + 1)
    }

    private static func isYear(_ value: Int) -> Bool {
        (1_900...2_999).contains(value)
    }

    /// Whether `3/4` is March 4th or the 3rd of April, decided by the calendar's locale.
    /// Only consulted on the slash path, so the formatter lookup never costs a keystroke.
    private var prefersMonthFirst: Bool {
        let locale = calendar.locale ?? Locale(identifier: "en_US_POSIX")
        guard let template = DateFormatter.dateFormat(fromTemplate: "Md", options: 0, locale: locale) else {
            return true
        }
        for character in template {
            if character == "M" { return true }
            if character == "d" { return false }
        }
        return true
    }

    // MARK: - Vocabulary

    private func isDatePhraseFragment(_ token: Token) -> Bool {
        if token.integer != nil || isPreposition(token) { return true }
        if let symbol = token.symbol {
            return Self.numericGlue.contains(symbol) || symbol == ","
        }
        guard let word = token.word else { return false }
        if Self.weekday(for: word) != nil || Self.month(for: word) != nil
            || Self.isOrdinalSuffix(word) || Self.unit(for: word) != nil
            || Meridiem(word) != nil || TimeOfDay.named(word) != nil { return true }
        return ["next", "this", "in", "weekend", "today", "tod", "tonight", "tomorrow", "tmr", "tmrw", "tom"].contains(word)
    }

    /// `by`, `due` and `before` introduce a deadline.
    private func isDeadlinePreposition(_ token: Token) -> Bool {
        switch token.word {
        case "by", "due", "before": true
        default: false
        }
    }

    private func isPreposition(_ token: Token) -> Bool {
        if let symbol = token.symbol { return symbol == "@" }
        guard let word = token.word else { return false }
        switch word {
        case "by", "on", "at", "due", "before": return true
        default: return false
        }
    }

    private static func weekday(for word: String) -> Int? {
        switch word {
        case "sun", "sunday": return 1
        case "mon", "monday": return 2
        case "tue", "tues", "tuesday": return 3
        case "wed", "weds", "wednesday": return 4
        case "thu", "thur", "thurs", "thursday": return 5
        case "fri", "friday": return 6
        case "sat", "saturday": return 7
        default: return nil
        }
    }

    private static func month(for word: String) -> Int? {
        switch word {
        case "jan", "january": return 1
        case "feb", "february": return 2
        case "mar", "march": return 3
        case "apr", "april": return 4
        case "may": return 5
        case "jun", "june": return 6
        case "jul", "july": return 7
        case "aug", "august": return 8
        case "sep", "sept", "september": return 9
        case "oct", "october": return 10
        case "nov", "november": return 11
        case "dec", "december": return 12
        default: return nil
        }
    }

    private static func isOrdinalSuffix(_ word: String) -> Bool {
        switch word {
        case "st", "nd", "rd", "th": return true
        default: return false
        }
    }

    private static func unit(for word: String) -> Calendar.Component? {
        switch word {
        case "min", "mins", "minute", "minutes": return .minute
        case "h", "hr", "hrs", "hour", "hours": return .hour
        case "d", "day", "days": return .day
        case "w", "wk", "wks", "week", "weeks": return .weekOfYear
        case "mo", "month", "months": return .month
        default: return nil
        }
    }

    /// Trailing punctuation is noise: `taxes oct 15.` still names a date.
    private func trimTrailingNoise(_ tokens: [Token]) -> [Token] {
        var end = tokens.count
        while end > 0, let symbol = tokens[end - 1].symbol, Self.noise.contains(symbol) {
            end -= 1
        }
        return end == tokens.count ? tokens : Array(tokens[0..<end])
    }

    private static let noise: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]"]

    /// Symbols that glue numbers into one run, such as `5/5/5` or `100-200`.
    private static let numericGlue: Set<Character> = ["/", ":", "-", "."]

    // MARK: - Title

    /// The parse of `input` with `match` taken out of it: the title is what comes before a
    /// phrase at the end, or with `leading`, what follows a phrase at the start.
    private func titled(_ input: String, _ match: Match, leading: Bool = false) -> DueDateParse? {
        let title = leading
            ? trimTitle(String(input[match.range.upperBound...]), leading: true)
            : trimTitle(String(input[input.startIndex..<match.range.lowerBound]))
        // Removing the phrase would leave nothing, so the phrase *is* the title.
        guard !title.isEmpty else { return nil }
        guard !Tags.occurrences(in: input).contains(where: { $0.range.overlaps(match.range) }) else { return nil }
        let resolved = ResolvedDate(date: match.date, hasTime: match.hasTime)
        return match.isDeadline
            ? DueDateParse(title: title, deadline: resolved, matchedRange: match.range)
            : DueDateParse(title: title, dueAt: match.date, hasTime: match.hasTime, matchedRange: match.range)
    }

    /// A detector match with the preposition before it taken into the phrase, so
    /// `pay rent by October 1, 2026` leaves `pay rent` and names a deadline, and
    /// `before October 1, 2026` names the day before.
    private func withLeadingPreposition(_ match: Match, in input: String, now: Date) -> Match {
        let before = Tokenizer.tokens(in: String(input[..<match.range.lowerBound]))
        guard let last = before.last, isPreposition(last) else { return match }
        var widened = match
        widened.range = last.range.lowerBound..<match.range.upperBound
        widened.isDeadline = isDeadlinePreposition(last)
        if last.word == "before" { widened.date = dayBefore(match.date, hasTime: match.hasTime, now: now) }
        return widened
    }

    /// `text` without the spaces and the `,` `;` `:` `-` that kept it from its phrase: at its
    /// end, or with `leading` at its start, as in `today: call mom`.
    private func trimTitle(_ text: String, leading: Bool = false) -> String {
        var title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let edge = leading ? title.first : title.last, Self.titleTrailers.contains(edge) {
            if leading { title.removeFirst() } else { title.removeLast() }
            title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return title
    }

    private static let titleTrailers: Set<Character> = [",", ";", ":", "-"]

    // MARK: - NSDataDetector fallback

    /// `NSDataDetector` is immutable and documented as safe for concurrent matching, but
    /// it is not `Sendable`, and building one costs milliseconds, so exactly one is built.
    private struct DetectorBox: @unchecked Sendable {
        let detector: NSDataDetector?

        init() {
            detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
        }
    }

    private static let shared = DetectorBox()

    /// The start of the trailing half of `input`, rounded back to a word boundary.
    /// `NSDataDetector` refuses a date glued to the tail of a word, so the midpoint is
    /// never allowed to fall inside one.
    private func trailingHalfIndex(of input: String) -> String.Index {
        var index = input.index(input.startIndex, offsetBy: input.count / 2)
        while index > input.startIndex, !input[input.index(before: index)].isWhitespace {
            index = input.index(before: index)
        }
        return index
    }

    /// One pass of `NSDataDetector` over `input[searchStart...]`.
    ///
    /// The match must sit at the end of the string (trailing punctuation aside) and must
    /// carry a four-digit year, which is what keeps the loose detector from butchering a
    /// title and keeps its answer independent of the real clock.
    private func detect(
        in input: String,
        from searchStart: String.Index,
        anchoredToStart: Bool,
        now: Date
    ) -> Match? {
        guard let detector = Self.shared.detector else { return nil }
        let haystack = String(input[searchStart...])
        guard haystack.contains(where: { $0.isASCII && $0.isNumber }) else { return nil }

        let text = haystack as NSString
        let results = detector.matches(in: haystack, options: [], range: NSRange(location: 0, length: text.length))
        guard let result = results.last, let detected = result.date else { return nil }
        guard let range = Range(result.range, in: haystack) else { return nil }

        let tail = haystack[range.upperBound...]
        guard tail.allSatisfy({ $0.isWhitespace || Self.noise.contains($0) }) else { return nil }
        if anchoredToStart {
            let head = haystack[..<range.lowerBound]
            guard head.allSatisfy({ $0.isWhitespace }) else { return nil }
        }

        let matched = String(haystack[range])
        guard hasFourDigitYear(matched) else { return nil }

        let hasTime = namesATime(matched)
        guard let date = rebuild(detected, timeZone: result.timeZone, hasTime: hasTime) else { return nil }

        let lower = input.index(searchStart, offsetBy: haystack.distance(from: haystack.startIndex, to: range.lowerBound))
        let upper = input.index(searchStart, offsetBy: haystack.distance(from: haystack.startIndex, to: range.upperBound))
        return Match(range: lower..<upper, date: date, hasTime: hasTime)
    }

    /// `NSDataDetector` answers in the system timezone; the wall-clock reading is lifted
    /// out of it and re-anchored in the injected calendar so the result never depends on
    /// where the machine running the tests happens to be.
    private func rebuild(_ detected: Date, timeZone: TimeZone?, hasTime: Bool) -> Date? {
        var source = calendar
        source.timeZone = timeZone ?? TimeZone.current
        let read = source.dateComponents([.year, .month, .day, .hour, .minute], from: detected)
        var components = DateComponents()
        components.year = read.year
        components.month = read.month
        components.day = read.day
        if hasTime {
            components.hour = read.hour
            components.minute = read.minute
        }
        guard let date = calendar.date(from: components) else { return nil }
        return hasTime ? date : calendar.startOfDay(for: date)
    }

    private func hasFourDigitYear(_ text: String) -> Bool {
        for token in Tokenizer.tokens(in: text) {
            guard let value = token.integer, (1_000...9_999).contains(value) else { continue }
            if text.distance(from: token.range.lowerBound, to: token.range.upperBound) == 4 { return true }
        }
        return false
    }

    private func namesATime(_ text: String) -> Bool {
        for token in Tokenizer.tokens(in: text) {
            if token.symbol == ":" { return true }
            guard let word = token.word else { continue }
            if Meridiem(word) != nil || TimeOfDay.named(word) != nil { return true }
        }
        return false
    }
}
