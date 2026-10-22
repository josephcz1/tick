import SwiftUI
import TickCore

// MARK: - Focus inside the popover

/// Where the keyboard is inside the popover. Arrow keys and `Return` drive all of it.
private enum PopoverFocus: Hashable {
    case preset(Int)
    case field
    case grid(Int)
    case noDate
}

// MARK: - The popover

/// The date popover.
///
/// A Do | Due switch on top, which `Tab` flips: Do sets the day to do the task, Due its
/// deadline. Then four presets, each showing its **resolved** date so "next week" is
/// never a guess; a text field running the same parser as the capture bar; a mini month
/// grid with today outlined and the current value filled; and `No date` or
/// `No deadline` at the bottom.
///
/// The grid is 42 cells built once per displayed month rather than a lazy container, so
/// the whole popover is laid out in one pass and opens inside its 60 ms budget.
struct DatePopover: View {
    let controller: AppController

    @State private var focus: PopoverFocus = .preset(0)
    @State private var phrase: String = ""
    @State private var monthStart: Date

    /// The 42 cells of the displayed month, built once per month.
    @State private var cells: [Date]

    /// Claims the popover window's keyboard so the arrow keys work the moment it opens,
    /// without the user having to click or tab first.
    @FocusState private var hasKeyboard: Bool

    init(controller: AppController) {
        self.controller = controller
        let calendar = controller.store.calendar
        let anchor = controller.datePopoverValue?.date ?? controller.store.now
        let start = MonthGrid.start(ofMonthContaining: anchor, calendar: calendar)
        _monthStart = State(initialValue: start)
        _cells = State(initialValue: MonthGrid.cells(forMonthStarting: start, calendar: calendar))
    }

    private var store: TaskStore { controller.store }
    private var calendar: Calendar { store.calendar }

