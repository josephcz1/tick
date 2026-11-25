import AppKit
import SwiftUI
import TickCore

// MARK: - Date text

/// The one place a resolved date becomes text, shared by the capture chip and the
/// popover's presets so "next week" reads identically in both.
@MainActor
enum InputDateFormatting {
    /// `Today`, `Tomorrow`, a weekday for the next six days, then a date.
    ///
    /// A weekday stops one day short of the seven-day window: the day exactly a week out
    /// shares today's weekday, so on a Saturday "This Weekend · Sat" would mean next
    /// Saturday while reading like today. The list's date column draws the same line.
    static func day(_ date: Date, now: Date, calendar: Calendar) -> String {
        let start = calendar.startOfDay(for: now)
        let target = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: start, to: target).day ?? 0

        switch days {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case 2..<Sectioning.rollingWindowDays:
            return formatter(template: "EEE", calendar: calendar).string(from: date)
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            let template = sameYear ? "dMMM" : "dMMMyyyy"
            return formatter(template: template, calendar: calendar).string(from: date)
        }
    }

    /// What a date preset shows after its name, in the date popover and the row menu: the
    /// day it lands on, so `This Weekend` reads `Sat` and `Next Week` `Mon`, or `nil` when
    /// that day's name is the preset's own, as `Today` and `Tomorrow` always are, which
    /// would only say the same word twice.
    static func presetDetail(for shortcut: DateShortcut, on date: Date?, now: Date, calendar: Calendar) -> String? {
        guard let date else { return nil }
        let day = day(date, now: now, calendar: calendar)
        return day.caseInsensitiveCompare(shortcut.title) == .orderedSame ? nil : day
    }

    /// The day, plus the hour when the phrase named one.
    static func resolved(_ resolved: ResolvedDate, now: Date, calendar: Calendar) -> String {
        let day = day(resolved.date, now: now, calendar: calendar)
        guard resolved.hasTime else { return day }
        let time = formatter(template: "jmm", calendar: calendar).string(from: resolved.date)
        return "\(day), \(time)"
    }

    /// Formatters are built *per calendar*, exactly as ``DateColumn`` builds them.
    ///
    /// The day arithmetic above runs in the injected calendar, so the text has to as
    /// well: a formatter left on the system zone and locale would name a different
    /// weekday and a different hour than the row the task is about to land on. Cached by
    /// template, time zone and locale, because the chip is rebuilt on every keystroke.
    private static var formatters: [String: DateFormatter] = [:]

    private static func formatter(template: String, calendar: Calendar) -> DateFormatter {
        let locale = calendar.locale ?? .autoupdatingCurrent
        let key = "\(template)|\(calendar.timeZone.identifier)|\(locale.identifier)"
        if let cached = formatters[key] { return cached }

        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        formatters[key] = formatter
        return formatter
    }
}

// MARK: - The capture chip

/// What the capture chip says, in its two parts: the place the text lands (`Inbox`, a
/// page's name) and the day or deadline its words name (`Fri`, `due Fri, 3:00 PM`).
///
/// Kept apart so a narrow bar can shorten the place and keep the day whole: the day is
/// what the parse is about, and a page's name is already on screen in its header.
struct CaptureChip: Equatable {
    var place: String?
    var day: String?

    /// `School · due Fri`, `Inbox`, `Fri`.
    var text: String { [place, day].compactMap { $0 }.joined(separator: Self.separator) }

    static let separator = " · "
}

/// A date picked for the capture draft from the chip's date popover, as the popover sets
/// one for a task: the day to do it, a deadline (the popover's field read `by friday`),
/// or No date. It stands in for the date the draft's words name, never for its title.
enum CapturePick: Equatable {
    case day(ResolvedDate)
    case deadline(ResolvedDate)
    case noDate
}

/// Lays out the capture field and its chip on one line: the chip takes its own width up
/// to ``Theme/captureChipMaxFraction`` of the line, and the field always takes the rest,
/// so a long page name never squeezes the field or spills past the border.
struct CaptureLineLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        let ideal = subviews.reduce(0) { $0 + $1.sizeThatFits(.unspecified).width }
        return CGSize(width: proposal.width ?? ideal, height: proposal.height ?? height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let field = subviews.first else { return }
        var fieldWidth = bounds.width
        if subviews.count > 1 {
            let chip = subviews[1]
            let width = Self.chipWidth(ideal: chip.sizeThatFits(.unspecified).width, line: bounds.width)
            chip.place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
                       proposal: ProposedViewSize(width: width, height: nil))
            fieldWidth = max(0, bounds.width - width - spacing)
        }
        field.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                    proposal: ProposedViewSize(width: fieldWidth, height: bounds.height))
    }

    /// The chip's width on a line `line` points wide: its own, up to the cap.
    static func chipWidth(ideal: CGFloat, line: CGFloat) -> CGFloat {
        min(ideal, (line * Theme.captureChipMaxFraction).rounded(.down))
    }
}

