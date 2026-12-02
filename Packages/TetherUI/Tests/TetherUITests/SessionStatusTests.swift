import Foundation
import Testing
import TetherClient
import TetherCore
@testable import TetherUI

/// epic-multi-agent-cockpit story 1: the shared display-status mapping and the attention order.
@MainActor @Suite struct SessionStatusTests {
    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func session(_ name: String, state: SessionStateName = .running, agent: AgentStateName? = nil,
                         kind: AgentKind? = nil, exitCode: Int32? = nil, hookSilent: Bool? = nil,
                         created: Int64 = 1_000, cwd: String? = "/work/tether-api") -> SessionInfo {
        SessionInfo(sessionID: WireID.makeV7(), state: state, cols: 80, rows: 24, outSeq: 0, createdAt: created,
                    name: name, cwd: cwd, agentKind: kind, agentState: agent, exitCode: exitCode,
                    hookSilent: hookSilent)
    }

    // R1.1: every row of EXPERIENCE.md#agent-and-session-status-vocabulary.
    @Test func mappingFollowsTheVocabularyTable() {
        let rows: [(SessionInfo, SessionStatus)] = [
            (session("a", agent: .waitingForApproval), .needsApproval),
            (session("b", agent: .waitingForInput), .waitingForInput),
            (session("c", agent: .working, hookSilent: true), .error),
            (session("d", state: .exited, exitCode: 3), .error),
            (session("e", state: .exited), .error),
            (session("f", agent: .working), .running),
            (session("g", agent: .working, hookSilent: false), .running),
            (session("h", agent: .idle), .idle),
            (session("i", agent: .done), .done),
            (session("j", state: .exited, agent: .working, exitCode: 0), .done),
            (session("k", agent: .unknown), .shell),
            (session("l"), .shell),
            (session("m", agent: AgentStateName(rawValue: "thinking_hard")), .shell),
            (session("n", state: SessionStatus.startingState), .starting),
        ]
        for (info, expected) in rows {
            #expect(SessionStatus.of(info) == expected, "\(info.name ?? "")")
        }
    }

    @Test func symbolsLabelsAndTokensComeFromDesign() {
        let expected: [SessionStatus: (String, String?, String)] = [
            .needsApproval: ("Needs approval", "hand.raised.fill", "status-approval"),
            .waitingForInput: ("Waiting for input", "questionmark.bubble.fill", "status-approval"),
            .error: ("Error", "exclamationmark.triangle.fill", "status-error"),
            .running: ("Running", "waveform", "status-running"),
            .idle: ("Idle", "pause.circle", "status-idle"),
            .done: ("Done", "checkmark.circle.fill", "status-done"),
            .shell: ("Shell", "terminal", "status-idle"),
            .starting: ("Starting", nil, "status-idle"),
        ]
        for status in SessionStatus.allCases {
            let (label, symbol, token) = try! #require(expected[status])
            #expect(status.label == label)
            #expect(status.symbol == symbol)
            #expect(status.tone.token.name == token)
        }
        #expect(SessionStatus.Tone.approval.token == .init(name: "status-approval", light: 0xB33A00, dark: 0xFF9F0A))
        #expect(SessionStatus.Tone.running.token == .init(name: "status-running", light: 0x1F7A35, dark: 0x30D158))
        #expect(SessionStatus.Tone.idle.token == .init(name: "status-idle", light: 0x5C6066, dark: 0x98989F))
        #expect(SessionStatus.Tone.done.token == .init(name: "status-done", light: 0x0060C7, dark: 0x409CFF))
        #expect(SessionStatus.Tone.error.token == .init(name: "status-error", light: 0xC4161C, dark: 0xFF6961))
    }

