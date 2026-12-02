import Foundation
import Testing
import TetherClient
import TetherCore
@testable import TetherUI

/// The iPhone and iPad cockpit model (epic-multi-agent-cockpit story 3): `RemoteHostLink` in attention order, its
/// approvals answered with this device's id, the cross-host Inbox, and the dates behind the offline headers.
@MainActor @Suite struct IOSCockpitTests {
    static let base: Int64 = 1_764_547_200_000
    static func date(_ millis: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(millis) / 1000) }

    static func session(_ name: String, _ state: AgentStateName?, created: Int64 = base,
                        exited: Int32? = nil) -> SessionInfo {
        SessionInfo(sessionID: WireID.makeV7(), state: exited == nil ? .running : .exited, cols: 80, rows: 24,
                    outSeq: 0, createdAt: created, name: name, cwd: "/p/\(name)", agentKind: state == nil ? nil : .claudeCode,
                    agentState: state, exitCode: exited)
    }

    static func welcome(_ sessions: [SessionInfo], host: String = "h1", name: String = "Studio") -> ClientEvent {
        .welcome(Welcome(proto: 1, hostID: host, hostVersion: "1", sessions: sessions, evSeq: 0, hostName: name))
    }

    static func request(_ session: WireID, at createdAt: Int64, tool: String = "Bash") -> ApprovalRequest {
        ApprovalRequest(requestID: WireID.makeV7(), sessionID: session, nonce: Base64URLBytes([1, 2]), tool: tool,
                        summary: "make", createdAt: createdAt, expiresAt: createdAt + 570_000,
                        toolInput: .object(["command": .string("make")]), sessionName: "api", cwd: "/p",
                        agentKind: .claudeCode)
    }

    final class Clock {
        var now = Date(timeIntervalSince1970: 1_764_547_260)  // base + 60 s
    }

    func link(_ clock: Clock, host: String = "h1", name: String = "Studio") -> RemoteHostLink {
        RemoteHostLink(hostID: host, name: name, now: { clock.now })
    }

    @Test func sessionsFollowTheAttentionOrderTheMacUses() {
        let clock = Clock()
        let link = link(clock)
        let idle = Self.session("idle", .idle, created: Self.base + 5)
        let running = Self.session("running", .working, created: Self.base + 4)
        let waiting = Self.session("waiting", .waitingForInput, created: Self.base + 3)
        let approval = Self.session("approval", .waitingForApproval, created: Self.base + 2)
        let done = Self.session("done", nil, created: Self.base + 6, exited: 0)
        let failed = Self.session("failed", nil, created: Self.base + 1, exited: 2)
        link.route(Self.welcome([idle, running, waiting, approval, done, failed]))
        #expect(link.sessions.map(\.name) == ["approval", "waiting", "failed", "running", "idle", "done"])

        // Running → Needs approval: to the top; within a group the latest change comes first.
        var announced: [String] = []
        link.announce = { announced.append($0) }
        clock.now = Self.date(Self.base + 120_000)
        link.route(.sessionUpdate(SessionUpdate(sessionID: running.sessionID, agentState: .waitingForApproval)))
        #expect(link.sessions.map(\.name).prefix(2) == ["running", "approval"])
        #expect(announced == ["Claude Code, running: Needs approval"])
        // The host leaves waiting_for_approval once answered (story 4.3 host fix): back among the Running.
        link.route(.sessionUpdate(SessionUpdate(sessionID: running.sessionID, agentState: .working)))
        #expect(link.sessions.map(\.name) == ["approval", "waiting", "failed", "running", "idle", "done"])
    }

    @Test func approvalsAreAnsweredAsThisDeviceAndNeverWhileDown() async {
        let clock = Clock()
        let link = link(clock)
        link.adopt(HostConnection(deviceID: "phone-1"))
        #expect(link.inbox.deviceID == "phone-1", "the TLS identity the Hello carries")
        let api = Self.session("api", .waitingForApproval)
        link.route(Self.welcome([api]))
        let request = Self.request(api.sessionID, at: Self.base)
        link.route(.approvalRequest(request))
        let card = try! #require(link.pendingApproval(for: api.sessionID))
        #expect(card.card.hostName == "Studio" && card.card.buttons.approveEnabled)
        #expect(link.inbox.pendingCount == 1)

        // Answered here: "Approved on …", never "Already approved".
        link.route(.approvalResolved(ApprovalResolved(requestID: request.requestID, sessionID: api.sessionID,
                                                      outcome: .approved, at: Self.base + 5_000,
                                                      resolvedBy: "phone-1", resolvedByName: "Vincent's iPhone")))
        #expect(card.statusText(time: { _ in "10:00" }) == "Approved on Vincent's iPhone at 10:00")
        #expect(link.pendingApproval(for: api.sessionID) == nil && link.inbox.pendingCount == 0)

        // A second request while the host is unreachable: buttons wait for the host; a tap is not sent anywhere.
        let second = Self.request(api.sessionID, at: Self.base + 10_000)
        link.route(.approvalRequest(second))
        link.setUnreachable(true)
        let waiting = try! #require(link.pendingApproval(for: api.sessionID))
        #expect(waiting.statusText() == "Waiting for Studio…" && !waiting.card.buttons.approveEnabled)
        link.route(Self.welcome([api]))
        #expect(waiting.card.buttons.approveEnabled, "the host is back")
        await waiting.tap(.approve)  // the connection is not really up: the send throws, the card offers Retry
        #expect(waiting.statusText() == "Couldn't reach Studio. Your answer wasn't sent.")
        #expect(waiting.card.buttons.retry && waiting.card.isOpen, "never an optimistic Approved (INV-7)")
    }

    @Test func theInboxMergesHostsPendingFirstThenHistoryNewestFirst() {
        let clock = Clock()
        clock.now = Self.date(Self.base + 600_000)
        let studio = link(clock, host: "h1", name: "Studio")
        let laptop = link(clock, host: "h2", name: "Laptop")
        let api = Self.session("api", .waitingForApproval), web = Self.session("web", .waitingForApproval)
        studio.route(Self.welcome([api], host: "h1", name: "Studio"))
        laptop.route(Self.welcome([web], host: "h2", name: "Laptop"))
        let late = Self.request(api.sessionID, at: Self.base + 300_000)
        let early = Self.request(web.sessionID, at: Self.base + 100_000)
        studio.route(.approvalRequest(late))
        laptop.route(.approvalRequest(early))
        let answered = WireID.makeV7(), expired = WireID.makeV7()
        func event(_ seq: UInt64, _ kind: EventKind, _ id: WireID, _ session: WireID, at: Int64,
                   _ extra: [String: String] = [:]) -> ClientEvent {
            var attrs: [String: JSONValue] = ["request_id": .string(id.string), "tool": .string("Write")]
            for (key, value) in extra { attrs[key] = .string(value) }
            return .event(EventMessage(evSeq: seq, eventID: WireID.makeV7(), kind: kind, at: at, sessionID: session,
                                       attrs: attrs))
        }
        studio.route(event(1, .approvalResolved, answered, api.sessionID, at: Self.base + 50_000,
                           ["outcome": "approved", "resolved_by": "local", "resolved_by_name": "Studio"]))
        laptop.route(event(1, .approvalResolved, expired, web.sessionID, at: Self.base + 200_000, ["outcome": "expired"]))

        let hosts = [studio, laptop]
        let inbox = CockpitInbox(links: hosts, now: clock.now)
        #expect(inbox.pending.map(\.id) == [early.requestID, late.requestID], "oldest first, across hosts")
        #expect(inbox.pending.map(\.hostID) == ["h2", "h1"])
        #expect(inbox.oldest?.id == early.requestID)
        #expect(inbox.badge == 2, "pending only")
        #expect(inbox.history.map(\.id) == [expired, answered], "newest first")
        #expect(inbox.history.map(\.hostName) == ["Laptop", "Studio"])
        #expect(inbox.history.first?.sessionName == "web")
        #expect(inbox.history.last?.record.statusText(time: { _ in "10:00" }) == "Approved on Studio at 10:00")

        // Older than 24 h: gone from the history.
        let tomorrow = CockpitInbox(links: hosts, now: Self.date(Self.base + 25 * 3_600_000))
        #expect(tomorrow.history.isEmpty && tomorrow.badge == 2)
    }

    @Test func lastSeenDatesTheCachedAndTheLostRows() {
        let clock = Clock()
        let link = link(clock)
        let api = Self.session("api", .working)
        let seen = Self.date(Self.base - 3_600_000)
        link.seed(sessions: [api], seenAt: seen)
        #expect(link.sessions.map(\.name) == ["api"] && link.lastSeen == seen && !link.isLive)
        #expect(link.cacheSnapshot?.seenAt == seen)

        clock.now = Self.date(Self.base + 1_000)
        link.route(Self.welcome([api]))
        #expect(link.lastSeen == clock.now && link.cacheSnapshot?.seenAt == clock.now)
        link.seed(sessions: [], seenAt: seen)
        #expect(link.sessions.count == 1, "a live host ignores the cache")

        clock.now = Self.date(Self.base + 9_000)
        link.route(.disconnected)
        #expect(!link.isLive && link.lastSeen == clock.now, "last seen when the link dropped")
        #expect(link.sessions.map(\.name) == ["api"], "rows keep their last known status")
        #expect(link.inbox.connected == false)
    }

    @Test func hostHeadersSayHowOldTheRowsAre() {
        let clock = Clock()
        let link = link(clock)
        #expect(link.header(.connecting, now: clock.now)
            == RemoteHostLink.Header(text: "Connecting to Studio…", symbol: nil))
        #expect(link.header(.offline, now: clock.now)
            == RemoteHostLink.Header(text: "Studio is asleep or offline.", symbol: "moon.zzz"))
        link.seed(sessions: [Self.session("api", .working)], seenAt: Self.date(Self.base - 240_000))
        #expect(link.header(.connecting, now: clock.now)
            == RemoteHostLink.Header(text: "Updated 5 min ago", symbol: nil), "reconnecting with cached rows")
        #expect(link.header(.offline, now: clock.now)
            == RemoteHostLink.Header(text: "Last seen 5 min ago", symbol: "moon.zzz"))
        link.route(Self.welcome([]))
        #expect(link.header(.connected(sessions: 0), now: clock.now) == nil, "normal: no chrome")
        #expect(link.header(.revoked, now: clock.now)?.text == "Removed this device")
    }
}
