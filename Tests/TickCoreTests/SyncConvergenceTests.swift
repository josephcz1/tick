import Foundation
import XCTest
@testable import TickCore

/// Done means check 2: two Macs driven through seeded random sequences of real store
/// intents - adds, edits, ticks, reschedules, nudges, drags, deletes, Clear Done, page
/// creation by tag and by name, renames, notes, goals, record deletes and Delete Page,
/// setting and clearing deadlines, adding, editing, moving, ticking and deleting steps
/// (and deleting tasks that have them), the notes box closing on a task's steps, Turn
/// into Page, undo,
/// redo, clocks running on and rolling
/// past midnight - with deliveries between them at
/// random points, partial, late and repeated. After a final full delivery both Macs
/// hold the same synced state, it equals the reference model of Joseph's rules over
/// every op either Mac made, and every row on screen and on disk is the carry rule
/// applied to that state.
///
/// Until slice 3a, deliveries cross in memory (``TwoMacs``); slice 3a runs the same
/// histories through a shared folder.
@MainActor
final class SyncConvergenceTests: XCTestCase {
    func testRandomEditsOnTwoMacsConverge() async throws {
        try await runHistories(throughAFolder: false)
    }

    func testRandomEditsOnTwoMacsConvergeThroughASharedFolder() async throws {
        try await runHistories(throughAFolder: true)
    }

    private func runHistories(throughAFolder: Bool) async throws {
        for seed in 0..<300 as Range<UInt64> {
            var random = StoreRandom(seed: 0x5EED_2B00_0000_0000 ^ seed)
            let skew = TimeInterval(Int.random(in: -300...300, using: &random))
            let folder = throughAFolder
                ? try makeTemporaryCloudDrive(for: self).appendingPathComponent("Tick Sync", isDirectory: true)
                : nil
            let macs = try await TwoMacs.make(clockB: Fixtures.clock.advanced(by: skew), folder: folder)
            var history = RandomHistory(macs: macs)
            for _ in 0..<Int.random(in: 10...45, using: &random) {
                try await history.step(using: &random)
            }
            try await settle(macs)
            try assertConverged(macs, seed: seed)
        }
    }

    /// Both clocks to the same noon on the day after the later one, rolled, then every op
    /// delivered both ways.
    private func settle(_ macs: TwoMacs) async throws {
        let later = max(macs.a.store.now, macs.b.store.now)
        let calendar = Fixtures.calendar
        let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: later)) ?? later
        let noon = calendar.date(byAdding: .hour, value: 12, to: nextDay) ?? nextDay
        for mac in [macs.a, macs.b] {
            mac.store.clock = FixedClock(now: noon, calendar: calendar)
            mac.store.rollDayForwardIfNeeded()
        }
        try await macs.sync()
        try await macs.sync()
    }

    private func assertConverged(_ macs: TwoMacs, seed: UInt64) throws {
        let label = "seed \(seed)"
        XCTAssertEqual(macs.a.replica.state, macs.b.replica.state, "\(label): the Macs' synced states differ")

        let reference = ReferenceModel(macs.a.log + macs.b.log)
        let state = macs.a.replica.state
        for id in Set(reference.tasks.keys).union(state.records.keys) {
            XCTAssertEqual(state[id]?.exists ?? false, reference.tasks[id]?.exists ?? false, "\(label): existence of \(id)")
            for field in SyncField.allCases {
                XCTAssertEqual(state[id]?.fields[field]?.value, reference.tasks[id]?.fields[field], "\(label): \(field) of \(id)")
            }
        }

        for (tag, page) in reference.pages {
            XCTAssertEqual(state[page: tag]?.exists ?? false, page.exists, "\(label): existence of page \(tag)")
            for field in PageField.allCases {
                XCTAssertEqual(state[page: tag]?.fields[field]?.value, page.fields[field], "\(label): \(field) of page \(tag)")
            }
        }
        XCTAssertEqual(Set(state.pages.keys), Set(reference.pages.keys), "\(label): pages sync heard of")
        var expectedPages: [String: Page] = [:]
        for (tag, record) in state.pages {
            if let page = record.syncedPage(tag: tag, updatedAt: .distantPast) { expectedPages[tag] = page }
        }

        for mac in [macs.a, macs.b] {
            // No step outlives its task: every path that deletes a task, here or on the
            // other Mac, by undo or redo, takes its steps.
            let orphans = mac.store.tasks.filter { step in
                step.parentID.map { mac.store.task(id: $0) == nil && state[$0]?.isDeleted == true } ?? false
            }
            XCTAssertTrue(orphans.isEmpty, "\(label): \(mac.name) shows steps of deleted tasks: \(orphans.map(\.title))")
            XCTAssertEqual(mac.store.pages.mapValues { ignoringUpdatedAt($0) }, expectedPages, "\(label): \(mac.name) shows other pages")
            let pagesOnDisk = try mac.database.loadPages()
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: pagesOnDisk.map { ($0.tag, ignoringUpdatedAt($0)) }), expectedPages,
                           "\(label): \(mac.name)'s disk holds other pages")
            let expected = expectedRows(state, on: mac)
            let onDisk = try mac.rowsOnDisk().mapValues(ignoringUpdatedAt)
            XCTAssertEqual(Set(onDisk.keys), Set(expected.keys), "\(label): \(mac.name)'s disk holds different tasks")
            for (id, row) in onDisk where row != expected[id] {
                XCTFail("\(label): \(mac.name)'s disk row \(row.title) differs from the rule: \(differences(row, expected[id]))")
            }

            let shown = Dictionary(mac.store.tasks.map { ($0.id, ignoringUpdatedAt($0)) }, uniquingKeysWith: { first, _ in first })
            for (id, row) in shown where row != expected[id] {
                XCTFail("\(label): \(mac.name) shows \(row.title) differently from the rule: \(differences(row, expected[id]))")
            }
            for (id, row) in expected {
                let hidden = DayBoundary.isHidden(row, now: mac.store.sectionDate, calendar: mac.store.sectionCalendar)
                if hidden {
                    XCTAssertNil(shown[id], "\(label): \(mac.name) shows \(row.title), which Done hides")
                } else {
                    XCTAssertNotNil(shown[id], "\(label): \(mac.name) does not show \(row.title)")
                }
            }
        }
    }

    /// `shown = carry(merged, today)` for every task that exists.
    private func expectedRows(_ state: SyncState, on mac: SimulatedMac) -> [UUID: TickTask] {
        var rows: [UUID: TickTask] = [:]
        for (id, record) in state.records {
            guard let synced = record.syncedTask(id: id, updatedAt: .distantPast) else { continue }
            rows[id] = ignoringUpdatedAt(DayBoundary.carried(synced, now: mac.store.sectionDate, calendar: mac.store.sectionCalendar))
        }
        return rows
    }

    /// The fields where `row` and the rule's row disagree, as `field: row vs rule`.
    private func differences(_ row: TickTask, _ rule: TickTask?) -> String {
        guard let rule else { return "the rule has no such task" }
        return SyncField.allCases.compactMap { field in
            let mine = field.value(of: row)
            let theirs = field.value(of: rule)
            return mine == theirs ? nil : "\(field.rawValue): \(mine) vs \(theirs)"
        }.joined(separator: "; ")
    }

    /// `updatedAt` is each Mac's own and never synced: undo moves it backwards.
    private func ignoringUpdatedAt(_ task: TickTask) -> TickTask {
        var task = task
        task.updatedAt = .distantPast
        return task
    }

    private func ignoringUpdatedAt(_ page: Page) -> Page {
        var page = page
        page.updatedAt = .distantPast
        return page
    }
}

