import AppKit
import SwiftUI
import TickCore

// MARK: - Typing a time

/// What the session editor's time fields take: `2:30`, `230`, `2.30`, `14:30`, `1430`, `2`,
/// `2:30pm`, `2:30 p`, `2p`, `noon` or `midnight`. Joseph asked for the times to be "less
/// default" while keeping "the way to accurately put in the right times".
enum SessionTimeText {
    /// The time of day `text` names, on the day holding `near`, or `nil` when it names none.
    ///
    /// An hour from 1 to 12 with no AM or PM is whichever of the two it could be comes
    /// nearer `near` on the clock, so `3` typed over 2:20 PM is 3 PM, and over 2:20 AM is
    /// 3 AM; an hour of 0, or past 12, is the 24 hour clock's.
    static func time(_ text: String, near: Date, calendar: Calendar) -> Date? {
        guard let (hour, minute) = clock(text, near: near, calendar: calendar) else { return nil }
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: calendar.startOfDay(for: near))
    }

    /// The hour, 0 to 23, and the minute `text` names.
    static func clock(_ text: String, near: Date, calendar: Calendar) -> (hour: Int, minute: Int)? {
        var words = text.lowercased().filter { !$0.isWhitespace && $0 != "." }
        if words == "noon" { return (12, 0) }
        if words == "midnight" { return (0, 0) }
        let symbols = formatter(calendar)
        var pm: Bool?
        let meridiems: [(String, Bool)] = [(symbols.amSymbol.lowercased(), false), (symbols.pmSymbol.lowercased(), true),
                                           ("am", false), ("pm", true), ("a", false), ("p", true)]
        for (symbol, isPM) in meridiems where !symbol.isEmpty && words.hasSuffix(symbol) {
            words.removeLast(symbol.count)
            pm = isPM
            break
        }
        let parts = words.split(separator: ":", omittingEmptySubsequences: false)
        let hour: Int
        let minute: Int
        switch parts.count {
        case 1:
            let digits = String(parts[0])
            guard digits.allSatisfy(\.isASCIIDigit), (1...4).contains(digits.count) else { return nil }
            if digits.count <= 2 {
                hour = Int(digits) ?? -1
                minute = 0
            } else {
                hour = Int(digits.dropLast(2)) ?? -1
                minute = Int(digits.suffix(2)) ?? -1
            }
        case 2:
            let (h, m) = (String(parts[0]), String(parts[1]))
            guard h.allSatisfy(\.isASCIIDigit), m.allSatisfy(\.isASCIIDigit), (1...2).contains(h.count), m.count == 2 else { return nil }
            hour = Int(h) ?? -1
            minute = Int(m) ?? -1
        default:
            return nil
        }
        guard (0...59).contains(minute) else { return nil }
        if let pm {
            guard (1...12).contains(hour) else { return nil }
            return (hour % 12 + (pm ? 12 : 0), minute)
        }
        guard (0...23).contains(hour) else { return nil }
        guard (1...12).contains(hour) else { return (hour, minute) }
        // Either half of the day: the one nearer `near` on the clock, round midnight too.
        let now = calendar.dateComponents([.hour, .minute], from: near)
        let at = (now.hour ?? 0) * 60 + (now.minute ?? 0)
        func distance(_ candidate: Int) -> Int {
            let apart = abs(candidate * 60 + minute - at)
            return min(apart, 1_440 - apart)
        }
        let morning = hour % 12
        return distance(morning) <= distance(morning + 12) ? (morning, minute) : (morning + 12, minute)
    }

    private static func formatter(_ calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = calendar.locale ?? .autoupdatingCurrent
        return formatter
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}

// MARK: - A time

