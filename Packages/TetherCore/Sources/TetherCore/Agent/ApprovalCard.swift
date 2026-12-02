import Foundation

/// The shared approval card's state machine (EXPERIENCE.md "Approval states"; E03 story 3), as a pure value.
///
/// It is fed what the client sees: the `ApprovalRequest`, the owner's taps, the outcome of sending the answer, the
/// host's `ApprovalResolved` (or the `approval_resolved` `Event` replayed after a reconnect), `Error(approval.not_pending)`
/// and the connection state. Rules:
/// - nothing ever shows "Approved" before the host's `ApprovalResolved` (no optimistic success);
/// - a failed send keeps the Approval pending, with Retry;
/// - while the host is not connected the buttons are disabled ("Waiting for {host}…");
/// - a final state is sticky, except that a host resolution replaces "no longer valid" (it says more).
///
/// Agent-supplied text (`tool`, `summary`, `tool_input`) is exposed only as plain `String`s. Views render them inert:
/// `Text(verbatim:)`, no links, no URL detection (spine AI boundaries).
public struct ApprovalCard: Sendable, Equatable, Identifiable {
    public enum Phase: Sendable, Equatable {
        /// Waiting for the owner; both buttons enabled when connected.
        case pending
        /// The answer is on its way; the tapped button shows progress, the other is disabled.
        case sending(ApprovalDecision)
        /// The answer could not be sent; the Approval is still pending. Retry resends this decision.
        case couldNotDeliver(ApprovalDecision)
        /// The host resolved the Approval (`approved` or `denied`): on this device when `here`, else elsewhere.
        case resolved(outcome: ApprovalOutcome, here: Bool, device: String?, at: Date)
        /// Nobody answered in time: the agent fell back to its own prompt (INV-7: never approved).
        case expired
        /// The host refused the answer (`approval.not_pending`) or the request was cancelled.
        case noLongerValid
    }

    /// What the decision buttons look like.
    public struct Buttons: Sendable, Equatable {
        public var visible: Bool
        public var approveEnabled: Bool
        public var denyEnabled: Bool
        /// The button showing progress, if any.
        public var busy: ApprovalDecision?
        /// The Retry button ("Couldn't reach {host}").
        public var retry: Bool
    }

    public let request: ApprovalRequest
    /// The device this card runs on (`Hello.device_id`).
    public let deviceID: String
    /// The host's display name, for "Waiting for {host}…" and "Couldn't reach {host}".
    public let hostName: String
    public private(set) var phase: Phase = .pending
    public private(set) var hostConnected: Bool

    public var id: WireID { request.requestID }

    public init(request: ApprovalRequest, deviceID: String, hostName: String, hostConnected: Bool = true) {
        self.request = request
        self.deviceID = deviceID
        self.hostName = hostName
        self.hostConnected = hostConnected
    }

    /// Whether the card can still be answered.
    public var isOpen: Bool {
        switch phase {
        case .pending, .sending, .couldNotDeliver: true
        case .resolved, .expired, .noLongerValid: false
        }
    }

    // MARK: - Inputs

    /// The owner tapped Approve or Deny: returns the answer to send, or `nil` when the card cannot be answered now.
    public mutating func tap(_ decision: ApprovalDecision) -> ApprovalAnswer? {
        guard hostConnected, decision == .approve || decision == .deny else { return nil }
        switch phase {
        case .pending, .couldNotDeliver:
            phase = .sending(decision)
            return ApprovalAnswer(requestID: request.requestID, nonce: request.nonce, decision: decision,
                                  sessionID: request.sessionID)
        default:
            return nil
        }
    }

    /// Retry after "Couldn't reach {host}": resends the same decision.
    public mutating func retry() -> ApprovalAnswer? {
        guard case .couldNotDeliver(let decision) = phase else { return nil }
        return tap(decision)
    }

    /// The answer could not be handed to the connection.
    public mutating func sendFailed() {
        guard case .sending(let decision) = phase else { return }
        phase = .couldNotDeliver(decision)
    }

    /// The connection to the host went up or down. An answer in flight when it drops may not have arrived: the card
    /// offers Retry; the host refuses a duplicate, and a resolution it already made arrives as `ApprovalResolved`.
    public mutating func connectionChanged(_ connected: Bool) {
        hostConnected = connected
        if !connected, case .sending(let decision) = phase {
            phase = .couldNotDeliver(decision)
        }
    }

    /// The host sent the request again (after a reconnect): it is still pending there.
    public mutating func requestRefreshed() {
        if phase == .noLongerValid { phase = .pending }
    }

