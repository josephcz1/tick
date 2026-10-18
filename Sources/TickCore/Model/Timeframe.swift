import Foundation

/// A page's rough timeframe: a label to show and the first instant after it. It moves
/// nothing; it says when the page is for.
public struct Timeframe: Hashable, Sendable {
    public var label: String
    public var end: Date

    public init(label: String, end: Date) {
        self.label = label
        self.end = end
    }

    /// The label, with `· ended` once `now` has reached the end: `By December · ended`.
    public func shownLabel(at now: Date) -> String {
        now >= end ? "\(label) · ended" : label
    }
}

/// Reads a timeframe typed into a page's header: `this fall`, `next summer`,
/// `spring 2027`, `winter`, `this year`, `next year`, `2027`, `this month`, `next month`,
/// `by december`, `by dec 2027`.
///
/// Seasons are the northern hemisphere's, by whole months: spring March to May, summer
/// June to August, fall (or autumn) September to November, winter December to February,
/// so a winter spans the turn of a year and is labelled with both (`Winter 2026–27`).
/// `this`, or a season alone, names the season of that name not yet over; `next` names
/// one not yet begun, so in late September next summer is the coming one and next fall the
/// one after this. Anything else is no timeframe.
public struct TimeframeParser: Sendable {
    public let calendar: Calendar

    public init(calendar: Calendar) {
        self.calendar = calendar
    }

    private enum Season: CaseIterable {
        case spring, summer, fall, winter

        init?(_ word: String) {
            switch word {
            case "spring": self = .spring
            case "summer": self = .summer
            case "fall", "autumn": self = .fall
            case "winter": self = .winter
            default: return nil
            }
        }

        /// The month a season starts in.
        var firstMonth: Int {
            switch self {
            case .spring: 3
            case .summer: 6
            case .fall: 9
            case .winter: 12
            }
        }

        var name: String {
            switch self {
            case .spring: "Spring"
            case .summer: "Summer"
            case .fall: "Fall"
            case .winter: "Winter"
            }
        }
    }

    public func parse(_ input: String, now: Date) -> Timeframe? {
        let words = input.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return nil }
        let year = calendar.component(.year, from: now)

        switch words {
        case ["this", "year"]:
            return yearTimeframe(year)
        case ["next", "year"]:
            return yearTimeframe(year + 1)
        case ["this", "month"]:
            return monthTimeframe(containing: now)
        case ["next", "month"]:
            return calendar.date(byAdding: .month, value: 1, to: now).flatMap(monthTimeframe(containing:))
        default:
            break
        }
        if words.count == 1, let explicit = Int(words[0]), (1_000...9_999).contains(explicit) {
            return yearTimeframe(explicit)
        }
        if words.first == "by" {
            return byMonth(Array(words.dropFirst()), now: now)
        }

        // Seasons: `this fall`, `next summer`, `winter`, `spring 2027`.
        var qualifier: String?
        var rest = words[...]
        if let first = rest.first, first == "this" || first == "next" {
            qualifier = first
            rest = rest.dropFirst()
        }
        guard let word = rest.first, let season = Season(word) else { return nil }
        rest = rest.dropFirst()
        if let explicit = rest.first {
            guard qualifier == nil, rest.count == 1, let explicitYear = Int(explicit), (1_000...9_999).contains(explicitYear) else { return nil }
            return seasonTimeframe(season, startingIn: explicitYear)
        }
        guard rest.isEmpty else { return nil }
        // The season of that name not yet over. `next` means one not yet begun: in late
        // September next summer is the coming one, and next fall the one after this.
        guard var start = firstStart(of: season, notOverAt: now) else { return nil }
        if qualifier == "next", start <= now {
            guard let later = calendar.date(byAdding: .year, value: 1, to: start) else { return nil }
            start = later
        }
        return seasonTimeframe(season, startingIn: calendar.component(.year, from: start))
    }

    // MARK: - Pieces

    private func yearTimeframe(_ year: Int) -> Timeframe? {
        date(year + 1, 1, 1).map { Timeframe(label: "\(year)", end: $0) }
    }

    private func monthTimeframe(containing date: Date) -> Timeframe? {
        guard let interval = calendar.dateInterval(of: .month, for: date) else { return nil }
        return Timeframe(label: monthName(of: interval.start, withYear: true), end: interval.end)
    }

    /// `by december`, `by dec 2027`: the end of that month, this year's unless it is over.
    private func byMonth(_ words: [String], now: Date) -> Timeframe? {
        guard let word = words.first, let month = Self.month(for: word), words.count <= 2 else { return nil }
        let thisYear = calendar.component(.year, from: now)
        var year = thisYear
        if words.count == 2 {
            guard let explicit = Int(words[1]), (1_000...9_999).contains(explicit) else { return nil }
            year = explicit
        }
        guard var start = date(year, month, 1) else { return nil }
        if words.count == 1, let end = calendar.date(byAdding: .month, value: 1, to: start), end <= now,
           let next = date(year + 1, month, 1) {
            start = next
        }
        guard let end = calendar.date(byAdding: .month, value: 1, to: start) else { return nil }
        return Timeframe(label: "By " + monthName(of: start, withYear: calendar.component(.year, from: start) != thisYear), end: end)
    }

    private func seasonTimeframe(_ season: Season, startingIn year: Int) -> Timeframe? {
        guard let start = date(year, season.firstMonth, 1),
              let end = calendar.date(byAdding: .month, value: 3, to: start) else { return nil }
        let label = season == .winter ? "Winter \(year)–\(String(format: "%02d", (year + 1) % 100))" : "\(season.name) \(year)"
        return Timeframe(label: label, end: end)
    }

    /// The start of the first `season` that has not ended by `now`.
    private func firstStart(of season: Season, notOverAt now: Date) -> Date? {
        let year = calendar.component(.year, from: now)
        for candidate in (year - 1)...(year + 1) {
            guard let start = date(candidate, season.firstMonth, 1),
                  let end = calendar.date(byAdding: .month, value: 3, to: start) else { continue }
            if end > now { return start }
        }
        return nil
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    private func monthName(of date: Date, withYear: Bool) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = calendar.locale ?? Locale(identifier: "en_US_POSIX")
        formatter.setLocalizedDateFormatFromTemplate(withYear ? "LLLLyyyy" : "LLLL")
        return formatter.string(from: date)
    }

    private static func month(for word: String) -> Int? {
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let prefix = String(word.prefix(3))
        guard word.count >= 3, let index = months.firstIndex(of: prefix) else { return nil }
        let full = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
        guard word.count == 3 || full[index].hasPrefix(word) || (word == "sept" && index == 8) else { return nil }
        return index + 1
    }
}

extension Page {
    /// The page's timeframe, or `nil` when it has none.
    public var timeframe: Timeframe? {
        guard let timeframeLabel, let timeframeEnd else { return nil }
        return Timeframe(label: timeframeLabel, end: timeframeEnd)
    }

    /// `true` for an ideas page, whose undated tasks are ideas rather than to-dos.
    public var isIdeas: Bool { kind == .ideas }
}
