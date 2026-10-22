import AppKit
import SwiftUI
import TickCore

// MARK: - The quick start card

/// The top of the Study view: a classic clock, quick to start.
///
/// Ready, it offers the class (the pages, then No class), and the stopwatch or a timer
/// with its length, each one click, the last ones used picked, so `Return` starts at once.
/// Running, the setup is one line of text that cannot change, the digits count, and Stop
/// waits under them. When a timer reaches zero the card says `Done` at `0:00:00` until the
/// next start.
///
/// Only the digits redraw with the study timer's beat; the rest of the card redraws when
/// what it shows changes.
struct StudyCardView: View {
    let controller: AppController

    var body: some View {
        let _ = RedrawProbe.note("study.card")
        let phase = controller.studyCardPhase
        VStack(alignment: .leading, spacing: Theme.studyCardRowSpacing) {
            if phase == .ready || phase == .done {
                StudyCardChoices(controller: controller)
            } else {
                StudyRunLine(controller: controller)
                    .frame(maxWidth: .infinity)
            }
            StudyCardDial(controller: controller, phase: phase)
                .frame(maxWidth: .infinity)
                .padding(.top, Theme.studyDialTopPadding - Theme.studyCardRowSpacing)
            StudyCardButtons(controller: controller, phase: phase)
                .frame(maxWidth: .infinity)
                .padding(.top, Theme.studyCardButtonTopPadding - Theme.studyCardRowSpacing)
        }
        .padding(Theme.studyCardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.studyCardRadius, style: .continuous)
                .fill(Color.primary.opacity(Theme.studyCardFillOpacity))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.studyCardRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(Theme.studyCardBorderOpacity), lineWidth: 1)
        )
        .padding(.horizontal, Theme.studyCardMargin)
        .padding(.top, Theme.studyCardMargin)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study-card")
    }
}

// MARK: - The choices

/// The setup's two rows of chips: the class, and the mode with a timer's lengths.
private struct StudyCardChoices: View {
    let controller: AppController

