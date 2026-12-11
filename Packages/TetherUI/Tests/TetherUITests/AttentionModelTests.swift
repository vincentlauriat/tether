import Foundation
import Observation
import Synchronization
import Testing
import TetherClient
import TetherCore
@testable import TetherUI

/// A clock the links read for "last activity" (a waiting episode's start).
@MainActor final class AttentionTestClock {
    var now = Date(timeIntervalSince1970: 1_764_547_200)
    func advance(_ seconds: TimeInterval) { now += seconds }
}

/// Tether Remote's attention (epic-remote-mac-client story 2): marks, ring, panel, ⌘⇧U and notifications come from
/// the links' current state, a read set and episode keys.
@MainActor @Suite struct AttentionModelTests {
    static let base: Int64 = 1_764_547_200_000

    let clock = AttentionTestClock()
    let api = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0, createdAt: 1,
                          cwd: "/srv/api", agentKind: .claudeCode, agentState: .working)
    let web = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0, createdAt: 2,
                          name: "web", cwd: "/srv/web", agentKind: .claudeCode, agentState: .working)

    func link(_ hostID: String, _ name: String, _ sessions: [SessionInfo]) -> RemoteHostLink {
        let clock = clock
        let link = RemoteHostLink(hostID: hostID, name: name, now: { clock.now })
        link.route(.welcome(Welcome(proto: 1, hostID: hostID, hostVersion: "1", sessions: sessions, evSeq: 0,
                                    hostName: name)))
        return link
    }

    func request(_ session: SessionInfo, at createdAt: Int64) -> ApprovalRequest {
        ApprovalRequest(requestID: WireID.makeV7(), sessionID: session.sessionID, nonce: Base64URLBytes([1, 2]),
                        tool: "Bash", summary: "secret summary", createdAt: createdAt, expiresAt: createdAt + 570_000,
                        toolInput: .object(["command": .string("rm -rf build")]), sessionName: "api", cwd: "/srv/api",
                        agentKind: .claudeCode)
    }

    func state(_ session: SessionInfo, _ agentState: AgentStateName) -> ClientEvent {
        .sessionUpdate(SessionUpdate(sessionID: session.sessionID, agentState: agentState))
    }

    @Test func anApprovalOnAnotherHostIsUnreadNewestFirstAndCounted() {
        let studio = link("h1", "Studio", [api])
        let minim6 = link("h2", "minim6", [web])
        let attention = AttentionModel()
        #expect(attention.update(links: [studio, minim6], now: clock.now).isEmpty)

        let first = request(api, at: Self.base)
        studio.route(.approvalRequest(first))
        let second = request(web, at: Self.base + 5_000)
        minim6.route(.approvalRequest(second))
        let fresh = attention.update(links: [studio, minim6], now: clock.now)
        #expect(fresh.count == 2, "one notification per new item")
        #expect(attention.items.map(\.requestID) == [second.requestID, first.requestID], "newest first")
        #expect(attention.items.first?.detail == "web on minim6")
        #expect(attention.items.first?.title == "Claude Code needs approval")
        #expect(!(attention.items.first?.detail.contains("secret") ?? true), "never the summary")
        #expect(attention.pendingApprovalCount == 2)
        #expect(attention.unreadCount == 2)
        #expect(attention.mostRecentUnread?.route == SessionRoute(hostID: "h2", session: web))
        #expect(attention.isUnread(SessionRoute(hostID: "h2", session: web)))
        #expect(attention.update(links: [studio, minim6], now: clock.now).isEmpty, "no second notification")
    }

    @Test func focusClearsTheMarkAndTheMostRecentUnreadMovesOn() {
        let studio = link("h1", "Studio", [api, web])
        let attention = AttentionModel()
        studio.route(.approvalRequest(request(api, at: Self.base)))
        studio.route(.approvalRequest(request(web, at: Self.base + 1_000)))
        attention.update(links: [studio], now: clock.now)
        attention.markRead(hostID: "h1", sessionID: web.sessionID)
        #expect(!attention.isUnread(SessionRoute(hostID: "h1", session: web)))
        #expect(attention.mostRecentUnread?.sessionID == api.sessionID)
        #expect(attention.unreadCount == 1)
        #expect(attention.items.count == 2, "a read approval is still listed until answered")
    }

    @Test func anApprovalAnsweredElsewhereMovesToAnsweredAndSaysSo() {
        let studio = link("h1", "Studio", [api])
        let attention = AttentionModel()
        let pending = request(api, at: Self.base)
        studio.route(.approvalRequest(pending))
        attention.update(links: [studio], now: clock.now)

        studio.route(.approvalResolved(ApprovalResolved(requestID: pending.requestID, sessionID: api.sessionID,
                                                        outcome: .approved, at: Self.base + 3_000,
                                                        resolvedBy: "phone-1", resolvedByName: "iPhone")))
        attention.update(links: [studio], now: clock.now)
        #expect(attention.items.isEmpty, "answering clears the mark")
        #expect(attention.answered.map(\.requestID) == [pending.requestID])
        let card = studio.inbox.card(pending.requestID)
        #expect(card?.statusText(time: { _ in "10:02" }) == "Already approved on iPhone at 10:02")
        attention.clearAnswered()
        #expect(attention.answered.isEmpty)
    }

    @Test func aWaitingSessionIsMarkedClearedByFocusAndUnreadAgainWhenItWaitsAgain() {
        let studio = link("h1", "Studio", [api])
        let attention = AttentionModel()
        attention.update(links: [studio], now: clock.now)

        clock.advance(10)
        studio.route(state(api, .waitingForInput))
        let fresh = attention.update(links: [studio], now: clock.now)
        #expect(fresh.map(\.title) == ["Claude Code is waiting for input"])
        #expect(fresh.first?.detail == "Claude Code, api on Studio")
        let route = SessionRoute(hostID: "h1", session: api)
        #expect(attention.isUnread(route))
        attention.markRead(hostID: "h1", sessionID: api.sessionID)
        #expect(!attention.isUnread(route))
        #expect(attention.update(links: [studio], now: clock.now).isEmpty)

        // An event while still waiting moves the last activity: still the same episode, still read.
        clock.advance(5)
        studio.route(.event(EventMessage(evSeq: 1, eventID: WireID.makeV7(), kind: .notification,
                                         at: Int64(clock.now.timeIntervalSince1970 * 1000), sessionID: api.sessionID)))
        #expect(attention.update(links: [studio], now: clock.now).isEmpty)
        #expect(!attention.isUnread(route))

        clock.advance(10)
        studio.route(state(api, .working))
        attention.update(links: [studio], now: clock.now)
        #expect(attention.items.isEmpty)
        clock.advance(10)
        studio.route(state(api, .waitingForInput))
        #expect(attention.update(links: [studio], now: clock.now).count == 1, "waits again: unread again")
        #expect(attention.isUnread(route))
    }

    @Test func aReconnectThatReplaysKnownApprovalsNotifiesNothingAndKeepsReadState() {
        let studio = link("h1", "Studio", [api, web])
        let attention = AttentionModel()
        let first = request(api, at: Self.base)
        let second = request(web, at: Self.base + 1_000)
        studio.route(.approvalRequest(first))
        studio.route(.approvalRequest(second))
        attention.update(links: [studio], now: clock.now)
        attention.markRead(hostID: "h1", sessionID: api.sessionID)

        studio.route(.disconnected)
        attention.update(links: [studio], now: clock.now)
        studio.route(.welcome(Welcome(proto: 1, hostID: "h1", hostVersion: "1", sessions: [api, web], evSeq: 0)))
        studio.route(.approvalRequest(first))
        studio.route(.approvalRequest(second))
        #expect(attention.update(links: [studio], now: clock.now).isEmpty)
        #expect(!attention.isUnread(SessionRoute(hostID: "h1", session: api)))
        #expect(attention.isUnread(SessionRoute(hostID: "h1", session: web)))
    }

    @Test(arguments: [true, false])
    func needsApprovalAndItsCardAreOneItemWhicheverArrivesFirst(stateFirst: Bool) {
        let studio = link("h1", "Studio", [api])
        let attention = AttentionModel()
        attention.update(links: [studio], now: clock.now)
        let pending = request(api, at: Self.base)
        var notified = 0
        clock.advance(1)
        if stateFirst {
            studio.route(state(api, .waitingForApproval))
            notified += attention.update(links: [studio], now: clock.now).count
            #expect(attention.items.map(\.kind) == [.needsApproval])
            attention.markRead(hostID: "h1", sessionID: api.sessionID)
            studio.route(.approvalRequest(pending))
        } else {
            studio.route(.approvalRequest(pending))
            notified += attention.update(links: [studio], now: clock.now).count
            attention.markRead(hostID: "h1", sessionID: api.sessionID)
            studio.route(state(api, .waitingForApproval))
        }
        notified += attention.update(links: [studio], now: clock.now).count
        #expect(notified == 1, "one request, one notification")
        #expect(attention.items.map(\.kind) == [.approval], "the card is the item")
        #expect(!attention.isUnread(SessionRoute(hostID: "h1", session: api)), "read carries over")
    }

    @Test(arguments: [true, false])
    func anAnsweredApprovalLeavesNoNeedsApprovalBehindWhicheverArrivesFirst(resolvedFirst: Bool) {
        let studio = link("h1", "Studio", [api])
        let attention = AttentionModel()
        let pending = request(api, at: Self.base)
        studio.route(state(api, .waitingForApproval))
        studio.route(.approvalRequest(pending))
        attention.update(links: [studio], now: clock.now)
        clock.advance(2)
        let resolved = ClientEvent.approvalResolved(ApprovalResolved(requestID: pending.requestID,
                                                                     sessionID: api.sessionID, outcome: .denied,
                                                                     at: Self.base + 2_000, resolvedBy: "phone-1"))
        if resolvedFirst {
            studio.route(resolved)
            #expect(attention.update(links: [studio], now: clock.now).isEmpty, "no new item before working arrives")
            #expect(attention.items.isEmpty)
            studio.route(state(api, .working))
        } else {
            studio.route(state(api, .working))
            studio.route(resolved)
        }
        #expect(attention.update(links: [studio], now: clock.now).isEmpty)
        #expect(attention.items.isEmpty)
    }

    @Test func anExpiredApprovalLeavesTheAgentsOwnPromptMarked() {
        let studio = link("h1", "Studio", [api])
        let attention = AttentionModel()
        let pending = request(api, at: Self.base)
        studio.route(state(api, .waitingForApproval))
        studio.route(.approvalRequest(pending))
        attention.update(links: [studio], now: clock.now)
        clock.advance(600)
        studio.route(.approvalResolved(ApprovalResolved(requestID: pending.requestID, sessionID: api.sessionID,
                                                        outcome: .expired, at: Self.base + 570_000)))
        let fresh = attention.update(links: [studio], now: clock.now)
        #expect(fresh.map(\.kind) == [.needsApproval], "the owner is still needed at the host")
        #expect(fresh.first?.title == "Claude Code needs approval")
        #expect(attention.answered.map(\.requestID) == [pending.requestID])
    }

    /// Tether Remote re-runs `update` from `withObservationTracking`: every host change that moves attention must be a
    /// tracked read, or the marks, the ring and the panel go stale.
    @Test func everyChangeThatMovesAttentionTriggersARecompute() {
        let studio = link("h1", "Studio", [api])
        let attention = AttentionModel()
        let fired = Mutex(false)
        func arm() {
            fired.withLock { $0 = false }
            withObservationTracking {
                _ = attention.update(links: [studio], now: clock.now)
            } onChange: {
                fired.withLock { $0 = true }
            }
        }
        let pending = request(api, at: Self.base)
        arm()
        studio.route(.approvalRequest(pending))
        #expect(fired.withLock { $0 }, "an approval arrives")
        arm()
        studio.route(state(api, .waitingForInput))
        #expect(fired.withLock { $0 }, "a session starts waiting")
        arm()
        studio.route(.approvalResolved(ApprovalResolved(requestID: pending.requestID, sessionID: api.sessionID,
                                                        outcome: .approved, at: Self.base + 1_000,
                                                        resolvedBy: "phone-1")))
        #expect(fired.withLock { $0 }, "an approval is answered elsewhere")
        arm()
        attention.markRead(hostID: "h1", sessionID: api.sessionID)
        #expect(fired.withLock { $0 }, "the owner reads it")
    }

    @Test func theLatestUnreadJumpSkipsAnApprovalWhoseSessionIsNotListed() {
        let studio = link("h1", "Studio", [api])
        let attention = AttentionModel()
        studio.route(.approvalRequest(request(api, at: Self.base)))
        let ghost = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0, createdAt: 9)
        studio.route(.approvalRequest(request(ghost, at: Self.base + 5_000)))
        attention.update(links: [studio], now: clock.now)
        #expect(attention.items.first?.route == nil, "the newest has no session to select")
        #expect(attention.mostRecentUnread?.route == SessionRoute(hostID: "h1", session: api))
    }

    @Test func sessionsSeededFromTheCacheAreNotAttentionUntilTheirHostIsLive() {
        let waiting = SessionInfo(sessionID: api.sessionID, state: .running, cols: 80, rows: 24, outSeq: 0,
                                  createdAt: 1, cwd: "/srv/api", agentKind: .claudeCode, agentState: .waitingForInput)
        let clock = clock
        let studio = RemoteHostLink(hostID: "h1", name: "Studio", now: { clock.now })
        studio.seed(sessions: [waiting], seenAt: clock.now)
        let attention = AttentionModel()
        #expect(attention.update(links: [studio], now: clock.now).isEmpty, "the cache is not current state")
        #expect(attention.items.isEmpty)
        studio.route(.welcome(Welcome(proto: 1, hostID: "h1", hostVersion: "1", sessions: [waiting], evSeq: 0)))
        #expect(attention.update(links: [studio], now: clock.now).count == 1)
        attention.markRead(hostID: "h1", sessionID: api.sessionID)
        studio.route(.disconnected)
        #expect(attention.update(links: [studio], now: clock.now).isEmpty)
        #expect(attention.items.count == 1, "a host that drops keeps its items")
        #expect(!attention.isUnread(SessionRoute(hostID: "h1", session: waiting)))
    }

    @Test func aRemovedSessionTakesItsItemsAway() {
        let studio = link("h1", "Studio", [api])
        let attention = AttentionModel()
        studio.route(state(api, .waitingForInput))
        attention.update(links: [studio], now: clock.now)
        studio.route(.sessionUpdate(SessionUpdate(sessionID: api.sessionID, removed: true)))
        attention.update(links: [studio], now: clock.now)
        #expect(attention.items.isEmpty)
        #expect(attention.mostRecentUnread == nil)
    }
}
