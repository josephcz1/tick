import AppKit
import SwiftUI
import TickCore

// MARK: - The clock

/// The top of the Study view: one clock, centred and alone above a hairline.
///
/// Ready, it offers the class, a pop-up button that opens the class picker, then the
/// Stopwatch | Timer switch and, for a timer, its length, a stepper whose value can be
/// typed; under them the digits at `0:00:00` or the timer's length, one round Start, and
/// one quiet line of keys. Running, the controls give way to one line of text, the digits
/// count in the accent colour, and the button is a red Stop. When a timer reaches zero the
/// digits read `0:00:00` and the line of keys begins with `Done`, until the next start.
///
/// The controls keep their place under the running line, so the clock is the same height
/// idle and running at any width. Only the digits redraw with the study timer's beat; the
/// rest redraws when what it shows changes.
struct StudyClockView: View {
    let controller: AppController

    var body: some View {
        let _ = RedrawProbe.note("study.card")
        let phase = controller.studyCardPhase
        VStack(spacing: 0) {
            // The running line sits where the controls' last row is, so the digits and the
            // button never move between idle and running.
            ZStack(alignment: .bottom) {
                StudyClockSetup(controller: controller)
                    .opacity(phase == .running ? 0 : 1)
                    .allowsHitTesting(phase != .running)
                    .accessibilityHidden(phase == .running)
                if phase == .running {
                    StudyRunLine(controller: controller)
                }
            }
            StudyDialDigits(controller: controller, phase: phase)
                .padding(.top, Theme.studyClockGap)
            StudyStartStopButton(controller: controller, phase: phase)
                .padding(.top, Theme.studyClockGap)
            StudyClockHint(phase: phase)
                .padding(.top, Theme.studyClockHintGap)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Theme.rowLeadingPadding)
        .padding(.top, Theme.studyClockTopPadding)
        .padding(.bottom, Theme.studyClockBottomPadding)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Theme.separatorColor)
                .frame(height: 1)
                .padding(.horizontal, Theme.rowLeadingPadding)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study-card")
    }
}

// MARK: - The controls

/// The class as a title, then under it the switch and the timer's length.
private struct StudyClockSetup: View {
    @Bindable var controller: AppController

    var body: some View {
        let setup = controller.studyCardSetup
        let store = controller.store
        StudyClockControls {
            StudyClassButton(controller: controller,
                             name: StudyClass.of(setup.pageTag, pages: store.takenPageTags, in: store).name,
                             isNoClass: setup.pageTag == nil)
            HStack(spacing: Theme.studyClockControlSpacing) {
                StudyModeSwitch(controller: controller, mode: setup.mode)
                if setup.mode == .timer {
                    StudyLengthStepper(controller: controller, length: setup.length)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if controller.isStudyLengthRefused {
                Text("Type minutes, such as 50, or 1h 15m, or 1:15.")
                    .font(.system(size: Theme.studyClockHintFontSize))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .offset(y: Theme.studyClockHintFontSize + 4)
                    .accessibilityIdentifier("study-length-refused")
            }
        }
    }
}

/// The class as a title, centred on a row of its own, and under it the switch and the
/// timer's length, centred: a heading over its settings at every width, so the row never
/// crowds a title beside two controls, and the clock keeps one height whichever mode is
/// picked. The class gives way at its end past ``Theme/studyClassButtonMaxWidth`` or the
/// width there is.
private struct StudyClockControls: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = self.sizes(of: subviews, in: proposal.width ?? .infinity)
        let height = sizes.map(\.height).reduce(0, +) + Theme.studyClockControlRowSpacing * CGFloat(max(0, sizes.count - 1))
        return CGSize(width: proposal.width ?? (sizes.map(\.width).max() ?? 0), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = self.sizes(of: subviews, in: bounds.width)
        var y = bounds.minY
        for (subview, size) in zip(subviews, sizes) {
            subview.place(at: CGPoint(x: bounds.minX + ((bounds.width - size.width) / 2).rounded(), y: y),
                          proposal: ProposedViewSize(size))
            y += size.height + Theme.studyClockControlRowSpacing
        }
    }

    private func sizes(of subviews: Subviews, in width: CGFloat) -> [CGSize] {
        subviews.enumerated().map { index, subview in
            let ideal = subview.sizeThatFits(.unspecified)
            guard index == 0 else { return ideal }
            // The class button hugs its name, and gives way at its end past the widest.
            let widest = min(Theme.studyClassButtonMaxWidth, width)
            return ideal.width > widest ? subview.sizeThatFits(ProposedViewSize(width: widest, height: nil)) : ideal
        }
    }
}

/// The class, as a title: its name in 15 pt semibold, giving way at its end, No class in
/// secondary, then a small secondary chevron, with no bezel. A click, or `Cmd-K`, opens
/// the class picker under it.
struct StudyClassButton: View {
    @Bindable var controller: AppController
    let name: String
    /// `true` for No class, whose name is quieter than a page's.
    var isNoClass = false

