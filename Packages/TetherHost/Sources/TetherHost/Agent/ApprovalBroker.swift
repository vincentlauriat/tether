import Foundation
#if canImport(os)
import os
#endif
import TetherCore

/// The Approval broker (AD-10, AD-14, INV-7; E03 story 3): parks a Claude Code `PermissionRequest`, sends it to the
/// devices, and returns the first valid answer to the waiting hook.
///
/// - **No decision at once** (`nil`, the listener answers 200 empty, so the local prompt shows) when the session is in
///   local-only mode or not opted in, when its Mac window is focused, when the tool needs input a plain Approve cannot
///   give (`AskUserQuestion`, `ExitPlanMode`), when no remote device has a live connection or a valid push token, or
///   when the request is too large to show whole (INV-7: the device must see the exact request).
/// - **First valid answer wins.** Every resolution (answer, expiry, cancel) goes through the synchronous `resolve`,
///   which removes the pending entry in one actor turn. An answer is valid only from a device that was sent the
///   request, with its `nonce` (compared in constant time), its session when named, and `approve` or `deny`. Anything
///   else gets `Error(approval.not_pending)` and changes nothing.
/// - **Never auto-approves.** At `hookTimeout − margin` the hook gets no decision and the Approval is `expired`. A hook
///   connection Claude Code drops, or a session that exits, ends the Approval as `cancelled`.
///
/// `tool_input` and the summary leave the broker only inside `ApprovalRequest`: never in logs, `events.jsonl`,
/// `metrics.jsonl` or a push.
public actor ApprovalBroker {
    public struct Configuration: Sendable {
        /// The `PermissionRequest` hook's `timeout` (600 s as installed, `hook-api-v1.md` §5).
        public var hookTimeout: Duration
        /// No decision this long before the hook would time out (AD-10: 30 s).
        public var margin: Duration
        /// Largest encoded `ApprovalRequest` sent; a larger request gets no decision (frames stop at 1 MiB).
        public var maxRequestBytes: Int

        public init(hookTimeout: Duration = .seconds(600), margin: Duration = .seconds(30),
                    maxRequestBytes: Int = 512 * 1024) {
            self.hookTimeout = hookTimeout
            self.margin = margin
            self.maxRequestBytes = maxRequestBytes
        }

        /// How long an Approval stays pending.
        public var lifetime: Duration { max(.zero, hookTimeout - margin) }
    }

    /// Whether a session's permission requests go to the devices (the default for sessions Tether launched).
    public enum Mode: Sendable, Equatable {
        case remote
        case localOnly
    }

    /// What the broker needs from the TSP server.
    public struct Outlet: Sendable {
        /// True when a remote device has a live connection or a valid push token.
        public var canReachDevice: @Sendable () async -> Bool
        /// The devices with a connection past `Hello`: a message delivered next reaches each of them.
        public var readyDevices: @Sendable () async -> Set<String>
        /// Queues the message on every connection past `Hello`.
        public var deliver: @Sendable (TSPMessage) async -> Void
        /// Pushes the approval alert for `(session, request)` to the devices without a live connection.
        public var push: @Sendable (WireID, WireID) async -> Void
        /// The display name of a device id (`local` is the Mac).
        public var deviceName: @Sendable (String) async -> String?

        public init(canReachDevice: @escaping @Sendable () async -> Bool,
                    readyDevices: @escaping @Sendable () async -> Set<String>,
                    deliver: @escaping @Sendable (TSPMessage) async -> Void,
                    push: @escaping @Sendable (WireID, WireID) async -> Void = { _, _ in },
                    deviceName: @escaping @Sendable (String) async -> String? = { _ in nil }) {
            self.canReachDevice = canReachDevice
            self.readyDevices = readyDevices
            self.deliver = deliver
            self.push = push
            self.deviceName = deviceName
        }
    }

    /// How an Approval ended.
    enum Resolution: Sendable, Equatable {
        case decided(ApprovalDecision, message: String?, by: String)
        case expired
        case cancelled

        var outcome: ApprovalOutcome {
            switch self {
            case .decided(let decision, _, _): decision == .approve ? .approved : .denied
            case .expired: .expired
            case .cancelled: .cancelled
            }
        }
    }

    /// Tools whose `allow` needs an `updatedInput` the owner cannot give from the card (hooks docs, "allow with
    /// updatedInput"): they always get no decision.
    static let localOnlyTools: Set<String> = ["AskUserQuestion", "ExitPlanMode"]
    /// Longest deny message passed to Claude Code, in UTF-8 bytes.
    static let maxMessageBytes = 1024

    private struct Pending {
        var request: ApprovalRequest
        /// Devices that were sent the request (INV-7).
        var seenBy: Set<String> = []
        var waiter: CheckedContinuation<Resolution, Never>?
        var timer: Task<Void, Never>?
        var signpost: OSSignpostIntervalState
        var started: ContinuousClock.Instant
    }

    public nonisolated let configuration: Configuration
    private let registry: SessionRegistry
    private let log: AgentEventLog
    private let metricsURL: URL
    private let clock: @Sendable () -> Date
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "approval")
    private let signposter = OSSignposter(subsystem: TetherConstants.logSubsystem, category: "approval")
    private var outlet: Outlet?
    private var pending: [WireID: Pending] = [:]
    /// Resolutions that happened before their `park` started waiting.
    private var finished: [WireID: Resolution] = [:]
    private var modes: [WireID: Mode] = [:]
    private var focused: Set<WireID> = []

    public init(registry: SessionRegistry, log: AgentEventLog, configuration: Configuration = Configuration(),
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.registry = registry
        self.log = log
        self.configuration = configuration
        metricsURL = registry.storage.metricsURL
        self.clock = clock
    }

    /// Connects the broker to the TSP server (`TSPServer.serveApprovals`). Without an outlet nothing is parked.
    public func connect(_ outlet: Outlet) {
        self.outlet = outlet
    }

    // MARK: - Session policy

    /// Sets a session's approval mode (default `.remote`).
    public func setMode(_ mode: Mode, for sessionID: WireID) {
        modes[sessionID] = mode == .remote ? nil : mode
    }

    /// `host.session_focus`: while a session's Mac window is focused its requests stay local.
    public func setFocused(_ isFocused: Bool, sessionID: WireID) {
        if isFocused { focused.insert(sessionID) } else { focused.remove(sessionID) }
    }

    /// The Mac's local link closed: no session window is focused any more.
    public func clearFocus() {
        focused.removeAll()
    }

    /// Whether a session's Mac window is focused (tests).
    func isFocused(_ sessionID: WireID) -> Bool {
        focused.contains(sessionID)
    }

    // MARK: - Hook side

    /// Handles one `PermissionRequest` for a live hosted session. Returns the hook's answer body: the decision JSON,
    /// or `nil` for no decision. Waits until the Approval is resolved; cancelling the calling task (the hook
    /// connection closed) resolves it as `cancelled`.
    public func park(session: SessionActor, permission: ClaudeAdapter.Permission) async -> Data? {
        let sessionID = session.id
        let received = clock()
        guard modes[sessionID, default: .remote] == .remote, !focused.contains(sessionID),
              !Self.localOnlyTools.contains(permission.tool) else {
            logger.info("approval stays local for session \(sessionID.string, privacy: .public): session policy or tool")
            return nil
        }
        guard let outlet, await outlet.canReachDevice() else {
            logger.info("approval stays local for session \(sessionID.string, privacy: .public): no device can answer")
            return nil
        }
        let info = await session.info
        let createdAt = SessionMeta.unixMillis(received)
        let lifetimeMillis = Int64(configuration.lifetime.components.seconds) * 1000
            + configuration.lifetime.components.attoseconds / 1_000_000_000_000_000
        let request = ApprovalRequest(
            requestID: WireID.makeV7(now: received), sessionID: sessionID, nonce: Base64URLBytes(PairingProof.randomBytes()),
            tool: permission.tool, summary: permission.summary, createdAt: createdAt,
            expiresAt: createdAt + lifetimeMillis, toolInput: permission.toolInput, sessionName: info.name,
            cwd: info.cwd, agentKind: info.agentKind ?? .claudeCode)
        guard let encoded = try? TSPMessage.approvalRequest(request).encodedFrame(),
              encoded.count <= configuration.maxRequestBytes else {
            logger.notice("approval stays local for session \(sessionID.string, privacy: .public): request too large")
            return nil
        }
        let requestID = request.requestID
        // From here on the entry exists before any suspension, so an answer, expiry or cancel can never be lost.
        let state = signposter.beginInterval("approval", id: signposter.makeSignpostID(), "hook.in")
        pending[requestID] = Pending(request: request, signpost: state, started: .now)
        let lifetime = configuration.lifetime
        pending[requestID]?.timer = Task { [weak self] in
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled else { return }
            await self?.finish(requestID, .expired)
        }
        writeMetric(["metric": "hook.in", "at": createdAt, "request_id": requestID.string,
                     "session_id": sessionID.string, "tool": permission.tool])
        logger.info("approval \(requestID.string, privacy: .public) raised for session \(sessionID.string, privacy: .public)")

        let resolution = await withTaskCancellationHandler {
            await log.append(event(.approvalRaised, request: request, attrs: [:]))
            // Marked seen before the frame is queued, so a fast answer is never refused as blind. A device that
            // finishes `Hello` after this gets the request with the pending list instead (`pendingRequests`).
            let devices = await outlet.readyDevices()
            pending[requestID]?.seenBy.formUnion(devices)
            await outlet.deliver(.approvalRequest(request))
            await outlet.push(sessionID, requestID)
            return await withCheckedContinuation { (continuation: CheckedContinuation<Resolution, Never>) in
                if let done = finished.removeValue(forKey: requestID) {
                    continuation.resume(returning: done)
                } else if pending[requestID] != nil {
                    pending[requestID]?.waiter = continuation
                } else {
                    continuation.resume(returning: .cancelled)
                }
            }
        } onCancel: {
            Task { [weak self] in await self?.finish(requestID, .cancelled) }
        }
        return Self.body(for: resolution)
    }

    /// The hook answer for `resolution`: Claude Code's `PermissionRequest` decision JSON, or `nil` (no decision).
    static func body(for resolution: Resolution) -> Data? {
        guard case .decided(let decision, let message, _) = resolution else { return nil }
        var decisionObject: [String: Any] = ["behavior": decision == .approve ? "allow" : "deny"]
        if decision == .deny, let message, !message.isEmpty {
            decisionObject["message"] = ClaudeAdapter.clip(message, maxBytes: maxMessageBytes)
        }
        let object: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest",
                                                            "decision": decisionObject]]
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    // MARK: - Device side

    /// The requests still pending, recorded as seen by `deviceID` (sent after `Welcome`, TSP §9).
    public func pendingRequests(for deviceID: String) -> [ApprovalRequest] {
        for id in pending.keys {
            pending[id]?.seenBy.insert(deviceID)
        }
        return pending.values.map(\.request).sorted { ($0.createdAt, $0.requestID.string) < ($1.createdAt, $1.requestID.string) }
    }

    /// Ids of the pending Approvals (tests, the Mac UI).
    public var pendingIDs: [WireID] { Array(pending.keys) }

    /// An `ApprovalAnswer` from `deviceID`. Returns `nil` when it won, or the error to send back.
    public func answer(_ answer: ApprovalAnswer, from deviceID: String) async -> ProtocolError? {
        let requestID = answer.requestID
        guard let entry = pending[requestID], entry.seenBy.contains(deviceID),
              Self.constantTimeEqual(entry.request.nonce.data, answer.nonce.data),
              answer.sessionID == nil || answer.sessionID == entry.request.sessionID,
              answer.decision == .approve || answer.decision == .deny,
              resolve(requestID, .decided(answer.decision, message: answer.message, by: deviceID)) else {
            logger.notice("approval answer from device \(deviceID, privacy: .public) refused: not pending")
            return ProtocolError(.approvalNotPending, message: "this request is no longer pending", ref: requestID.string)
        }
        await announce(entry, .decided(answer.decision, message: answer.message, by: deviceID))
        return nil
    }

    /// The session ended: its pending Approvals are cancelled.
    public func sessionEnded(_ sessionID: WireID) async {
        for (id, entry) in pending where entry.request.sessionID == sessionID {
            await finish(id, .cancelled)
        }
        modes[sessionID] = nil
        focused.remove(sessionID)
    }

    /// Shutdown: every pending Approval is cancelled, so each parked hook gets its (empty) answer.
    public func shutdown() async {
        for id in pending.keys {
            await finish(id, .cancelled)
        }
        outlet = nil
    }

    // MARK: - Resolution

    /// The one place an Approval leaves `pending`, in a single actor turn. False when it was not pending.
    private func resolve(_ requestID: WireID, _ resolution: Resolution) -> Bool {
        guard let entry = pending.removeValue(forKey: requestID) else { return false }
        entry.timer?.cancel()
        if let waiter = entry.waiter {
            waiter.resume(returning: resolution)
        } else {
            finished[requestID] = resolution
        }
        return true
    }

    private func finish(_ requestID: WireID, _ resolution: Resolution) async {
        guard let entry = pending[requestID], resolve(requestID, resolution) else { return }
        await announce(entry, resolution)
    }

    /// Broadcasts `ApprovalResolved`, logs `approval_resolved` and writes `decision.out`.
    private func announce(_ entry: Pending, _ resolution: Resolution) async {
        let request = entry.request
        let now = clock()
        var resolvedBy: String?
        var resolvedByName: String?
        if case .decided(_, _, let by) = resolution {
            resolvedBy = by
            resolvedByName = await outlet?.deviceName(by)
        }
        let resolved = ApprovalResolved(requestID: request.requestID, sessionID: request.sessionID,
                                        outcome: resolution.outcome, at: SessionMeta.unixMillis(now),
                                        resolvedBy: resolvedBy, resolvedByName: resolvedByName)
        signposter.endInterval("approval", entry.signpost, "decision.out")
        let elapsed = ContinuousClock.now - entry.started
        let millis = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        var line: [String: Any] = ["metric": "decision.out", "at": resolved.at, "request_id": request.requestID.string,
                                   "session_id": request.sessionID.string, "outcome": resolution.outcome.rawValue,
                                   "duration_ms": (millis * 1000).rounded() / 1000]
        if let resolvedBy { line["resolved_by"] = resolvedBy }
        writeMetric(line)
        var attrs: [String: JSONValue] = ["outcome": .string(resolution.outcome.rawValue)]
        if let resolvedBy { attrs["resolved_by"] = .string(resolvedBy) }
        if let resolvedByName { attrs["resolved_by_name"] = .string(ClaudeAdapter.clip(resolvedByName)) }
        await log.append(event(.approvalResolved, request: request, attrs: attrs))
        await outlet?.deliver(.approvalResolved(resolved))
        // Approved or denied on a device: Claude Code goes on, so the session leaves `waiting_for_approval` now
        // rather than at its next hook event (every cockpit row and the Mac's menu bar dot follow the host's state,
        // AD-12). Expired and cancelled leave it: the local prompt is showing, the owner is still needed at the Mac.
        if case .decided = resolution, !pending.values.contains(where: { $0.request.sessionID == request.sessionID }) {
            await registry.session(request.sessionID)?.approvalAnswered()
        }
        logger.info("approval \(request.requestID.string, privacy: .public) \(resolution.outcome.rawValue, privacy: .public)")
    }

    private func event(_ kind: EventKind, request: ApprovalRequest, attrs: [String: JSONValue]) -> AgentEvent {
        var attrs = attrs
        attrs["request_id"] = .string(request.requestID.string)
        attrs["tool"] = .string(request.tool)
        return AgentEvent(eventID: WireID.makeV7(now: clock()), sessionID: request.sessionID,
                          agentKind: request.agentKind ?? .claudeCode, kind: kind,
                          at: SessionMeta.unixMillis(clock()), attrs: attrs)
    }

    private func writeMetric(_ line: [String: Any]) {
        ResumeMetrics.appendLine(line, to: metricsURL, logger: logger)
    }

    static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        var difference: UInt8 = 0
        for (x, y) in zip(a, b) {
            difference |= x ^ y
        }
        return difference == 0
    }
}