    /// `ApprovalResolved` for this request.
    public mutating func resolved(_ message: ApprovalResolved) {
        guard message.requestID == request.requestID else { return }
        apply(outcome: message.outcome, by: message.resolvedBy, name: message.resolvedByName, at: message.at)
    }

    /// An `approval_resolved` `Event` (replayed after a reconnect) for this request.
    public mutating func event(_ message: EventMessage) {
        guard message.kind == .approvalResolved, let attrs = message.attrs,
              case .string(let rid)? = attrs["request_id"], rid == request.requestID.string,
              case .string(let outcome)? = attrs["outcome"] else { return }
        var by: String?
        if case .string(let value)? = attrs["resolved_by"] { by = value }
        var name: String?
        if case .string(let value)? = attrs["resolved_by_name"] { name = value }
        apply(outcome: ApprovalOutcome(rawValue: outcome), by: by, name: name, at: message.at)
    }

    /// An `Error` from the host; only `approval.not_pending` about this request matters.
    public mutating func error(_ error: ProtocolError) {
        guard error.code == TetherError.approvalNotPending.wireCode, error.ref == request.requestID.string else { return }
        if isOpen { phase = .noLongerValid }
    }

    private mutating func apply(outcome: ApprovalOutcome, by: String?, name: String?, at: Int64) {
        switch phase {
        case .resolved, .expired:
            return
        case .pending, .sending, .couldNotDeliver, .noLongerValid:
            break
        }
        let date = Date(timeIntervalSince1970: TimeInterval(at) / 1000)
        switch outcome {
        case .approved, .denied:
            phase = .resolved(outcome: outcome, here: by == deviceID, device: name ?? by, at: date)
        case .expired:
            phase = .expired
        default:
            phase = .noLongerValid
        }
    }

    // MARK: - Presentation

    /// "Claude Code", or "The agent" when the host did not say.
    public var agentName: String {
        switch request.agentKind {
        case .claudeCode?: "Claude Code"
        case .codex?: "Codex"
        default: "The agent"
        }
    }

    /// `tool_input` as inert, pretty-printed JSON text (sorted keys), or `""` without one.
    public var toolInputText: String {
        guard let input = request.toolInput else { return "" }
        if case .string(let text) = input { return text }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(input) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Seconds since the host raised the request.
    public func age(now: Date) -> TimeInterval {
        max(0, now.timeIntervalSince1970 - TimeInterval(request.createdAt) / 1000)
    }

    public var buttons: Buttons {
        switch phase {
        case .pending:
            Buttons(visible: true, approveEnabled: hostConnected, denyEnabled: hostConnected, busy: nil, retry: false)
        case .sending(let decision):
            Buttons(visible: true, approveEnabled: false, denyEnabled: false, busy: decision, retry: false)
        case .couldNotDeliver:
            Buttons(visible: true, approveEnabled: hostConnected, denyEnabled: hostConnected, busy: nil,
                    retry: hostConnected)
        case .resolved, .expired, .noLongerValid:
            Buttons(visible: false, approveEnabled: false, denyEnabled: false, busy: nil, retry: false)
        }
    }

    /// The decision buttons in reading order: Deny, then Approve. At accessibility sizes they stack vertically,
    /// full-width, in this order (EXPERIENCE.md accessibility floor).
    public static let buttonOrder: [ApprovalDecision] = [.deny, .approve]

    /// Whether the buttons stack vertically, full-width.
    public static func stacksButtons(accessibilitySize: Bool) -> Bool {
        accessibilitySize
    }

    /// The Voice Control / VoiceOver name of a decision button.
    public static func buttonName(_ decision: ApprovalDecision) -> String {
        decision == .approve ? "Approve" : "Deny"
    }

    /// The card's status line, or `nil` for a pending card with nothing to say. `time` formats the resolution time.
    public func statusText(time: (Date) -> String) -> String? {
        switch phase {
        case .pending, .couldNotDeliver:
            if !hostConnected { return "Waiting for \(hostName)…" }
            if case .couldNotDeliver = phase { return "Couldn't reach \(hostName). Your answer wasn't sent." }
            return nil
        case .sending:
            return nil
        case .resolved(let outcome, let here, let device, let at):
            let verb = outcome == .approved ? "approved" : "denied"
            let place = device ?? "another device"
            return here ? "\(verb.capitalized) on \(place) at \(time(at))"
                : "Already \(verb) on \(place) at \(time(at))"
        case .expired:
            return "Expired. \(agentName) moved on."
        case .noLongerValid:
            return "This request is no longer valid."
        }
    }
}