/// A time in the session editor: `-` and `+` in 5 minute steps either side of it, as the
/// timer's length is, and between them the time as a field: click it and type `2:30p` or
/// `1430`, `Up` and `Down` a minute, `Shift-Up` and `Shift-Down` a quarter of an hour.
/// What is typed is held in the draft until it is kept: at `Return`, which then saves, at
/// `Tab`, at a step, or as the field gives up the keyboard; Save and the day's controls keep it
/// too (``AppController/keepSessionTyping(_:)``). A time it cannot read beeps and stays, and
/// the keyboard and the time stay with it; `Esc` drops it, and with nothing typed closes the
/// editor.
struct SessionTimeControl: View {
    /// `Start` or `End`, for VoiceOver.
    let label: String
    let time: Date
    let calendar: Calendar
    let holdsKeyboard: Bool
    let takeKeyboard: () -> Void
    /// What is typed and not kept yet, or `nil` while the field shows the time.
    @Binding var typed: String?
    /// Keep what is typed: `true` when it named a time, or nothing was typed; else a beep,
    /// and the text stays to be put right.
    let keep: () -> Bool
    /// A step, in minutes, later or earlier when negative (``SessionTrack/nudged(_:_:by:in:)``).
    let step: (Int) -> Void
    let submit: () -> Void
    let cancel: () -> Void
    /// `Tab`, or `Shift-Tab` with `true`: `true` when the editor moved the keyboard on.
    let tab: (Bool) -> Bool

    var body: some View {
        let shown = StudyText.time(time, calendar: calendar)
        HStack(spacing: 0) {
            StudyLengthStep(symbol: "minus", label: "5 minutes earlier", enabled: true, height: Theme.sessionControlHeight) {
                guard keep() else { return }
                step(-5)
            }
            CaptureTextField(
                text: Binding(get: { typed ?? shown }, set: { typed = $0 == shown ? nil : $0 }),
                placeholder: shown,
                isFirstResponder: holdsKeyboard,
                fontSize: Theme.studyControlFontSize,
                onSubmit: { _ in submit() },
                onCancel: {
                    guard typed == nil else { return typed = nil }
                    cancel()
                },
                onFocus: {},
                onVerticalMove: { delta in
                    guard keep() else { return true }
                    step(-delta)
                    return true
                },
                onShiftedVerticalMove: { delta in
                    guard keep() else { return true }
                    step(-delta * 15)
                    return true
                },
                onEndEditing: { _ = keep() },
                onTab: { backward in
                    guard keep() else { return true }
                    return tab(backward)
                },
                alignment: .center,
                onTakeKeyboard: takeKeyboard
            )
            .frame(width: Theme.sessionTimeValueWidth, height: Theme.studyControlFontSize + 4)
            .accessibilityLabel(label)
            StudyLengthStep(symbol: "plus", label: "5 minutes later", enabled: true, height: Theme.sessionControlHeight) {
                guard keep() else { return }
                step(5)
            }
        }
        .frame(height: Theme.sessionControlHeight)
        .background(StudyControlBezel(isFocused: holdsKeyboard))
        .help("Type a time: 2:30, 230 or 2:30 PM. Up and Down move it a minute.")
        .accessibilityElement(children: .contain)
    }
}

// MARK: - The class

/// The session's class, as the clock's picker shows classes: a control with the class's dot
/// and name, which opens the same picker, a `Find a class` field over every class with its
/// dot and this week's time. A class whose page is gone, while it is the session's, stays
/// first in the list, so changing only the times keeps it.
struct SessionClassButton: View {
    let controller: AppController

    @State private var isOpen = false
    @State private var query = ""
    @State private var highlight = 0
    @State private var choices: [StudyClassChoice] = []

