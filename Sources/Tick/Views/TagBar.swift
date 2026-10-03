import SwiftUI
import TickCore

// MARK: - The tag bar

/// Every tag as a pill with how many open tasks carry it, `All` first.
///
/// Clicking a pill shows only that tag's tasks; clicking it again, or `All`, or `Esc`,
/// shows everything. It is how a group is found without first finding one of its rows.
/// The pills wrap onto another line rather than scrolling, so no tag is ever hidden off
/// the edge. Shown once any task has a tag, and kept while the list is grouped by tag or
/// a tag is shown, so the way back is always on screen.
struct TagBar: View {
    let controller: AppController

    private var store: TaskStore { controller.store }

    /// Whether the bar, and the grouping switch with it, is on screen.
    static func isShown(for store: TaskStore, tags: [TagCount]) -> Bool {
        store.grouping == .tag || store.shownTag != nil || !tags.isEmpty
    }

    var body: some View {
        let tags = store.tagCounts()
        if Self.isShown(for: store, tags: tags) {
            pills(tags)
                .padding(.top, Theme.tagBarTopGap)
        }
    }

    private func pills(_ tags: [TagCount]) -> some View {
        FlowLayout(spacing: Theme.tagPillSpacing, lineSpacing: Theme.tagPillSpacing) {
            TagPill(
                title: "All",
                count: store.openCount,
                color: nil,
                isShown: store.shownTag == nil,
                help: "Show every task",
                onSelect: { controller.showTag(nil) }
            )
            ForEach(tags) { entry in
                let isShown = store.shownTag == entry.tag
                TagPill(
                    title: entry.tag,
                    count: entry.openCount,
                    color: Theme.tagColor(slot: store.tagColors.slot(for: entry.tag)),
                    isShown: isShown,
                    help: isShown ? "Show every task" : "Show only #\(entry.tag)",
                    onSelect: { controller.showTag(isShown ? nil : entry.tag) }
                )
            }
        }
    }
}

// MARK: - The grouping switch

/// `Day | Tag`: group the list by day or by tag. It sits at the end of the capture bar's
/// hint line, beside the tag bar it belongs with, and goes through the controller so it
/// shares `Cmd-1` / `Cmd-2`'s path. On screen exactly when the tag bar is.
struct GroupingSwitch: View {
    let controller: AppController

    var body: some View {
        let store = controller.store
        if TagBar.isShown(for: store, tags: store.tagCounts()) {
            picker
        }
    }

    private var picker: some View {
        Picker("Group by", selection: grouping) {
            ForEach(ListGrouping.allCases, id: \.self) { grouping in
                Text(grouping.title).tag(grouping)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.mini)
        .fixedSize()
        .help("Group by day (Command-1) or by tag (Command-2)")
    }

    private var grouping: Binding<ListGrouping> {
        Binding(
            get: { controller.store.grouping },
            set: { controller.perform(.setGrouping($0)) }
        )
    }
}

// MARK: - One pill

/// One pill in the tag bar. `color` is `nil` for `All`, which has no dot and is drawn in
/// the primary colour when shown.
private struct TagPill: View {
    let title: String
    let count: Int
    let color: Color?
    let isShown: Bool
    let help: String
    let onSelect: () -> Void

    @State private var isHovering = false

    var body: some View {
        let tint = color ?? .primary
        Button(action: onSelect) {
            HStack(spacing: 5) {
                if let color {
                    Circle()
                        .fill(color)
                        .frame(width: Theme.tagPillDotSize, height: Theme.tagPillDotSize)
                }
                Text(title)
                    .foregroundStyle(isShown ? AnyShapeStyle(tint) : AnyShapeStyle(.secondary))
                // An empty group says nothing rather than "0", as section counts do.
                if count > 0 {
                    Text(count.formatted(.number))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
            }
            .font(.system(size: Theme.tagBarFontSize, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, Theme.tagPillPaddingX)
            .frame(height: Theme.tagPillHeight)
            .background(
                Capsule().fill(isShown
                    ? tint.opacity(Theme.tagPillShownFillOpacity)
                    : Color.primary.opacity(Theme.tagPillRestOpacity * (isHovering ? 2 : 1)))
            )
            .overlay {
                if isShown {
                    Capsule().strokeBorder(tint.opacity(Theme.tagPillShownBorderOpacity), lineWidth: 1)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(help)
        .accessibilityLabel(color == nil ? "All tasks, \(count) open" : "Tag \(title), \(count) open")
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }
}

// MARK: - Flow layout

/// Lays its children out left to right at their natural size, starting a new line when
/// the next one would not fit.
struct FlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = arrange(subviews, width: proposal.width ?? .infinity)
        let width = lines.map(\.width).max() ?? 0
        let height = lines.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(lines.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in line.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (line.height - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private struct Line {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Line] {
        var lines: [Line] = []
        var line = Line()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = line.indices.isEmpty ? size.width : line.width + spacing + size.width
            if needed > width, !line.indices.isEmpty {
                lines.append(line)
                line = Line()
            }
            line.width = line.indices.isEmpty ? size.width : line.width + spacing + size.width
            line.height = max(line.height, size.height)
            line.indices.append(index)
        }
        if !line.indices.isEmpty { lines.append(line) }
        return lines
    }
}
