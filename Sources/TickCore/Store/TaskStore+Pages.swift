import Foundation

/// The page intents: each builds an ``EditPage``, applies it, registers its undo and
/// enqueues its writes, as the task intents do.
extension TaskStore {
    /// The page record for `tag`, or `nil` while the tag has none.
    public func page(_ tag: String) -> Page? {
        pages[tag]
    }

    /// Give `tag` a page record of its own, named `title`, unless it already has one.
    /// Returns the record.
    @discardableResult
    public func createPage(tag: String, title: String?) -> Page? {
        guard Tags.isName(tag) else { return nil }
        if let existing = pages[tag] { return existing }
        let page = Page(tag: tag, title: Self.cleaned(title), createdAt: now, updatedAt: now)
        let fields: Set<PageField> = page.title == nil ? [.createdAt] : [.title, .createdAt]
        perform(EditPage(tag: tag, previous: nil, new: page, fields: fields, undoName: "New Page"))
        return page
    }

    /// Show `tag`'s page as `title`; `nil` or blank shows the name made from the tag.
    /// Only the display name changes: the tag that files tasks into the page stays.
    ///
    /// A page with no name of its own, renamed to the very name it already shows, keeps
    /// having none: Rename opens on that name, and `Return` on it unchanged must not pin
    /// today's spelling of the tag as the page's own name, or writing the tag a new way
    /// would no longer rename the page.
    public func renamePage(_ tag: String, to title: String?) {
        var title = Self.cleaned(title)
        if pages[tag]?.title == nil, title == pageName(tag) { title = nil }
        editPage(tag, undoName: "Rename Page", [.title]) { $0.title = title }
    }

    /// Give `tag` the colour `slot`, from a page's Color menu. A tag already wearing
    /// it takes `tag`'s old colour (``TagColors/picking(_:for:chosen:)``), in one undo step.
    public func setTagColor(_ tag: String, to slot: Int) {
        let chosen = syncReplica?.tagColors.mapValues(\.value) ?? [:]
        let after = tagColors.picking(slot, for: tag, chosen: chosen)
        guard !after.isEmpty else { return }
        // Every tag `picking` changes wears a colour now, so each has one to go back to.
        let before = tagColors.slots.filter { after[$0.key] != nil }
        perform(SetTagColors(before: before, after: after))
    }

    /// Remove the page's own record, its name. Its tasks are untouched, so a tag still on
    /// some task still shows as a page.
    public func deletePageRecord(_ tag: String) {
        guard let page = pages[tag] else { return }
        perform(EditPage(tag: tag, previous: page, new: nil, fields: [], undoName: "Delete Page"))
    }

    /// Every tag a new page's name must not take: every page the sidebar lists.
    public var takenPageTags: Set<String> {
        Set(sidebarPages().map(\.tag)).union(pages.keys)
    }

    /// New Page: make a page named `name`, its tag made from the name (``PageSlug``), and
    /// return its tag.
    @discardableResult
    public func createPage(named name: String) -> Result<String, PageSlug.Refusal> {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = PageSlug.tag(for: trimmed, taken: takenPageTags)
        if case .success(let tag) = result { createPage(tag: tag, title: trimmed) }
        return result
    }

    /// The tasks carrying `tag`, open and ticked off: what Delete Page asks about.
    public func tasks(inPage tag: String) -> [Task] {
        listRows().filter { tags(of: $0).contains(tag) }
    }

    /// Delete Page, as one undo step: the page's record; every task whose only tag is
    /// this one, ticked off or not; and just this tag from tasks that also carry another,
    /// which stay in their other pages.
    public func deletePage(_ tag: String) {
        var commands: [any Command] = []
        if let page = pages[tag] {
            commands.append(EditPage(tag: tag, previous: page, new: nil, fields: [], undoName: "Delete Page"))
        }
        for task in tasks(inPage: tag) {
            if tags(of: task).allSatisfy({ $0 == tag }) {
                commands.append(contentsOf: deleting(task))
            } else {
                commands.append(EditTitle(
                    taskID: task.id, previousTitle: task.title, newTitle: Tags.removing(tag, from: task.title),
                    previousUpdatedAt: task.updatedAt, newUpdatedAt: now))
            }
        }
        guard !commands.isEmpty else { return }
        if let selectedTaskID, let selected = task(id: selectedTaskID), tags(of: selected) == [tag] {
            self.selectedTaskID = nil
        }
        perform(CompositeCommand(undoName: "Delete Page", commands))
        if destination == .page(tag) { showList(.today) }
    }

    /// Change `fields` of `tag`'s page with `body`. A tag with no record yet gets one,
    /// as its first edit. Changing nothing records nothing, and makes no record: clearing
    /// the name of a page that has none is no edit.
    private func editPage(_ tag: String, undoName: String, _ fields: Set<PageField>, _ body: (inout Page) -> Void) {
        guard Tags.isName(tag) else { return }
        let previous = pages[tag]
        let base = previous ?? Page(tag: tag, createdAt: now, updatedAt: now)
        var page = base
        body(&page)
        guard fields.contains(where: { $0.value(of: page) != $0.value(of: base) }) else { return }
        page.updatedAt = now
        perform(EditPage(tag: tag, previous: previous, new: page, fields: previous == nil ? fields.union([.createdAt]) : fields, undoName: undoName))
    }

    /// Surrounding whitespace trimmed, and blank as `nil`.
    private static func cleaned(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
