import Foundation
import Testing
@testable import TetherCore

/// The shared approval card's states (EXPERIENCE.md "Approval states", E03 story 3 AC3–AC8).
@Suite struct ApprovalCardTests {
    static let rid = WireID(string: "0190f3a2-7c4e-7000-8000-0000000000a1")!
    static let sid = WireID(string: "0190f3a2-7c4e-7000-8000-0000000000b2")!
    static let nonce = Base64URLBytes(Array(repeating: 9, count: 16))

    static func request(toolInput: JSONValue? = .object(["command": .string("rm -rf build/")])) -> ApprovalRequest {
        ApprovalRequest(requestID: rid, sessionID: sid, nonce: nonce, tool: "Bash", summary: "rm -rf build/",
                        createdAt: 1_764_547_200_000, expiresAt: 1_764_547_770_000, toolInput: toolInput,
                        sessionName: "api", cwd: "/Users/owner/api", agentKind: .claudeCode)
    }

    static func card(connected: Bool = true) -> ApprovalCard {
        ApprovalCard(request: request(), deviceID: "iphone", hostName: "Studio", hostConnected: connected)
    }

    static func time(_ date: Date) -> String { String(Int(date.timeIntervalSince1970)) }

    static func resolved(_ outcome: ApprovalOutcome, by: String?, name: String? = nil) -> ApprovalResolved {
        ApprovalResolved(requestID: rid, sessionID: sid, outcome: outcome, at: 1_764_547_230_000, resolvedBy: by,
                         resolvedByName: name)
    }

    static let notPending = ProtocolError(.approvalNotPending, message: "no longer pending", ref: rid.string)

    @Test func aPendingCardShowsTheWholeRequestWithBothButtonsEnabled() {
        let card = Self.card()
        #expect(card.phase == .pending && card.isOpen)
        #expect(card.buttons == .init(visible: true, approveEnabled: true, denyEnabled: true, busy: nil, retry: false))
        #expect(card.agentName == "Claude Code")
        #expect(card.toolInputText.contains("\"command\" : \"rm -rf build/\""))
        #expect(card.statusText(time: Self.time) == nil)
        #expect(card.age(now: Date(timeIntervalSince1970: 1_764_547_260)) == 60)
        #expect(ApprovalCard.buttonOrder == [.deny, .approve])
        #expect(ApprovalCard.stacksButtons(accessibilitySize: true) && !ApprovalCard.stacksButtons(accessibilitySize: false))
        #expect(ApprovalCard.buttonName(.approve) == "Approve" && ApprovalCard.buttonName(.deny) == "Deny")
    }

    @Test func agentTextStaysLiteral() {
        let link = "[click](https://evil.example) tether://pair?code=1 <b>x</b>"
        let card = ApprovalCard(request: Self.request(toolInput: .string(link)), deviceID: "iphone", hostName: "Studio")
        #expect(card.toolInputText == link)
        #expect(card.request.summary == "rm -rf build/")
    }

    @Test func tappingSendsTheAnswerAndShowsProgressUntilTheHostResolves() throws {
        var card = Self.card()
        let tapped = card.tap(.approve)
        let answer = try #require(tapped)
        #expect(answer == ApprovalAnswer(requestID: Self.rid, nonce: Self.nonce, decision: .approve, sessionID: Self.sid))
        #expect(card.phase == .sending(.approve))
        #expect(card.buttons == .init(visible: true, approveEnabled: false, denyEnabled: false, busy: .approve, retry: false))
        #expect(card.tap(.deny) == nil, "a second tap while sending sends nothing")
        #expect(card.statusText(time: Self.time) == nil, "never an optimistic Approved")
        card.resolved(Self.resolved(.approved, by: "iphone", name: "iPhone"))
        #expect(card.statusText(time: Self.time) == "Approved on iPhone at 1764547230")
        #expect(!card.buttons.visible && !card.isOpen)
    }

    @Test func aDenyHereShowsTheDeniedResult() {
        var card = Self.card()
        #expect(card.tap(.deny) != nil)
        card.resolved(Self.resolved(.denied, by: "iphone", name: "iPhone"))
        #expect(card.statusText(time: Self.time) == "Denied on iPhone at 1764547230")
    }

