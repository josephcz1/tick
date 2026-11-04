import SwiftUI
import TickCore

// MARK: - The draft

/// What the session editor holds while it is open: Edit Session… on a session, or Add
/// Time… on time studied without the timer.
///
/// The start is a whole instant, its day set by the Day field and its time by the Start
/// field. The end is set by its time of day alone, and lands on the start's day or, when
/// that time comes before the start, the next day, so a session past midnight is written
/// as it is said, `11:30 PM` to `12:40 AM`. Moving the start keeps the end's time of day
/// and lands it again after the new start; a field left alone keeps its instant to the
/// second, so changing only the class never moves a session.
struct SessionDraft: Equatable {
    enum Target: Equatable {
        /// A session here, by id.
        case session(UUID)
        /// Time to add.
        case newTime
    }

    /// Where a session that was running when the editor opened is timed, which says what
    /// its end row offers.
    enum Running: Equatable {
        /// On this Mac's timer, which alone ends it, with Stop.
        case here
        /// Not on this Mac's timer: the other Mac's, or, when `timedByNoMac`, no Mac's at
        /// all (``TaskStore/isTimedByNoMac(_:)``). Either can be given an end here.
        case elsewhere(timedByNoMac: Bool)
    }

    let target: Target
    var pageTag: String?
    var start: Date
    /// `nil` while the session runs on.
    var end: Date?
    /// `nil` for a session that had an end when the editor opened, and for time to add.
    let running: Running?
    /// The start as the editor opened on it, `nil` for time to add: a start left as it was
    /// is no change, so the running session keeps a start the clock follow moved while the
    /// editor was open (``TaskStore/followClockSetting()``).
    var openedStart: Date?

    var isAddingTime: Bool { target == .newTime }

    /// The draft for editing `session`.
    @MainActor
    static func editing(_ session: StudySession, in store: TaskStore) -> SessionDraft {
        let running: Running? = !session.isRunning ? nil
            : store.isRunningHere(session) ? .here : .elsewhere(timedByNoMac: store.isTimedByNoMac(session))
        return SessionDraft(target: .session(session.id), pageTag: session.pageTag,
                            start: session.startedAt, end: session.endedAt, running: running, openedStart: session.startedAt)
    }

    /// The draft for adding time on the day holding `day`: the hour up to now on that day's
    /// clock, or up to the start of the session this Mac's timer is running, so it overlaps
    /// nothing at first; never before that day began.
    @MainActor
    static func adding(on day: Date, in store: TaskStore) -> SessionDraft {
        let calendar = store.calendar
        var latest = store.now
        if let running = store.runningSession { latest = min(latest, running.startedAt) }
        let wholeMinute = minute(of: latest, calendar: calendar)
        let end = at(wholeMinute, on: day, calendar: calendar)
        let start = max(end.addingTimeInterval(-3_600), calendar.startOfDay(for: day))
        return SessionDraft(target: .newTime, pageTag: nil, start: start, end: end, running: nil)
    }

    /// The draft as the session it would save: `current` with its class, start and end
    /// changed, or the time to add. `nil` when the session is gone.
    @MainActor
    func proposal(in store: TaskStore) -> StudySession? {
        switch target {
        case .newTime:
            return StudySession(pageTag: pageTag, startedAt: start, endedAt: end,
                                createdAt: store.now, updatedAt: store.now)
        case .session(let id):
            guard var session = store.sessions[id] else { return nil }
            session.pageTag = pageTag
            if start != openedStart { session.startedAt = start }
            // A session this Mac is timing keeps whatever end it has now: none, or the one
            // Stop gave it while the editor was open.
            if running != .here { session.endedAt = end ?? session.endedAt }
            return session
        }
    }

    // MARK: The fields

    /// The Day field: the start moves to `day`, at the same time of day.
    mutating func setDay(_ day: Date, calendar: Calendar) {
        start = Self.at(start, on: day, calendar: calendar)
        landEnd(calendar: calendar)
    }

    /// The Start field: the start moves to the time of day of `time`, on its own day.
    mutating func setStartTime(_ time: Date, calendar: Calendar) {
        start = Self.at(time, on: start, calendar: calendar)
        landEnd(calendar: calendar)
    }

    /// The End field: the time of day of `time`, after the start.
    mutating func setEndTime(_ time: Date, calendar: Calendar) {
        end = Self.end(at: time, after: start, calendar: calendar)
    }

    /// The track: the start and the end as instants, where a drag put them (``SessionTrack``);
    /// a session still running keeps no end.
    mutating func setTimes(start: Date, end: Date?) {
        self.start = start
        if self.end != nil, let end { self.end = end }
    }

