import AppKit
import SwiftUI
import TickCore

// MARK: - Metrics
//
// These are the capture bar's numbers from the visual spec. `Theme` is owned by the list
// agent; at merge each constant here becomes a `Theme.` reference and this enum goes away.

private enum CaptureMetrics {
    static let fieldRadius: CGFloat = 7
    static let fieldBorder: CGFloat = 1
    static let focusGlow: CGFloat = 3
    static let chipRadius: CGFloat = 5
    static let accentFill: Double = 0.09
    static let borderOpacity: Double = 0.18
    static let horizontalPadding: CGFloat = 12
    static let verticalPadding: CGFloat = 8
    static let fieldHeight: CGFloat = 28
    static let hintSize: CGFloat = 10.5
    static let chipSize: CGFloat = 11
    static let fieldSize: CGFloat = 13
}

// MARK: - Date text

/// The one place a resolved date becomes text, shared by the capture chip and the
/// popover's presets so "next week" reads identically in both.
@MainActor
enum InputDateFormatting {
    private static let weekday: DateFormatter = formatter("EEE")
    private static let dayMonth: DateFormatter = formatter("d MMM")
    private static let dayMonthYear: DateFormatter = formatter("d MMM yyyy")
    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()

    private static func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    /// `Today`, `Tomorrow`, a weekday inside the rolling window, then a date.
    static func day(_ date: Date, now: Date, calendar: Calendar) -> String {
        let start = calendar.startOfDay(for: now)
        let target = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: start, to: target).day ?? 0

        switch days {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case 2...Sectioning.rollingWindowDays: return weekday.string(from: date)
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            return (sameYear ? dayMonth : dayMonthYear).string(from: date)
        }
    }

    /// The day, plus the hour when the phrase named one.
    static func resolved(_ resolved: ResolvedDate, now: Date, calendar: Calendar) -> String {
        let day = day(resolved.date, now: now, calendar: calendar)
        guard resolved.hasTime else { return day }
        return "\(day), \(time.string(from: resolved.date))"
    }
}

// MARK: - The capture bar

/// The capture bar: the field, the live parse chip and the permanent hint line.
///
/// The parser runs on every keystroke and the chip shows the resolved date *before* the
/// user commits, so a bad parse is visible rather than surprising.
struct CaptureBar: View {
    @Bindable var controller: AppController

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            field
            hintRow
            if controller.isFilterActive { filterField }
        }
        .padding(.horizontal, CaptureMetrics.horizontalPadding)
        .padding(.vertical, CaptureMetrics.verticalPadding)
    }

    // MARK: Field

    private var isFocused: Bool {
        controller.store.focus == .capturing && !controller.isFilterActive
    }

    private var field: some View {
        CaptureTextField(
            text: $controller.captureText,
            placeholder: "What needs doing?",
            isFirstResponder: isFocused,
            fontSize: CaptureMetrics.fieldSize,
            onSubmit: { verbatim in controller.perform(.commitCapture(verbatim: verbatim)) },
            onCancel: { controller.perform(.clearCaptureAndBrowse) },
            onFocus: { controller.perform(.focusCapture) }
        )
        .frame(height: CaptureMetrics.fieldHeight)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: CaptureMetrics.fieldRadius, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: CaptureMetrics.fieldRadius, style: .continuous)
                .strokeBorder(
                    isFocused ? Color.accentColor : Color.primary.opacity(CaptureMetrics.borderOpacity),
                    lineWidth: CaptureMetrics.fieldBorder
                )
        )
        .shadow(
            color: isFocused ? Color.accentColor.opacity(0.45) : .clear,
            radius: isFocused ? CaptureMetrics.focusGlow : 0
        )
        .animation(.snappy(duration: 0.12), value: isFocused)
    }

    // MARK: Chip and hint

    /// The hint line is permanent, because `Option-Return` is not discoverable otherwise.
    private var hintRow: some View {
        HStack(spacing: 6) {
            if let chip = chipText {
                Text(chip)
                    .font(.system(size: CaptureMetrics.chipSize, weight: .medium))
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: CaptureMetrics.chipRadius, style: .continuous)
                            .fill(Color.accentColor.opacity(CaptureMetrics.accentFill))
                    )
                    .foregroundStyle(Color.accentColor)
                    .transition(.opacity)
            }
            Text("Return adds · Option-Return adds verbatim")
                .font(.system(size: CaptureMetrics.hintSize))
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        .animation(.snappy(duration: 0.12), value: chipText)
    }

    /// The resolved date of the current parse, or `nil` when nothing matched.
    private var chipText: String? {
        guard let resolved = controller.capturePreview.resolved else { return nil }
        return InputDateFormatting.resolved(
            resolved,
            now: controller.store.now,
            calendar: controller.store.calendar
        )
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
        CaptureTextField(
            text: filterText,
            placeholder: "Filter all sections",
            isFirstResponder: controller.isFilterActive && controller.store.focus == .capturing,
            fontSize: CaptureMetrics.fieldSize - 1,
            onSubmit: { _ in controller.perform(.clearFilter) },
            onCancel: { controller.perform(.clearFilter) },
            onFocus: { controller.perform(.focusCapture) }
        )
        .frame(height: CaptureMetrics.fieldHeight - 4)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: CaptureMetrics.fieldRadius, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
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

    func makeNSView(context: Context) -> NSTextField {
        let field = FirstResponderTextField(string: text)
        field.delegate = context.coordinator
        field.placeholderString = placeholder
        field.font = .systemFont(ofSize: fontSize)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
        }
        field.placeholderString = placeholder
        (field as? FirstResponderTextField)?.wantsKeyboard = isFirstResponder

        guard let window = field.window else { return }
        if isFirstResponder, !field.holdsKeyboard(in: window) {
            window.makeFirstResponder(field)
        }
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

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard wantsKeyboard, let window, !holdsKeyboard(in: window) else { return }
            window.makeFirstResponder(self)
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
            default:
                return false
            }
        }
    }
}
