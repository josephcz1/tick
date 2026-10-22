import CoreServices
import Foundation

// MARK: - Scheduling

/// Runs sync work after a delay. Injected, so a test runs it when it chooses and nothing
/// ever sleeps.
@MainActor
public protocol SyncScheduler: AnyObject {
    /// Run `work` once `delay` has passed. Calling it again before then replaces the
    /// earlier request, which is how a burst of edits becomes one publish.
    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void)
}

/// The app's scheduler: a real delay on the main actor.
@MainActor
public final class DelayScheduler: SyncScheduler {
    private var pending: _Concurrency.Task<Void, Never>?

    /// How late the work may run, so the system can fold it in with other wake-ups, or
    /// `nil` to leave that to the system, which may wait a good deal longer.
    public let tolerance: Duration?

    public init(tolerance: Duration? = nil) {
        self.tolerance = tolerance
    }

    public func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) {
        pending?.cancel()
        pending = _Concurrency.Task { @MainActor [tolerance] in
            try? await _Concurrency.Task.sleep(for: delay, tolerance: tolerance)
            guard !_Concurrency.Task.isCancelled else { return }
            work()
        }
    }
}

// MARK: - Watching

/// Tells sync the folder may have changed. Injected, so a test fires it by hand.
@MainActor
public protocol SyncWatcher: AnyObject {
    func start(_ onChange: @escaping @MainActor () -> Void)
    func stop()
}

/// Watches the sync folder with FSEvents, which slice 0 showed sees every change iCloud
/// Drive delivers from the other Mac, so there is no polling timer.
///
/// File-level events, coalesced for 0.3 s; this Mac's own writes are reported too, and
/// a pull that finds nothing new costs a directory listing.
@MainActor
public final class FolderWatcher: SyncWatcher {
    private let path: String
    private var stream: FSEventStreamRef?
    private var onChange: (@MainActor () -> Void)?

    public init(folder: URL) {
        path = folder.resolvingSymlinksInPath().path
    }

    public func start(_ onChange: @escaping @MainActor () -> Void) {
        stop()
        self.onChange = onChange
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.onChange?() }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags)
        else {
            TickLog.sync.error("could not watch \(self.path, privacy: .public)")
            return
        }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    /// Stop the stream. Call before letting go of the watcher: the stream refers to it
    /// unretained. ``SyncRunner`` holds its watcher for the process's life and stops it.
    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}

// MARK: - Running

/// Decides when sync runs, and runs one thing at a time.
///
/// A local change asks for a publish a moment later, so a burst of edits goes out as one
/// append. A folder change, a wake or the app becoming active asks for a pull. Requests
/// made while something runs are remembered and run next, once each, however many came.
/// Nothing here polls.
@MainActor
public final class SyncRunner {
    /// How long after the last local change the outbox is published.
    public static let publishDelay: Duration = .seconds(2)

    public let engine: SyncEngine
    private let watcher: any SyncWatcher
    private let scheduler: any SyncScheduler

    /// Between ``start()`` and ``stop()``. A stopped runner ignores every request, so
    /// nothing touches the database after quitting has written it for the last time.
    public private(set) var isRunning = false

    private var wantsPublish = false
    private var wantsPull = false
    private var running: _Concurrency.Task<Void, Never>?

    /// How long after a failed retry a pull may not ask for another.
    public static let retryBackoff: TimeInterval = 60

    /// Whether the publish asked for is a retry a pull asked for.
    private var isRetrying = false

    /// When the last retry a pull asked for failed, or `nil` since a publish succeeded.
    private var lastFailedRetry: Date?

    private var mayRetry: Bool {
        guard let lastFailedRetry else { return true }
        return engine.store.now.timeIntervalSince(lastFailedRetry) >= Self.retryBackoff
    }

    /// What is wrong with sync after the last run, or `nil` while it works.
    public private(set) var problem: SyncProblem?

    /// Told whenever ``problem`` changes, for the footer.
    public var onProblemChange: (@MainActor (SyncProblem?) -> Void)?

    /// Told each time the runner has nothing left to do, such as after a pull that may
    /// have brought the other Mac's newer build.
    public var onIdle: (@MainActor () -> Void)?

    public init(engine: SyncEngine, watcher: any SyncWatcher, scheduler: any SyncScheduler) {
        self.engine = engine
        self.watcher = watcher
        self.scheduler = scheduler
    }

    /// Start watching and listening for local changes, and catch up once. Starting a
    /// runner that runs does nothing; one that was stopped starts again.
    public func start() {
        guard !isRunning else { return }
        isRunning = true
        engine.store.didQueueSyncWork = { [weak self] in self?.publishSoon() }
        watcher.start { [weak self] in self?.pullNow() }
        wantsPublish = true
        wantsPull = true
        drain()
    }

    /// Stop watching and ignore every later request. What is already running finishes;
    /// changes keep waiting in the outbox for the next start.
    public func stop() {
        isRunning = false
        wantsPublish = false
        wantsPull = false
        watcher.stop()
        engine.store.didQueueSyncWork = nil
    }

    /// A local change: publish after a short quiet spell.
    public func publishSoon() {
        guard isRunning else { return }
        scheduler.schedule(after: Self.publishDelay) { [weak self] in
            guard let self, isRunning else { return }
            wantsPublish = true
            drain()
        }
    }

    /// The folder may hold something new, or the Mac woke or Tick came forward.
    public func pullNow() {
        guard isRunning else { return }
        wantsPull = true
        drain()
    }

    /// Publish now, for quitting: whatever is queued goes to the folder if it can.
    public func publishNow() async {
        guard isRunning else { return }
        wantsPublish = true
        drain()
        await idle()
    }

    /// Wait until nothing is running or asked for.
    public func idle() async {
        while let running {
            await running.value
            if self.running == running { return }
        }
    }

    /// Take the engine's verdict, and pass it on when it changed.
    public func reportProblem() {
        let current = engine.problem
        guard current != problem else { return }
        problem = current
        onProblemChange?(current)
    }

    private func drain() {
        guard running == nil else { return }
        running = _Concurrency.Task { @MainActor [weak self] in
            while let self, self.isRunning, self.wantsPublish || self.wantsPull {
                if self.wantsPublish {
                    self.wantsPublish = false
                    let retrying = self.isRetrying
                    self.isRetrying = false
                    do {
                        try await self.engine.publish()
                        self.lastFailedRetry = nil
                    } catch {
                        if retrying { self.lastFailedRetry = self.engine.store.now }
                        TickLog.sync.error("publish failed: \(error, privacy: .public)")
                    }
                }
                if self.wantsPull {
                    self.wantsPull = false
                    do {
                        try await self.engine.pull()
                    } catch {
                        TickLog.sync.error("pull failed: \(error, privacy: .public)")
                    }
                    // A heartbeat due, or a failed write to try again, goes out now
                    // rather than waiting for a local change; but not again within a
                    // minute of such a retry failing, in case a failed write itself
                    // changes the folder and so asks for the next pull.
                    if self.isRunning, self.engine.wantsPublish, self.mayRetry {
                        self.wantsPublish = true
                        self.isRetrying = true
                    }
                }
                self.reportProblem()
            }
            self?.running = nil
            if self?.isRunning == true { self?.onIdle?() }
        }
    }
}