    var body: some View {
        Button {
            controller.toggleClassPicker()
        } label: {
            HStack(spacing: Theme.studyClassChevronGap) {
                Text(name)
                    .font(.system(size: Theme.studyClassTitleFontSize, weight: .semibold))
                    .foregroundStyle(isNoClass ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: Theme.studyClassChevronSize, weight: .semibold))
                    .foregroundStyle(.secondary)
                    // On the name's x-height, not its baseline.
                    .offset(y: 1)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Theme.studyClassTitlePaddingX)
            .frame(height: Theme.studyClassTitleHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(StudyClassTitleStyle(isOpen: controller.isClassPickerOpen))
        .frame(maxWidth: Theme.studyClassButtonMaxWidth)
        .focusable(false)
        .focusEffectDisabled()
        .help(name + "  (⌘K)")
        .accessibilityLabel("Class")
        .accessibilityValue(name)
        .accessibilityIdentifier("study-class")
        .popover(isPresented: Binding(get: { controller.isClassPickerOpen && controller.studyCardFace.takesChoices },
                                      set: { if !$0 { controller.closeClassPicker() } }),
                 arrowEdge: .bottom) {
            StudyClassPicker(controller: controller)
        }
    }
}

/// The class button's look: no bezel, a faint rounded tint while hovered or while its
/// picker is open, a little more while pressed.
struct StudyClassTitleStyle: ButtonStyle {
    let isOpen: Bool

    func makeBody(configuration: Configuration) -> some View {
        StudyClassTitleBody(configuration: configuration, isOpen: isOpen)
    }

    /// The tint's opacity for a state: pressed, else hovered or open, else none.
    static func tint(isPressed: Bool, isHovering: Bool, isOpen: Bool) -> Double {
        if isPressed { return Theme.studyClassPressedOpacity }
        return isHovering || isOpen ? Theme.studyClassHoverOpacity : 0
    }
}

private struct StudyClassTitleBody: View {
    let configuration: ButtonStyleConfiguration
    let isOpen: Bool

    @State private var isHovering = false

    var body: some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: Theme.studyControlRadius, style: .continuous)
                    .fill(Color.primary.opacity(StudyClassTitleStyle.tint(isPressed: configuration.isPressed,
                                                                         isHovering: isHovering, isOpen: isOpen)))
            )
            .onHover { isHovering = $0 }
    }
}

/// The bezel the class button and the length stepper share: the control colour in a
/// rounded rect with a hairline border and the faintest shadow, as a pop-up button's; its
/// border the accent while it holds the keyboard.
struct StudyControlBezel: View {
    var isFocused = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.studyControlRadius, style: .continuous)
        shape
            .fill(Theme.studyControlFill)
            .shadow(color: .black.opacity(Theme.studyControlShadowOpacity), radius: 0.5, y: 0.5)
            .overlay(shape.strokeBorder(isFocused ? Theme.accent : Theme.studyControlBorder, lineWidth: isFocused ? 1 : 0.5))
    }
}

/// The picker's find field: the text background, so it reads as a field on the popover's
/// own material in light and dark, ringed in the accent colour as it holds the keyboard.
private struct StudyFindFieldBezel: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.studyControlRadius, style: .continuous)
        shape
            .fill(Color(nsColor: .textBackgroundColor))
            .overlay(shape.strokeBorder(Theme.accent, lineWidth: 1))
    }
}

/// Stopwatch | Timer, the system's segmented control.
private struct StudyModeSwitch: View {
    let controller: AppController
    let mode: StudyMode

