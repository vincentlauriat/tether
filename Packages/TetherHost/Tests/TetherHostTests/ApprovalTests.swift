import Foundation
import Testing
import TetherCore
import TetherTransport
@testable import TetherHost

// Everything up to the broker unit tests drives the host through the TLS test client, which is Apple-only.
#if canImport(Network)
// MARK: - Support

/// A host with the agent bridge, the broker and the remote mTLS endpoint (loopback), with `names` paired as real
/// TLS identities. Push is attached when `pushDevices` is given (story 4's rig: fake APNs).
struct ApprovalRig {
    let host: AgentHost
    let tspPort: UInt16
    let hostIdentity: TLSIdentity
    let devices: [TLSIdentity]
    let pairing: PairingStore
    let apns: FakeAPNs?
    let push: PushService?

    var broker: ApprovalBroker {
        get async throws { try #require(await host.bridge.approvalBroker) }
    }

    /// A device client past `Hello` (its `Welcome` and whatever follows it are left unread).
    func connect(_ index: Int) async throws -> TLSRawClient {
        let client = try await TLSRawClient(port: tspPort, identity: devices[index], hostPin: hostIdentity.spkiHash)
        try await client.hello()
        _ = try await client.next("Welcome") { if case .welcome(let w) = $0 { w } else { nil } }
        return client
    }

    /// Posts a PermissionRequest for `session` in the background.
    func permission(_ session: WireID?, body: Data = RecordedPayloads.permissionRequest) -> Task<HTTPResult, any Error> {
        let host = host
        return Task { try await host.post(body, session: session, path: HookListener.permissionPath) }
    }
}

func withApprovalRig<T>(names: [String] = ["iPhone", "iPad"], hookTimeout: Duration = .seconds(600),
                        pushTokens: Bool = false, _ body: (ApprovalRig) async throws -> T) async throws -> T {
    try await withAgentHost(approvals: ApprovalBroker.Configuration(hookTimeout: hookTimeout)) { host in
        let hostIdentity = try TLSIdentity.generate(commonName: "tether-host")
        let identities = try names.map { try TLSIdentity.generate(commonName: $0) }
        let clock = TestClock()
        let paired = zip(names, identities).map { name, identity in
            PairedDevice(deviceID: identity.id, spki: identity.spkiHash, name: name,
                         pairedAt: Date(timeIntervalSince1970: 1_764_547_200),
                         push: pushTokens ? PushFixtures.registration() : nil)
        }
        let pairing = try await PushFixtures.pairingStore(host.storage, devices: paired, clock: clock)
        var apns: FakeAPNs?
        var service: PushService?
        if pushTokens {
            let store = APNsCredentialStore(store: InMemoryKeyStore())
            try store.save(try PushFixtures.credentials())
            let fake = FakeAPNs()
            let push = PushService(hostID: "testhost", devices: pairing, credentials: store,
                                   transport: DirectAPNsTransport(client: fake, credentials: nil))
            await push.start()
            await host.server.servePush(push)
            apns = fake
            service = push
        }
        let port = try await host.server.startRemote(
            RemoteListenerConfiguration(identity: hostIdentity, pairing: pairing, port: 0, advertise: false,
                                        loopbackOnly: true, addresses: { ["127.0.0.1"] }))
        return try await body(ApprovalRig(host: host, tspPort: port, hostIdentity: hostIdentity, devices: identities,
                                          pairing: pairing, apns: apns, push: service))
    }
}

extension TLSRawClient {
    /// Reads until `match` returns a value; other messages are skipped.
    func next<T>(_ what: String, timeout: Duration = .seconds(10), _ match: (TSPMessage) -> T?) async throws -> T {
        while true {
            guard let message = try await receive(timeout: timeout) else {
                throw TimedOut(description: "connection closed before \(what)")
            }
            if let value = match(message) { return value }
        }
    }

    func approvalRequest() async throws -> ApprovalRequest {
        try await next("ApprovalRequest") { if case .approvalRequest(let r) = $0 { r } else { nil } }
    }

    func approvalResolved() async throws -> ApprovalResolved {
        try await next("ApprovalResolved") { if case .approvalResolved(let r) = $0 { r } else { nil } }
    }

