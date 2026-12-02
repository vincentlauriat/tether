import Foundation
import Synchronization
import Testing
import TetherClient
import TetherCore
@testable import TetherUI

/// A sender that records answers and fails while `failing` is set.
final class FakeAnswering: ApprovalAnswering {
    struct Unreachable: Error {}
    private let state = Mutex<(sent: [ApprovalAnswer], failing: Bool)>(([], false))

    var sent: [ApprovalAnswer] { state.withLock { $0.sent } }
    func fail(_ value: Bool) { state.withLock { $0.failing = value } }

    func sendApprovalAnswer(_ answer: ApprovalAnswer) async throws {
        try state.withLock {
            if $0.failing { throw Unreachable() }
            $0.sent.append(answer)
        }
    }
}

@MainActor @Suite struct ApprovalCardModelTests {
    static let sid = WireID.makeV7()

    static func request(_ createdAt: Int64 = 1_764_547_200_000) -> ApprovalRequest {
        ApprovalRequest(requestID: WireID.makeV7(), sessionID: sid, nonce: Base64URLBytes([7, 7]), tool: "Bash",
                        summary: "make", createdAt: createdAt, expiresAt: createdAt + 570_000,
                        toolInput: .object(["command": .string("make")]), sessionName: "api", cwd: "/p",
                        agentKind: .claudeCode)
    }

    static let time: (Date) -> String = { _ in "10:02" }

    @Test func theInboxAddsOneCardPerRequestAndTheAnswerRoundTrips() async {
        let sender = FakeAnswering()
        let inbox = ApprovalInboxModel(deviceID: "iphone", hostName: "Studio", sender: sender)
        let request = Self.request()
        inbox.receive(.approvalRequest(request))
        inbox.receive(.approvalRequest(request))
        #expect(inbox.cards.count == 1 && inbox.pending.count == 1)
        let model = inbox.cards[0]
        await model.tap(.approve)
        #expect(sender.sent.map(\.decision) == [.approve])
        #expect(model.card.phase == .sending(.approve) && model.statusText(time: Self.time) == nil)
        inbox.receive(.approvalResolved(ApprovalResolved(requestID: request.requestID, sessionID: Self.sid,
                                                         outcome: .approved, at: 1_764_547_230_000,
                                                         resolvedBy: "iphone", resolvedByName: "iPhone")))
        #expect(model.statusText(time: Self.time) == "Approved on iPhone at 10:02")
        #expect(inbox.pending.isEmpty)
    }

    @Test func aFailedSendShowsCouldNotReachAndRetryResends() async {
        let sender = FakeAnswering()
        let model = ApprovalCardModel(card: ApprovalCard(request: Self.request(), deviceID: "iphone",
                                                         hostName: "Studio"), sender: sender)
        sender.fail(true)
        await model.tap(.deny)
        #expect(model.statusText(time: Self.time) == "Couldn't reach Studio. Your answer wasn't sent.")
        #expect(model.card.buttons.retry && model.card.isOpen)
        sender.fail(false)
        await model.retry()
        #expect(sender.sent.map(\.decision) == [.deny] && model.card.phase == .sending(.deny))
    }

    @Test func disconnectionDisablesTheButtonsAndAReconnectRestoresThem() async {
        let sender = FakeAnswering()
        let inbox = ApprovalInboxModel(deviceID: "iphone", hostName: "Studio", sender: sender)
        inbox.receive(.disconnected)
        let request = Self.request()
        inbox.receive(.approvalRequest(request))
        let model = inbox.cards[0]
        #expect(model.statusText(time: Self.time) == "Waiting for Studio…" && !model.card.buttons.approveEnabled)
        await model.tap(.approve)
        #expect(sender.sent.isEmpty)
        inbox.receive(.welcome(Welcome(proto: 1, hostID: "h", hostVersion: "1", sessions: [], evSeq: 0)))
        #expect(model.card.buttons.approveEnabled)
    }

    @Test func answeredElsewhereAndExpiredHaveNoButtons() {
        let sender = FakeAnswering()
        let inbox = ApprovalInboxModel(deviceID: "iphone", hostName: "Studio", sender: sender)
        let first = Self.request(1)
        let second = Self.request(2)
        inbox.receive(.approvalRequest(second))
        inbox.receive(.approvalRequest(first))
        #expect(inbox.pending.map(\.id) == [first.requestID, second.requestID], "oldest first")
        inbox.receive(.approvalResolved(ApprovalResolved(requestID: first.requestID, sessionID: Self.sid,
                                                         outcome: .denied, at: 5, resolvedBy: "ipad",
                                                         resolvedByName: "iPad")))
        inbox.receive(.error(ProtocolError(.approvalNotPending, message: "", ref: first.requestID.string)))
        inbox.receive(.approvalResolved(ApprovalResolved(requestID: second.requestID, sessionID: Self.sid,
                                                         outcome: .expired, at: 6)))
        #expect(inbox.card(first.requestID)?.statusText(time: Self.time) == "Already denied on iPad at 10:02")
        #expect(inbox.card(second.requestID)?.statusText(time: Self.time) == "Expired. Claude Code moved on.")
        #expect(inbox.cards.allSatisfy { !$0.card.buttons.visible } && inbox.pending.isEmpty)
    }
}
