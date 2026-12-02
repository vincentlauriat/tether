import Foundation
import Testing
import TetherClient
import TetherCore
@testable import TetherUI

/// The Mac Inbox (epic-multi-agent-cockpit story 2): pending first, then 24 h of history rebuilt from the host's
/// approval events, the badge, answers from elsewhere, the host going away, and the menu bar glyph.
@MainActor @Suite struct ApprovalInboxTests {
    static let base: Int64 = 1_764_547_200_000  // 2025-12-01 00:00 UTC
    static let sid = WireID.makeV7()
    static let time: (Date) -> String = { _ in "10:02" }

    static func request(at createdAt: Int64, tool: String = "Bash") -> ApprovalRequest {
        ApprovalRequest(requestID: WireID.makeV7(), sessionID: sid, nonce: Base64URLBytes([1, 2]), tool: tool,
                        summary: "make", createdAt: createdAt, expiresAt: createdAt + 570_000,
                        toolInput: .object(["command": .string("make")]), sessionName: "api", cwd: "/p",
                        agentKind: .claudeCode)
    }

    static func event(_ seq: UInt64, _ kind: EventKind, _ requestID: WireID, at: Int64,
                      _ extra: [String: String] = [:]) -> ClientEvent {
        var attrs: [String: JSONValue] = ["request_id": .string(requestID.string), "tool": .string("Write")]
        for (key, value) in extra { attrs[key] = .string(value) }
        return .event(EventMessage(evSeq: seq, eventID: WireID.makeV7(), kind: kind, at: at, sessionID: sid,
                                   attrs: attrs))
    }

