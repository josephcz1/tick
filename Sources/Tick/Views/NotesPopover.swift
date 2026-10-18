import AppKit
import SwiftUI
import TickCore

// MARK: - The popover

/// The notes box: somewhere to keep what a task needs - a link, an email address, a
/// reference number - opened with `Cmd-I`, the row menu, or the row's note icon.
///
/// It edits ``AppController/notesDraft``, and closing it is saving it: `Esc`, a click
/// outside and every other way out go through ``AppController/closeNotes()``. Links and
/// email addresses are detected as they are typed or pasted and open with a click.
struct NotesPopover: View {
    @Bindable var controller: AppController

    private var title: String {
        controller.notesTaskID.flatMap { controller.store.task(id: $0)?.title } ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: Theme.popoverHeaderFontSize, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            StepsChecklist(controller: controller)
            Rectangle()
                .fill(Theme.separatorColor)
                .frame(height: Theme.separatorHeight)
            ZStack(alignment: .topLeading) {
                NotesTextView(
                    text: $controller.notesDraft,
                    onEditingChanged: { editing in if editing { controller.setStepFocus(nil) } },
                    keyboardRequest: controller.notesKeyboardRequest,
                    onMoveUpFromTop: { controller.moveUpFromNotes() }
                )
                if controller.notesDraft.isEmpty {
                    Text("Links, emails, anything this task needs")
                        .font(.system(size: Theme.notesFontSize))
                        .foregroundStyle(.tertiary)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: Theme.notesHeight)
        }
        .padding(Theme.notesPadding)
        .frame(width: Theme.notesWidth)
        .onAppear { controller.didPresentNotes() }
    }
}

// MARK: - Steps

/// The notes box's checklist: one line per step, then Add a step.
///
/// `Return` in a step adds the next step below it; `Backspace` in an empty one deletes
/// it; `Up` and `Down` move between the lines, `Down` from Add a step into the notes; a
/// click on a step's circle or `Command-Return` ticks it. Nothing is written until the
/// box closes. The list grows with its steps up to ``Theme/notesStepsMaxVisible`` lines,
/// then scrolls, with Add a step kept in sight below it.
private struct StepsChecklist: View {
    @Bindable var controller: AppController

    var body: some View {
        let steps = controller.stepDrafts.count
        VStack(alignment: .leading, spacing: 0) {
            if steps > 0 {
                // Only the steps scroll; Add a step stays in sight below them.
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach($controller.stepDrafts) { $draft in
                                stepLine($draft).id(draft.id)
                            }
                        }
                    }
                    .scrollIndicators(steps > Theme.notesStepsMaxVisible ? .automatic : .never)
                    .frame(height: CGFloat(min(steps, Theme.notesStepsMaxVisible)) * Theme.notesStepRowHeight)
                    // The line with the keyboard is always on screen.
                    .onChange(of: controller.stepFocus) { _, focus in
                        if case .step(let line) = focus { proxy.scrollTo(line) }
                    }
                }
            }
            adderLine
        }
        .accessibilityIdentifier("notes-steps")
    }

    private func stepLine(_ draft: Binding<AppController.StepDraft>) -> some View {
        let line = draft.wrappedValue
        return HStack(spacing: Theme.notesStepGap) {
            Button { controller.toggleStepDraft(line.id) } label: { StepCircle(isDone: line.isDone) }
                .buttonStyle(.plain)
                .accessibilityLabel(line.isDone ? "Mark step as not done" : "Mark step as done")
            CaptureTextField(
                text: draft.title,
                placeholder: "Step",
                isFirstResponder: controller.stepFocus == .step(line.id),
                fontSize: Theme.notesFontSize,
                onSubmit: { _ in controller.insertStep(after: line.id) },
                onCancel: { controller.closeNotes() },
                onFocus: { controller.setStepFocus(.step(line.id)) },
                onVerticalMove: { controller.moveStepFocus(from: .step(line.id), by: $0) },
                onDeleteWhenEmpty: {
                    controller.deleteEmptyStep(line.id)
                    return true
                },
                onCommandReturn: {
                    controller.toggleStepDraft(line.id)
                    return true
                },
                onTakeKeyboard: { controller.setStepFocus(.step(line.id)) },
                isDimmed: line.isDone
            )
        }
        .frame(height: Theme.notesStepRowHeight)
    }

    private var adderLine: some View {
        HStack(spacing: Theme.notesStepGap) {
            Image(systemName: "plus")
                .font(.system(size: Theme.notesStepCircleSize - 4, weight: .medium))
                .foregroundStyle(.tertiary)
                .frame(width: Theme.notesStepCircleSize, height: Theme.notesStepCircleSize)
            CaptureTextField(
                text: $controller.newStepText,
                placeholder: "Add a step",
                isFirstResponder: controller.stepFocus == .adder,
                fontSize: Theme.notesFontSize,
                onSubmit: { _ in controller.commitNewStep() },
                onCancel: { controller.closeNotes() },
                onFocus: { controller.setStepFocus(.adder) },
                onVerticalMove: { controller.moveStepFocus(from: .adder, by: $0) },
                onDeleteWhenEmpty: { controller.leaveEmptyAdder() },
                onTakeKeyboard: { controller.setStepFocus(.adder) }
            )
        }
        .frame(height: Theme.notesStepRowHeight)
    }
}

