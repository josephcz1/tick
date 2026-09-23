import Foundation

/// A wall-clock time of day, with no date and no timezone attached.
///
/// The parser produces one of these when the input carried a time; ``applied(to:calendar:)``
/// then grafts it onto a resolved day.
public struct TimeOfDay: Hashable, Comparable, Sendable {
    /// 0...23.
    public let hour: Int

    /// 0...59.
    public let minute: Int

    /// Returns `nil` when `hour` is outside 0...23 or `minute` outside 0...59.
    ///
    /// Failable rather than trapping, because the parser feeds it user input.
    public init?(hour: Int, minute: Int) {
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        self.hour = hour
        self.minute = minute
    }

    /// Non-failable initialiser for compile-time-known values. Values are clamped.
    private init(unchecked hour: Int, _ minute: Int) {
        self.hour = min(max(hour, 0), 23)
        self.minute = min(max(minute, 0), 59)
    }

    /// 12:00, from the word `noon`.
    public static let noon = TimeOfDay(unchecked: 12, 0)

    /// 00:00, from the word `midnight`.
    public static let midnight = TimeOfDay(unchecked: 0, 0)

    /// 09:00, from the word `morning`.
    public static let morning = TimeOfDay(unchecked: 9, 0)

    /// 14:00, from the word `afternoon`.
    public static let afternoon = TimeOfDay(unchecked: 14, 0)

    /// 19:00, from the word `evening`.
    public static let evening = TimeOfDay(unchecked: 19, 0)

    /// 20:00, from the word `tonight`.
    public static let tonight = TimeOfDay(unchecked: 20, 0)

    /// The named time for a `TIME` keyword, or `nil` if the word names no time.
    ///
    /// Recognises `noon`, `midnight`, `morning`, `afternoon`, `evening`, `tonight`.
    /// `word` is matched case-insensitively.
    public static func named(_ word: String) -> TimeOfDay? {
        switch word.lowercased() {
        case "noon": return .noon
        case "midnight": return .midnight
        case "morning": return .morning
        case "afternoon": return .afternoon
        case "evening": return .evening
        case "tonight": return .tonight
        default: return nil
        }
    }

    /// This time of day on the calendar day containing `day`.
    ///
    /// Returns `nil` only when the calendar cannot form the date, which happens for a
    /// wall-clock time that a DST spring-forward skips.
    public func applied(to day: Date, calendar: Calendar) -> Date? {
        var components = calendar.dateComponents([.era, .year, .month, .day], from: day)
        components.hour = hour
        components.minute = minute
        components.second = 0
        components.nanosecond = 0
        guard let date = calendar.date(from: components) else { return nil }
        // `Calendar` silently shifts a wall-clock time a spring-forward skips, so the
        // result is verified rather than trusted.
        let resolved = calendar.dateComponents([.hour, .minute], from: date)
        guard resolved.hour == hour, resolved.minute == minute else { return nil }
        return date
    }

    /// Minutes since midnight, used for ordering.
    public var minutesSinceMidnight: Int { hour * 60 + minute }

    public static func < (lhs: TimeOfDay, rhs: TimeOfDay) -> Bool {
        lhs.minutesSinceMidnight < rhs.minutesSinceMidnight
    }
}
