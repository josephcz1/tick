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
            ZStack(alignment: .topLeading) {
                NotesTextView(text: $controller.notesDraft)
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
        guard textView.string != text else { return }
        textView.string = text
        textView.setFontAndColor()
        textView.detectLinks()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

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