// MARK: - The capture bar

/// The capture chip as a button that opens the draft's date popover. It holds its own
/// hover state, so the shade under the pointer goes with the chip when the field empties.
private struct CaptureChipButton: View {
    let controller: AppController
    let chip: CaptureChip

    @State private var isHovered = false

    var body: some View {
        Button { controller.requestCaptureDatePopover() } label: { label }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .onHover { isHovered = $0 }
    }

    private var label: some View {
        HStack(spacing: 0) {
            if let place = chip.place {
                Text(place)
                    .truncationMode(.tail)
            }
            if let day = chip.day {
                Text(chip.place == nil ? day : CaptureChip.separator + day)
                    .layoutPriority(1)
            }
        }
        .font(.system(size: Theme.captureChipFontSize, weight: .medium))
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: Theme.captureChipCornerRadius, style: .continuous)
                // A shade deeper under the pointer or while its popover is open, as a
                // button the user can press.
                .fill(Color.accentColor.opacity(isHovered || controller.isCaptureDatePopoverOpen
                                                ? Theme.captureChipHoverOpacity : Theme.captureChipOpacity))
        )
        .foregroundStyle(Color.accentColor)
        .contentShape(Rectangle())
    }
}

/// The capture bar: the field, with the live parse chip at its trailing edge, and the
/// search field under it while a search is open.
///
/// The parser runs on every keystroke and the chip shows the capture destination *before* the
/// user commits, so a bad parse is visible rather than surprising. `Option-Return`, which
/// adds the text exactly as typed, is listed in the shortcut sheet rather than under the
/// field.
struct CaptureBar: View {
    @Bindable var controller: AppController

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.captureStackSpacing) {
            field
            if controller.isFilterActive { filterField }
        }
        .padding(.horizontal, Theme.capturePaddingX)
        .padding(.vertical, Theme.capturePaddingY)
    }

    // MARK: Field

    /// The sidebar's page name field and the search field each take the keyboard in turn
    /// while the focus machine is capturing; the capture field has it otherwise.
    ///
    /// A popover open, the chip's or a row's, has it instead, and the field takes it back,
    /// the caret after its text, once the popover closes.
    private var isFocused: Bool {
        controller.store.focus == .capturing && !controller.isFilterActive && !controller.isSideFieldActive
            && !controller.isPopoverOpen
    }

    private var field: some View {
        CaptureLineLayout(spacing: 6) {
            CaptureTextField(
                text: $controller.captureText,
                placeholder: placeholder,
                isFirstResponder: isFocused,
                fontSize: Theme.captureFontSize,
                onSubmit: { verbatim in controller.perform(.commitCapture(verbatim: verbatim)) },
                onCancel: { controller.perform(.clearCaptureAndBrowse) },
                onFocus: { controller.perform(.focusCapture) }
            )
            chip
        }
        .animation(.snappy(duration: 0.12), value: currentChip)
        .frame(height: Theme.captureFieldHeight)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: Theme.captureCornerRadius, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.captureCornerRadius, style: .continuous)
                .strokeBorder(
                    isFocused ? Color.accentColor : Color.primary.opacity(Theme.captureBorderOpacity),
                    lineWidth: Theme.captureBorderWidth
                )
        )
        .animation(.snappy(duration: 0.12), value: isFocused)
    }

    /// The Inbox asks for a task and a page names itself; Today and the Study view ask what
    /// needs doing, and the chip says where the words put it.
    private var placeholder: String {
        switch controller.store.destination {
        case .inbox: return "Add a task…"
        case .page(let tag): return "Add to \(controller.store.pageName(tag))…"
        case .today, .study: return "What needs doing?"
        }
    }

    // MARK: Chip

    /// Where the text goes, at the field's trailing edge, so the bar is one line and
    /// nothing sits under the field while it is empty. It keeps its own width up to a cap
    /// (``CaptureLineLayout``); past it a long page name ends in `…` and the day stays
    /// whole, and a long title scrolls under the caret.
    ///
    /// A click on it opens the date popover for the draft, so a date can be picked rather
    /// than typed; the chip then says the picked date (``CapturePick``).
    @ViewBuilder
    private var chip: some View {
        if let chip = currentChip {
            CaptureChipButton(controller: controller, chip: chip)
                .popover(isPresented: isDatePopoverPresented, arrowEdge: .bottom) {
                    DatePopover(controller: controller)
                }
                .transition(.opacity)
                .accessibilityLabel(chip.text)
                .accessibilityHint("Choose a date")
                .accessibilityIdentifier("capture-chip")
                // The whole of a page name the chip had to cut short.
                .help(chip.text)
        }
    }

    /// Open while the controller says so; SwiftUI's report of a click outside or `Esc`
    /// closes it, only while it is still the chip's, never a row's opened since.
    private var isDatePopoverPresented: Binding<Bool> {
        Binding(
            get: { controller.isCaptureDatePopoverOpen },
            set: { presented in
                guard !presented, controller.isCaptureDatePopoverOpen else { return }
                controller.dismissDatePopover()
            }
        )
    }

    /// Where the current text will land, or `nil` while the field is empty.
    ///
    /// Undated text lands in the Inbox or a page, so the chip says which rather than going
    /// blank.
    private var currentChip: CaptureChip? {
        guard !controller.captureText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return controller.captureChip(for: controller.capturePreview)
    }

    // MARK: Filter

    /// `store` is a `let` on the controller, so it needs a hand-written binding.
    private var filterText: Binding<String> {
        Binding(
            get: { controller.store.filterText },
            set: { controller.store.filterText = $0 }
        )
    }

    private var filterField: some View {
        HStack(spacing: 4) {
            CaptureTextField(
                text: filterText,
                placeholder: "Search all tasks",
                isFirstResponder: controller.isFilterActive && controller.store.focus == .capturing && !controller.isSideFieldActive,
                fontSize: Theme.captureFontSize - 1,
                onSubmit: { _ in controller.focusSearchResults() },
                onCancel: { controller.perform(.clearFilter) },
                onFocus: { controller.perform(.beginFilter) }
            )
            clearFilterButton
        }
        .frame(height: Theme.captureFieldHeight - 4)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: Theme.captureCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    /// Clears the search's text, as the first `Esc` does. Shown only while there is text
    /// to clear, which is how a click on a `#tag` label is undone with the mouse.
    @ViewBuilder
    private var clearFilterButton: some View {
        if !controller.store.filterText.isEmpty {
            Button {
                controller.perform(.clearFilter)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: Theme.captureFontSize - 1))
                    .foregroundStyle(.tertiary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Clear the search")
            .accessibilityLabel("Clear the search")
        }
    }
}

