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

/// One Approval as the host's events tell it (`approval_raised`, `approval_resolved`, `docs/contracts/agent-events-v1.md`
/// §2): the Inbox history every client rebuilds the same way. It never holds the request's summary or input.
public struct ApprovalRecord: Sendable, Equatable, Identifiable {
    public let requestID: WireID
    public var sessionID: WireID?
    public var tool: String?
    /// When the host raised it.
    public var raisedAt: Date?
    /// `nil` while pending.
    public var outcome: ApprovalOutcome?
    public var resolvedBy: String?
    public var resolvedByName: String?
    public var resolvedAt: Date?

    public var id: WireID { requestID }

    public init(requestID: WireID, sessionID: WireID? = nil, tool: String? = nil, raisedAt: Date? = nil,
                outcome: ApprovalOutcome? = nil, resolvedBy: String? = nil, resolvedByName: String? = nil,
                resolvedAt: Date? = nil) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.tool = tool
        self.raisedAt = raisedAt
        self.outcome = outcome
        self.resolvedBy = resolvedBy
        self.resolvedByName = resolvedByName
        self.resolvedAt = resolvedAt
    }

    /// The time the history sorts and ages by.
    public var lastChange: Date { resolvedAt ?? raisedAt ?? .distantPast }

    /// "Approved on iPhone at 14:02", "Denied on Mac at 14:03", "Expired at 14:10", "Cancelled at 14:11".
    public func statusText(time: (Date) -> String) -> String {
        let when = time(lastChange)
        switch outcome {
        case .approved?, .denied?:
            let verb = outcome == .approved ? "Approved" : "Denied"
            return "\(verb) on \(resolvedByName ?? resolvedBy ?? "another device") at \(when)"
        case .expired?: return "Expired at \(when)"
        case nil: return "Waiting for an answer"
        default: return "Cancelled at \(when)"
        }
    }
}

/// The approvals of one host, keyed by `request_id` (E03 story 3; epic-multi-agent-cockpit story 2): the cards it
/// opens, the pending list the badge counts, and the last 24 h of history rebuilt from the host's approval events.
@MainActor @Observable
public final class ApprovalInboxModel {
    /// How long answered, expired and cancelled approvals stay listed (EXPERIENCE.md, Inbox).
    public static let historyWindow: TimeInterval = 24 * 3600

    public private(set) var cards: [ApprovalCardModel] = []
    /// Every approval the host's events told about, by `request_id`.
    public private(set) var records: [WireID: ApprovalRecord] = [:]
    public private(set) var connected: Bool
    /// This device's id as the host knows it (`local` for the Mac's socket, the TLS identity for a phone): a card
    /// tells "Approved on {this device}" from "Already approved on {another}" by it.
    public private(set) var deviceID: String
    public private(set) var hostName: String
    private let sender: any ApprovalAnswering

    public init(deviceID: String, hostName: String, sender: any ApprovalAnswering, connected: Bool = true) {
        self.deviceID = deviceID
        self.hostName = hostName
        self.sender = sender
        self.connected = connected
    }

    /// Open cards, oldest first: the badge counts these.
    public var pending: [ApprovalCardModel] {
        cards.filter(\.card.isOpen).sorted { $0.card.request.createdAt < $1.card.request.createdAt }
    }

    /// The badge: pending approvals only.
    public var pendingCount: Int { cards.count { $0.card.isOpen } }

    /// Open cards of one session, oldest first (the cockpit's session detail).
    public func pending(for sessionID: WireID) -> [ApprovalCardModel] {
        pending.filter { $0.card.request.sessionID == sessionID }
    }

    public func card(_ requestID: WireID) -> ApprovalCardModel? {
        cards.first { $0.id == requestID }
    }

    /// Answered, expired and cancelled approvals of the last 24 h at `now`, newest first; never one still open here.
    public func history(now: Date) -> [ApprovalRecord] {
        let open = Set(pending.map(\.id))
        return records.values
            .filter { $0.outcome != nil && !open.contains($0.requestID)
                && now.timeIntervalSince($0.lastChange) <= Self.historyWindow }
            .sorted { $0.lastChange != $1.lastChange ? $0.lastChange > $1.lastChange
                : $0.requestID.string > $1.requestID.string }
    }