    func notPending() async throws -> ProtocolError {
        try await next("Error(approval.not_pending)") {
            if case .error(let e) = $0, e.code == TetherError.approvalNotPending.wireCode { e } else { nil }
        }
    }

    func answer(_ request: ApprovalRequest, _ decision: ApprovalDecision, message: String? = nil,
                nonce: Base64URLBytes? = nil, sessionID: WireID? = nil) async throws {
        try await send(.approvalAnswer(ApprovalAnswer(requestID: request.requestID, nonce: nonce ?? request.nonce,
                                                      decision: decision, message: message,
                                                      sessionID: sessionID ?? request.sessionID)))
    }
}



// MARK: - Round trip

@Suite(.serialized) struct ApprovalRoundTripTests {
    @Test func anApprovedRequestReturnsAllowAndEveryClientSeesTheResult() async throws {
        try await withApprovalRig { rig in
            let session = try await rig.host.registry.create(argv: ["/bin/cat"],
                                                             cwd: rig.host.storage.root.path(percentEncoded: false),
                                                             name: "api")
            let phone = try await rig.connect(0)
            defer { phone.close() }
            let tablet = try await rig.connect(1)
            defer { tablet.close() }
            let local = try RawClient(rig.host.server.socketPath)
            defer { local.close() }
            _ = try await local.hello()

            let post = rig.permission(session.id)
            let request = try await phone.approvalRequest()
            #expect(try await tablet.approvalRequest() == request)
            #expect(request.sessionID == session.id && request.tool == "Bash" && request.agentKind == .claudeCode)
            #expect(request.summary == "rm -rf node_modules \(toolInputSentinel)")
            #expect(request.toolInput == .object(["command": .string("rm -rf node_modules \(toolInputSentinel)"),
                                                  "description": .string("Remove node_modules directory")]))
            #expect(request.sessionName == "api" && request.cwd == rig.host.storage.root.path(percentEncoded: false))
            #expect(request.expiresAt - request.createdAt == 570_000)
            #expect(request.nonce.data.count == 16)
            #expect(await session.agentState == .waitingForApproval)
            #expect(try await rig.broker.pendingIDs == [request.requestID])

            try await phone.answer(request, .approve)
            let result = try await post.value
            #expect(result.status == 200)
            #expect(String(decoding: result.body, as: UTF8.self) == allowBody)

            for client in [phone, tablet] {
                let resolved = try await client.approvalResolved()
                #expect(resolved.outcome == .approved && resolved.resolvedBy == rig.devices[0].id)
                #expect(resolved.resolvedByName == "iPhone" && resolved.requestID == request.requestID)
            }
            let localResolved = try await local.receive { if case .approvalResolved = $0 { true } else { false } }
            #expect(localResolved.contains { if case .approvalResolved(let r) = $0 { r.outcome == .approved } else { false } })
            #expect(try await rig.broker.pendingIDs.isEmpty)