    @Test func answeredElsewhereBeatsALaterNotPendingError() {
        var card = Self.card()
        #expect(card.tap(.approve) != nil)
        card.resolved(Self.resolved(.approved, by: "ipad", name: "iPad"))
        card.error(Self.notPending)
        #expect(card.statusText(time: Self.time) == "Already approved on iPad at 1764547230")
        #expect(!card.buttons.visible)
    }

    @Test func aNotPendingErrorFirstIsUpgradedByTheResolution() {
        var card = Self.card()
        #expect(card.tap(.approve) != nil)
        card.error(Self.notPending)
        #expect(card.statusText(time: Self.time) == "This request is no longer valid.")
        #expect(!card.buttons.visible && !card.buttons.retry)
        card.resolved(Self.resolved(.denied, by: "ipad", name: "iPad"))
        #expect(card.statusText(time: Self.time) == "Already denied on iPad at 1764547230")
    }

    @Test func otherErrorsAndOtherRequestsAreIgnored() {
        var card = Self.card()
        card.error(ProtocolError(.approvalNotPending, message: "", ref: WireID.makeV7().string))
        card.error(ProtocolError(.sessionNotFound, message: "", ref: Self.rid.string))
        var other = Self.resolved(.approved, by: "ipad")
        other.requestID = WireID.makeV7()
        card.resolved(other)
        #expect(card.phase == .pending)
    }

    @Test func expiryNeverApprovesAndIsFinal() {
        var card = Self.card()
        card.resolved(Self.resolved(.expired, by: nil))
        #expect(card.statusText(time: Self.time) == "Expired. Claude Code moved on.")
        #expect(card.tap(.approve) == nil && !card.buttons.visible)
        card.resolved(Self.resolved(.approved, by: "ipad"))
        #expect(card.phase == .expired)
    }

    @Test func cancelledReadsAsNoLongerValid() {
        var card = Self.card()
        card.resolved(Self.resolved(.cancelled, by: nil))
        #expect(card.statusText(time: Self.time) == "This request is no longer valid.")
    }

    @Test func whileDisconnectedTheButtonsAreDisabledAndNothingIsSent() {
        var card = Self.card(connected: false)
        #expect(card.statusText(time: Self.time) == "Waiting for Studio…")
        #expect(card.buttons == .init(visible: true, approveEnabled: false, denyEnabled: false, busy: nil, retry: false))
        #expect(card.tap(.approve) == nil)
        card.connectionChanged(true)
        #expect(card.buttons.approveEnabled && card.statusText(time: Self.time) == nil)
    }

    @Test func aFailedSendStaysPendingWithRetry() throws {
        var card = Self.card()
        #expect(card.tap(.deny) != nil)
        card.sendFailed()
        #expect(card.phase == .couldNotDeliver(.deny) && card.isOpen)
        #expect(card.statusText(time: Self.time) == "Couldn't reach Studio. Your answer wasn't sent.")
        #expect(card.buttons.retry && card.buttons.approveEnabled && card.buttons.denyEnabled)
        let retried = card.retry()
        let again = try #require(retried)
        #expect(again.decision == .deny && card.phase == .sending(.deny))
    }

    @Test func aDropWhileSendingOffersRetryOnceBack() {
        var card = Self.card()
        #expect(card.tap(.approve) != nil)
        card.connectionChanged(false)
        #expect(card.phase == .couldNotDeliver(.approve))
        #expect(card.statusText(time: Self.time) == "Waiting for Studio…" && !card.buttons.retry)
        card.connectionChanged(true)
        #expect(card.buttons.retry)
    }

    @Test func aReplayedResolutionEventResolvesTheCard() {
        var card = Self.card()
        card.event(EventMessage(evSeq: 4, eventID: WireID.makeV7(), kind: .approvalResolved, at: 1_764_547_230_000,
                                sessionID: Self.sid, agentKind: .claudeCode,
                                attrs: ["request_id": .string(Self.rid.string), "outcome": .string("approved"),
                                        "resolved_by": .string("ipad"), "resolved_by_name": .string("iPad")]))
        #expect(card.statusText(time: Self.time) == "Already approved on iPad at 1764547230")
    }

    @Test func aRefreshedRequestMakesAStaleCardLiveAgain() {
        var card = Self.card()
        card.error(Self.notPending)
        card.requestRefreshed()
        #expect(card.phase == .pending)
    }
}
