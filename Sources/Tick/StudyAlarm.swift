import AppKit
import UserNotifications
import TickCore

// MARK: - Saying a timer is done

/// Posts the notification a timer makes at zero. Injected, so no test ever posts a real one.
@MainActor
protocol StudyNotifier: AnyObject {
    /// Ask to post notifications. The system asks the user once and remembers the answer.
    func askPermission()

    /// Post `message`, which the system shows when the user allowed it.
    func post(_ message: String)
}

/// Plays the sound a timer makes at zero. Injected, so no test ever plays one.
@MainActor
protocol StudySound: AnyObject {
    func play()
}

/// Says nothing: what every window but the app's own has, tests' included.
@MainActor
final class QuietStudyNotifier: StudyNotifier {
    func askPermission() {}
    func post(_ message: String) {}
}

/// Plays nothing.
@MainActor
final class QuietStudySound: StudySound {
    func play() {}
}

/// The app's ``StudyNotifier``: the system's notifications, as a banner even while Tick is
/// in front, since its window may be on another list.
///
/// Only a Tick running from its bundle has notifications at all, so a build run any other
/// way says nothing rather than failing.
@MainActor
final class SystemStudyNotifier: NSObject, StudyNotifier, UNUserNotificationCenterDelegate {
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil ? .current() : nil
    }

    override init() {
        super.init()
        center?.delegate = self
    }

    func askPermission() {
        guard let center else { return }
        _Concurrency.Task {
            do {
                _ = try await center.requestAuthorization(options: [.alert])
            } catch {
                TickLog.app.error("could not ask to post notifications: \(error, privacy: .public)")
            }
        }
    }

    func post(_ message: String) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = message
        // One at a time: a later timer replaces the last one's notification.
        let request = UNNotificationRequest(identifier: "tick.studyTimer.done", content: content, trigger: nil)
        _Concurrency.Task {
            do {
                try await center.add(request)
            } catch {
                TickLog.app.error("could not post the timer's notification: \(error, privacy: .public)")
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}

/// The app's ``StudySound``: the system's `Glass`.
@MainActor
final class SystemStudySound: StudySound {
    func play() {
        NSSound(named: "Glass")?.play()
    }
}
