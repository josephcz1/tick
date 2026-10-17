import SwiftUI
import TickCore

/// A page's header, above its list: the page's dot and name, how many of its tasks are
/// open and done, and its notes box.
///
/// It sits outside the list's scroll view at a fixed height, so rows stay 34 pt and the
/// notes scroll inside their own box. The box waits to be clicked; while it holds the
/// keyboard it owns every key (``AppController/isEditingPageNotes``), and letting go of
/// it - `Esc`, a click on a row or the capture field, another list - saves it as one undo
/// step.
struct PageHeaderView: View {
    @Bindable var controller: AppController
    let tag: String

    private var store: TaskStore { controller.store }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Circle()
                    .fill(Theme.tagColor(slot: store.tagColors.slot(for: tag)))
                    .frame(width: Theme.pageHeaderDotSize, height: Theme.pageHeaderDotSize)
                    // Centred on a row's checkbox.
                    .padding(.leading, Theme.rowLeadingPadding + (Theme.checkboxDiameter - Theme.pageHeaderDotSize) / 2)
                    .frame(width: Theme.separatorInset, alignment: .leading)
                Text(Page.displayName(title: store.page(tag)?.title, tag: tag))
                    .font(.system(size: Theme.pageHeaderTitleSize, weight: .bold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("page-header-name")
            }
            // A page with no tasks says so in its list; the line keeps its place.
            Text(meta)
                .opacity(store.tasks(inPage: tag).isEmpty ? 0 : 1)
                .font(.system(size: Theme.pageHeaderMetaFontSize))
                .foregroundStyle(.secondary)
                .padding(.leading, Theme.separatorInset)
                .padding(.top, Theme.pageHeaderMetaTopPadding)
                .accessibilityIdentifier("page-header-meta")
            ZStack(alignment: .topLeading) {
                NotesTextView(
                    text: Binding(
                        get: { controller.pageNotesText(for: tag) },
                        set: { controller.pageNotesDraft = $0 }
                    ),
                    takesKeyboardOnAppear: false,
                    onEditingChanged: { editing in
                        if editing { controller.beginPageNotes() } else { controller.endPageNotes() }
                    }
                )
                if controller.pageNotesText(for: tag).isEmpty {
                    Text("Notes")
                        .font(.system(size: Theme.notesFontSize))
                        .foregroundStyle(.tertiary)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: Theme.pageHeaderNotesHeight)
            .padding(.leading, Theme.separatorInset)
            .padding(.trailing, Theme.rowTrailingPadding)
            .padding(.top, Theme.pageHeaderNotesTopPadding)
            .accessibilityIdentifier("page-header-notes")
        }
        .padding(.top, Theme.pageHeaderTopPadding)
        .padding(.bottom, Theme.pageHeaderBottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        // One surface with the list it heads.
        .background(Theme.listBackground)
    }

    /// `4 open · 12 done`, leaving out a zero done.
    private var meta: String {
        let tasks = store.tasks(inPage: tag)
        let done = tasks.lazy.filter(\.isCompleted).count
        let open = tasks.count - done
        return done == 0 ? "\(open) open" : "\(open) open · \(done) done"
    }
}