/// A step's circle: the row's checkbox, a size down.
private struct StepCircle: View {
    let isDone: Bool

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(Color.secondary.opacity(0.55), lineWidth: Theme.checkboxStroke)
                .opacity(isDone ? 0 : 1)
            Circle()
                .fill(Theme.accent)
                .opacity(isDone ? 1 : 0)
            Image(systemName: "checkmark")
                .font(.system(size: Theme.notesStepCircleSize * 0.55, weight: .bold))
                .foregroundStyle(.white)
                .opacity(isDone ? 1 : 0)
        }
        .frame(width: Theme.notesStepCircleSize, height: Theme.notesStepCircleSize)
        .contentShape(Circle())
    }
}

// MARK: - The text view

/// A plain-text `NSTextView` that turns web links and email addresses into clickable
/// links.
///
/// SwiftUI's `TextEditor` has no link detection, which is the whole point of the box.
/// Links are found with `NSDataDetector` after every change rather than by the text
/// view's automatic detection, which only runs on some edits and so misses a pasted or
/// reopened link. Link attributes live on the view's own storage; what is saved is the
/// plain string, and pasting always pastes plain text.
struct NotesTextView: NSViewRepresentable {
    @Binding var text: String

    /// `true` for the notes box, which takes the keyboard the moment it opens; `false` for
    /// a box that waits to be clicked, such as a page's.
    var takesKeyboardOnAppear = true

    /// Called when the box takes the keyboard and when it lets go of it.
    var onEditingChanged: (Bool) -> Void = { _ in }

    /// Bumped to hand the box the keyboard once, as `Down` from the last line of the
    /// notes box's checklist does. Asked for, never held, so a click elsewhere wins.
    var keyboardRequest = 0

    /// `Up` on the first line. `nil` leaves `Up` to the text view, as the page's notes do.
    var onMoveUpFromTop: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NotesNSTextView(frame: .zero)
        textView.takesKeyboardOnAppear = takesKeyboardOnAppear
        textView.onFirstResponderChange = onEditingChanged
        textView.delegate = context.coordinator
        // Rich, so detected links can carry a link attribute; `paste(_:)` keeps what the
        // user brings in plain.
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.font = .systemFont(ofSize: Theme.notesFontSize)
        textView.typingAttributes = NotesNSTextView.baseAttributes
        textView.drawsBackground = false
        // The placeholder sits exactly where the first character will.
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.string = text
        textView.setFontAndColor()
        textView.detectLinks()

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = $text
        guard let textView = scrollView.documentView as? NotesNSTextView else { return }
        textView.onFirstResponderChange = onEditingChanged
        textView.onMoveUpFromTop = onMoveUpFromTop
        if keyboardRequest != context.coordinator.keyboardRequest {
            context.coordinator.keyboardRequest = keyboardRequest
            textView.window?.makeFirstResponder(textView)
        }
        guard textView.string != text else { return }
        textView.string = text
        textView.setFontAndColor()
        textView.detectLinks()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var keyboardRequest = 0

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NotesNSTextView else { return }
            if !textView.hasMarkedText() {
                let selection = textView.selectedRanges
                textView.setFontAndColor()
                textView.detectLinks()
                textView.selectedRanges = selection
            }
            text.wrappedValue = textView.string
        }

        /// A click on a link opens it, through the one seam a test can replace.
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
            guard let url else { return false }
            NotesNSTextView.openLink(url)
            return true
        }
    }
}

