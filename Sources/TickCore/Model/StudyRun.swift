import Foundation

/// How the study clock counts a run: up from zero, or down from a length.
public enum StudyMode: String, CaseIterable, Hashable, Sendable, Codable {
    /// Counts up, with no end of its own: Stop ends it.
    case stopwatch

    /// Counts down a length of time worked, and ends the run at zero by itself.
    case timer
}

/// What the Study view's quick start card starts: a class, a kind, a mode and, for a
/// timer, a length.
///
/// Remembered on this Mac alone (``SessionState/studySetup``), so opening Study and pressing
/// `Return` starts the last one again. Never synced: the other Mac sees only the sessions a
/// run records.
public struct StudySetup: Hashable, Sendable, Codable {
    /// A page's tag, or `nil` for no class.
    public var pageTag: String?

    public var kind: StudySession.Kind

    public var mode: StudyMode

    /// The timer's length, kept while the stopwatch is picked so it is there when the
    /// timer is picked again.
    public var length: TimeInterval

    public init(pageTag: String? = nil, kind: StudySession.Kind = .study, mode: StudyMode = .stopwatch,
                length: TimeInterval = StudySetup.defaultLength) {
        self.pageTag = pageTag
        self.kind = kind
        self.mode = mode
        self.length = length
    }

    /// The lengths the card offers by name: 25 and 45 minutes, an hour and two.
    public static let lengths: [TimeInterval] = [25 * 60, 45 * 60, 60 * 60, 120 * 60]

    /// The length a timer has before one is picked.
    public static let defaultLength: TimeInterval = 45 * 60

    /// What the card shows before anything was ever started: no class, Study, the
    /// stopwatch, and 45 minutes ready for the timer.
    public static let standard = StudySetup()
}

/// A run of the study clock: from a Start to its Stop, across its breaks, as the card
/// counts it.
///
/// The timer's sessions are still one per stretch, as Pause and Resume make them; the run
/// is what ties a stretch to the ones before it, so the stopwatch shows the run's total
/// across its breaks and a timer counts down only the time worked.
///
/// This Mac's alone, like the break (``SessionState/studyRun``): never synced, so the other
/// Mac sees the sessions as it always has. It holds no time of its own: its total is the
/// length of its sessions, read from the sessions themselves, so an edit, a delete or an
/// undo of one of them is counted at once, and the run can never disagree with them.
public struct StudyRun: Hashable, Sendable, Codable {
    /// The timer's length of time worked, or `nil` for the stopwatch.
    public var countdown: TimeInterval?

    /// Every session the run started, oldest first: one per stretch.
    public var sessionIDs: [UUID]

    /// `true` once a timer reached zero and ended the run by itself. The card says `Done`
    /// until the next start.
    public var isDone: Bool

    public init(countdown: TimeInterval? = nil, sessionIDs: [UUID] = [], isDone: Bool = false) {
        self.countdown = countdown
        self.sessionIDs = sessionIDs
        self.isDone = isDone
    }

    /// `.timer` with a countdown, `.stopwatch` without.
    public var mode: StudyMode { countdown == nil ? .stopwatch : .timer }
}

/// Where one study run's timer steps are filed on the undo stacks: an object of its own,
/// so they can all be taken off together. It holds nothing.
final class StudyRunUndo: Sendable {}

/// A timer that reached zero: what ended, for the sound and the notification.
public struct StudyCountdownDone: Hashable, Sendable {
    /// The timer's length.
    public var length: TimeInterval

    /// The class of the stretch that ended at zero: a page's tag, or `nil`.
    public var pageTag: String?

    public var kind: StudySession.Kind

    /// The instant the timer reached zero, where its last session ends.
    public var at: Date

    public init(length: TimeInterval, pageTag: String?, kind: StudySession.Kind, at: Date) {
        self.length = length
        self.pageTag = pageTag
        self.kind = kind
        self.at = at
    }
}

// MARK: - Lengths as typed

/// A timer's length as the card's own field reads it: `50` or `50m` for minutes, `1h`,
/// `1h 15m` or `1h15m`, and `1:15` for an hour and a quarter.
public enum StudyLength {
    /// The longest length the field takes: a day.
    public static let longest: TimeInterval = 24 * 3_600

    /// The length `text` names, or `nil` when it names none, is none at all, or is longer
    /// than ``longest``. Spaces, case and a trailing `min`, `mins`, `hr` or `hrs` are
    /// forgiven.
    public static func parse(_ text: String) -> TimeInterval? {
        let words = text.lowercased().filter { !$0.isWhitespace }
        guard !words.isEmpty else { return nil }
        let minutes: Int?
        if words.contains(":") {
            minutes = clock(words)
        } else {
            minutes = units(words)
        }
        guard let minutes, minutes > 0 else { return nil }
        let length = TimeInterval(minutes) * 60
        return length <= longest ? length : nil
    }

    /// `1:15` as hours and minutes, the minutes two digits under 60.
    private static func clock(_ text: String) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let hours = number(parts[0]), parts[1].count == 2,
              let minutes = number(parts[1]), minutes < 60 else { return nil }
        return hours * 60 + minutes
    }

    /// `50`, `50m`, `1h`, `1h15m`, `1h15`: hours then minutes, each at most once, and a
    /// bare number after hours read as minutes.
    private static func units(_ text: String) -> Int? {
        var rest = Substring(text)
        var total = 0
        var sawHours = false
        var sawMinutes = false
        while !rest.isEmpty {
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            guard let value = number(digits) else { return nil }
            rest = rest.dropFirst(digits.count)
            let unit = rest.prefix { $0.isLetter }
            rest = rest.dropFirst(unit.count)
            switch unit {
            case "h", "hr", "hrs", "hour", "hours":
                guard !sawHours, !sawMinutes else { return nil }
                sawHours = true
                total += value * 60
            case "m", "min", "mins", "minute", "minutes", "":
                guard !sawMinutes else { return nil }
                sawMinutes = true
                total += value
            default:
                return nil
            }
        }
        return total
    }

    /// A run of ASCII digits as a number, or `nil`; at most four digits, so no length
    /// typed can overflow.
    private static func number(_ digits: Substring) -> Int? {
        guard !digits.isEmpty, digits.count <= 4, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(digits)
    }
}

extension StudyTime {
    /// A run's clock as the card's large digits show it, always hours, minutes and seconds:
    /// `0:00:00`, `0:45:00`, `1:15:30`.
    ///
    /// Whole seconds are counted down, as a stopwatch counts; a countdown passes
    /// `roundingUp`, so it shows `0:45:00` until a whole second has gone and reads
    /// `0:00:00` only at zero.
    public static func dial(_ time: TimeInterval, roundingUp: Bool = false) -> String {
        // Capped far past any real time, so a corrupt start centuries away cannot trap.
        let clamped = min(max(0, time), 1e15)
        let seconds = Int(roundingUp ? clamped.rounded(.up) : clamped.rounded(.down))
        let hours = seconds / 3_600
        let minutes = seconds / 60 % 60
        let rest = seconds % 60
        return String(hours) + (minutes < 10 ? ":0" : ":") + String(minutes) + (rest < 10 ? ":0" : ":") + String(rest)
    }
}