    /// Set Time: give a session running elsewhere, or on no Mac, an end, at now or at the
    /// start of the session this Mac's timer is running if that came later than this one's
    /// start, so the two do not overlap; to the whole minute, as the field shows it.
    @MainActor
    mutating func giveAnEnd(in store: TaskStore) {
        guard end == nil, case .elsewhere = running else { return }
        var latest = store.now
        if let running = store.runningSession, running.startedAt > start { latest = min(latest, running.startedAt) }
        end = Self.minute(of: latest, calendar: store.calendar)
    }

    private mutating func landEnd(calendar: Calendar) {
        guard let end else { return }
        self.end = Self.end(at: end, after: start, calendar: calendar)
    }

    // MARK: Times of day

    /// The time of day of `time`, to the second, on the day holding `day`.
    static func at(_ time: Date, on day: Date, calendar: Calendar) -> Date {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: time)
        return calendar.date(bySettingHour: parts.hour ?? 0, minute: parts.minute ?? 0, second: parts.second ?? 0,
                             of: calendar.startOfDay(for: day)) ?? day
    }

    /// The first instant at the time of day of `time` that is not before `start`: on the
    /// start's day, or the next day when that time has passed by the start.
    ///
    /// On the night the clocks go back a time of day happens twice, and the end is the
    /// first of those not before the start: a start in the repeated hour's second pass with
    /// an end later in that pass ends the same night, not the next day.
    static func end(at time: Date, after start: Date, calendar: Calendar) -> Date {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: time)
        let startDay = calendar.startOfDay(for: start)
        let days = [startDay, calendar.date(byAdding: .day, value: 1, to: startDay)].compactMap { $0 }
        let candidates = days.flatMap { day in
            [Calendar.RepeatedTimePolicy.first, .last].compactMap { policy in
                calendar.date(bySettingHour: parts.hour ?? 0, minute: parts.minute ?? 0, second: parts.second ?? 0, of: day,
                              matchingPolicy: .nextTime, repeatedTimePolicy: policy, direction: .forward)
            }
        }
        return candidates.filter { $0 >= start }.min() ?? at(time, on: start, calendar: calendar)
    }

    /// `date` with its seconds dropped.
    static func minute(of date: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .minute, for: date)?.start ?? date
    }
}

// MARK: - The controller's side

extension AppController {
    /// Open the editor on `session`: Edit Session…, from the Study menu or the session's
    /// right-click menu. Whatever the window was in the middle of settles first.
    func beginEditingSession(_ session: StudySession) {
        settleBeforeTheSessionEditor()
        sessionDraft = .editing(session, in: store)
    }

    /// Open the editor on time to add, `Add Time…`, on the day the Study view lists, or
    /// today from any other list.
    func beginAddingTime() {
        settleBeforeTheSessionEditor()
        sessionDraft = .adding(on: isStudyViewShown ? shownStudyDay : store.now, in: store)
    }

    private func settleBeforeTheSessionEditor() {
        closeNotes()
        dismissDatePopover()
        finishInlineEdit()
    }

    /// Why the draft cannot be saved as it stands, or `nil` when it can. Read live, so the
    /// editor says why as the fields change, and its Save waits.
    var sessionDraftRefusal: SessionRefusal? {
        guard let draft = sessionDraft else { return nil }
        guard let proposal = draft.proposal(in: store) else { return .gone }
        return draft.isAddingTime ? store.refusal(forAdding: proposal) : store.refusal(forEditing: proposal)
    }

    /// Save or Add: the edit, or the time added, as one undo step sent to the other Mac,
    /// and the editor closes with the session picked in the Study view, its day shown when
    /// the list no longer holds it. A draft the store refuses stays open saying why, and
    /// one whose session is gone closes, as there is nothing left to save.
    func saveSessionDraft() {
        guard let draft = sessionDraft else { return }
        guard let proposal = draft.proposal(in: store) else {
            sessionDraft = nil
            return
        }
        touch()
        let saved: StudySession
        if draft.isAddingTime {
            guard let end = proposal.endedAt,
                  case .success(let added) = store.addSession(page: proposal.pageTag, start: proposal.startedAt, end: end) else { return }
            saved = added
        } else {
            switch store.editSession(proposal) {
            case nil: saved = store.sessions[proposal.id] ?? proposal
            case .gone?:
                sessionDraft = nil
                return
            case _?: return
            }
        }
        sessionDraft = nil
        guard isStudyViewShown else { return }
        selectStudySession(saved.id, on: saved.startedAt)
    }

    /// The editor's Delete Session: one undo step, and the editor closes.
    func deleteSessionInDraft() {
        guard let draft = sessionDraft, case .session(let id) = draft.target else { return }
        touch()
        store.deleteSession(id)
        letGoOfSession(id)
        sessionDraft = nil
    }

    /// Cancel or `Esc`: the editor closes and nothing changes.
    func cancelSessionDraft() {
        sessionDraft = nil
    }
}