/// The text view behind ``NotesTextView``.
final class NotesNSTextView: NSTextView {
    /// What a click on a link does. Tests swap it so no browser ever opens.
    @MainActor static var openLink: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// Web links, including bare `docs.google.com/...`, and email addresses as `mailto:`.
    private static let detector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
    )

    /// Whether the view takes the keyboard when it appears. See ``NotesTextView``.
    var takesKeyboardOnAppear = true

    /// See ``NotesTextView/onEditingChanged``. Told on the keyboard itself rather than on
    /// the first change, so the box owns every key, menu equivalents included, from the
    /// click that puts the caret in it.
    var onFirstResponderChange: (Bool) -> Void = { _ in }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        onFirstResponderChange(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        onFirstResponderChange(false)
        return true
    }

    /// Take the keyboard as soon as the popover shows, with the caret after the last
    /// character, so the user can start typing without clicking.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, takesKeyboardOnAppear else { return }
        // As the window becomes key AppKit hands the keyboard to its first key view, which
        // with steps is a line of the checklist; naming this view keeps it here.
        window.initialFirstResponder = self
        window.makeFirstResponder(self)
        setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
    }

    /// The box's one text style, for typed and loaded text alike.
    static let baseAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: Theme.notesFontSize),
        .foregroundColor: NSColor.labelColor,
    ]

    /// Replacing ``string`` wholesale drops the typing attributes, so text set from the
    /// model would otherwise come up in the default 12 pt black.
    func setFontAndColor() {
        guard let storage = textStorage else { return }
        storage.setAttributes(Self.baseAttributes, range: NSRange(location: 0, length: storage.length))
    }

    /// See ``NotesTextView/onMoveUpFromTop``.
    var onMoveUpFromTop: (() -> Void)?

    /// `Up` with the caret on the first line leaves the notes for the checklist above.
    override func moveUp(_ sender: Any?) {
        guard let onMoveUpFromTop, let layout = layoutManager else { return super.moveUp(sender) }
        let length = (string as NSString).length
        guard length > 0 else { return onMoveUpFromTop() }
        let caret = layout.glyphIndexForCharacter(at: min(selectedRange().location, length - 1))
        let first = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let line = layout.lineFragmentRect(forGlyphAt: caret, effectiveRange: nil)
        guard line.minY <= first.minY else { return super.moveUp(sender) }
        onMoveUpFromTop()
    }

    /// `Esc` lets go of the keyboard, which is what saves a box that waits to be clicked.
    override func cancelOperation(_ sender: Any?) {
        guard !takesKeyboardOnAppear else { return super.cancelOperation(sender) }
        window?.makeFirstResponder(nil)
    }

    /// Whatever is on the clipboard arrives as plain text in the box's own font, so a
    /// link copied from a web page is detected like a typed one.
    override func paste(_ sender: Any?) {
        pasteAsPlainText(sender)
    }

    /// Mark every link in the box, and only those. Run after every change, so a link
    /// edited into plain text stops being one.
    func detectLinks() {
        guard let storage = textStorage else { return }
        let whole = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.removeAttribute(.link, range: whole)
        for match in Self.detector?.matches(in: string, range: whole) ?? [] {
            guard let url = match.url else { continue }
            storage.addAttribute(.link, value: url, range: match.range)
        }
        storage.endEditing()
    }
}
