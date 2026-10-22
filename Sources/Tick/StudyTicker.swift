import Foundation
import Observation
import TickCore

// MARK: - Keeping macOS from napping the timer

/// What keeps macOS from putting Tick to nap while the study timer runs. Injected, so a
/// test sees exactly when it is held.
@MainActor
protocol TimerActivity: AnyObject {
    /// Hold off App Nap and timer coalescing. Called only while not held.
    func begin()

    /// Let them back. Called only while held.
    func end()
}

/// The app's ``TimerActivity``: a process activity, `userInitiatedAllowingIdleSystemSleep`,
/// so with the window closed or behind other apps macOS neither naps Tick nor gathers its
/// once-a-second tick into a wake-up seconds later, and the Mac still sleeps when idle.
@MainActor
final class ProcessTimerActivity: TimerActivity {
    private var token: (any NSObjectProtocol)?

    func begin() {
        guard token == nil else { return }
        token = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "The study timer is running")
    }

    func end() {
        guard let token else { return }
        ProcessInfo.processInfo.endActivity(token)
        self.token = nil
    }
}

// MARK: - The ticker

/// The study timer's clock: the one beat every live study time keeps to, the menu bar's
/// label and the window's alike.
///
/// It beats just past every whole second of the running session or the break, and not at
/// all while idle. Before every beat it lets the store follow a clock that was set
/// (``TaskStore/followClockSetting()``), and once a minute it notes the timer as seen
/// (``TaskStore/noteTimerSeen()``). It beats at once when the Mac's clock is set, rather
/// than on the next second, and when the timer starts, pauses, resumes or stops, from
/// anywhere, which it hears by observing ``TaskStore/studyTimer`` alone.
///
/// A beat writes ``beat`` and nothing else a view observes, so only the views that show a
/// live time read it and redraw: the rest of the window, the list included, never redraws
/// for the clock. The menu bar's label, plain AppKit, is told through ``onBeat(_:)``.
///
/// While the timer runs or is on a break it holds a ``TimerActivity``, so the beat stays
/// on time with the window closed; while idle it holds nothing.
@MainActor
@Observable
final class StudyTicker {
    @ObservationIgnored let store: TaskStore

    /// One more on every beat. A view showing a live study time reads it, so it redraws
    /// with the clock, and nothing else does.
    private(set) var beat = 0

    /// `true` while the ``TimerActivity`` is held: exactly while the timer runs or is on a
    /// break.
    @ObservationIgnored private(set) var holdsActivity = false

    /// How late a beat may come, so it can share a wake-up without ever being seconds late.
    static let tolerance: Duration = .milliseconds(50)

    /// What the next beat waits on. Injected, so a test beats by hand.
    @ObservationIgnored private let scheduler: any SyncScheduler
    @ObservationIgnored private let activity: any TimerActivity
    @ObservationIgnored private let notifications: NotificationCenter
    @ObservationIgnored private var listeners: [@MainActor () -> Void] = []
    @ObservationIgnored private var clockObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var isStarted = false

    init(
        store: TaskStore,
        scheduler: any SyncScheduler = DelayScheduler(tolerance: StudyTicker.tolerance),
        activity: any TimerActivity = ProcessTimerActivity(),
        notifications: NotificationCenter = .default
    ) {
        self.store = store
        self.scheduler = scheduler
        self.activity = activity
        self.notifications = notifications
    }

    /// Run `listener` on every beat, after the store has followed the clock.
    func onBeat(_ listener: @escaping @MainActor () -> Void) {
        listeners.append(listener)
    }

    /// Start beating with the timer, for the life of the object. Idempotent.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        clockObserver = notifications.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        observe()
    }

    /// Read the timer under observation and beat. A change re-reads on the next turn of
    /// the main actor, so a burst of changes costs one beat.
    private func observe() {
        store.followClockSetting()
        let timer = withObservationTracking {
            store.studyTimer
        } onChange: {
            _Concurrency.Task { @MainActor [weak self] in self?.observe() }
        }
        advance(timer)
    }

    /// The clock's beat: follow a clock that was set, note the timer as seen, and tell
    /// every live time. Called by the scheduler, by the clock-change notification, and by
    /// tests standing in for them.
    func tick() {
        store.followClockSetting()
        store.noteTimerSeen()
        advance(store.studyTimer)
    }

    /// Hold or release the activity for `timer`, beat, and schedule the next beat while
    /// anything runs.
    private func advance(_ timer: StudyTimer) {
        hold(timer != .idle)
        beat &+= 1
        for listener in listeners { listener() }
        guard let delay = Self.untilNextBeat(of: timer, now: store.now) else { return }
        scheduler.schedule(after: .milliseconds(Int((delay * 1_000).rounded(.up)))) { [weak self] in
            self?.tick()
        }
    }

    /// How long until the next beat: just past the next whole second of the running
    /// session or the break, or `nil` while idle, when nothing beats at all.
    static func untilNextBeat(of timer: StudyTimer, now: Date) -> TimeInterval? {
        let elapsed: TimeInterval
        switch timer {
        case .idle: return nil
        case .running(let session): elapsed = session.length(now: now)
        case .onBreak(let studyBreak): elapsed = studyBreak.length(now: now)
        }
        // A hair past the second, so the clock is sure to read the new one.
        return elapsed.rounded(.down) + 1 - elapsed + 0.01
    }

    private func hold(_ held: Bool) {
        guard held != holdsActivity else { return }
        holdsActivity = held
        if held { activity.begin() } else { activity.end() }
    }
}
