import SwiftUI
import TickCore

// MARK: - Focus inside the popover

/// Where the keyboard is inside the popover. Arrow keys and `Return` drive all of it.
enum PopoverFocus: Hashable {
    case preset(Int)
    case field
    case grid(Int)
    case noDate

    /// Where `Tab` goes from here, or `Shift-Tab` when `backward`: the next of the
    /// popover's four parts, round in a loop - the presets (from the first), the field,
    /// the grid (on `gridCell`, the day to do it or the month's first day), then No date.
    func tabbed(backward: Bool, gridCell: Int) -> PopoverFocus {
        let grid = PopoverFocus.grid(gridCell)
        switch self {
        case .preset: return backward ? .noDate : .field
        case .field: return backward ? .preset(0) : grid
        case .grid: return backward ? .field : .noDate
        case .noDate: return backward ? grid : .preset(0)
        }
    }
}

// MARK: - The popover

/// The date popover.
///
/// A sentence on top says what the task has (`Do today`, `Due Fri`, `Do Mon · due Fri`,
/// `No date`). Then four presets, each showing its **resolved** date so "next week" is
/// never a guess, and each setting the day to do it; a text field that reads the same
/// words as capture, so `friday` sets the day and `by friday` the deadline; a mini month
/// grid with today outlined and the day to do it filled, which sets the day; and
/// `No date`, which takes away the day and the deadline.
///
/// Arrow keys walk all of it, `Tab` and `Shift-Tab` jump between its four parts,
/// `Return` chooses and `Esc` closes.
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
        let anchor = controller.datePopoverDay?.date ?? controller.store.now
        let start = MonthGrid.start(ofMonthContaining: anchor, calendar: calendar)
        _monthStart = State(initialValue: start)
        _cells = State(initialValue: MonthGrid.cells(forMonthStarting: start, calendar: calendar))
    }

    private var store: TaskStore { controller.store }
    private var calendar: Calendar { store.calendar }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            summary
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

    // MARK: What the task has

    private var summary: some View {
        let task = controller.datePopoverTask
        let text = DateColumn.sentence(day: controller.datePopoverDay, deadline: task?.deadline,
                                       now: store.now, calendar: calendar)
        return Text(text)
            .font(.system(size: Theme.popoverPresetFontSize, weight: .semibold))
            .foregroundStyle(task?.isUndated ?? true ? .secondary : .primary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.top, 2)
            .accessibilityIdentifier("date-popover-summary")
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
                onTab: { backward in
                    tab(backward: backward)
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

            // What `Return` would set, in the words of the sentence on top.
            Text(phraseResult.map { result in
                     DateColumn.sentence(day: result.isDeadline ? nil : result.date,
                                         deadline: result.isDeadline ? result.date : nil,
                                         now: store.now, calendar: calendar)
                 }
                 ?? (phrase.isEmpty ? " " : "No date in that"))
                .font(.system(size: Theme.popoverHeaderFontSize))
                .foregroundStyle(
                    phraseResult == nil
                        ? AnyShapeStyle(HierarchicalShapeStyle.tertiary)
                        : AnyShapeStyle(Color.accentColor)
                )
                // Under the typed text, not the field's box, as the rows' titles are.
                .padding(.horizontal, 6)
        }
    }

    /// The same parser the capture bar runs, on the popover's own field.
    private var phraseResult: DatePhrase? {
        controller.popoverPhrase(for: phrase)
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
        let isValue = controller.datePopoverDay.map { calendar.isDate($0.date, inSameDayAs: date) } ?? false
        let isFocused = focus == .grid(index)

        return Button {
            commit(day: date)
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

    /// Takes away the day and the deadline: what the sentence on top then says.
    private var noDateRow: some View {
        row(title: "No date", trailing: "", isFocused: focus == .noDate) {
            controller.clearPopoverDates()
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

    /// A preset: the day to do it.
    private func commit(_ shortcut: DateShortcut) {
        controller.applyPopoverPreset(shortcut)
    }

    /// A day in the grid: the day to do it, all day.
    private func commit(day: Date) {
        controller.applyPopoverDay(ResolvedDate(date: calendar.startOfDay(for: day), hasTime: false))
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

    /// The grid's cell for the day to do it, when the displayed month shows it.
    private var currentValueCell: Int? {
        guard let value = controller.datePopoverDay else { return nil }
        return cells.firstIndex { calendar.isDate($0, inSameDayAs: value.date) }
    }

    private func focusCurrentValue() {
        guard let index = currentValueCell else { return }
        focus = .grid(index)
    }

    private func step(months: Int) {
        guard let moved = calendar.date(byAdding: .month, value: months, to: monthStart) else { return }
        monthStart = MonthGrid.start(ofMonthContaining: moved, calendar: calendar)
        cells = MonthGrid.cells(forMonthStarting: monthStart, calendar: calendar)
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        if press.key == .tab {
            tab(backward: press.modifiers.contains(.shift))
            return .handled
        }
        guard press.modifiers.isEmpty else { return .ignored }

        switch press.key {
        case .upArrow: move(-1, vertical: true)
        case .downArrow: move(1, vertical: true)
        case .leftArrow: move(-1, vertical: false)
        case .rightArrow: move(1, vertical: false)
        case .return: activate()
        case .escape: controller.dismissDatePopover()
        default: return .ignored
        }
        return .handled
    }

    /// `Tab` jumps to the next of the popover's four parts, `Shift-Tab` to the one before.
    /// See ``PopoverFocus/tabbed(backward:gridCell:)``.
    private func tab(backward: Bool) {
        focus = focus.tabbed(backward: backward, gridCell: currentValueCell ?? firstSelectableCell)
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
            commit(day: cells[index])
        case .noDate:
            controller.clearPopoverDates()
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