    var body: some View {
        let setup = controller.studyCardSetup
        let store = controller.store
        VStack(alignment: .leading, spacing: Theme.studyCardRowSpacing) {
            StudyChipFlow {
                ForEach(controller.studyCardClasses) { page in
                    StudyChip(title: page.displayName, dot: Theme.tagColor(slot: store.tagColors.slot(for: page.tag)),
                              isPicked: setup.pageTag == page.tag) {
                        controller.pickStudyClass(page.tag)
                    }
                }
                StudyChip(title: "No class", dot: Theme.tagColor(slot: nil), isPicked: setup.pageTag == nil) {
                    controller.pickStudyClass(nil)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Class")
            StudyChipFlow(groupGapAfter: 1) {
                StudyChip(title: "Stopwatch", isPicked: setup.mode == .stopwatch) { controller.pickStudyMode(.stopwatch) }
                StudyChip(title: "Timer", isPicked: setup.mode == .timer) { controller.pickStudyMode(.timer) }
                if setup.mode == .timer {
                    ForEach(StudySetup.lengths, id: \.self) { length in
                        StudyChip(title: StudyTime.text(length), isPicked: setup.length == length) {
                            controller.pickStudyLength(length)
                        }
                        .accessibilityLabel(StudyText.minutes(length))
                    }
                    StudyLengthField(controller: controller,
                                     custom: StudySetup.lengths.contains(setup.length) ? nil : setup.length)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Clock")
            if controller.isStudyLengthRefused {
                Text("Type minutes, such as 50, or 1h 15m, or 1:15.")
                    .font(.system(size: Theme.studyDialCaptionFontSize))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

/// One choice: a neutral pill, picked by a fill, as the sidebar's selection is.
private struct StudyChip: View {
    let title: String
    var dot: Color?
    let isPicked: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.studyChipDotGap) {
                if let dot {
                    Circle()
                        .fill(dot)
                        .frame(width: Theme.studyChipDotSize, height: Theme.studyChipDotSize)
                }
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .font(.system(size: Theme.studyChipFontSize, weight: isPicked ? .semibold : .regular))
            .foregroundStyle(isPicked ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .padding(.horizontal, Theme.studyChipPaddingX)
            .frame(height: Theme.studyChipHeight)
            .background(StudyChipShape(isPicked: isPicked, isHovering: isHovering))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
    }
}

/// A chip's pill: a hairline always, a fill when picked or hovered.
private struct StudyChipShape: View {
    let isPicked: Bool
    var isHovering = false
    var isFocused = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.studyChipRadius, style: .continuous)
        shape
            .fill(Color.primary.opacity(isPicked ? Theme.studyChipPickedOpacity : isHovering ? Theme.studyChipHoverOpacity : 0))
            .overlay(
                shape.strokeBorder(isFocused ? Color.accentColor : Color.primary.opacity(Theme.studyChipBorderOpacity),
                                   lineWidth: 1)
            )
    }
}

/// The length field, a chip that takes typing: `50`, `50m`, `1h 15m` or `1:15`, then
/// `Return` starts that timer. It shows a length picked that is none of the four named.
private struct StudyLengthField: View {
    @Bindable var controller: AppController
    /// The length picked when it is not one of the named ones, which the field shows.
    let custom: TimeInterval?

    var body: some View {
        let isEditing = controller.isEditingStudyLength
        CaptureTextField(
            text: Binding(get: { isEditing ? controller.studyLengthDraft : custom.map(StudyTime.text) ?? "" },
                          set: { typed in
                              guard controller.isEditingStudyLength else { return }
                              controller.studyLengthDraft = typed
                              controller.studyLengthDraftChanged()
                          }),
            placeholder: "Other",
            isFirstResponder: isEditing && controller.store.focus == .capturing,
            fontSize: Theme.studyChipFontSize,
            onSubmit: { _ in controller.commitStudyLength(andStart: true) },
            onCancel: { controller.cancelStudyLength() },
            onFocus: {},
            alignment: .center,
            onTakeKeyboard: { controller.beginStudyLength() }
        )
        .padding(.horizontal, 6)
        .frame(width: Theme.studyLengthFieldWidth, height: Theme.studyChipHeight)
        .background(StudyChipShape(isPicked: custom != nil && !isEditing, isFocused: isEditing))
        .help("Another length: 50, 1h 15m or 1:15, then Return")
        .accessibilityLabel("Another length")
        .accessibilityIdentifier("study-length")
    }
}

/// While a run goes on: its class's dot and name, then its mode, as text.
private struct StudyRunLine: View {
    let controller: AppController

    var body: some View {
        if let line = controller.studyRunLine {
            HStack(spacing: 0) {
                Circle()
                    .fill(Theme.tagColor(slot: line.studyClass.colorSlot))
                    .frame(width: Theme.studyDotSize, height: Theme.studyDotSize)
                    .padding(.trailing, Theme.studyChipDotGap + 1)
                Text(line.studyClass.name)
                    .font(.system(size: Theme.rowTitleSize, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(" · " + line.words)
                    .font(.system(size: Theme.rowTitleSize))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(height: Theme.studyChipHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.studyClass.name + ", " + line.words)
            .accessibilityIdentifier("study-run")
        }
    }
}

// MARK: - The clock

/// The large digits, and under them `Done` once a timer reached zero. Only the digits
/// redraw with the beat, while a session runs.
private struct StudyCardDial: View {
    let controller: AppController
    let phase: StudyCardFace.Phase

    var body: some View {
        VStack(spacing: 0) {
            StudyDialDigits(controller: controller, phase: phase)
            Group {
                switch phase {
                case .done:
                    Text("Done")
                        .font(.system(size: Theme.studyDialCaptionFontSize, weight: .semibold))
                        .foregroundStyle(.secondary)
                case .ready, .running:
                    Color.clear
                }
            }
            .frame(height: Theme.studyDialCaptionHeight)
        }
    }
}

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

// MARK: - The buttons

/// Start; or, while running, Stop.
private struct StudyCardButtons: View {
    let controller: AppController
    let phase: StudyCardFace.Phase

    var body: some View {
        HStack(spacing: Theme.studyCardButtonSpacing) {
            switch phase {
            case .ready, .done:
                button("Start", help: "Start  (Return)", prominent: true) { controller.pressStudyStart() }
            case .running:
                button("Stop", help: "Stop  (Space)", prominent: false) { controller.perform(.stopTimer) }
            }
        }
        .controlSize(.large)
        .disabled(!controller.acceptsInput)
    }

    @ViewBuilder
    private func button(_ title: String, help: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        let label = Text(title).frame(minWidth: Theme.studyCardButtonWidth - 24)
        Group {
            if prominent {
                Button(action: action) { label }.buttonStyle(.borderedProminent)
            } else {
                Button(action: action) { label }.buttonStyle(.bordered)
            }
        }
        .focusable(false)
        .focusEffectDisabled()
        .help(help)
        .accessibilityIdentifier("study-" + title.lowercased())
    }
}

// MARK: - Chips in rows that wrap

/// Lays chips out left to right in rows centred under the clock, wrapping onto the next
/// row when the next would not fit, so a long list of pages, or the timer's lengths at the
/// narrowest window, never spill past the card.
private struct StudyChipFlow: Layout {
    /// After this many chips the row leaves a wider gap: the mode's two chips, before the
    /// timer's lengths.
    var groupGapAfter: Int?

    init(groupGapAfter: Int? = nil) {
        self.groupGapAfter = groupGapAfter
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(of: subviews, in: proposal.width ?? .infinity)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + CGFloat(max(0, rows.count - 1)) * Theme.studyCardRowSpacing
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(of: subviews, in: bounds.width) {
            // Each row centred, under the clock.
            let indent = max(0, (bounds.width - row.width) / 2).rounded()
            for item in row.items {
                subviews[item.index].place(at: CGPoint(x: bounds.minX + indent + item.x, y: y + (row.height - item.size.height) / 2),
                                           proposal: ProposedViewSize(item.size))
            }
            y += row.height + Theme.studyCardRowSpacing
        }
    }

    private struct Row {
        var items: [(index: Int, x: CGFloat, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(of subviews: Subviews, in width: CGFloat) -> [Row] {
        // A chip with a very long name gives way at its end rather than filling a row.
        let widest = min(Theme.studyChipMaxWidth, width)
        let sizes = subviews.map { subview in
            let ideal = subview.sizeThatFits(.unspecified)
            return ideal.width > widest ? subview.sizeThatFits(ProposedViewSize(width: widest, height: nil)) : ideal
        }
        let groupStart = groupGapAfter.map { $0 + 1 }
        // The group after the gap wraps whole when it fits a row of its own, so the timer's
        // lengths are never split from their field.
        let groupWidth = groupStart.map { start in
            sizes.indices.filter { $0 >= start }.reduce(CGFloat(0)) { $0 + sizes[$1].width }
                + Theme.studyChipSpacing * CGFloat(max(0, sizes.count - start - 1))
        } ?? 0
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = sizes[index]
            let gap = row.items.isEmpty ? 0 : (index == groupStart ? Theme.studyChipGroupGap : Theme.studyChipSpacing)
            let wrapsGroup = index == groupStart && row.width + gap + groupWidth > width && groupWidth <= width
            if !row.items.isEmpty, wrapsGroup || row.width + gap + size.width > width {
                rows.append(row)
                row = Row()
                row.items.append((index, 0, size))
                row.width = size.width
                row.height = size.height
                continue
            }
            row.items.append((index, row.width + gap, size))
            row.width += gap + size.width
            row.height = max(row.height, size.height)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}