            // AC9: raised and resolved events with who answered, and the hook.in / decision.out metric lines.
            let events = rig.host.eventLines()
            let raised = try #require(events.first { $0["kind"] as? String == "approval_raised" })
            let done = try #require(events.first { $0["kind"] as? String == "approval_resolved" })
            #expect((raised["attrs"] as? [String: Any])?["request_id"] as? String == request.requestID.string)
            let attrs = try #require(done["attrs"] as? [String: Any])
            #expect(attrs["outcome"] as? String == "approved" && attrs["resolved_by"] as? String == rig.devices[0].id)
            #expect(attrs["resolved_by_name"] as? String == "iPhone")
            let metrics = metricLines(rig.host.storage)
            #expect(metrics.contains { $0["metric"] as? String == "hook.in" && $0["request_id"] as? String == request.requestID.string })
            #expect(metrics.contains { $0["metric"] as? String == "decision.out" && $0["outcome"] as? String == "approved" })
            // Agent text reaches a device only inside ApprovalRequest.
            for file in [rig.host.storage.eventsURL, rig.host.storage.metricsURL] {
                let text = try String(contentsOf: file, encoding: .utf8)
                #expect(!text.contains(toolInputSentinel) && !text.contains("rm -rf"), "\(file.lastPathComponent) leaks agent text")
            }
        }
    }

    @Test func aDeniedRequestReturnsDenyWithTheMessage() async throws {
        try await withApprovalRig { rig in
            let session = try await rig.host.catSession()
            let phone = try await rig.connect(0)
            defer { phone.close() }
            let post = rig.permission(session.id)
            let request = try await phone.approvalRequest()
            try await phone.answer(request, .deny, message: "not on main")
            let result = try await post.value
            let object = try #require(jsonObject(result.body))
            let specific = try #require(object["hookSpecificOutput"] as? [String: Any])
            #expect(specific["hookEventName"] as? String == "PermissionRequest")
            let decision = try #require(specific["decision"] as? [String: Any])
            #expect(decision["behavior"] as? String == "deny" && decision["message"] as? String == "not on main")
            #expect(decision.count == 2, "never updatedInput or updatedPermissions")
            #expect(try await phone.approvalResolved().outcome == .denied)
        }
    }

    @Test func twoDevicesRacingGetExactlyOneDecision() async throws {
        try await withApprovalRig { rig in
            let session = try await rig.host.catSession()
            let phone = try await rig.connect(0)
            defer { phone.close() }
            let tablet = try await rig.connect(1)
            defer { tablet.close() }
            let post = rig.permission(session.id)
            let request = try await phone.approvalRequest()
            _ = try await tablet.approvalRequest()
            async let a: Void = phone.answer(request, .approve)
            async let b: Void = tablet.answer(request, .deny)
            _ = try await (a, b)
            let result = try await post.value
            // Each device reads until it has the resolution; the loser's refusal may come before or after it.
            var resolutions: [ApprovalResolved] = []
            var refusals: [String] = []
            for (client, id) in [(phone, rig.devices[0].id), (tablet, rig.devices[1].id)] {
                var resolved: ApprovalResolved?
                var refused = false
                while resolved == nil || (!refused && resolved?.resolvedBy != id) {
                    switch try await client.receive() {
                    case .approvalResolved(let r)?: resolved = r
                    case .error(let e)? where e.code == TetherError.approvalNotPending.wireCode:
                        #expect(e.ref == request.requestID.string)
                        refused = true
                    case nil: throw TimedOut(description: "closed")
                    default: break
                    }
                }
                resolutions.append(try #require(resolved))
                if refused { refusals.append(id) }
            }
            #expect(resolutions[0] == resolutions[1], "every client sees the same result")
            let winner = try #require(resolutions[0].resolvedBy)
            #expect(refusals == [winner == rig.devices[0].id ? rig.devices[1].id : rig.devices[0].id],
                    "exactly the loser is refused")
            let expected = winner == rig.devices[0].id ? "allow" : "deny"
            let decision = try #require((jsonObject(result.body)?["hookSpecificOutput"] as? [String: Any])?["decision"]
                as? [String: Any])
            #expect(decision["behavior"] as? String == expected)
            #expect(rig.host.eventLines().filter { $0["kind"] as? String == "approval_resolved" }.count == 1)
        }
    }

    @Test func wrongNonceWrongSessionAndReplaysAreRefused() async throws {
        try await withApprovalRig { rig in
            let session = try await rig.host.catSession()
            let phone = try await rig.connect(0)
            defer { phone.close() }
            let post = rig.permission(session.id)
            let request = try await phone.approvalRequest()

            try await phone.answer(request, .approve, nonce: Base64URLBytes(Array(repeating: 1, count: 16)))
            _ = try await phone.notPending()
            try await phone.answer(request, .approve, sessionID: WireID.makeV7())
            _ = try await phone.notPending()
            try await phone.send(.approvalAnswer(ApprovalAnswer(requestID: request.requestID, nonce: request.nonce,
                                                                decision: ApprovalDecision(rawValue: "maybe"))))
            _ = try await phone.notPending()
            let broker = try await rig.broker
            let blind = await broker.answer(ApprovalAnswer(requestID: request.requestID, nonce: request.nonce,
                                                           decision: .approve), from: "never-sent-the-request")
            #expect(blind?.code == TetherError.approvalNotPending.wireCode, "INV-7: no blind approval")
            #expect(await broker.pendingIDs == [request.requestID], "nothing changed")

            try await phone.answer(request, .deny)
            #expect(try await post.value.body.isEmpty == false)
            try await phone.answer(request, .approve)
            let late = try await phone.notPending()
            #expect(late.ref == request.requestID.string && !late.fatal)
            #expect(rig.host.eventLines().filter { $0["kind"] as? String == "approval_resolved" }.count == 1)
        }
    }

    @Test func pendingApprovalsFollowAReconnect() async throws {
        try await withApprovalRig { rig in
            let session = try await rig.host.catSession()
            let first = try await rig.connect(0)
            let post = rig.permission(session.id)
            let request = try await first.approvalRequest()
            first.close()
            try await waitUntil("the phone's connection is gone") {
                await rig.host.server.connectedDeviceIDs().isEmpty
            }
            // The tablet never had a connection when it was raised: it gets the request after Welcome.
            let tablet = try await rig.connect(1)
            defer { tablet.close() }
            let again = try await tablet.approvalRequest()
            #expect(again == request)
            try await tablet.answer(again, .approve)
            #expect(String(decoding: try await post.value.body, as: UTF8.self) == allowBody)
        }
    }
}

