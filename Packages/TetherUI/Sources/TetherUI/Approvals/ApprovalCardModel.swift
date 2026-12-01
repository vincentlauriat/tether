import Foundation
import Observation
import TetherClient
import TetherCore

/// What the approval card needs to send the owner's answer. `HostConnection` conforms; tests use a fake.
public protocol ApprovalAnswering: Sendable {
    /// Hands the answer to the connection; throws when it cannot be sent.
    func sendApprovalAnswer(_ answer: ApprovalAnswer) async throws
}

extension HostConnection: ApprovalAnswering {
    public func sendApprovalAnswer(_ answer: ApprovalAnswer) async throws {
        try answerApproval(answer)
    }
}

/// The shared approval card (E03 story 3; E04 places it on the Mac, the menu bar and the iPad): an observable
/// wrapper around `ApprovalCard`, the pure state machine in TetherCore.
///
/// The view renders `card`: agent, tool, summary and `toolInputText` with `Text(verbatim:)` (inert: no links, no
/// URL detection), session name, cwd, host and age, then the buttons from `card.buttons` in
/// `ApprovalCard.buttonOrder`, named `ApprovalCard.buttonName(_:)`, stacked full-width at accessibility sizes.
@MainActor @Observable
public final class ApprovalCardModel: Identifiable {
    public private(set) var card: ApprovalCard
    private let sender: any ApprovalAnswering

    public nonisolated var id: WireID { requestID }
    private nonisolated let requestID: WireID

    public init(card: ApprovalCard, sender: any ApprovalAnswering) {
        self.card = card
        self.sender = sender
        requestID = card.request.requestID
    }

    /// Approve or Deny: sends the answer; a failure leaves the Approval pending with Retry.
    public func tap(_ decision: ApprovalDecision) async {
        guard let answer = card.tap(decision) else { return }
        await send(answer)
    }

    /// Retry after "Couldn't reach {host}".
    public func retry() async {
        guard let answer = card.retry() else { return }
        await send(answer)
    }

    private func send(_ answer: ApprovalAnswer) async {
        do {
            try await sender.sendApprovalAnswer(answer)
        } catch {
            card.sendFailed()
        }
    }

    /// Feeds one event of the host connection.
    public func receive(_ event: ClientEvent) {
        switch event {
        case .welcome:
            card.connectionChanged(true)
        case .disconnected:
            card.connectionChanged(false)
        case .approvalRequest(let request) where request.requestID == requestID:
            card.requestRefreshed()
        case .approvalResolved(let resolved):
            card.resolved(resolved)
        case .event(let message):
            card.event(message)
        case .error(let error):
            card.error(error)
        default:
            break
        }
    }

    /// The status line; `time` formats the resolution time (the view passes a short time style).
    public func statusText(time: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }) -> String? {
        card.statusText(time: time)
    }
}

/// The approvals of one host, keyed by `request_id`: the Inbox's pending list and the cards it opens.
@MainActor @Observable
public final class ApprovalInboxModel {
    public private(set) var cards: [ApprovalCardModel] = []
    private let deviceID: String
    private let hostName: String
    private let sender: any ApprovalAnswering
    private var connected = true

    public init(deviceID: String, hostName: String, sender: any ApprovalAnswering) {
        self.deviceID = deviceID
        self.hostName = hostName
        self.sender = sender
    }

    /// Open cards, oldest first: the badge counts these.
    public var pending: [ApprovalCardModel] {
        cards.filter(\.card.isOpen).sorted { $0.card.request.createdAt < $1.card.request.createdAt }
    }

    public func card(_ requestID: WireID) -> ApprovalCardModel? {
        cards.first { $0.id == requestID }
    }

    /// Feeds one event of the host connection: a new `ApprovalRequest` adds a card (once per `request_id`); every
    /// event reaches every card.
    public func receive(_ event: ClientEvent) {
        switch event {
        case .welcome: connected = true
        case .disconnected: connected = false
        case .approvalRequest(let request) where card(request.requestID) == nil:
            cards.append(ApprovalCardModel(card: ApprovalCard(request: request, deviceID: deviceID, hostName: hostName,
                                                              hostConnected: connected), sender: sender))
            return
        default: break
        }
        for card in cards {
            card.receive(event)
        }
    }
}
