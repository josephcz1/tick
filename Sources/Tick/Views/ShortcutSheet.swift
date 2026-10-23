import SwiftUI
import TickCore

// MARK: - Presentation

extension View {
    /// Covers the window with the keyboard shortcut sheet while
    /// ``AppController/isShowingShortcuts`` is `true`.
    ///
    /// An in-window overlay rather than a sheet window: the list keeps the keyboard, so
    /// `Esc` and `?` reach ``AppController/handle(_:)`` like every other key, and a click
    /// anywhere outside the card closes it, which a window-modal sheet cannot do.
    func shortcutSheet(_ controller: AppController) -> some View {
        overlay {
            if controller.isShowingShortcuts {
                ShortcutSheetOverlay(controller: controller)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: controller.isShowingShortcuts)
    }
}

/// The dimmed window and the card on top of it.
private struct ShortcutSheetOverlay: View {
    let controller: AppController

    var body: some View {
        ZStack {
            Color.black
                .opacity(Theme.shortcutSheetScrimOpacity)
                .contentShape(Rectangle())
                .onTapGesture { controller.perform(.hideShortcutSheet) }
                .accessibilityHidden(true)

            ShortcutSheetCard(flavor: controller.flavor)
                .padding(Theme.shortcutSheetMargin)
        }
    }
}

// MARK: - The card

/// The shortcut list itself, drawn from ``ShortcutGuide`` and nothing else.
struct ShortcutSheetCard: View {
    /// Whose Quick Capture chord the sheet lists.
    var flavor: AppFlavor = .standard

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The title and its "Esc to close" stay put while the list scrolls.
            header
                .padding([.horizontal, .top], Theme.shortcutSheetPadding)
            // The overlay proposes the window less its margins, so a window tall enough
            // for the whole list gets a card that hugs it, and a shorter one gets a card
            // exactly as tall as the space, scrolling inside rather than running into the
            // window's edges. Nothing here may fix the vertical size: an unlimited
            // proposal always "fits", and the card would overflow its margins instead.
            ViewThatFits(in: .vertical) {
                groups
                VStack(spacing: 0) {
                    // Marks where the list slides under the pinned title, so a group
                    // label half scrolled away reads as scrolled rather than clipped.
                    Rectangle()
                        .fill(Theme.separatorColor)
                        .frame(height: Theme.separatorHeight)
                        .padding(.top, Theme.shortcutSheetHeaderRulePadding)
                    ScrollView { groups }
                }
            }
        }
        .frame(maxWidth: Theme.shortcutSheetMaxWidth)
        .background(
            RoundedRectangle(cornerRadius: Theme.shortcutSheetCornerRadius, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.shortcutSheetCornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(Theme.shortcutSheetBorderOpacity), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.shortcutSheetCornerRadius, style: .continuous))
        .shadow(
            color: .black.opacity(Theme.shortcutSheetShadowOpacity),
            radius: Theme.shortcutSheetShadowRadius,
            y: 6
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Keyboard Shortcuts")
        .accessibilityAddTraits(.isModal)
    }

    private var groups: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(ShortcutGroup.allCases) { group in
                groupLabel(group)
                ForEach(ShortcutGuide.entries(in: group, for: flavor)) { entry in
                    row(entry)
                }
            }
        }
        .padding([.horizontal, .bottom], Theme.shortcutSheetPadding)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Keyboard Shortcuts")
                .font(.system(size: Theme.shortcutSheetTitleSize, weight: .semibold))
                .foregroundStyle(.primary)
            Spacer(minLength: 12)
            Text("Esc to close")
                .font(.system(size: Theme.shortcutSheetHintSize))
                .foregroundStyle(.tertiary)
        }
    }

    /// The same treatment as a section header in the list.
    private func groupLabel(_ group: ShortcutGroup) -> some View {
        Text(group.title.uppercased())
            .font(.system(size: Theme.sectionHeaderFontSize, weight: .bold))
            .tracking(Theme.sectionHeaderTracking)
            .foregroundStyle(.secondary)
            .padding(.top, Theme.shortcutSheetGroupTopPadding)
            .padding(.bottom, Theme.shortcutSheetGroupBottomPadding)
            .accessibilityAddTraits(.isHeader)
    }

    /// Description on the left, keys on the right, the way a menu lays out its items.
    private func row(_ entry: ShortcutEntry) -> some View {
        HStack(spacing: 12) {
            Text(entry.description)
                .font(.system(size: Theme.shortcutSheetDescriptionSize))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
            HStack(spacing: Theme.keyCapSpacing) {
                if entry.isRange, let first = entry.bindings.first, let last = entry.bindings.last {
                    KeyCap(label: first.chord.capLabel)
                    Text("to")
                        .font(.system(size: Theme.shortcutSheetHintSize))
                        .foregroundStyle(.secondary)
                    KeyCap(label: last.chord.capLabel)
                } else {
                    ForEach(Array(entry.bindings.enumerated()), id: \.offset) { _, binding in
                        KeyCap(label: binding.chord.capLabel)
                    }
                }
            }
            .fixedSize()
        }
        .frame(height: Theme.shortcutSheetRowHeight)
        .accessibilityElement(children: .combine)
    }
}

/// One key cap: a small rounded rect in a neutral fill. Never coloured.
private struct KeyCap: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: Theme.keyCapFontSize, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, Theme.keyCapPaddingX)
            .frame(minWidth: Theme.keyCapMinWidth, minHeight: Theme.keyCapHeight)
            .background(
                RoundedRectangle(cornerRadius: Theme.keyCapCornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(Theme.keyCapFillOpacity))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.keyCapCornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(Theme.keyCapBorderOpacity), lineWidth: 0.5)
            )
    }
}
