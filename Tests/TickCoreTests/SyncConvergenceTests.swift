import Foundation
import XCTest
@testable import TickCore

/// Done means check 2: two Macs driven through seeded random sequences of real store
/// intents - adds, edits, ticks, reschedules, nudges, drags, deletes, page
/// creation by tag and by name, renames, record deletes and Delete Page, setting and
/// clearing deadlines, adding, editing, moving, ticking and deleting steps (and deleting
/// tasks that have them) through their own rows' keys, starting, pausing, resuming and
/// stopping the study timer, editing and deleting study sessions, undo, redo, clocks
/// running on, rolling past midnight and being set, which the timer follows - with
/// deliveries between them at random points, partial, late and repeated. After a final
/// full delivery both Macs hold the same synced state, it equals the reference model of
/// Joseph's rules over every op either Mac made, every row on screen and on disk is the
/// carry rule applied to that state, every session on screen and on disk is that state's
/// (but for the start of a session a Mac's timer runs while the merged interval is that
/// Mac's own, which a clock follow may have moved there and not sent yet), no session in
/// it ends before it starts, and neither Mac runs more than one session of its own.
/// Then both timers stop, which sends any such start, and after one more delivery every
/// session is the merged state's to the second.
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
            try assertConverged(macs, seed: seed, allowingUnsentStarts: true)
            for mac in [macs.a, macs.b] { mac.store.stopTimer() }
            try await macs.sync()
            try await macs.sync()
            try assertConverged(macs, seed: seed, allowingUnsentStarts: false)
        }
    }

    /// Both clocks to the same noon on the day after the later one, rolled, then every op
    /// delivered both ways. Getting there is time passing, not the clock being set.
    private func settle(_ macs: TwoMacs) async throws {
        let later = max(macs.a.store.now, macs.b.store.now)
        let calendar = Fixtures.calendar
        let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: later)) ?? later
        let noon = calendar.date(byAdding: .hour, value: 12, to: nextDay) ?? nextDay
        for mac in [macs.a, macs.b] {
            let setting = (mac.store.clock as? FixedClock)?.timeSetting ?? 0
            mac.store.clock = FixedClock(now: noon, calendar: calendar, timeSetting: setting)
            mac.store.rollDayForwardIfNeeded()
        }
        try await macs.sync()
        try await macs.sync()
    }

    /// - Parameter allowingUnsentStarts: `true` while timers may still run: the session a
    ///   Mac's timer runs may then show a start the clock follow moved there and has not
    ///   sent yet, which its next start and end will carry, but only while the merged
    ///   interval is that Mac's own.
    private func assertConverged(_ macs: TwoMacs, seed: UInt64, allowingUnsentStarts: Bool) throws {
        let label = "seed \(seed)\(allowingUnsentStarts ? "" : ", timers stopped")"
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

        for (id, session) in reference.sessions {
            XCTAssertEqual(state[session: id]?.exists ?? false, session.exists, "\(label): existence of session \(id)")
            for field in SessionField.allCases {
                XCTAssertEqual(state[session: id]?.fields[field]?.value, session.fields[field], "\(label): \(field) of session \(id)")
            }
        }
        XCTAssertEqual(Set(state.sessions.keys), Set(reference.sessions.keys), "\(label): sessions sync heard of")
        var expectedSessions: [UUID: StudySession] = [:]
        for (id, record) in state.sessions {
            if let session = record.syncedSession(id: id, updatedAt: .distantPast, timedHere: false) { expectedSessions[id] = session }
        }
        // Every Mac's edits keep a session's end after its start, and the merge takes one
        // Mac's whole interval, so no merged session ever ends before it starts.
        for (id, session) in expectedSessions where session.hasConflictingTimes {
            XCTFail("\(label): session \(id) ends at \(String(describing: session.endedAt)), not after its start \(session.startedAt)")
        }
        // A session is timed on the Mac that started it, and on no other.
        let timedOnA = Set(macs.a.store.sessions.values.filter(\.timedHere).map(\.id))
        let timedOnB = Set(macs.b.store.sessions.values.filter(\.timedHere).map(\.id))
        XCTAssertTrue(timedOnA.isDisjoint(with: timedOnB), "\(label): a session is timed on both Macs")

        for mac in [macs.a, macs.b] {
            let running = mac.store.sessions.values.filter { $0.timedHere && $0.isRunning }
            XCTAssertLessThanOrEqual(running.count, 1, "\(label): \(mac.name) runs \(running.count) sessions of its own")
            // Only a start this Mac sent last may differ: once the other Mac's start or end
            // has won, the row must show it, so a settle that ignored it fails here.
            let shownSessions = mac.store.sessions.mapValues { session in
                var shown = ignoringLocalState(session)
                if allowingUnsentStarts, session.timedHere, session.isRunning,
                   let merged = expectedSessions[session.id], merged.isRunning,
                   state[session: session.id]?.fields[.startedAt]?.stamp.device == mac.replica.device {
                    shown.startedAt = merged.startedAt
                }
                return shown
            }
            XCTAssertEqual(shownSessions, expectedSessions, "\(label): \(mac.name) shows other sessions")
            let sessionsOnDisk = try Dictionary(uniqueKeysWithValues: mac.database.loadSessions().map { ($0.id, $0) })
            XCTAssertEqual(sessionsOnDisk, mac.store.sessions, "\(label): \(mac.name)'s disk holds other sessions than it shows")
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

    /// `updatedAt` and whether this Mac's timer started a session are each Mac's own.
    private func ignoringLocalState(_ session: StudySession) -> StudySession {
        var session = session
        session.updatedAt = .distantPast
        session.timedHere = false
        return session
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

    /// Both Macs fix one ended session's times at once, before either hears the other: `mac`
    /// moves its start later and `other` its end earlier, each by two fifths to nine tenths
    /// of its length, so each edit is valid where it is made and the two often pass each
    /// other. Merged field by field, such a pair once made a session ending before it
    /// started. The session is one both hold as it is and at least ten minutes long, or,
    /// when there is none, an hour `mac` adds now and hands `other` first.
    private mutating func raceTheTimes(of mac: SimulatedMac, against other: SimulatedMac,
                                       using random: inout StoreRandom) async throws {
        func shared() -> [StudySession] {
            mac.store.sessions.values.sorted { $0.id.uuidString < $1.id.uuidString }.filter { mine in
                guard let end = mine.endedAt, let theirs = other.store.sessions[mine.id] else { return false }
                return theirs.startedAt == mine.startedAt && theirs.endedAt == end && end.timeIntervalSince(mine.startedAt) >= 10 * 60
            }
        }
        if shared().isEmpty {
            let end = mac.store.now.addingTimeInterval(-TimeInterval(Int.random(in: 60...600, using: &random)) * 60)
            mac.store.addSession(page: nil, kind: .study, start: end.addingTimeInterval(-3_600), end: end)
            try await macs.deliver(from: mac, to: other)
        }
        guard var mine = shared().randomElement(using: &random), let end = mine.endedAt,
              var theirs = other.store.sessions[mine.id] else { return }
        let length = end.timeIntervalSince(mine.startedAt)
        func part() -> TimeInterval { (length * Double(Int.random(in: 40...90, using: &random)) / 100).rounded() }
        mine.startedAt = mine.startedAt.addingTimeInterval(part())
        theirs.endedAt = end.addingTimeInterval(-part())
        trace.append("\(mac.name) moves the start of \(mine.id) to \(mine.startedAt); \(other.name) its end to \(String(describing: theirs.endedAt))")
        mac.store.editSession(mine)
        other.store.editSession(theirs)
    }

    /// Stop on `mac` racing an edit of the same session's start on `other`, which still
    /// sees it running and moves its start up to an hour either way. When the edit is the
    /// later, it brings the session back running, and `mac`'s timer takes it back only
    /// while it runs nothing else. The session is one `mac`'s timer runs and `other` holds
    /// running, or, when there is none, one `mac` starts now and hands `other` first.
    private mutating func raceStopAgainstAStartEdit(of mac: SimulatedMac, against other: SimulatedMac,
                                                    using random: inout StoreRandom) async throws {
        func shared() -> StudySession? {
            guard let mine = mac.store.runningSession, let theirs = other.store.sessions[mine.id], theirs.isRunning else { return nil }
            return theirs
        }
        if shared() == nil {
            guard mac.store.startTimer(page: nil, kind: .study) != nil else { return }
            mac.advance(by: TimeInterval(Int.random(in: 1...90, using: &random)) * 60)
            try await macs.deliver(from: mac, to: other)
        }
        guard var theirs = shared() else { return }
        mac.store.stopTimer()
        theirs.startedAt = theirs.startedAt.addingTimeInterval(TimeInterval(Int.random(in: -60...60, using: &random)) * 60)
        trace.append("\(mac.name) stops \(theirs.id); \(other.name) moves its start to \(theirs.startedAt)")
        other.store.editSession(theirs)
    }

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

        func pickSession() -> StudySession? {
            store.sessions.values.sorted { $0.id.uuidString < $1.id.uuidString }.randomElement(using: &random)
        }
        func pickClass() -> String? {
            Bool.random(using: &random) ? nil : pickTag()
        }
        func pickKind() -> StudySession.Kind {
            Bool.random(using: &random) ? .study : .homework
        }

        let kind = Int.random(in: 0..<42, using: &random)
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
            let groups: [ListGroup] = [.section(.today), .day(day(1)), .day(day(3)), .month(nextMonth), .noDate]
            store.move(task.id, toIndex: Int.random(in: 0...3, using: &random), in: groups[Int.random(in: 0..<groups.count, using: &random)])
        case 10:
            guard let task = pickTask() else { return }
            store.moveWithinSection(task.id, by: Bool.random(using: &random) ? 1 : -1)
        case 11:
            guard let task = pickTask() else { return }
            store.delete(task.id)
        case 12:
            guard let task = pickTask() else { return }
            store.toggleComplete(task.id)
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
            store.deletePageRecord(pickTag())
        case 23:
            store.deletePage(pickTag())
        case 24:
            store.createPage(named: Self.pageTitles[Int.random(in: 0..<Self.pageTitles.count, using: &random)] ?? "Reading")
        case 25:
            guard let task = pickTask(), let day = someDate() else { return }
            store.setDeadline(task.id, to: ResolvedDate(date: day, hasTime: Bool.random(using: &random)))
        case 26:
            guard let task = pickTask() else { return }
            store.setDeadline(task.id, to: nil)
        case 27, 28:
            // A step on a task, never on a step.
            guard let task = pickTask(), !task.isStep else { return }
            store.addStep(to: task.id, title: Self.stepTitles[Int.random(in: 0..<Self.stepTitles.count, using: &random)],
                          at: Int.random(in: 0...3, using: &random))
        case 29:
            guard let step = store.tasks.filter(\.isStep).randomElement(using: &random) else { return }
            store.toggleStep(step.id)
        case 30:
            guard let step = store.tasks.filter(\.isStep).randomElement(using: &random) else { return }
            if Bool.random(using: &random) {
                store.editStep(step.id, to: Self.stepTitles[Int.random(in: 0..<Self.stepTitles.count, using: &random)] + " again")
            } else {
                store.moveStep(step.id, toIndex: Int.random(in: 0...3, using: &random))
            }
        case 31:
            guard let step = store.tasks.filter(\.isStep).randomElement(using: &random) else { return }
            store.deleteStep(step.id)
        case 32:
            // A subtask's row, as the keys work it: an edit in place, Space, Cmd-Up or
            // Cmd-Down, and Cmd-Delete.
            guard let step = store.tasks.filter(\.isStep).randomElement(using: &random) else { return }
            switch Int.random(in: 0..<4, using: &random) {
            case 0: store.editTitle(step.id, to: Self.stepTitles[Int.random(in: 0..<Self.stepTitles.count, using: &random)] + " by friday")
            case 1: store.toggleComplete(step.id)
            case 2: store.moveWithinSection(step.id, by: Bool.random(using: &random) ? 1 : -1)
            default: store.delete(step.id)
            }
        case 33, 34:
            // Start the timer, which ends a session this Mac is running first.
            store.startTimer(page: pickClass(), kind: pickKind())
        case 35:
            // Stop, now and then within seconds of the start, which discards the session.
            if Bool.random(using: &random) { mac.advance(by: TimeInterval(Int.random(in: 0...90, using: &random))) }
            store.stopTimer()
        case 36:
            // Pause, or resume with the class and kind of the session the break ended.
            if store.runningSession != nil {
                store.pauseTimer()
            } else {
                store.resumeTimer()
            }
        case 37:
            // Fix the record: a session's class, kind, start or end, which also gives a
            // session running on the other Mac an end.
            let change = Int.random(in: 0..<6, using: &random)
            if change == 4 {
                try await raceTheTimes(of: mac, against: other, using: &random)
                return
            }
            guard var session = pickSession() else { return }
            switch change {
            case 0: session.pageTag = pickClass()
            case 1: session.kind = pickKind()
            case 2: session.startedAt = session.startedAt.addingTimeInterval(-TimeInterval(Int.random(in: 1...120, using: &random)) * 60)
            case 3: session.startedAt = session.startedAt.addingTimeInterval(TimeInterval(Int.random(in: 1...90, using: &random)) * 60)
            default: session.endedAt = (session.endedAt ?? store.now).addingTimeInterval(TimeInterval(Int.random(in: -60...60, using: &random)) * 60)
            }
            store.editSession(session)
        case 38:
            guard let session = pickSession() else { return }
            store.deleteSession(session.id)
        case 39:
            // Add Time: up to two hours recorded after the fact, ending up to ten hours ago.
            let end = store.now.addingTimeInterval(-TimeInterval(Int.random(in: 0...600, using: &random)) * 60)
            let start = end.addingTimeInterval(-TimeInterval(Int.random(in: 1...120, using: &random)) * 60)
            store.addSession(page: pickClass(), kind: pickKind(), start: start, end: end)
        case 40:
            // The Mac's clock is set, by seconds or by hours either way, and the timer
            // follows it, as the app does when the system says the clock changed.
            guard let clock = store.clock as? FixedClock else { return }
            let sizes: [TimeInterval] = [2, 59, 600, 3_600, 3 * 3_600]
            let size = sizes[Int.random(in: 0..<sizes.count, using: &random)]
            store.clock = clock.settingTime(by: Bool.random(using: &random) ? size : -size)
            store.rollDayForwardIfNeeded()
        case 41:
            try await raceStopAgainstAStartEdit(of: mac, against: other, using: &random)
        default:
            // A delivery that lands while the user is mid-edit waits for the edit to end.
            other.store.beginInteraction()
            try await macs.deliver(from: mac, to: other)
            other.store.endInteraction()
        }
    }
}