    static func date(_ millis: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(millis) / 1000) }

    func inbox(_ sender: FakeAnswering = FakeAnswering()) -> ApprovalInboxModel {
        ApprovalInboxModel(deviceID: "local", hostName: "Studio", sender: sender)
    }

    @Test func pendingComeFirstOldestFirstThenTheHistoryNewestFirst() async {
        let inbox = inbox()
        let late = Self.request(at: Self.base + 60_000)
        let early = Self.request(at: Self.base)
        inbox.receive(.approvalRequest(late))
        inbox.receive(.approvalRequest(early))
        // Two answered elsewhere, one expired, one cancelled: all from the host's events.
        let a = WireID.makeV7(), b = WireID.makeV7(), c = WireID.makeV7(), d = WireID.makeV7()
        inbox.receive(Self.event(1, .approvalRaised, a, at: Self.base - 600_000))
        inbox.receive(Self.event(2, .approvalResolved, a, at: Self.base - 590_000,
                                 ["outcome": "approved", "resolved_by": "p1", "resolved_by_name": "iPhone"]))
        inbox.receive(Self.event(3, .approvalResolved, b, at: Self.base - 300_000,
                                 ["outcome": "denied", "resolved_by": "local", "resolved_by_name": "Studio Mac"]))
        inbox.receive(Self.event(4, .approvalResolved, c, at: Self.base - 200_000, ["outcome": "expired"]))
        inbox.receive(Self.event(5, .approvalResolved, d, at: Self.base - 100_000, ["outcome": "cancelled"]))

        let now = Self.date(Self.base + 120_000)
        let items = inbox.items(now: now)
        #expect(items.pending.map(\.id) == [early.requestID, late.requestID])
        #expect(items.history.map(\.requestID) == [d, c, b, a])
        #expect(items.history.map { $0.statusText(time: Self.time) }
            == ["Cancelled at 10:02", "Expired at 10:02", "Denied on Studio Mac at 10:02", "Approved on iPhone at 10:02"])
        #expect(items.history.last?.tool == "Write" && items.history.last?.sessionID == Self.sid)
        #expect(inbox.pendingCount == 2, "the badge counts pending approvals only")
    }

    @Test func historyKeepsTwentyFourHoursAndPruningDropsOlderCards() async {
        let sender = FakeAnswering()
        let inbox = inbox(sender)
        let old = Self.request(at: Self.base)
        inbox.receive(.approvalRequest(old))
        inbox.receive(.approvalResolved(ApprovalResolved(requestID: old.requestID, sessionID: Self.sid,
                                                         outcome: .approved, at: Self.base + 10_000,
                                                         resolvedBy: "local", resolvedByName: "Studio Mac")))
        let fresh = WireID.makeV7()
        inbox.receive(Self.event(9, .approvalResolved, fresh, at: Self.base + 20 * 3_600_000, ["outcome": "denied"]))

        let dayLater = Self.date(Self.base + 10_000 + 24 * 3_600_000 + 1_000)
        #expect(inbox.history(now: dayLater).map(\.requestID) == [fresh], "older than 24 h: not listed")
        #expect(inbox.history(now: Self.date(Self.base + 20_000)).map(\.requestID) == [fresh, old.requestID])
        inbox.prune(now: dayLater)
        #expect(inbox.card(old.requestID) == nil && inbox.records[old.requestID] == nil)
        #expect(inbox.records[fresh] != nil)
    }

    @Test func anApprovalAnsweredOnThePhoneReadsAlreadyApprovedWithNoButtons() async {
        let inbox = inbox()
        let request = Self.request(at: Self.base)
        inbox.receive(.approvalRequest(request))
        // As after a reconnect: the host's replayed event, not the live message.
        inbox.receive(Self.event(7, .approvalResolved, request.requestID, at: Self.base + 5_000,
                                 ["outcome": "approved", "resolved_by": "p1", "resolved_by_name": "Test iPhone"]))
        let card = try! #require(inbox.card(request.requestID))
        #expect(card.statusText(time: Self.time) == "Already approved on Test iPhone at 10:02")
        #expect(!card.card.buttons.visible && inbox.pendingCount == 0)
        #expect(inbox.history(now: Self.date(Self.base + 6_000)).map(\.requestID) == [request.requestID])
        // A late not_pending about it changes nothing.
        inbox.receive(.error(ProtocolError(code: TetherError.approvalNotPending.wireCode, message: "x", fatal: false,
                                           ref: request.requestID.string)))
        #expect(card.statusText(time: Self.time) == "Already approved on Test iPhone at 10:02")
    }

    @Test func approvingHereShowsTheHostConfirmedResultInPlace() async {
        let sender = FakeAnswering()
        let inbox = inbox(sender)
        inbox.receive(.welcome(Welcome(proto: 1, hostID: "h", hostVersion: "1", sessions: [], evSeq: 0,
                                       hostName: "Studio Mac")))
        let request = Self.request(at: Self.base)
        inbox.receive(.approvalRequest(request))
        let card = try! #require(inbox.card(request.requestID))
        await card.tap(.deny)
        #expect(sender.sent.map(\.decision) == [.deny] && card.statusText(time: Self.time) == nil,
                "no result before the host confirms")
        inbox.receive(.approvalResolved(ApprovalResolved(requestID: request.requestID, sessionID: Self.sid,
                                                         outcome: .denied, at: Self.base + 3_000,
                                                         resolvedBy: "local", resolvedByName: "Studio Mac")))
        #expect(card.statusText(time: Self.time) == "Denied on Studio Mac at 10:02")
        #expect(inbox.card(request.requestID) != nil, "the card stays, with its result")
    }

    @Test func theHostGoingAwayDisablesTheButtonsWithItsName() async {
        let inbox = inbox()
        inbox.receive(.welcome(Welcome(proto: 1, hostID: "h", hostVersion: "1", sessions: [], evSeq: 0,
                                       hostName: "Studio Mac")))
        let request = Self.request(at: Self.base)
        inbox.receive(.approvalRequest(request))
        inbox.hostUnavailable()
        let card = try! #require(inbox.card(request.requestID))
        #expect(card.statusText(time: Self.time) == "Waiting for Studio Mac…" && !card.card.buttons.approveEnabled)
        #expect(!inbox.connected)
        let other = Self.request(at: Self.base + 1)
        inbox.receive(.approvalRequest(other))
        #expect(inbox.card(other.requestID)?.card.buttons.approveEnabled == false, "a card raised while down waits too")
    }

    @Test func sessionDetailListsThatSessionsPendingCards() async {
        let inbox = inbox()
        let mine = Self.request(at: Self.base)
        var theirs = Self.request(at: Self.base + 1)
        theirs.sessionID = WireID.makeV7()
        inbox.receive(.approvalRequest(mine))
        inbox.receive(.approvalRequest(theirs))
        #expect(inbox.pending(for: Self.sid).map(\.id) == [mine.requestID])
    }

    @Test func theMenuBarGlyphShowsItsDotWhileAnApprovalIsPending() async {
        let model = HostMenuModel()
        let inbox = inbox()
        model.approvalsPending = { inbox.pendingCount > 0 }
        model.receive(.welcome(Welcome(proto: 1, hostID: "h", hostVersion: "1", sessions: [], evSeq: 0)))
        #expect(model.glyph == .normal)
        let request = Self.request(at: Self.base)
        inbox.receive(.approvalRequest(request))
        #expect(model.glyph == .attention)
        inbox.receive(.approvalResolved(ApprovalResolved(requestID: request.requestID, sessionID: Self.sid,
                                                         outcome: .approved, at: Self.base + 1)))
        #expect(model.glyph == .normal)
    }
}