    var body: some View {
        Picker("Clock", selection: Binding(get: { mode }, set: { controller.pickStudyMode($0) })) {
            Text("Stopwatch").tag(StudyMode.stopwatch)
            Text("Timer").tag(StudyMode.timer)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .focusable(false)
        .accessibilityIdentifier("study-mode")
    }
}

/// The timer's length: `-` and `+` in 5 minute steps either side of the length, which a
/// click turns into a field that takes `50`, `50m`, `1h 15m` or `1:15`, then `Return`
/// starts that timer and `Esc` keeps the length there was.
private struct StudyLengthStepper: View {
    @Bindable var controller: AppController
    let length: TimeInterval

    /// Its whole width: the value between its two ends.
    static let width = Theme.studyLengthValueWidth + 2 * Theme.studyLengthButtonWidth

    var body: some View {
        let isEditing = controller.isEditingStudyLength
        let words = StudyText.minutes(length)
        HStack(spacing: 0) {
            StudyLengthStep(symbol: "minus", label: "5 minutes shorter", enabled: AppController.steppedStudyLength(length, by: -1) != nil) {
                controller.stepStudyLength(by: -1)
            }
            CaptureTextField(
                text: Binding(get: { isEditing ? controller.studyLengthDraft : words },
                              set: { typed in
                                  guard controller.isEditingStudyLength else { return }
                                  controller.studyLengthDraft = typed
                                  controller.studyLengthDraftChanged()
                              }),
                placeholder: words,
                isFirstResponder: isEditing && controller.store.focus == .capturing,
                fontSize: Theme.studyControlFontSize,
                onSubmit: { _ in controller.commitStudyLength(andStart: true) },
                onCancel: { controller.cancelStudyLength() },
                onFocus: {},
                alignment: .center,
                onTakeKeyboard: { controller.beginStudyLength() }
            )
            .frame(width: Theme.studyLengthValueWidth, height: Theme.studyControlFontSize + 4)
            .help("Type a length: 50, 1h 15m or 1:15, then Return")
            .accessibilityLabel("Timer length")
            StudyLengthStep(symbol: "plus", label: "5 minutes longer", enabled: AppController.steppedStudyLength(length, by: 1) != nil) {
                controller.stepStudyLength(by: 1)
            }
        }
        .frame(height: Theme.studyControlHeight)
        .background(StudyControlBezel(isFocused: isEditing))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study-length")
    }
}

/// One of the stepper's ends: a quiet glyph that darkens while hovered. The session
/// editor's time controls share it.
struct StudyLengthStep: View {
    let symbol: String
    let label: String
    let enabled: Bool
    /// The control's height: the clock's, or the session editor's taller one.
    var height: CGFloat = Theme.studyControlHeight
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(!enabled ? AnyShapeStyle(.quaternary) : isHovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(width: Theme.studyLengthButtonWidth, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .focusable(false)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
        .accessibilityLabel(label)
    }
}

/// While a run goes on: its class, then its mode, `Organic Chemistry · 45 min timer`.
private struct StudyRunLine: View {
    let controller: AppController

