import Foundation
import os
import TetherCore

/// The host half of the hook bridge (AD-10, AD-12, E03 story 1): hook requests in, agent state and events out.
///
/// - A request naming a live hosted session (`X-Tether-Session`) is normalized by `ClaudeAdapter`, folded into that
///   `SessionActor` (which reports `agent_state` and `hook_silent` as `SessionUpdate`s through the registry) and
///   appended to the `AgentEventLog` (`ev_seq`, ring, `events.jsonl`, `Event` broadcast).
/// - Any other request is recorded as "observed, not hosted" and changes nothing hosted.
/// - A `PermissionRequest` for a live hosted session also goes to the `ApprovalBroker` once one is attached
///   (`serveApprovals`), which may park it and return Claude Code's decision JSON. Everything else is answered 200
///   with an empty body (no decision).
///
/// `tetherd` calls `AgentBridge.start(registry:server:token:)` at boot (story 1.6), after the TSP server is up.
public actor AgentBridge {
    /// One agent the host sees through its hooks but does not host.
    public struct ObservedAgent: Sendable, Equatable {
        /// Claude Code's own `session_id`, when the payload had one.
        public var agentSessionID: String?
        public var lastKind: EventKind
        /// Unix ms.
        public var lastAt: Int64
        public var count: Int
    }

    /// Most observed agents kept; the oldest is dropped first.
    static let observedLimit = 256

    public nonisolated let registry: SessionRegistry
    public nonisolated let log: AgentEventLog
    private let clock: @Sendable () -> Date
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "hook")
    private var observed: [String: ObservedAgent] = [:]
    private var listener: HookListener?
    private var broker: ApprovalBroker?

    public init(registry: SessionRegistry, log: AgentEventLog, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.registry = registry
        self.log = log
        self.clock = clock
    }

    /// Starts the bridge: the event log on the registry's storage, served by `server`, the `ApprovalBroker` (E03
    /// story 3) wired to `server`, and the hook listener on `127.0.0.1:<port>` (`host.json` `hook_port`, 7342, when
    /// `port` is `nil`; 0 picks an ephemeral port).
    public static func start(registry: SessionRegistry, server: TSPServer, token: HookToken, port: UInt16? = nil,
                             approvals: ApprovalBroker.Configuration = ApprovalBroker.Configuration(),
                             clock: @escaping @Sendable () -> Date = { Date() }) async throws(HookListenerError) -> AgentBridge {
        let log = AgentEventLog(storage: registry.storage)
        let bridge = AgentBridge(registry: registry, log: log, clock: clock)
        let broker = ApprovalBroker(registry: registry, log: log, configuration: approvals, clock: clock)
        await server.serveApprovals(broker)
        await bridge.serveApprovals(broker)
        let listener = try HookListener(port: port ?? registry.settings.hookPort, token: token) { [weak bridge] request in
            await bridge?.handle(request)
        }
        await server.serveEvents(from: log)
        do {
            try await listener.start()
        } catch {
            await log.close()
            throw error
        }
        await bridge.attach(listener)
        return bridge
    }

    private func attach(_ listener: HookListener) {
        self.listener = listener
    }

    /// The listener's bound port, once started.
    public var port: UInt16? { listener?.port }

    /// Cancels pending Approvals, stops the listener and ends the event stream.
    public func stop() async {
        await broker?.shutdown()
        await listener?.stop()
        listener = nil
        await log.close()
    }

    /// Hands permission requests of hosted sessions to `broker` (E03 story 3).
    public func serveApprovals(_ broker: ApprovalBroker) {
        self.broker = broker
    }

    /// The broker permission requests go to, once attached.
    public var approvalBroker: ApprovalBroker? { broker }

    /// Handles one authenticated hook request; returns the answer body (`nil`: empty, no decision).
    @discardableResult
    public func handle(_ request: HookRequest) async -> Data? {
        let now = clock()
        let sessionID = request.sessionHeader.flatMap { WireID(string: $0.lowercased()) }
        let session: SessionActor? = if let sessionID { await registry.session(sessionID) } else { nil }
        guard let event = ClaudeAdapter.event(from: request.body, route: request.route,
                                              sessionID: session == nil ? nil : sessionID, at: now) else {
            logger.debug("hook body is not a Claude Code payload; dropped")
            return nil
        }
        if let session, await session.applyAgentEvent(event) {
            await log.append(event)
            guard request.route == .permission, let broker,
                  let permission = ClaudeAdapter.permission(from: request.body) else { return nil }
            return await broker.park(session: session, permission: permission)
        }
        recordObserved(event)
        return nil
    }

    /// Agents seen but not hosted, most recent first.
    public func observedAgents() -> [ObservedAgent] {
        observed.values.sorted { $0.lastAt > $1.lastAt }
    }

    private func recordObserved(_ event: AgentEvent) {
        var agentSessionID: String?
        if case .string(let value) = event.attrs["agent_session_id"] { agentSessionID = value }
        let key = agentSessionID ?? ""
        var entry = observed[key] ?? ObservedAgent(agentSessionID: agentSessionID, lastKind: event.kind, lastAt: event.at,
                                                   count: 0)
        entry.lastKind = event.kind
        entry.lastAt = event.at
        entry.count += 1
        observed[key] = entry
        if observed.count > Self.observedLimit, let oldest = observed.min(by: { $0.value.lastAt < $1.value.lastAt })?.key {
            observed[oldest] = nil
        }
        logger.info("agent event \(event.kind.rawValue, privacy: .public) observed, not hosted")
    }
}
