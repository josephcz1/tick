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

    /// Change `fields` of `tag`'s page with `body`. A tag with no record yet gets one,
    /// as its first edit. Changing nothing records nothing.
    private func editPage(_ tag: String, undoName: String, _ fields: Set<PageField>, _ body: (inout Page) -> Void) {
        guard Tags.isName(tag) else { return }
        let previous = pages[tag]
        var page = previous ?? Page(tag: tag, createdAt: now, updatedAt: now)
        body(&page)
        if let previous {
            guard fields.contains(where: { $0.value(of: page) != $0.value(of: previous) }) else { return }
        }
        page.updatedAt = now
        perform(EditPage(tag: tag, previous: previous, new: page, fields: previous == nil ? fields.union([.createdAt]) : fields, undoName: undoName))
    }

    /// Surrounding whitespace trimmed, and blank as `nil`.
    private static func cleaned(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