    var body: some View {
        let store = controller.store
        let tag = controller.sessionDraft?.pageTag
        let studyClass = StudyClass.of(tag, pages: store.takenPageTags, in: store)
        Button(action: open) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Theme.tagColor(slot: studyClass.colorSlot))
                    .frame(width: Theme.sidebarDotSize, height: Theme.sidebarDotSize)
                    .accessibilityHidden(true)
                Text(studyClass.name)
                    .font(.system(size: Theme.studyControlFontSize))
                    .foregroundStyle(tag == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Image(systemName: "chevron.down")
                    .font(.system(size: Theme.studyClassChevronSize, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(width: Theme.sessionEditorClassWidth, height: Theme.sessionControlHeight)
            .background(StudyControlBezel(isFocused: isOpen))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityLabel("Class")
        .accessibilityValue(studyClass.name)
        .accessibilityIdentifier("session-editor-class")
        .popover(isPresented: Binding(get: { isOpen }, set: { if !$0 { close() } }), arrowEdge: .bottom) {
            let matches = StudyClassChoice.matching(query, in: choices)
            StudyClassList(
                query: Binding(get: { query }, set: { query = $0; highlight = 0 }),
                matches: matches, picked: tag, highlight: highlight, holdsKeyboard: isOpen,
                choose: choose,
                chooseHighlighted: { if matches.indices.contains(highlight) { choose(matches[highlight].tag) } },
                close: close,
                moveHighlight: { highlight = min(max(0, highlight + $0), max(0, matches.count - 1)) },
                highlightRow: { highlight = $0 })
            .accessibilityIdentifier("session-editor-class-picker")
        }
    }

    private func open() {
        let store = controller.store
        let tag = controller.sessionDraft?.pageTag
        var list = controller.studyClassChoices
        if let tag, !store.takenPageTags.contains(tag) {
            list.insert(StudyClassChoice(tag: tag, name: StudyClass.of(tag, pages: store.takenPageTags, in: store).name, week: 0), at: 0)
        }
        choices = list
        query = ""
        highlight = list.firstIndex { $0.tag == tag } ?? 0
        isOpen = true
    }

    private func choose(_ tag: String?) {
        controller.sessionDraft?.pageTag = tag
        close()
    }

    private func close() {
        isOpen = false
        query = ""
        highlight = 0
    }
}

// MARK: - The day

/// The session's day, as the Study view's day header steps days: `‹ Today  Thu 24 Sep ›`,
/// the arrows a day earlier or later, never past today, and the day itself opening a month
/// to pick from. A time still being typed is kept first, or, unread, keeps the day as it is.
struct SessionDayStepper: View {
    let controller: AppController

    @State private var isPicking = false

    var body: some View {
        let store = controller.store
        let calendar = store.calendar
        let start = controller.sessionDraft?.start ?? store.now
        let words = StudyText.day(start, now: store.now, calendar: calendar)
        let isToday = calendar.startOfDay(for: start) >= calendar.startOfDay(for: store.now)
        HStack(spacing: 1) {
            StudyStepperButton(symbol: "chevron.left", help: "The day before", isEnabled: true) { move(by: -1) }
            Button { isPicking.toggle() } label: {
                HStack(spacing: 6) {
                    Text(words.title)
                        .font(.system(size: Theme.studyControlFontSize, weight: .medium))
                    Text(words.date)
                        .font(.system(size: Theme.studyControlFontSize))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 6)
                .frame(height: Theme.sessionControlHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(StudyClassTitleStyle(isOpen: isPicking))
            .focusEffectDisabled()
            .help("Pick a day")
            .accessibilityLabel("Day")
            .accessibilityValue(words.title + ", " + words.date)
            .accessibilityIdentifier("session-editor-day")
            .popover(isPresented: $isPicking, arrowEdge: .bottom) {
                DatePicker("Day", selection: Binding(get: { controller.sessionDraft?.start ?? start },
                                                     set: { day in
                                                         isPicking = false
                                                         guard controller.keepSessionTyping() else { return }
                                                         controller.sessionDraft?.setDay(day, calendar: calendar)
                                                     }),
                           in: ...store.now, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                    .environment(\.calendar, calendar)
                    .environment(\.timeZone, calendar.timeZone)
                    .padding(Theme.studyPickerPadding * 2)
            }
            StudyStepperButton(symbol: "chevron.right", help: "The day after", isEnabled: !isToday) { move(by: 1) }
        }
    }

    private func move(by days: Int) {
        let calendar = controller.store.calendar
        guard controller.keepSessionTyping(), let start = controller.sessionDraft?.start,
              let day = calendar.date(byAdding: .day, value: days, to: start) else { return }
        controller.sessionDraft?.setDay(day, calendar: calendar)
    }
}
