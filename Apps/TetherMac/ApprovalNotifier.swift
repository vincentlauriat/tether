import AppKit
import Foundation
import Observation
import TetherCore
import TetherUI
@preconcurrency import UserNotifications

/// Whether the Mac may post notifications (EXPERIENCE.md#permission-states, Notifications (Mac)).
enum NotificationPermission: Sendable, Equatable {
    case notDetermined
    case allowed
    case denied
}

/// The system notification center, behind a seam: tests and the e2e never ask for the real authorization (it is
/// stored per bundle on the owner's Mac and shows a system prompt).
@MainActor
protocol ApprovalNotificationCenter: AnyObject {
    func permission() async -> NotificationPermission
    /// Shows the system prompt once; returns whether notifications are allowed.
    func requestPermission() async -> Bool
    func post(id: String, title: String, subtitle: String, body: String) async
    func remove(id: String)
    /// Whether this center may show the system prompt (false for the inert one).
    var canAsk: Bool { get }
    /// Called with the notification's id when the owner clicks it.
    var onOpen: (@MainActor (String) -> Void)? { get set }
}

/// The Mac notification for approvals (epic-multi-agent-cockpit story 2, R5): when an Approval arrives while the
/// cockpit is closed, the first one asks for permission, then each posts a local notification that opens that
/// Approval in the cockpit. The notification never leaves the Mac (no APNs). Denied: the menu bar glyph's orange dot
/// still shows, and Settings → Notifications says notifications are off.
@MainActor @Observable
final class ApprovalNotifier {
    private(set) var permission: NotificationPermission = .notDetermined
    @ObservationIgnored private let center: any ApprovalNotificationCenter
    @ObservationIgnored private var asked = false

    init(center: any ApprovalNotificationCenter) {
        self.center = center
    }

    /// Opens the approval with this `request_id` (the cockpit selects it).
    var onOpen: (@MainActor (WireID) -> Void)? {
        didSet {
            let open = onOpen
            center.onOpen = { id in
                if let requestID = WireID(string: id) { open?(requestID) }
            }
        }
    }

    /// Reads the current setting (Settings → Notifications).
    func refresh() async {
        permission = await center.permission()
    }

    /// A new Approval: notifies only while the cockpit is closed.
    func approvalRaised(_ card: ApprovalCard, cockpitOpen: Bool) async {
        guard !cockpitOpen, card.isOpen else { return }
        if permission == .notDetermined {
            permission = await center.permission()
        }
        if permission == .notDetermined, !asked, center.canAsk {
            asked = true
            permission = await center.requestPermission() ? .allowed : .denied
        }
        guard permission == .allowed else { return }
        let request = card.request
        let project = request.cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? request.sessionName ?? "a session"
        await center.post(id: request.requestID.string, title: "\(card.agentName) needs approval",
                          subtitle: "\(project) on \(card.hostName)",
                          body: "\(request.tool): \(request.summary)")
    }

    /// The Approval ended (answered anywhere, expired, cancelled): its notification goes away.
    func approvalEnded(_ requestID: WireID) {
        center.remove(id: requestID.string)
    }
}

/// `UNUserNotificationCenter`, for the real app.
@MainActor
final class SystemNotificationCenter: NSObject, ApprovalNotificationCenter, UNUserNotificationCenterDelegate {
    var onOpen: (@MainActor (String) -> Void)?
    let canAsk = true
    private let center = UNUserNotificationCenter.current()

    override init() {
        super.init()
        center.delegate = self
    }

    func permission() async -> NotificationPermission {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .notDetermined
        case .denied: .denied
        default: .allowed
        }
    }

    func requestPermission() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func post(id: String, title: String, subtitle: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = subtitle
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func remove(id: String) {
        center.removeDeliveredNotifications(withIdentifiers: [id])
        center.removePendingNotificationRequests(withIdentifiers: [id])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        await MainActor.run { onOpen?(id) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

/// No notifications at all (tests, `-TetherNotifications off`): permission reads as not decided and is never asked.
@MainActor
final class InertNotificationCenter: ApprovalNotificationCenter {
    var onOpen: (@MainActor (String) -> Void)?
    let canAsk = false
    func permission() async -> NotificationPermission { .notDetermined }
    func requestPermission() async -> Bool { false }
    func post(id: String, title: String, subtitle: String, body: String) async {}
    func remove(id: String) {}
}