    var body: some View {
        if let line = controller.studyRunLine {
            HStack(spacing: 0) {
                Text(line.studyClass.name)
                    .font(.system(size: Theme.studyControlFontSize, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(" · " + line.words)
                    .font(.system(size: Theme.studyControlFontSize))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(height: Theme.studyControlHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.studyClass.name + ", " + line.words)
            .accessibilityIdentifier("study-run")
        }
    }
}

// MARK: - The digits, the button and the keys

/// The large digits. Only these redraw with the beat, while a session runs.
private struct StudyDialDigits: View {
    let controller: AppController
    let phase: StudyCardFace.Phase

    var body: some View {
        // Only a running session's beat redraws the digits.
        let _ = phase == .running ? controller.studyTicker.beat : 0
        let _ = RedrawProbe.note("study.card-dial")
        let face = controller.studyCardFace
        Text(face.digits)
            .font(.system(size: Theme.studyDialFontSize, weight: .light))
            .monospacedDigit()
            .foregroundStyle(Self.style(phase))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .accessibilityLabel(Self.spoken(face, controller: controller))
            .accessibilityIdentifier("study-dial")
    }

    /// Running, the timer's accent, as everywhere a running timer shows; at `Done`,
    /// secondary; ready, the text's own colour.
    static func style(_ phase: StudyCardFace.Phase) -> AnyShapeStyle {
        switch phase {
        case .running: AnyShapeStyle(Theme.accent)
        case .done: AnyShapeStyle(.secondary)
        case .ready: AnyShapeStyle(.primary)
        }
    }

    @MainActor
    static func spoken(_ face: StudyCardFace, controller: AppController) -> String {
        switch face.phase {
        case .done: return "Done"
        case .ready: return face.digits
        case .running:
            guard let run = controller.store.currentStudyRun else { return face.digits }
            if let left = controller.store.timeLeft(in: run) { return SpokenTime.length(left) + " left" }
            return SpokenTime.length(controller.store.timeWorked(in: run))
        }
    }
}

/// The one round button: Start in the accent colour while idle, Stop in red while running.
private struct StudyStartStopButton: View {
    let controller: AppController
    let phase: StudyCardFace.Phase

    var body: some View {
        let isRunning = phase == .running
        Button {
            if isRunning { controller.perform(.stopTimer) } else { controller.pressStudyStart() }
        } label: {
            Text(isRunning ? "Stop" : "Start")
        }
        .buttonStyle(StudyRoundButtonStyle(color: isRunning ? Theme.studyStop : Theme.accent))
        .focusable(false)
        .focusEffectDisabled()
        .disabled(!controller.acceptsInput)
        .help(isRunning ? "Stop  (Return or Space)" : "Start  (Return)")
        .accessibilityIdentifier(isRunning ? "study-stop" : "study-start")
    }
}

/// A filled circle with white words, ringed in its own colour a little out from its edge.
struct StudyRoundButtonStyle: ButtonStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: Theme.studyStartFontSize, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: Theme.studyStartDiameter, height: Theme.studyStartDiameter)
            .background(Circle().fill(color.opacity(configuration.isPressed ? 0.8 : 1)))
            .padding(Theme.studyStartRingGap + Theme.studyStartRingWidth)
            .overlay(Circle().strokeBorder(color, lineWidth: Theme.studyStartRingWidth))
            .contentShape(Circle())
    }
}

/// The line under the button: the keys that start while idle, `Done` first once a timer
/// reached zero, and the keys that stop while running.
struct StudyClockHint: View {
    let phase: StudyCardFace.Phase

    var body: some View {
        Group {
            switch phase {
            case .ready:
                Text(Self.keys)
            case .done:
                Text("Done").fontWeight(.semibold).foregroundStyle(.primary) + Text("  ·  " + Self.keys)
            case .running:
                Text(Self.stopKeys)
            }
        }
        .font(.system(size: Theme.studyClockHintFontSize))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .frame(height: Theme.studyClockHintHeight)
        .accessibilityIdentifier("study-keys")
    }

    static let keys = "Return starts  ·  ⌘K picks a class"
    static let stopKeys = "Return or Space stops"

    /// What the line says for `phase`, as plain text.
    static func text(for phase: StudyCardFace.Phase) -> String {
        switch phase {
        case .ready: keys
        case .done: "Done  ·  " + keys
        case .running: stopKeys
        }
    }
}

// MARK: - The class picker

/// The class picker, in a popover under the class button: a `Find a class` field holding
/// the keyboard, then every class with this week's time on it, the most recently started
/// first and No class last, the class picked now ticked, under no header of its own. Typing filters by any part of a
/// name; `Up` and `Down` move the highlight, `Return` picks it, `Esc` closes, and a click
/// picks a row. A long name gives way at its end.
struct StudyClassPicker: View {
    @Bindable var controller: AppController

