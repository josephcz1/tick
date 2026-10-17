import Foundation

/// Create, change or delete one page record.
///
/// Carries the page before and after: `previous == nil` creates it, `new == nil`
/// deletes it, and both set changes the fields in ``fields``. A tag with no record is
/// already a page on screen, so the first edit of one - a rename, notes - creates its
/// record, and its undo removes the record again. A creation sends only ``fields``,
/// what the user set, plus what a page cannot exist without.
public struct EditPage: Command {
    public let tag: String
    public let previous: Page?
    public let new: Page?

    /// The fields the user set, which are all sync sends.
    public let fields: Set<PageField>

    public let undoName: String

    public init(tag: String, previous: Page?, new: Page?, fields: Set<PageField>, undoName: String) {
        self.tag = tag
        self.previous = previous
        self.new = new
        self.fields = fields
        self.undoName = undoName
    }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        move(store, from: previous, to: new, creating: .user(fields))
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        move(store, from: new, to: previous, creating: nil)
    }

    /// Redoing a creation brings back the page its undo deleted.
    @MainActor
    @discardableResult
    public func reapply(to store: TaskStore) -> [TaskChange] {
        move(store, from: previous, to: new, creating: nil)
    }

    /// - Parameter creating: What a page coming into being sends: the fields the user
    ///   set when the user makes it, or `nil` for a page coming back, a reinsert.
    @MainActor
    private func move(_ store: TaskStore, from before: Page?, to after: Page?, creating: PageProvenance?) -> [TaskChange] {
        switch (before, after) {
        case (_, nil):
            return store.changes(deletingPage: tag)
        case (nil, let page?):
            guard let creating else { return store.changes(reinsertingPage: page) }
            store.upsertPage(page)
            return [.upsertPage(page, creating)]
        case (_?, let page?):
            // A page the other Mac deleted meanwhile is not brought back by an edit.
            guard var current = store.pages[tag] else { return [] }
            for field in fields {
                field.assign(field.value(of: page), to: &current)
            }
            current.updatedAt = page.updatedAt
            store.upsertPage(current)
            return [.upsertPage(current, .user(fields))]
        }
    }
}