/// Random steps of real intents on two Macs, and deliveries between them.
@MainActor
struct RandomHistory {
    let macs: TwoMacs

    /// What each step did, to read back when a seed fails.
    var trace: [String] = []

    private static let titles = [
        "buy milk", "math pset #pset", "stats pset #pset", "email Dieter #email", "call mom",
        "ship the deck", "renew passport", "water plants #home",
    ]
    private static let retitles = [
        "buy oat milk", "math pset tomorrow #pset", "call mom friday", "ship the final deck",
        "email Dieter and Ana #email", "renew passport #travel", "water the fern",
    ]
    private static let notes: [String?] = [nil, "form DS-82", "https://example.com/brief", "ask about the deadline"]
    private static let pageTags = ["pset", "email", "home", "reading"]
    private static let stepTitles = ["outline", "draft", "edit", "find sources"]
    private static let pageTitles: [String?] = [nil, "Problem sets", "Inbox zero", "Books to read"]

    mutating func step(using random: inout StoreRandom) async throws {
        let mac = Bool.random(using: &random) ? macs.a : macs.b
        let other = mac === macs.a ? macs.b : macs.a
        let store = mac.store
        let today = store.calendar.startOfDay(for: store.now)
        func pickTask() -> TickTask? {
            store.tasks.isEmpty ? nil : store.tasks[Int.random(in: 0..<store.tasks.count, using: &random)]
        }
        func someDate() -> Date? {
            let offset = [-3, -1, 0, 0, 1, 2, 4, 9][Int.random(in: 0..<8, using: &random)]
            return store.calendar.date(byAdding: .day, value: offset, to: today)
        }

        func pickTag() -> String {
            Self.pageTags[Int.random(in: 0..<Self.pageTags.count, using: &random)]
        }

        let kind = Int.random(in: 0..<36, using: &random)
        trace.append("\(mac.name) step \(kind) at \(store.now)")
        switch kind {
        case 0, 1, 2:
            let title = Self.titles[Int.random(in: 0..<Self.titles.count, using: &random)]
            let due = Bool.random(using: &random) ? someDate() : nil
            store.add(title: title, dueAt: due, hasTime: false)
        case 3:
            guard let task = pickTask() else { return }
            store.editTitle(task.id, to: Self.retitles[Int.random(in: 0..<Self.retitles.count, using: &random)])
        case 4:
            guard let task = pickTask() else { return }
            store.editNotes(task.id, to: Self.notes[Int.random(in: 0..<Self.notes.count, using: &random)])
        case 5, 6:
            guard let task = pickTask() else { return }
            store.toggleComplete(task.id)
        case 7:
            guard let task = pickTask() else { return }
            store.reschedule(task.id, to: Bool.random(using: &random) ? someDate() : nil, hasTime: false)
        case 8:
            guard let task = pickTask() else { return }
            store.nudge(task.id, byDays: [-7, -1, 1, 7][Int.random(in: 0..<4, using: &random)])
        case 9:
            guard let task = pickTask() else { return }
            func day(_ offset: Int) -> Date { store.calendar.date(byAdding: .day, value: offset, to: today) ?? today }
            let nextMonth = store.calendar.dateInterval(of: .month, for: day(40))?.start ?? today
            let groups: [ListGroup] = [.section(.today), .day(day(1)), .day(day(3)), .month(nextMonth), .section(.someday)]
            store.move(task.id, toIndex: Int.random(in: 0...3, using: &random), in: groups[Int.random(in: 0..<groups.count, using: &random)])
        case 10:
            guard let task = pickTask() else { return }
            store.moveWithinSection(task.id, by: Bool.random(using: &random) ? 1 : -1)
        case 11:
            guard let task = pickTask() else { return }
            store.delete(task.id)
        case 12:
            store.clearDone()
        case 13:
            store.undo()
        case 14:
            store.redo()
        case 15:
            // Time passes: minutes, or past midnight with the roll a wake runs.
            let hours = Bool.random(using: &random) ? Double(Int.random(in: 1...30, using: &random)) / 10 : Double(Int.random(in: 20...60, using: &random))
            mac.advance(by: hours * 3_600)
        case 16, 17:
            let count = Int.random(in: 1...6, using: &random)
            try await macs.deliver(from: mac, to: other, count: count)
        case 18:
            try await macs.redeliverEverything(from: mac, to: other)
        case 20:
            store.createPage(tag: pickTag(), title: Self.pageTitles[Int.random(in: 0..<Self.pageTitles.count, using: &random)])
        case 21:
            store.renamePage(pickTag(), to: Self.pageTitles[Int.random(in: 0..<Self.pageTitles.count, using: &random)])
        case 22:
            store.editPageNotes(pickTag(), to: Self.notes[Int.random(in: 0..<Self.notes.count, using: &random)])
        case 23:
            let target = Bool.random(using: &random) ? Int.random(in: 1...12, using: &random) : nil
            store.setPageGoal(pickTag(), target: target, start: today, end: store.calendar.date(byAdding: .month, value: 3, to: today))
        case 24:
            store.deletePageRecord(pickTag())
        case 25:
            store.deletePage(pickTag())
        case 26:
            store.createPage(named: Self.pageTitles[Int.random(in: 0..<Self.pageTitles.count, using: &random)] ?? "Reading")
        case 27:
            guard let task = pickTask(), let day = someDate() else { return }
            store.setDeadline(task.id, to: ResolvedDate(date: day, hasTime: Bool.random(using: &random)))
        case 28:
            guard let task = pickTask() else { return }
            store.setDeadline(task.id, to: nil)
        case 29, 30:
            // A step on a task, never on a step.
            guard let task = pickTask(), !task.isStep else { return }
            store.addStep(to: task.id, title: Self.stepTitles[Int.random(in: 0..<Self.stepTitles.count, using: &random)],
                          at: Int.random(in: 0...3, using: &random))
        case 31:
            guard let step = store.tasks.filter(\.isStep).randomElement(using: &random) else { return }
            store.toggleStep(step.id)
        case 32:
            guard let step = store.tasks.filter(\.isStep).randomElement(using: &random) else { return }
            if Bool.random(using: &random) {
                store.editStep(step.id, to: Self.stepTitles[Int.random(in: 0..<Self.stepTitles.count, using: &random)] + " again")
            } else {
                store.moveStep(step.id, toIndex: Int.random(in: 0...3, using: &random))
            }
        case 33:
            guard let step = store.tasks.filter(\.isStep).randomElement(using: &random) else { return }
            store.deleteStep(step.id)
        case 34:
            guard let task = pickTask(), !task.isStep else { return }
            store.turnIntoPage(task.id)
        case 35:
            // The notes box closing: its steps reordered, some dropped, ticked or added.
            guard let task = pickTask(), !task.isStep else { return }
            var edits = store.steps(of: task.id).map { TaskStore.StepEdit(id: $0.id, title: $0.title, isDone: $0.isCompleted) }
            edits.shuffle(using: &random)
            if !edits.isEmpty, Bool.random(using: &random) { edits.removeLast() }
            if !edits.isEmpty { edits[0].isDone.toggle() }
            if Bool.random(using: &random) {
                edits.append(.init(id: nil, title: Self.stepTitles[Int.random(in: 0..<Self.stepTitles.count, using: &random)], isDone: false))
            }
            store.editStepsAndNotes(of: task.id, steps: edits, notes: Self.notes[Int.random(in: 0..<Self.notes.count, using: &random)])
        default:
            // A delivery that lands while the user is mid-edit waits for the edit to end.
            other.store.beginInteraction()
            try await macs.deliver(from: mac, to: other)
            other.store.endInteraction()
        }
    }
}
