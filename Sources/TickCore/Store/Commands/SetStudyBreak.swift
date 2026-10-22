import Foundation

/// Begin, end or keep the study timer's break, beside the session change Pause, Resume,
/// Start or Stop makes, so the two undo as one.
///
/// Changes no row: a break is this Mac's alone and is never synced.
public struct SetStudyBreak: Command {
    public let previous: StudyBreak?
    public let new: StudyBreak?
    public let undoName: String

    public init(previous: StudyBreak?, new: StudyBreak?, undoName: String) {
        self.previous = previous
        self.new = new
        self.undoName = undoName
    }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        store.setStudyBreak(new)
        return []
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        store.setStudyBreak(previous)
        return []
    }
}