extension NSTextField {
    /// `true` when this field's editor is the window's first responder.
    ///
    /// A focused `NSTextField` is not itself the first responder: its field editor, an
    /// `NSTextView` shared by the window, is.
    fileprivate func holdsKeyboard(in window: NSWindow) -> Bool {
        guard let editor = currentEditor() else { return false }
        return window.firstResponder === editor
    }

    /// Takes the keyboard and leaves the caret *after* the existing text.
    ///
    /// `makeFirstResponder` installs the field editor with the whole string selected,
    /// which is right when a user tabs into a field and wrong when the field was just
    /// seeded programmatically: the next keystroke replaces the seed instead of
    /// extending it.
    ///
    /// That is the whole of the lost-first-letter bug. Typing from the list routes the
    /// triggering letter through ``AppAction/typeIntoCapture``, which appends it to
    /// `captureText` and moves focus here. The letter arrived and the field did hold the
    /// keyboard, but it arrived *selected*, so `zebra task` was committed as `ebra task`.
    ///
    /// Collapsing the selection is deliberately the entire fix. Nothing about who owns
    /// first-responder state changes, because that part was never broken.
    @discardableResult
    fileprivate func takeKeyboard(in window: NSWindow) -> Bool {
        guard window.makeFirstResponder(self) else { return false }
        // NSRange counts UTF-16 units, which is what the field editor indexes by.
        currentEditor()?.selectedRange = NSRange(location: (stringValue as NSString).length, length: 0)
        return true
    }
}

// MARK: - The field itself