// MARK: - No decision

@Suite(.serialized) struct ApprovalNoDecisionTests {
    /// Posts and expects an immediate empty answer with nothing raised.
    func expectNoDecision(_ rig: ApprovalRig, _ session: WireID?, body: Data = RecordedPayloads.permissionRequest,
                          _ comment: Comment) async throws {
        let started = SuspendingClock.now
        let result = try await rig.host.post(body, session: session, path: HookListener.permissionPath)
        #expect(result.status == 200 && result.body.isEmpty && result.contentLength == "0", comment)
        #expect(SuspendingClock.now - started < .seconds(2), comment)
        #expect(try await rig.broker.pendingIDs.isEmpty, comment)
    }

    @Test func nobodyCanAnswerMeansTheLocalPromptAtOnce() async throws {
        try await withApprovalRig { rig in
            let session = try await rig.host.catSession()
            // The Mac's own socket does not count as a device that can answer.
            let local = try RawClient(rig.host.server.socketPath)
            defer { local.close() }
            _ = try await local.hello()
            try await expectNoDecision(rig, session.id, "no remote connection and no push token")
            #expect(await session.agentState == .waitingForApproval, "the local prompt is waiting")
            #expect(!rig.host.eventLines().contains { $0["kind"] as? String == "approval_raised" })
        }
    }

    @Test func unknownOrMissingSessionsGetNoDecision() async throws {
        try await withApprovalRig { rig in
            let phone = try await rig.connect(0)
            defer { phone.close() }
            try await expectNoDecision(rig, WireID.makeV7(), "unknown session")
            try await expectNoDecision(rig, nil, "missing header")
        }
    }

