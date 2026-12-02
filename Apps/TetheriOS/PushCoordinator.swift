import Observation
import os
import SwiftUI
import TetherClient
import TetherCore
import TetherUI
import UIKit
import UserNotifications

/// Notifications on the iPhone (E03 story 4; EXPERIENCE.md#permission-states, #approval-flow): the permission, the
/// APNs token sent to every paired Mac (`PushRegister` after each `Welcome`), a tapped alert opening the real request,
/// and delivered alerts tidied once the request is resolved. Alerts are content-free (AD-11): no categories, no
/// actions; the decision happens in the app.
@MainActor @Observable
final class PushCoordinator: NSObject {
    enum Permission: Equatable {
        case unknown, notDetermined, denied, allowed
    }

    /// The system's notification permission for Tether.
    private(set) var permission: Permission = .unknown
    /// The owner dismissed the Inbox's "Notifications are off" row (shown again on the next launch).
    var deniedRowDismissed = false
    /// The pairing pre-prompt was answered (Turn On or Not Now) in this run.
    var prePromptAnswered = false
    /// The hex token as the hosts store it (`nil` until APNs gives one).
    private(set) var token: String?
    /// The last tapped alert's route (DEBUG state for the e2e).
    @ObservationIgnored private(set) var lastTap: PushRoute?
    @ObservationIgnored private var pendingTap: PushRoute?

    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private let logger = Logger(subsystem: "fr.lauriat.tether", category: "push")

    static let shared = PushCoordinator()

    /// The pre-prompt line under "Paired with {host}" (EXPERIENCE.md#permission-states).
    static let prePrompt = "Get approval requests even when Tether is closed"
    /// The Inbox row while notifications are denied.
    static let deniedText = "Notifications are off. You'll only see approvals while Tether is open."

    /// Launch: the delegate takes taps, the permission is read, and an allowed app registers again (the token can
    /// change; APNs gives it back at once when it did not).
    func start(app: AppModel) {
        // SwiftUI may build the App (and its model) more than once: the model the scene uses calls again from its
        // `.task` and wins.
        guard self.app !== app else { return }
        self.app = app
        app.hosts?.onLinkLive = { [weak self] hostID in self?.tidyDelivered(hostID: hostID) }
        if let pendingTap {
            self.pendingTap = nil
            app.openFromNotification(pendingTap)
        }
        UNUserNotificationCenter.current().delegate = self
        Task {
            await refreshPermission()
            if permission == .allowed { UIApplication.shared.registerForRemoteNotifications() }
        }
        #if DEBUG
        DebugPush.injectTokenIfRequested(self)
        #endif
    }

    func refreshPermission() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        permission = switch settings.authorizationStatus {
        case .notDetermined: .notDetermined
        case .denied: .denied
        default: .allowed
        }
    }

    /// Turn On Notifications (the pre-prompt's button): only now does the system ask.
    func requestPermission() async {
        prePromptAnswered = true
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            if granted { UIApplication.shared.registerForRemoteNotifications() }
        } catch {
            logger.error("notification authorization failed")
        }
        await refreshPermission()
    }

    /// APNs gave a token: every paired Mac gets it after each `Welcome` (and at once while connected).
    func registered(deviceToken: Data) {
        received(token: PushDevice.hex(deviceToken))
    }

    func received(token hex: String) {
        token = hex
        let bundleID = Bundle.main.bundleIdentifier ?? "fr.lauriat.tether.ios"
        #if DEBUG
        let environment = PushDevice.environment(debug: true)
        #else
        let environment = PushDevice.environment(debug: false)
        #endif
        app?.hosts?.pushRegistration = PushRegister(token: hex, environment: environment, bundleID: bundleID)
        logger.notice("APNs token received; sent to paired Macs on connect")
    }

    func registrationFailed() {
        logger.notice("APNs registration failed (simulator without APNs, or no aps-environment entitlement)")
    }

    /// A tapped alert: open the approval card (its result if answered meanwhile), else the session.
    func open(_ route: PushRoute) {
        lastTap = route
        guard let app else {
            // A cold launch's tap can arrive before the app model is wired: handled in `start`.
            pendingTap = route
            return
        }
        app.openFromNotification(route)
    }

    /// After a host's `Welcome` (and its replayed events and pending requests): delivered alerts whose request is no
    /// longer pending, or whose session no longer waits for the owner, are removed (story AC6).
    func tidyDelivered(hostID: String) {
        Task {
            // The pending `ApprovalRequest`s follow the `Welcome` and the event replay.
            try? await Task.sleep(for: .seconds(3))
            let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
            guard let link = app?.hosts?.link(hostID), link.isLive else { return }
            let stale = delivered.compactMap { note -> String? in
                guard let route = PushRoute(userInfo: note.request.content.userInfo), route.hostID == hostID else {
                    return nil
                }
                return Self.isStale(route, link: link) ? note.request.identifier : nil
            }
            if !stale.isEmpty {
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: stale)
            }
        }
    }

    static func isStale(_ route: PushRoute, link: RemoteHostLink) -> Bool {
        if let request = route.requestID {
            return link.inbox.card(request)?.card.isOpen != true
        }
        guard let session = link.session(route.sessionID) else { return true }
        let status = SessionStatus.of(session)
        switch route.kind {
        case .input?: return status != .waitingForInput
        case .error?: return status != .error
        default: return !status.needsYou
        }
    }
}

extension PushCoordinator: UNUserNotificationCenterDelegate {
    /// In the foreground the cockpit already shows the request: no banner.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard let route = PushRoute(userInfo: response.notification.request.content.userInfo) else { return }
        await MainActor.run { PushCoordinator.shared.open(route) }
    }
}

/// The APNs callbacks, which SwiftUI apps only get through an app delegate.
final class TetherAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushCoordinator.shared.registered(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        PushCoordinator.shared.registrationFailed()
    }
}

#if DEBUG
/// Simulator-only path (DEBUG builds), for the push e2e: a simulator gets no real APNs token, so a harness drops a hex
/// token in `tmp/tether-debug-push-token` (read at each launch, as APNs gives a real app its token) and the app
/// uses it as its token. A one-shot `tmp/tether-debug-push-open` holding an alert's `userInfo` JSON is handled as a
/// tap on that alert (a headless simulator cannot tap). Not compiled into Release builds.
enum DebugPush {
    @MainActor static func injectTokenIfRequested(_ push: PushCoordinator) {
        let file = FileManager.default.temporaryDirectory.appending(path: "tether-debug-push-token")
        // Kept: a real app gets its token again from APNs at every launch; this file stands in for that.
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let hex = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hex.isEmpty else { return }
        push.received(token: hex)
    }

    /// Polled by the window driver: a pending tap file, as `didReceive` would deliver it.
    @MainActor static func tapIfRequested(_ push: PushCoordinator) {
        let file = FileManager.default.temporaryDirectory.appending(path: "tether-debug-push-open")
        guard let data = try? Data(contentsOf: file) else { return }
        try? FileManager.default.removeItem(at: file)
        guard let userInfo = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let route = PushRoute(userInfo: userInfo) else { return }
        push.open(route)
    }
}
#endif