// MARK: - Why not, in words

extension SessionRefusal {
    /// What the editor says when it cannot save.
    @MainActor
    func message(in store: TaskStore) -> String {
        switch self {
        case .gone: "This session was deleted."
        case .loading: "Saved sessions are still loading."
        case .notAClass: "That class is not a page."
        case .endsBeforeStart: "The end comes before the start."
        case .tooShort: "Too short to keep: a session lasts 30 seconds or more."
        case .startsAfterNow: "The start is later than now."
        case .endsAfterNow: "The end is later than now."
        case .endsTheRunningSession: "Only Stop ends the session the timer is running."
        case .reopens: "A session that ended cannot run again."
        case .overlaps(let other):
            if store.isRunningHere(other) {
                "Overlaps the session the timer is running, since \(StudyText.time(other.startedAt, calendar: store.calendar))."
            } else {
                "Overlaps " + StudyClass.of(other.pageTag, pages: store.takenPageTags, in: store).name
                    + " from \(StudyText.time(other.startedAt, calendar: store.calendar))."
            }
        }
    }
}

// MARK: - The sheet

/// Edit Session… and Add Time…: a sheet on the window with the session's class and day,
/// the day's track, where the session's block drags, its start and end to the minute, a
/// line under them with its length or why it cannot be saved, and Save, which waits while
/// it cannot.
///
/// The times are fields in the store's calendar and timezone, so they agree with the day
/// list and the week's picture.
struct SessionEditorSheet: View {
    let controller: AppController

    /// The field holding the keyboard. The editor opens on Start, the time a correction
    /// most often moves and the first field that takes typing; Return still saves and Esc
    /// still cancels from it, as the sheet's buttons hold those keys.
    @FocusState private var focusedField: Field?

    enum Field: Hashable {
        case start
    }