/// An `NSTextField` rather than a SwiftUI `TextField`.
///
/// SwiftUI's `onSubmit` cannot tell `Return` from `Option-Return`, and the two mean
/// different things here. A field editor routes them as `insertNewline:` and
/// `insertNewlineIgnoringFieldEditor:`, and `Esc` as `cancelOperation:`, so an AppKit
/// field gives the exact three-way split the spec asks for with no guessing.
struct CaptureTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String

    /// Driven by the focus machine, never by the field itself.
    let isFirstResponder: Bool

    let fontSize: CGFloat

    /// `verbatim` is `true` for `Option-Return`.
    let onSubmit: (Bool) -> Void
    let onCancel: () -> Void
    let onFocus: () -> Void

    /// `Up` / `Down` inside a single-line field, passed as -1 / +1.
    ///
    /// Return `true` to take the key, which is how the date popover walks from its text
    /// field into the month grid. The default declines, so the capture bar is unaffected.
    var onVerticalMove: (Int) -> Bool = { _ in false }

    /// `Shift-Up` / `Shift-Down`, passed as -1 / +1, as the session editor's time fields
    /// take them for a bigger step. Return `true` to take the key; the default declines,
    /// so the text's selection grows as in any field.
    var onShiftedVerticalMove: (Int) -> Bool = { _ in false }

    /// The field gave up the keyboard, as when a click or `Tab` moves it on: the session
    /// editor's time fields keep what was typed then. The default does nothing.
    var onEndEditing: () -> Void = {}

    /// `Tab`, or `Shift-Tab` with `true`. Return `true` to take the key, as the date
    /// popover does to jump to its next or previous part. The default declines.
    var onTab: (_ backward: Bool) -> Bool = { _ in false }

    /// How the text sits in the field: leading, or centred as in the quick start card's
    /// length chip.
    var alignment: NSTextAlignment = .natural

    /// Called when a click hands the field the keyboard, before anything is typed, for a
    /// field whose taking the keyboard is itself what moves the focus machine, as the
    /// quick start card's length field. The default does nothing.
    var onTakeKeyboard: (() -> Void)?

    func makeNSView(context: Context) -> NSTextField {
        let field = FirstResponderTextField(string: text)
        field.delegate = context.coordinator
        field.placeholderString = placeholder
        field.font = .systemFont(ofSize: fontSize)
        field.textColor = .labelColor
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.alignment = alignment
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        // A long line scrolls under the caret; without this its first letters, scrolled
        // out, draw past the field's leading edge toward the border (views no longer clip
        // by default on macOS 14).
        field.clipsToBounds = true
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
        }
        field.placeholderString = placeholder
        if field.alignment != alignment { field.alignment = alignment }
        guard let field = field as? FirstResponderTextField else { return }
        field.wantsKeyboard = isFirstResponder
        field.onTakeKeyboard = onTakeKeyboard
        field.claimKeyboard()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    /// Claims the keyboard the moment it joins a window.
    ///
    /// `updateNSView` alone is not enough: on the first layout pass the field has no
    /// window yet, and SwiftUI has no reason to run another pass once it gets one. The
    /// capture bar would then open unfocused, which is the first thing a keyboard-first
    /// app must get right.
    final class FirstResponderTextField: NSTextField {
        var wantsKeyboard = false
        var onTakeKeyboard: (() -> Void)?

        override func becomeFirstResponder() -> Bool {
            let took = super.becomeFirstResponder()
            if took { onTakeKeyboard?() }
            return took
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            claimKeyboard()
        }

        /// The line being typed kept whole, and its caret in view, as the field changes
        /// width under it, as it does with every change to the capture chip. AppKit cuts
        /// the text being typed back to the field's width at each change and lets it out
        /// again only at the next key, so after a fast burst of keys, each changing the
        /// chip, the end of a long line was left hidden behind the chip.
        override func setFrameSize(_ newSize: NSSize) {
            let widthChanged = newSize.width != frame.width
            super.setFrameSize(newSize)
            guard widthChanged, let editor = currentEditor() as? NSTextView else { return }
            editor.sizeToFit()
            editor.scrollRangeToVisible(editor.selectedRange())
        }

        /// Takes the keyboard if the field wants it and does not hold it already.
        ///
        /// In a window not yet on screen, as a popover's while it is being presented, on
        /// the next turn instead: presenting it ends an edit begun now without taking
        /// that edit's field editor away, and the next claim adds a second one under it,
        /// still drawing the placeholder behind what is typed. The class picker showed
        /// `Find a class` under its find text.
        func claimKeyboard() {
            guard let window else { return }
            guard window.isVisible else {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.claimKeyboardIfWanted() }
                }
                return
            }
            claimKeyboardIfWanted()
        }

        private func claimKeyboardIfWanted() {
            guard wantsKeyboard, let window, !holdsKeyboard(in: window) else { return }
            takeKeyboard(in: window)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CaptureTextField

        init(parent: CaptureTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.onFocus()
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            parent.onEndEditing()
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy selector: Selector
        ) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit(false)
                return true
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                // Option-Return: commit the text exactly as typed, with no parsing.
                parent.onSubmit(true)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel()
                return true
            case #selector(NSResponder.moveUp(_:)):
                return parent.onVerticalMove(-1)
            case #selector(NSResponder.moveDown(_:)):
                return parent.onVerticalMove(1)
            case #selector(NSResponder.moveUpAndModifySelection(_:)):
                return parent.onShiftedVerticalMove(-1)
            case #selector(NSResponder.moveDownAndModifySelection(_:)):
                return parent.onShiftedVerticalMove(1)
            case #selector(NSResponder.insertTab(_:)):
                return parent.onTab(false)
            case #selector(NSResponder.insertBacktab(_:)):
                return parent.onTab(true)
            default:
                return false
            }
        }
    }
}