    /// The Inbox: pending first (oldest first), then the history.
    public func items(now: Date) -> (pending: [ApprovalCardModel], history: [ApprovalRecord]) {
        (pending, history(now: now))
    }

    /// The id the connection's `Hello` carries, once known (iOS creates the link before its first connection).
    public func setDeviceID(_ id: String) {
        deviceID = id
    }

    /// The host's display name, once `Welcome` named it.
    public func setHostName(_ name: String) {
        hostName = name
    }

    /// The host cannot be reached: every card waits ("Waiting for {host}…").
    public func hostUnavailable() {
        receive(.disconnected)
    }

    /// Drops records and finished cards older than the history window.
    public func prune(now: Date) {
        let open = Set(pending.map(\.id))
        records = records.filter { entry in
            open.contains(entry.key) || now.timeIntervalSince(entry.value.lastChange) <= Self.historyWindow
        }
        cards.removeAll { model in
            guard !model.card.isOpen else { return false }
            let raised = Date(timeIntervalSince1970: TimeInterval(model.card.request.createdAt) / 1000)
            let last = records[model.id]?.lastChange ?? raised
            return now.timeIntervalSince(max(last, raised)) > Self.historyWindow
        }
    }

    /// Feeds one event of the host connection: a new `ApprovalRequest` adds a card (once per `request_id`), approval
    /// events and resolutions update the history, and every event reaches every card.
    public func receive(_ event: ClientEvent) {
        switch event {
        case .welcome(let welcome):
            connected = true
            if let name = welcome.hostName { hostName = name }
        case .disconnected:
            connected = false
        case .approvalRequest(let request) where card(request.requestID) == nil:
            cards.append(ApprovalCardModel(card: ApprovalCard(request: request, deviceID: deviceID, hostName: hostName,
                                                              hostConnected: connected), sender: sender))
            var record = records[request.requestID] ?? ApprovalRecord(requestID: request.requestID)
            record.sessionID = request.sessionID
            record.tool = request.tool
            record.raisedAt = record.raisedAt ?? Self.date(request.createdAt)
            records[request.requestID] = record
            return
        case .approvalResolved(let resolved):
            note(resolved.requestID, sessionID: resolved.sessionID, outcome: resolved.outcome, by: resolved.resolvedBy,
                 name: resolved.resolvedByName, at: resolved.at)
        case .event(let message):
            noteEvent(message)
        default: break
        }
        for card in cards {
            card.receive(event)
        }
    }

    private func noteEvent(_ message: EventMessage) {
        guard message.kind == .approvalRaised || message.kind == .approvalResolved, let attrs = message.attrs,
              case .string(let rid)? = attrs["request_id"], let requestID = WireID(string: rid) else { return }
        func text(_ key: String) -> String? {
            if case .string(let value)? = attrs[key] { return value }
            return nil
        }
        var record = records[requestID] ?? ApprovalRecord(requestID: requestID)
        record.sessionID = record.sessionID ?? message.sessionID
        record.tool = record.tool ?? text("tool")
        if message.kind == .approvalRaised {
            record.raisedAt = Self.date(message.at)
            records[requestID] = record
        } else if let outcome = text("outcome") {
            records[requestID] = record
            note(requestID, sessionID: message.sessionID, outcome: ApprovalOutcome(rawValue: outcome),
                 by: text("resolved_by"), name: text("resolved_by_name"), at: message.at)
        }
    }

    private func note(_ requestID: WireID, sessionID: WireID?, outcome: ApprovalOutcome, by: String?, name: String?,
                      at: Int64) {
        var record = records[requestID] ?? ApprovalRecord(requestID: requestID)
        record.sessionID = record.sessionID ?? sessionID
        guard record.outcome == nil else { return }  // the first resolution is the only one (AD-14)
        record.outcome = outcome
        record.resolvedBy = by
        record.resolvedByName = name
        record.resolvedAt = Self.date(at)
        records[requestID] = record
    }

    private static func date(_ millis: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(millis) / 1000)
    }
}