    private var mode: AppController.DateMode { controller.datePopoverMode }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            modeSwitch
            presets
            Divider()
            field
            monthHeader
            weekdayHeader
            grid
            Divider()
            noDateRow
        }
        .padding(10)
        .frame(width: Theme.popoverWidth)
        .focusable()
        .focusEffectDisabled()
        .focused($hasKeyboard)
        .onKeyPress(phases: .down) { press in handle(press) }
        .onAppear {
            focusCurrentValue()
            hasKeyboard = true
            controller.didPresentDatePopover()
        }
        .onChange(of: focus) { _, next in
            // The text field owns the keyboard only while it is the focused row: it takes
            // it itself, and the popover takes it back when the user leaves the field.
            // Never set to `false` here: SwiftUI carries that out after the field has
            // already taken the keyboard, and would resign the field in the middle of
            // typing.
            if next != .field { hasKeyboard = true }
        }
    }

    // MARK: Do | Due

    private var modeSwitch: some View {
        Picker("Sets", selection: Binding(get: { mode }, set: { switchMode(to: $0) })) {
            Text("Do").tag(AppController.DateMode.doDay)
            Text("Due").tag(AppController.DateMode.deadline)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityIdentifier("date-popover-mode")
    }

    /// The other mode shows the other date, so the grid moves to it and the keyboard with it.
    private func switchMode(to next: AppController.DateMode) {
        controller.setDatePopoverMode(next)
        if let value = controller.datePopoverValue {
            monthStart = MonthGrid.start(ofMonthContaining: value.date, calendar: calendar)
            cells = MonthGrid.cells(forMonthStarting: monthStart, calendar: calendar)
        }
        // Typing in the field, the keyboard stays there: `Return` commits what was typed.
        guard focus != .field else { return }
        focus = .preset(0)
        focusCurrentValue()
    }

    private func toggleMode() {
        switchMode(to: mode == .doDay ? .deadline : .doDay)
    }

    // MARK: Presets

    private static let presetOrder: [DateShortcut] = [.today, .tomorrow, .thisWeekend, .nextWeek]

    private var presets: some View {
        VStack(spacing: 1) {
            ForEach(Self.presetOrder.indices, id: \.self) { index in
                let shortcut = Self.presetOrder[index]
                row(
                    title: shortcut.title,
                    trailing: resolvedText(for: shortcut),
                    isFocused: focus == .preset(index)
                ) {
                    commit(shortcut)
                }
            }
        }
    }

    private func resolvedText(for shortcut: DateShortcut) -> String {
        guard let date = controller.resolvedDate(for: shortcut) else { return "" }
        return InputDateFormatting.day(date, now: store.now, calendar: calendar)
    }

    // MARK: Text field

    private var field: some View {
        VStack(alignment: .leading, spacing: 3) {
            CaptureTextField(
                text: $phrase,
                placeholder: "or type a date",
                isFirstResponder: focus == .field,
                fontSize: Theme.popoverPresetFontSize,
                onSubmit: { _ in commitPhrase() },
                onCancel: { controller.dismissDatePopover() },
                onFocus: { focus = .field },
                onVerticalMove: { delta in
                    focus = delta < 0 ? .preset(Self.presetOrder.count - 1) : .grid(firstSelectableCell)
                    return true
                },
                onTab: {
                    toggleMode()
                    return true
                }
            )
            .frame(height: 22)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: Theme.popoverRowRadius, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.popoverRowRadius, style: .continuous)
                    .strokeBorder(focus == .field ? Color.accentColor : .clear, lineWidth: 1)
            )

            Text(phraseResult.map { result in
                     let day = InputDateFormatting.resolved(result.date, now: store.now, calendar: calendar)
                     return result.isDeadline || mode == .deadline ? "due \(day)" : day
                 }
                 ?? (phrase.isEmpty ? " " : "No date in that"))
                .font(.system(size: Theme.popoverHeaderFontSize))
                .foregroundStyle(
                    phraseResult == nil
                        ? AnyShapeStyle(HierarchicalShapeStyle.tertiary)
                        : AnyShapeStyle(Color.accentColor)
                )
        }
    }

    /// The same parser the capture bar runs, on the popover's own field.
    private var phraseResult: DatePhrase? {
        store.parser.parsePhrase(phrase, now: store.now)
    }

    // MARK: Month grid

    private var monthHeader: some View {
        HStack {
            Button { step(months: -1) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Previous month")
            Spacer()
            Text(MonthGrid.title(of: monthStart, calendar: calendar))
                .font(.system(size: Theme.popoverHeaderFontSize, weight: .semibold))
            Spacer()
            Button { step(months: 1) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Next month")
        }
        .foregroundStyle(.secondary)
    }

    private var weekdayHeader: some View {
        HStack(spacing: 0) {
            let symbols = MonthGrid.weekdaySymbols(calendar: calendar)
            ForEach(symbols.indices, id: \.self) { index in
                Text(symbols[index])
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var grid: some View {
        VStack(spacing: 1) {
            ForEach(0..<MonthGrid.weeks, id: \.self) { week in
                HStack(spacing: 0) {
                    ForEach(0..<MonthGrid.daysPerWeek, id: \.self) { weekday in
                        cell(at: week * MonthGrid.daysPerWeek + weekday)
                    }
                }
            }
        }
    }

    private func cell(at index: Int) -> some View {
        let date = cells[index]
        let inMonth = calendar.isDate(date, equalTo: monthStart, toGranularity: .month)
        let isToday = calendar.isDate(date, inSameDayAs: store.now)
        let isValue = controller.datePopoverValue.map { calendar.isDate($0.date, inSameDayAs: date) } ?? false
        let isFocused = focus == .grid(index)

        return Button {
            commit(ResolvedDate(date: calendar.startOfDay(for: date), hasTime: false))
        } label: {
            Text(MonthGrid.dayNumber(of: date, calendar: calendar))
                .font(.system(size: Theme.popoverCellFontSize))
                .monospacedDigit()
                .foregroundStyle(cellForeground(isValue: isValue, inMonth: inMonth))
                .frame(width: Theme.popoverCellWidth, height: Theme.popoverCellHeight)
                .background(
                    RoundedRectangle(cornerRadius: Theme.popoverRowRadius, style: .continuous)
                        .fill(isValue ? AnyShapeStyle(Color.accentColor)
                              : isFocused ? AnyShapeStyle(Color.accentColor.opacity(Theme.popoverAccentOpacity))
                              : AnyShapeStyle(Color.clear))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.popoverRowRadius, style: .continuous)
                        .strokeBorder(isToday && !isValue ? Color.accentColor : .clear, lineWidth: 1)
                )
                // The seven columns share the popover's width, so the grid spans it as the
                // month header above does; the day's box keeps its size in the middle.
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func cellForeground(isValue: Bool, inMonth: Bool) -> AnyShapeStyle {
        if isValue { return AnyShapeStyle(Color.white) }
        return inMonth
            ? AnyShapeStyle(HierarchicalShapeStyle.primary)
            : AnyShapeStyle(HierarchicalShapeStyle.tertiary)
    }

    // MARK: No date

    private var noDateRow: some View {
        row(title: mode == .deadline ? "No deadline" : "No date", trailing: "", isFocused: focus == .noDate) {
            commit(nil)
        }
    }

    // MARK: Row chrome

    private func row(
        title: String,
        trailing: String,
        isFocused: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: Theme.popoverPresetFontSize))
                Spacer()
                Text(trailing)
                    .font(.system(size: Theme.popoverPresetFontSize))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: Theme.popoverRowRadius, style: .continuous)
                    .fill(isFocused ? Color.accentColor.opacity(Theme.popoverAccentOpacity) : .clear)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: Commit

    private func commit(_ shortcut: DateShortcut) {
        guard let date = controller.resolvedDate(for: shortcut) else {
            commit(nil)
            return
        }
        commit(ResolvedDate(date: date, hasTime: false))
    }

    private func commit(_ resolved: ResolvedDate?) {
        controller.applyPopoverDate(resolved)
    }

    private func commitPhrase() {
        guard let result = phraseResult else { return }
        controller.applyPopoverPhrase(result)
    }

    // MARK: Navigation

    /// The first cell of the displayed month, so `Down` out of the field lands on a real day.
    private var firstSelectableCell: Int {
        cells.firstIndex { calendar.isDate($0, equalTo: monthStart, toGranularity: .month) } ?? 0
    }

    private func focusCurrentValue() {
        guard let value = controller.datePopoverValue else { return }
        guard let index = cells.firstIndex(where: { calendar.isDate($0, inSameDayAs: value.date) }) else { return }
        focus = .grid(index)
    }

    private func step(months: Int) {
        guard let moved = calendar.date(byAdding: .month, value: months, to: monthStart) else { return }
        monthStart = MonthGrid.start(ofMonthContaining: moved, calendar: calendar)
        cells = MonthGrid.cells(forMonthStarting: monthStart, calendar: calendar)
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        // `Tab` and `Shift-Tab` both flip Do and Due: there are only two.
        if press.key == .tab {
            toggleMode()
            return .handled
        }
        guard press.modifiers.isEmpty else { return .ignored }

        switch press.key {
        case .upArrow: move(-1, vertical: true)
        case .downArrow: move(1, vertical: true)
        case .leftArrow: move(-1, vertical: false)
        case .rightArrow: move(1, vertical: false)
        case .return: activate()
        case .tab: toggleMode()
        case .escape: controller.dismissDatePopover()
        default: return .ignored
        }
        return .handled
    }

    private func move(_ delta: Int, vertical: Bool) {
        let lastPreset = Self.presetOrder.count - 1
        switch focus {
        case .preset(let index):
            guard vertical else { return }
            focus = delta < 0
                ? (index > 0 ? .preset(index - 1) : .noDate)
                : (index < lastPreset ? .preset(index + 1) : .field)

        case .field:
            guard vertical else { return }
            focus = delta < 0 ? .preset(lastPreset) : .grid(firstSelectableCell)

        case .grid(let index):
            let stride = vertical ? MonthGrid.daysPerWeek : 1
            let target = index + delta * stride
            if target < 0 {
                focus = .field
            } else if target >= cells.count {
                focus = .noDate
            } else {
                focus = .grid(target)
            }

        case .noDate:
            guard vertical else { return }
            focus = delta < 0 ? .grid(cells.count - 1) : .preset(0)
        }
    }

    private func activate() {
        switch focus {
        case .preset(let index):
            guard Self.presetOrder.indices.contains(index) else { return }
            commit(Self.presetOrder[index])
        case .field:
            commitPhrase()
        case .grid(let index):
            guard cells.indices.contains(index) else { return }
            commit(ResolvedDate(date: calendar.startOfDay(for: cells[index]), hasTime: false))
        case .noDate:
            commit(nil)
        }
    }
}

// MARK: - Grid arithmetic

/// The month grid's pure arithmetic, kept out of the view so it can be tested.
enum MonthGrid {
    static let daysPerWeek = 7
    static let weeks = 6

    /// Always 42: six weeks of seven days, so the grid never changes height and never
    /// has to be rebuilt lazily while the popover is opening.
    static let cellCount = daysPerWeek * weeks

    /// Midnight on the first day of the month containing `date`.
    static func start(ofMonthContaining date: Date, calendar: Calendar) -> Date {
        let components = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: components) ?? calendar.startOfDay(for: date)
    }

    /// The 42 dates of the grid for a month, starting on the calendar's first weekday and
    /// spilling into the neighbouring months at both ends.
    static func cells(forMonthStarting monthStart: Date, calendar: Calendar) -> [Date] {
        let weekday = calendar.component(.weekday, from: monthStart)
        let leading = (weekday - calendar.firstWeekday + daysPerWeek) % daysPerWeek
        guard let first = calendar.date(byAdding: .day, value: -leading, to: monthStart) else {
            return Array(repeating: monthStart, count: cellCount)
        }
        return (0..<cellCount).map { offset in
            calendar.date(byAdding: .day, value: offset, to: first) ?? first
        }
    }

    /// `September 2026`.
    static func title(of monthStart: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = .autoupdatingCurrent
        formatter.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        return formatter.string(from: monthStart)
    }

    /// The one-or-two letter weekday headings, rotated to the calendar's first weekday.
    static func weekdaySymbols(calendar: Calendar) -> [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        guard symbols.count == daysPerWeek else { return symbols }
        let offset = calendar.firstWeekday - 1
        return (0..<daysPerWeek).map { symbols[($0 + offset) % daysPerWeek] }
    }

    /// The day-of-month number as text.
    static func dayNumber(of date: Date, calendar: Calendar) -> String {
        String(calendar.component(.day, from: date))
    }
}
