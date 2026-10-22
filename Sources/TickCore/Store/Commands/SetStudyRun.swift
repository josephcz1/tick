import Foundation

/// Begin, extend or end the study clock's run, beside the session change Start, Resume or
/// Stop makes, so the two undo as one.
///
/// Changes no row: a run is this Mac's alone and is never synced.
public struct SetStudyRun: Command {
    public let previous: StudyRun?
    public let new: StudyRun?
    public let undoName: String

    public init(previous: StudyRun?, new: StudyRun?, undoName: String) {
        self.previous = previous
        self.new = new
        self.undoName = undoName
    }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        store.setStudyRun(new)
        return []
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        store.setStudyRun(previous)
        return []
    }
}