    // R1.2: attention order, most recent activity first within a group.
    @Test func sortsByAttentionThenRecentActivity() {
        let done = session("done", state: .exited, exitCode: 0)
        let idle = session("idle", agent: .idle)
        let shell = session("shell")
        let runningOld = session("running-old", agent: .working)
        let runningNew = session("running-new", agent: .working)
        let error = session("error", agent: .working, hookSilent: true)
        let input = session("input", agent: .waitingForInput)
        let approval = session("approval", agent: .waitingForApproval)
        let activity: [WireID: Date] = [
            done.sessionID: Self.t0, idle.sessionID: Self.t0.addingTimeInterval(-10),
            shell.sessionID: Self.t0.addingTimeInterval(-5),
            runningOld.sessionID: Self.t0.addingTimeInterval(-60), runningNew.sessionID: Self.t0,
            error.sessionID: Self.t0, input.sessionID: Self.t0, approval.sessionID: Self.t0.addingTimeInterval(-900),
        ]
        let lists = CockpitLists.arrange([done, idle, shell, runningOld, runningNew, error, input, approval],
                                         activity: activity, now: Self.t0)
        #expect(lists.active.map(\.name) == ["approval", "input", "error", "running-new", "running-old", "shell",
                                             "idle", "done"])
        #expect(lists.finished.isEmpty, "done for less than an hour stays in Sessions")
    }

    @Test func tiesFallBackToCreationThenID() {
        let older = session("older", agent: .working, created: 1_000)
        let newer = session("newer", agent: .working, created: 2_000)
        let lists = CockpitLists.arrange([older, newer], activity: [:], now: Self.t0)
        #expect(lists.active.map(\.name) == ["newer", "older"], "no activity: created_at seeds it")
    }

    // R1.2: Done for over an hour moves to Finished and stays until dismissed.
    @Test func doneSessionsMoveToFinishedAfterAnHour() {
        let done = session("done", agent: .done)
        let exitedOK = session("exited", state: .exited, exitCode: 0)
        let failed = session("failed", state: .exited, exitCode: 1)
        let old = Self.t0.addingTimeInterval(-CockpitLists.finishedAfter)
        let activity = [done.sessionID: old, exitedOK.sessionID: Self.t0.addingTimeInterval(-59 * 60),
                        failed.sessionID: old]
        var lists = CockpitLists.arrange([done, exitedOK, failed], activity: activity, now: Self.t0)
        #expect(lists.active.map(\.name) == ["failed", "exited"], "errors never collapse")
        #expect(lists.finished.map(\.name) == ["done"])
        lists = CockpitLists.arrange([done, exitedOK, failed], activity: activity, now: Self.t0.addingTimeInterval(120))
        #expect(lists.finished.map(\.name) == ["exited", "done"])
        lists = CockpitLists.arrange([done, exitedOK, failed], activity: activity, dismissed: [done.sessionID],
                                     now: Self.t0.addingTimeInterval(120))
        #expect(lists.finished.map(\.name) == ["exited"])
        #expect(lists.all.map(\.name) == ["failed", "exited"])
    }

    // R1.5 + R1.2: the model re-sorts at once on a SessionUpdate and stamps the activity.
    @Test func modelResortsOnUpdatesAndStampsActivity() {
        var clock = Self.t0
        let model = HostMenuModel(now: { clock })
        let a = session("a", agent: .working, created: 1_000)
        let b = session("b", agent: .idle, created: 2_000)
        model.receive(.welcome(Welcome(proto: 1, hostID: "h", hostVersion: "1", sessions: [b, a], evSeq: 0,
                                       hostName: "Studio")))
        #expect(model.hostName == "Studio")
        #expect(model.sessions.map(\.name) == ["a", "b"], "Running before Idle")
        clock = Self.t0.addingTimeInterval(30)
        model.receive(.sessionUpdate(SessionUpdate(sessionID: b.sessionID, agentState: .waitingForApproval)))
        #expect(model.sessions.map(\.name) == ["b", "a"])
        #expect(model.lastActivity(of: model.sessions[0]) == clock)
        #expect(model.glyph == .attention)
        model.receive(.sessionUpdate(SessionUpdate(sessionID: b.sessionID, cols: 100)))
        #expect(model.lastActivity(of: model.sessions[0]) == clock, "a resize is not activity")
    }

    @Test func agentEventsAreActivityAtTheHostsTime() {
        let model = HostMenuModel(now: { Self.t0 })
        let a = session("a", agent: .working, created: 1_000)
        let b = session("b", agent: .working, created: 2_000)
        model.receive(.welcome(Welcome(proto: 1, hostID: "h", hostVersion: "1", sessions: [a, b], evSeq: 0)))
        #expect(model.sessions.map(\.name) == ["b", "a"])
        let at = Int64(Self.t0.timeIntervalSince1970 * 1000)
        model.receive(.event(EventMessage(evSeq: 0, eventID: WireID.makeV7(), kind: EventKind(rawValue: "tool_finished"),
                                          at: at, sessionID: a.sessionID)))
        #expect(model.sessions.map(\.name) == ["a", "b"])
    }

    @Test func menuListsTheCockpitOrderAndDismissHidesFinished() {
        let model = HostMenuModel(now: { Self.t0 })
        let done = session("done", state: .exited, exitCode: 0, created: 1_000)
        let live = (1...8).map { session("s\($0)", agent: .working, created: Int64($0) * 1_000) }
        model.receive(.welcome(Welcome(proto: 1, hostID: "h", hostVersion: "1", sessions: [done] + live, evSeq: 0)))
        #expect(model.lists(at: Self.t0).finished.map(\.name) == ["done"])
        #expect(model.menuSessions.count == 8)
        #expect(model.menuSessions.first?.name == "s8")
        #expect(model.hiddenSessionCount == 1)
        model.dismiss(done.sessionID)
        #expect(model.hiddenSessionCount == 0)
        #expect(model.sessions.count == 9, "dismissing never removes the host's session")
    }

    // R1.8: VoiceOver row text and announcements only into the statuses that need the owner.
    @Test func accessibilityLabelAndAnnouncements() {
        let claude = session("Claude Code", agent: .working, kind: .claudeCode, cwd: "/work/billing-svc")
        #expect(SessionRowText.accessibilityLabel(claude, host: "Studio", elapsed: "3 min")
                == "Claude Code, billing-svc on Studio, Running, 3 min")
        #expect(claude.rowTitle == "Claude Code, billing-svc")
        let shell = session("Shell", cwd: nil)
        #expect(shell.rowTitle == "Shell")

        var announced: [String] = []
        let model = HostMenuModel(now: { Self.t0 })
        model.announce = { announced.append($0) }
        model.receive(.welcome(Welcome(proto: 1, hostID: "h", hostVersion: "1", sessions: [claude], evSeq: 0)))
        model.receive(.sessionUpdate(SessionUpdate(sessionID: claude.sessionID, agentState: .idle)))
        model.receive(.sessionUpdate(SessionUpdate(sessionID: claude.sessionID, agentState: .waitingForApproval)))
        model.receive(.sessionUpdate(SessionUpdate(sessionID: claude.sessionID, agentState: .working)))
        model.receive(.sessionUpdate(SessionUpdate(sessionID: claude.sessionID, hookSilent: true)))
        model.receive(.sessionUpdate(SessionUpdate(sessionID: claude.sessionID, agentState: .waitingForInput,
                                                   hookSilent: false)))
        #expect(announced == ["Claude Code, billing-svc: Needs approval", "Claude Code, billing-svc: Error",
                              "Claude Code, billing-svc: Waiting for input"])
    }

    @Test func elapsedTextIsCompact() {
        #expect(SessionRowText.elapsed(since: Self.t0, now: Self.t0.addingTimeInterval(42)) == "42 s")
        #expect(SessionRowText.elapsed(since: Self.t0, now: Self.t0.addingTimeInterval(190)) == "3 min")
        #expect(SessionRowText.elapsed(since: Self.t0, now: Self.t0.addingTimeInterval(7_300)) == "2 h")
        #expect(SessionRowText.elapsed(since: Self.t0, now: Self.t0.addingTimeInterval(200_000)) == "2 d")
        #expect(SessionRowText.elapsed(since: Self.t0, now: Self.t0.addingTimeInterval(-5)) == "0 s")
    }
}