    var body: some View {
        StudyClassList(
            query: Binding(get: { controller.classPickerQuery }, set: { controller.typeInClassPicker($0) }),
            matches: controller.classPickerMatches,
            picked: controller.studyCardSetup.pageTag,
            highlight: controller.classPickerHighlight,
            holdsKeyboard: controller.isClassPickerOpen,
            choose: { controller.chooseClass($0) },
            chooseHighlighted: { controller.chooseHighlightedClass() },
            close: { controller.closeClassPicker() },
            moveHighlight: { controller.moveClassPickerHighlight(by: $0) },
            highlightRow: { controller.highlightClassPickerRow($0) })
            .accessibilityIdentifier("study-class-picker")
    }
}

/// The picker's find field and rows, for whoever holds its query and highlight: the
/// clock's class picker, and the session editor's Class.
struct StudyClassList: View {
    @Binding var query: String
    let matches: [StudyClassChoice]
    /// The class picked now, ticked: a page's tag, or `nil` for No class.
    let picked: String?
    let highlight: Int
    /// `true` while the find field should hold the keyboard: while the picker is open.
    let holdsKeyboard: Bool
    let choose: (String?) -> Void
    let chooseHighlighted: () -> Void
    let close: () -> Void
    let moveHighlight: (Int) -> Void
    let highlightRow: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CaptureTextField(
                text: $query,
                placeholder: "Find a class",
                isFirstResponder: holdsKeyboard,
                fontSize: Theme.studyControlFontSize,
                onSubmit: { _ in chooseHighlighted() },
                onCancel: { close() },
                onFocus: {},
                onVerticalMove: { delta in
                    moveHighlight(delta)
                    return true
                }
            )
            .frame(height: Theme.studyControlFontSize + 4)
            .padding(.horizontal, 8)
            .frame(height: Theme.studyPickerRowHeight)
            .background(StudyFindFieldBezel())
            .accessibilityIdentifier("study-class-find")

            Color.clear.frame(height: Theme.studyPickerPadding)

            if matches.isEmpty {
                Text("No class by that name")
                    .font(.system(size: Theme.studyControlFontSize - 1))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .frame(height: Theme.studyPickerRowHeight)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(spacing: 0) {
                            ForEach(Array(matches.enumerated()), id: \.element.id) { index, choice in
                                StudyClassPickerRow(
                                    choice: choice, isPicked: choice.tag == picked, isHighlighted: index == highlight,
                                    action: { choose(choice.tag) },
                                    hover: { highlightRow(index) })
                                .id(choice.id)
                            }
                        }
                    }
                    .scrollIndicators(matches.count > Theme.studyPickerMaxRows ? .automatic : .never)
                    .scrollDisabled(matches.count <= Theme.studyPickerMaxRows)
                    .frame(height: CGFloat(min(matches.count, Theme.studyPickerMaxRows)) * Theme.studyPickerRowHeight)
                    .onAppear { scroll(proxy, to: highlight) }
                    .onChange(of: highlight) { _, next in scroll(proxy, to: next) }
                }
            }
        }
        .padding(Theme.studyPickerPadding)
        .frame(width: Theme.studyPickerWidth)
    }

    private func scroll(_ proxy: ScrollViewProxy, to index: Int) {
        guard matches.indices.contains(index), matches.count > Theme.studyPickerMaxRows else { return }
        proxy.scrollTo(matches[index].id)
    }
}

/// One class in the picker: a tick for the class picked now, its page's dot in its tag's
/// colour, grey for No class, its name, and this week's time on it, highlighted in the
/// accent colour as a menu's row is. Joseph: "i think I want the color back into the
/// search so it's easier to identify".
struct StudyClassPickerRow: View {
    let choice: StudyClassChoice
    let isPicked: Bool
    let isHighlighted: Bool
    let action: () -> Void
    let hover: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(isHighlighted ? Color.white : Theme.accent)
                    .opacity(isPicked ? 1 : 0)
                    .frame(width: Theme.studyPickerCheckWidth)
                Circle()
                    .fill(Theme.tagColor(slot: choice.colorSlot))
                    .frame(width: Theme.sidebarDotSize, height: Theme.sidebarDotSize)
                    // On the accent's highlight a hairline keeps the dot apart from it.
                    .overlay(Circle().strokeBorder(Color.white.opacity(isHighlighted ? 0.9 : 0), lineWidth: 1))
                    .accessibilityHidden(true)
                Text(choice.name)
                    .font(.system(size: Theme.studyControlFontSize))
                    .foregroundStyle(isHighlighted ? Color.white : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Text(choice.week > 0 ? StudyTime.text(choice.week) : "")
                    .font(.system(size: Theme.studyControlFontSize - 1.5))
                    .monospacedDigit()
                    .foregroundStyle(isHighlighted ? AnyShapeStyle(Color.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .frame(minHeight: Theme.studyPickerRowHeight)
            .background(
                RoundedRectangle(cornerRadius: Theme.studyPickerRowRadius, style: .continuous)
                    .fill(isHighlighted ? Theme.accent : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { if $0 { hover() } }
        .help(choice.name)
        .accessibilityLabel(choice.name + (choice.week > 0 ? ", " + SpokenTime.length(choice.week) + " this week" : ""))
        .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
    }
}