    @Test func focusLocalOnlyAndInteractiveToolsStayLocal() async throws {
        try await withApprovalRig { rig in
            let session = try await rig.host.catSession()
            let phone = try await rig.connect(0)
            defer { phone.close() }
            let local = try RawClient(rig.host.server.socketPath)
            defer { local.close() }
            _ = try await local.hello()
            let focusID = WireID.makeV7()
            local.send(.hostSessionFocus(HostSessionFocus(requestID: focusID, sessionID: session.id, focused: true)))
            let ok = try await local.receive { if case .hostOK = $0 { true } else { false } }
            #expect(ok.contains(.hostOK(HostRequest(requestID: focusID))))
            try await expectNoDecision(rig, session.id, "session focused on the Mac")

            local.send(.hostSessionFocus(HostSessionFocus(requestID: focusID, sessionID: WireID.makeV7(), focused: true)))
            let refused = try await local.receive { if case .error = $0 { true } else { false } }
            guard case .error(let error)? = refused.last else { throw TimedOut(description: "no Error") }
            #expect(error.code == TetherError.sessionNotFound.wireCode && !error.fatal)

            local.send(.hostSessionFocus(HostSessionFocus(requestID: focusID, sessionID: session.id, focused: false)))
            _ = try await local.receive { if case .hostOK = $0 { true } else { false } }
            let broker = try await rig.broker
            await broker.setMode(.localOnly, for: session.id)
            try await expectNoDecision(rig, session.id, "local-only session")
            await broker.setMode(.remote, for: session.id)

            for tool in ApprovalBroker.localOnlyTools.sorted() {
                let body = Data(#"{"hook_event_name":"PermissionRequest","tool_name":"\#(tool)","tool_input":{}}"#.utf8)
                try await expectNoDecision(rig, session.id, body: body, "\(tool) needs updatedInput")
            }
            let huge = String(repeating: "x", count: 600 * 1024)
            let big = Data(#"{"hook_event_name":"PermissionRequest","tool_name":"Write","tool_input":{"content":"\#(huge)"}}"#.utf8)
            try await expectNoDecision(rig, session.id, body: big, "too large to show whole")

            // Unfocused, remote, ordinary tool: it parks again.
            let post = rig.permission(session.id)
            let request = try await phone.approvalRequest()
            try await phone.answer(request, .approve)
            #expect(String(decoding: try await post.value.body, as: UTF8.self) == allowBody)
        }
    }

    /// epic-multi-agent-cockpit story 2: the Mac answers over its socket as the device `local` (the host sent it the
    /// request), and a Mac link that drops while a terminal window was focused leaves no session local-only.
    @Test func theMacAnswersOverItsSocketAndADroppedLinkClearsFocus() async throws {
        try await withApprovalRig { rig in
            let session = try await rig.host.catSession()
            let phone = try await rig.connect(0)
            defer { phone.close() }
            let mac = try RawClient(rig.host.server.socketPath)
            _ = try await mac.hello()

            let post = rig.permission(session.id)
            let seen = try await mac.receive { if case .approvalRequest = $0 { true } else { false } }
            guard case .approvalRequest(let request)? = seen.last else { throw TimedOut(description: "no request") }
            mac.send(.approvalAnswer(ApprovalAnswer(requestID: request.requestID, nonce: request.nonce,
                                                    decision: .approve, sessionID: request.sessionID)))
            #expect(String(decoding: try await post.value.body, as: UTF8.self) == allowBody)
            let resolved = try await phone.approvalResolved()
            #expect(resolved.outcome == .approved && resolved.resolvedBy == "local")
            try await phone.answer(request, .deny)
            _ = try await phone.notPending()

            let focusID = WireID.makeV7()
            mac.send(.hostSessionFocus(HostSessionFocus(requestID: focusID, sessionID: session.id, focused: true)))
            _ = try await mac.receive { if case .hostOK = $0 { true } else { false } }
            try await expectNoDecision(rig, session.id, "focused on the Mac")
            mac.close()
            let broker = try await rig.broker
            for _ in 0..<100 where await broker.isFocused(session.id) {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(await !broker.isFocused(session.id), "the Mac's link closed: focus cleared")
            let again = rig.permission(session.id)
            let second = try await phone.approvalRequest()
            try await phone.answer(second, .approve)
            #expect(String(decoding: try await again.value.body, as: UTF8.self) == allowBody)
        }
    }
}

/// The session leaves `waiting_for_approval` when a device answers (the Mac's menu bar dot and every cockpit row
/// follow `agent_state`, epic-multi-agent-cockpit story 3), not at Claude Code's next hook event.
@Suite(.serialized) struct ApprovalAgentStateTests {
    func agentState(_ session: SessionActor, becomes state: AgentStateName) async throws -> AgentStateName? {
        for _ in 0..<100 {
            if await session.info.agentState == state { return state }
            try await Task.sleep(for: .milliseconds(20))
        }
        return await session.info.agentState
    }

    @Test func anAnsweredApprovalPutsTheSessionBackToWorking() async throws {
        try await withApprovalRig { rig in
            let session = try await rig.host.catSession()
            let phone = try await rig.connect(0)
            defer { phone.close() }
            for decision in [ApprovalDecision.approve, .deny] {
                let post = rig.permission(session.id)
                let request = try await phone.approvalRequest()
                #expect(await session.info.agentState == .waitingForApproval)
                try await phone.answer(request, decision)
                _ = try await post.value
                #expect(try await agentState(session, becomes: .working) == .working, "after \(decision)")
                let update = try await phone.next("SessionUpdate working") { message -> SessionUpdate? in
                    if case .sessionUpdate(let u) = message, u.sessionID == session.id, u.agentState == .working {
                        return u
                    }
                    return nil
                }
                #expect(update.agentState == .working)
            }
        }
    }

    @Test func aSecondPendingApprovalKeepsTheSessionWaiting() async throws {
        try await withApprovalRig { rig in
            let session = try await rig.host.catSession()
            let phone = try await rig.connect(0)
            defer { phone.close() }
            let first = rig.permission(session.id)
            let one = try await phone.approvalRequest()
            let second = rig.permission(session.id)
            let two = try await phone.approvalRequest()
            try await phone.answer(one, .approve)
            _ = try await first.value
            try await Task.sleep(for: .milliseconds(300))
            #expect(await session.info.agentState == .waitingForApproval, "one Approval is still pending")
            try await phone.answer(two, .approve)
            _ = try await second.value
            #expect(try await agentState(session, becomes: .working) == .working)
        }
    }

    @Test func anExpiredApprovalLeavesTheLocalPromptWaiting() async throws {
        try await withApprovalRig(hookTimeout: .seconds(31)) { rig in
            let session = try await rig.host.catSession()
            let phone = try await rig.connect(0)
            defer { phone.close() }
            let post = rig.permission(session.id)
            _ = try await phone.approvalRequest()
            _ = try await post.value
            let resolved = try await phone.approvalResolved()
            #expect(resolved.outcome == .expired)
            try await Task.sleep(for: .milliseconds(300))
            #expect(await session.info.agentState == .waitingForApproval)
        }
    }
}

// MARK: - Expiry and cancellation

@Suite(.serialized) struct ApprovalExpiryTests {
    @Test func anUnansweredApprovalExpiresWithNoDecisionAtTheMargin() async throws {
        // 31 s hook timeout − 30 s margin: the Approval lives 1 s.
        try await withApprovalRig(hookTimeout: .seconds(31)) { rig in
            let session = try await rig.host.catSession()
            let phone = try await rig.connect(0)
            defer { phone.close() }
            let started = SuspendingClock.now
            let startedOnWallClock = ContinuousClock.now  // the broker's expiry timer runs on this clock
            let post = rig.permission(session.id)
            let request = try await phone.approvalRequest()
            #expect(request.expiresAt - request.createdAt == 1000)
            let result = try await post.value
            let elapsed = SuspendingClock.now - started
            let wallElapsed = ContinuousClock.now - startedOnWallClock
            #expect(result.status == 200 && result.body.isEmpty, "INV-7: expiry never approves")
            #expect(wallElapsed >= .milliseconds(900) && elapsed < .seconds(5))
            let resolved = try await phone.approvalResolved()
            #expect(resolved.outcome == .expired && resolved.resolvedBy == nil)
            try await phone.answer(request, .approve)
            _ = try await phone.notPending()
        }
    }

    @Test func aDroppedHookConnectionCancelsTheApproval() async throws {
        try await withApprovalRig { rig in
            let session = try await rig.host.catSession()
            let phone = try await rig.connect(0)
            defer { phone.close() }
            let post = rig.permission(session.id)
            let request = try await phone.approvalRequest()
            post.cancel()
            let resolved = try await phone.approvalResolved()
            #expect(resolved.outcome == .cancelled && resolved.requestID == request.requestID)
            try await phone.answer(request, .approve)
            _ = try await phone.notPending()
        }
    }

    @Test func aSessionThatExitsCancelsItsApprovals() async throws {
        try await withApprovalRig { rig in
            let session = try await rig.host.catSession()
            let phone = try await rig.connect(0)
            defer { phone.close() }
            let post = rig.permission(session.id)
            _ = try await phone.approvalRequest()
            #expect(await rig.host.registry.kill(session.id))
            #expect(try await phone.approvalResolved().outcome == .cancelled)
            #expect(try await post.value.body.isEmpty)
        }
    }
}

// MARK: - Push

@Suite(.serialized) struct ApprovalPushTests {
    /// Story 4's handoff: a device reachable only by push makes the host park; the alert carries the real
    /// `request_id` and no agent text; the device then connects and answers the request it was sent after Welcome.
    @Test func aPushReachableDeviceGetsTheRequestIDAndAnswersAfterConnecting() async throws {
        try await withApprovalRig(names: ["iPhone"], pushTokens: true) { rig in
            let apns = try #require(rig.apns)
            let session = try await rig.host.registry.create(argv: ["/bin/cat"], name: "secret-project-name")
            let post = rig.permission(session.id)
            try await waitUntil("an alert is sent") { !apns.requests.isEmpty }
            let broker = try await rig.broker
            let requestID = try #require(await broker.pendingIDs.first)
            await rig.push?.drain()
            #expect(apns.requests.count == 1, "one alert, from the broker only")
            let body = String(decoding: try #require(apns.requests.first?.httpBody), as: UTF8.self)
            #expect(body.contains("\"request_id\":\"\(requestID.string)\"") && body.contains("A session needs your approval"))
            for leak in ["secret-project-name", "Bash", "rm -rf", toolInputSentinel, "/Users/owner"] {
                #expect(!body.contains(leak), "payload leaks \(leak)")
            }
            let phone = try await rig.connect(0)
            defer { phone.close() }
            let request = try await phone.approvalRequest()
            #expect(request.requestID == requestID)
            try await phone.answer(request, .approve)
            #expect(String(decoding: try await post.value.body, as: UTF8.self) == allowBody)
        }
    }
}

// MARK: - Unit

#endif

func jsonObject(_ data: Data) -> [String: Any]? {
    try? JSONSerialization.jsonObject(with: data) as? [String: Any]
}
let allowBody = #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#

@Suite struct ApprovalBrokerUnitTests {
    @Test func decisionBodiesMatchClaudeCodesSchema() throws {
        let allow = try #require(ApprovalBroker.body(for: .decided(.approve, message: "ignored", by: "d")))
        #expect(String(decoding: allow, as: UTF8.self) == allowBody)
        let long = String(repeating: "é", count: 2000)
        let deny = try #require(ApprovalBroker.body(for: .decided(.deny, message: long, by: "d")))
        let message = try #require(((jsonObject(deny)?["hookSpecificOutput"] as? [String: Any])?["decision"]
            as? [String: Any])?["message"] as? String)
        #expect(message.utf8.count <= ApprovalBroker.maxMessageBytes)
        #expect(ApprovalBroker.body(for: .expired) == nil && ApprovalBroker.body(for: .cancelled) == nil)
    }

    @Test func noncesCompareInConstantTimeAndNeverMatchEmpty() {
        #expect(ApprovalBroker.constantTimeEqual(Data([1, 2, 3]), Data([1, 2, 3])))
        #expect(!ApprovalBroker.constantTimeEqual(Data([1, 2, 3]), Data([1, 2, 4])))
        #expect(!ApprovalBroker.constantTimeEqual(Data([1, 2]), Data([1, 2, 3])))
        #expect(!ApprovalBroker.constantTimeEqual(Data(), Data()))
    }

    @Test func summariesComeFromTheToolInput() throws {
        let bash = try #require(ClaudeAdapter.permission(from: RecordedPayloads.permissionRequest))
        #expect(bash.tool == "Bash" && bash.summary == "rm -rf node_modules \(toolInputSentinel)")
        let write = try #require(ClaudeAdapter.permission(from: Data(
            #"{"tool_name":"Write","tool_input":{"file_path":"/tmp/a.txt","content":"x"}}"#.utf8)))
        #expect(write.summary == "/tmp/a.txt")
        let bare = try #require(ClaudeAdapter.permission(from: Data(#"{"tool_name":"mcp__x__y"}"#.utf8)))
        #expect(bare.summary == "mcp__x__y" && bare.toolInput == nil)
        #expect(ClaudeAdapter.permission(from: Data("[1]".utf8)) == nil)
    }

    @Test func approvalLogLinesInterpolateOnlyIdsAndOutcomes() throws {
        let allowed: Set<String> = ["sessionID.string", "requestID.string", "deviceID", "request.requestID.string",
                                    "resolution.outcome.rawValue"]
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/TetherHost/Agent/ApprovalBroker.swift")
        let interpolation = /\\\((.+?)(?:, privacy: \.\w+)?\)/
        var seen = 0
        for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") where line.contains("logger.") {
            for match in line.matches(of: interpolation) {
                seen += 1
                #expect(allowed.contains(String(match.1)), "\(line)")
            }
        }
        #expect(seen >= 5)
    }
}