    var body: some View {
        let store = controller.store
        if let draft = controller.sessionDraft {
            VStack(alignment: .leading, spacing: 0) {
                Text(draft.isAddingTime ? "Add Time" : "Edit Session")
                    .font(.system(size: Theme.shortcutSheetTitleSize, weight: .semibold))
                    .padding(.bottom, Theme.sessionEditorPadding - 4)
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Theme.sessionEditorLabelGap,
                     verticalSpacing: Theme.sessionEditorRowSpacing) {
                    row("Class") { classPicker(draft, store) }
                    row("Day") { dayPicker(draft, store) }
                    GridRow {
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        SessionTrack(controller: controller)
                            .frame(width: Theme.sessionEditorFieldsWidth)
                    }
                    row("Time") {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            startPicker(draft, store)
                            Text("to").foregroundStyle(.secondary)
                            endRow(draft, store)
                        }
                    }
                    GridRow {
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        status(draft, store)
                    }
                }
                buttons(draft)
                    .padding(.top, Theme.sessionEditorPadding - 4)
            }
            .padding(Theme.sessionEditorPadding)
            .frame(width: Theme.sessionEditorWidth, alignment: .leading)
            .environment(\.calendar, store.calendar)
            .environment(\.timeZone, store.calendar.timeZone)
            .environment(\.locale, store.calendar.locale ?? .autoupdatingCurrent)
            .accessibilityIdentifier("session-editor")
            .defaultFocus($focusedField, .start)
            .onAppear { focusedField = .start }
            // VoiceOver hears why it cannot save the moment that changes, as a sighted
            // person sees the line change under the fields.
            .onChange(of: controller.sessionDraftRefusal?.message(in: store)) { _, line in
                if let line { controller.announce(line) }
            }
        }
    }

    // MARK: Rows

    private func row(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        GridRow {
            Text(label + ":")
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            content()
        }
    }

    private func classPicker(_ draft: SessionDraft, _ store: TaskStore) -> some View {
        let classes = store.studyClasses()
        let pages = store.takenPageTags
        let binding = Binding<String?>(get: { controller.sessionDraft?.pageTag }, set: { controller.sessionDraft?.pageTag = $0 })
        return Picker("Class", selection: binding) {
            // A class whose page is gone stays choosable, so changing only the times keeps it.
            if let tag = draft.pageTag, !pages.contains(tag) {
                Text(StudyClass.of(tag, pages: pages, in: store).name).tag(String?.some(tag))
                Divider()
            }
            ForEach(classes.recent) { page in
                Text(page.displayName).tag(String?.some(page.tag))
            }
            if !classes.recent.isEmpty, !classes.others.isEmpty { Divider() }
            ForEach(classes.others) { page in
                Text(page.displayName).tag(String?.some(page.tag))
            }
            if !classes.recent.isEmpty || !classes.others.isEmpty { Divider() }
            Text("No class").tag(String?.none)
        }
        .labelsHidden()
        .frame(maxWidth: Theme.sessionEditorClassWidth, alignment: .leading)
        .accessibilityIdentifier("session-editor-class")
    }

    private func dayPicker(_ draft: SessionDraft, _ store: TaskStore) -> some View {
        let binding = Binding<Date>(get: { controller.sessionDraft?.start ?? draft.start },
                                    set: { controller.sessionDraft?.setDay($0, calendar: store.calendar) })
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            DatePicker("Day", selection: binding, displayedComponents: .date)
                .datePickerStyle(.stepperField)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("session-editor-day")
            Text(StudyText.day(draft.start, now: store.now, calendar: store.calendar).title)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    private func startPicker(_ draft: SessionDraft, _ store: TaskStore) -> some View {
        let binding = Binding<Date>(get: { controller.sessionDraft?.start ?? draft.start },
                                    set: { controller.sessionDraft?.setStartTime($0, calendar: store.calendar) })
        return DatePicker("Start", selection: binding, displayedComponents: .hourAndMinute)
            .datePickerStyle(.stepperField)
            .labelsHidden()
            .fixedSize()
            .focused($focusedField, equals: .start)
            .accessibilityIdentifier("session-editor-start")
    }

    /// The end's field; or, for a session still running, where it runs and, when that is
    /// not this Mac's timer, Set End.
    @ViewBuilder
    private func endRow(_ draft: SessionDraft, _ store: TaskStore) -> some View {
        if let end = draft.end {
            let binding = Binding<Date>(get: { controller.sessionDraft?.end ?? end },
                                        set: { controller.sessionDraft?.setEndTime($0, calendar: store.calendar) })
            DatePicker("End", selection: binding, displayedComponents: .hourAndMinute)
                .datePickerStyle(.stepperField)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("session-editor-end")
        } else {
            HStack(spacing: 8) {
                Text(Self.runningWords(draft.running))
                    .foregroundStyle(.secondary)
                if case .elsewhere = draft.running {
                    Button("Set End") { controller.sessionDraft?.giveAnEnd(in: store) }
                        .controlSize(.small)
                        .accessibilityIdentifier("session-editor-set-end")
                }
            }
        }
    }

    static func runningWords(_ running: SessionDraft.Running?) -> String {
        switch running {
        case .here?, nil: "Running"
        case .elsewhere(let timedByNoMac)?: timedByNoMac ? "Not running on any Mac" : "Running on another Mac"
        }
    }

    // MARK: The line under the fields

    /// Why it cannot be saved; else its length, and whether it ends the next day; else, for
    /// a session still running, what ends it.
    private func status(_ draft: SessionDraft, _ store: TaskStore) -> some View {
        let refusal = controller.sessionDraftRefusal
        return Group {
            if let refusal {
                Label {
                    Text(refusal.message(in: store))
                        .foregroundStyle(.primary)
                } icon: {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("session-editor-refusal")
            } else {
                Text(Self.note(draft, calendar: store.calendar))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("session-editor-note")
            }
        }
        .font(.system(size: Theme.studyTimeFontSize))
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: Theme.sessionEditorFieldsWidth, alignment: .leading)
        .frame(minHeight: Theme.sessionEditorStatusHeight, alignment: .topLeading)
    }

    /// `45m`, `1h 10m · ends the next day`, or what ends a running session.
    static func note(_ draft: SessionDraft, calendar: Calendar) -> String {
        guard let end = draft.end else {
            switch draft.running {
            case .here?, nil: return "Stop ends it."
            case .elsewhere(let timedByNoMac)?:
                return timedByNoMac ? "No timer will end it, so it counts on until you set its end."
                    : "Its own Mac's timer ends it, or set its end here."
            }
        }
        guard end > draft.start else { return "The times conflict: the end is not after the start. Set its end, or delete it." }
        var line = StudyTime.text(end.timeIntervalSince(draft.start))
        if !calendar.isDate(end, inSameDayAs: draft.start) { line += " · ends the next day" }
        if draft.running == .elsewhere(timedByNoMac: false) { line += "\nSaving stops its timer on the other Mac." }
        return line
    }

    // MARK: Buttons

    private func buttons(_ draft: SessionDraft) -> some View {
        HStack(spacing: 8) {
            if !draft.isAddingTime {
                Button("Delete Session") { controller.deleteSessionInDraft() }
                    .accessibilityIdentifier("session-editor-delete")
            }
            Spacer(minLength: 0)
            Button("Cancel", role: .cancel) { controller.cancelSessionDraft() }
                .keyboardShortcut(.cancelAction)
            Button(draft.isAddingTime ? "Add" : "Save") { controller.saveSessionDraft() }
                .keyboardShortcut(.defaultAction)
                .disabled(controller.sessionDraftRefusal != nil)
                .accessibilityIdentifier("session-editor-save")
        }
    }
}
