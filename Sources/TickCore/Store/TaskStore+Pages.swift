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
    public func renamePage(_ tag: String, to title: String?) {
        editPage(tag, undoName: "Rename Page", [.title]) { $0.title = Self.cleaned(title) }
    }

    /// Replace the page's notes; blank clears them. Changing nothing records nothing.
    public func editPageNotes(_ tag: String, to notes: String?) {
        editPage(tag, undoName: "Edit Page Notes", [.notes]) { $0.notes = Self.cleaned(notes) }
    }

    /// Make the page a checklist or an ideas page.
    public func setPageKind(_ tag: String, to kind: Page.Kind) {
        editPage(tag, undoName: kind == .ideas ? "Use as Ideas Page" : "Use as Task List", [.kind]) { $0.kind = kind }
    }

    /// Set the page's goal, or clear it with a `nil` target.
    public func setPageGoal(_ tag: String, target: Int?, start: Date?, end: Date?) {
        editPage(tag, undoName: target == nil ? "Remove Goal" : "Set Goal", [.goalTarget, .goalStart, .goalEnd]) {
            $0.goalTarget = target
            $0.goalStart = target == nil ? nil : start
            $0.goalEnd = target == nil ? nil : end
        }
    }

    /// Set the page's timeframe, or clear it with a `nil` label.
    public func setPageTimeframe(_ tag: String, label: String?, end: Date?) {
        let label = Self.cleaned(label)
        editPage(tag, undoName: label == nil ? "Remove Timeframe" : "Set Timeframe", [.timeframeLabel, .timeframeEnd]) {
            $0.timeframeLabel = label
            $0.timeframeEnd = label == nil ? nil : end
        }
    }

    /// Remove the page's own record: its name, notes, goal and timeframe. Its tasks are
    /// untouched, so a tag still on some task still shows as a page.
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
        if destination == .page(tag) { destination = .today }
        perform(CompositeCommand(undoName: "Delete Page", commands))
    }

    /// Change `fields` of `tag`'s page with `body`. A tag with no record yet gets one,
    /// as its first edit. Changing nothing records nothing, and makes no record: clearing
    /// the notes of a page that has none is no edit.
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
