import Foundation
import Testing
import TetherClient
import TetherCore
@testable import TetherUI

@MainActor @Suite struct HostMenuModelTests {
    private func session(_ created: Int64, state: SessionStateName = .running, agent: AgentStateName? = nil,
                         exitCode: Int32? = nil, hookSilent: Bool? = nil) -> SessionInfo {
        SessionInfo(sessionID: WireID.makeV7(), state: state, cols: 80, rows: 24, outSeq: 0, createdAt: created,
                    name: "s\(created)", agentState: agent, exitCode: exitCode, hookSilent: hookSilent)
    }

    private func welcome(_ sessions: [SessionInfo], version: String = "5") -> ClientEvent {
        .welcome(Welcome(proto: 1, hostID: "host", hostVersion: version, sessions: sessions, evSeq: 0))
    }

    // AC2: host not running.
    @Test func hostDownShowsTheSlashedGlyphAndTheReason() {
        let model = HostMenuModel()
        model.hostUnavailable(reason: "Approve Tether in System Settings → General → Login Items.")
        #expect(model.glyph == .notRunning)
        #expect(model.hostLine == "The Tether host isn't running.")
        #expect(model.notRunningReason == "Approve Tether in System Settings → General → Login Items.")
        #expect(model.menuSessions.isEmpty)
    }

    // AC3: host line, up to 8 sessions, live first and newest first.
    @Test func runningHostListsAtMostEightSessions() {
        let model = HostMenuModel()
        let exited = session(100, state: .exited, exitCode: 0)
        let live = (1...9).map { session(Int64($0)) }
        model.receive(welcome([exited] + live))
        model.pairedDeviceCount = 1
        #expect(model.glyph == .normal)
        #expect(model.hostLine == "Host running · 1 paired device")
        #expect(model.menuSessions.count == 8)
        #expect(model.menuSessions.first?.createdAt == 9)
        #expect(model.hiddenSessionCount == 2)
        #expect(model.sessions.last == exited, "exited sessions come after live ones")
        model.pairedDeviceCount = 3
        #expect(model.hostLine == "Host running · 3 paired devices")
    }

    @Test func badgesFollowTheStatusVocabulary() {
        #expect(SessionStatus.of(session(1)) == .shell)
        #expect(SessionStatus.of(session(1, agent: .unknown)) == .shell)
        #expect(SessionStatus.of(session(1, agent: .working)) == .running)
        #expect(SessionStatus.of(session(1, agent: .waitingForApproval)) == .needsApproval)
        #expect(SessionStatus.of(session(1, agent: .waitingForInput)) == .waitingForInput)
        #expect(SessionStatus.of(session(1, agent: .idle)) == .idle)
        #expect(SessionStatus.of(session(1, agent: .working, hookSilent: true)) == .error)
        #expect(SessionStatus.of(session(1, state: .exited, exitCode: 0)) == .done)
        #expect(SessionStatus.of(session(1, state: .exited, exitCode: 2)) == .error)
        #expect(SessionStatus.of(session(1, state: .exited)) == .error, "host_restarted has no exit code")
    }

    @Test func aPendingApprovalLightsTheGlyph() {
        let model = HostMenuModel()
        let working = session(1, agent: .working)
        model.receive(welcome([working]))
        model.receive(.sessionUpdate(SessionUpdate(sessionID: working.sessionID, agentState: .waitingForApproval)))
        #expect(model.glyph == .attention)
    }

    // AC4: a created session shows up at once.
    @Test func createdAndUpdatedSessionsAreApplied() {
        let model = HostMenuModel()
        model.receive(welcome([]))
        let new = session(7)
        model.receive(.sessionCreated(SessionCreated(requestID: WireID.makeV7(), session: new)))
        #expect(model.menuSessions.map(\.sessionID) == [new.sessionID])
        model.receive(.sessionUpdate(SessionUpdate(sessionID: new.sessionID, state: .exited, exitCode: 0)))
        #expect(SessionStatus.of(model.sessions[0]) == .done)
        model.receive(.sessionUpdate(SessionUpdate(sessionID: new.sessionID, removed: true)))
        #expect(model.sessions.isEmpty)
    }

    // AC5: Quit Host confirms with the number of sessions that will end.
    @Test func quitConfirmationCountsLiveSessions() {
        let model = HostMenuModel()
        model.receive(welcome([session(1, state: .exited, exitCode: 0)]))
        #expect(model.quitConfirmation == nil)
        model.receive(welcome([session(1), session(2, state: .exited, exitCode: 1)]))
        #expect(model.quitConfirmation == "1 session will end.")
        model.receive(welcome([session(1), session(2), session(3)]))
        #expect(model.quitConfirmation == "3 sessions will end.")
    }

    // AC6: update gating.
    @Test func updateDecisionGatesRestartsOnRunningSessions() {
        #expect(HostUpdateDecision.decide(hostVersion: "5", appVersion: "5", runningSessions: 3) == .upToDate)
        #expect(HostUpdateDecision.decide(hostVersion: "5", appVersion: "6", runningSessions: 0) == .reregisterSilently)
        let offer = HostUpdateDecision.decide(hostVersion: "5", appVersion: "6", runningSessions: 2)
        #expect(offer == .offerRestart(runningSessions: 2))
        #expect(offer.restartTitle == "Restart host: 2 sessions will end")
        #expect(HostUpdateDecision.offerRestart(runningSessions: 1).restartTitle == "Restart host: 1 session will end")

        let model = HostMenuModel()
        #expect(model.updateDecision(appVersion: "6") == .upToDate, "no decision before Welcome")
        model.receive(welcome([session(1)], version: "5"))
        #expect(model.updateDecision(appVersion: "6") == .offerRestart(runningSessions: 1))
    }

    @Test func disconnectFallsBackToConnecting() {
        let model = HostMenuModel()
        model.receive(welcome([]))
        model.receive(.disconnected)
        #expect(model.state == .connecting)
        #expect(model.glyph == .notRunning)
    }

    @Test func presetsBuildTheCommand() {
        #expect(SessionPreset.allCases.map(\.title) == ["Claude Code", "Codex", "OpenCode", "Shell", "Custom command"])
        #expect(SessionPreset.claudeCode.argv() == ["claude"])
        #expect(SessionPreset.codex.argv() == ["codex"])
        #expect(SessionPreset.openCode.argv() == ["opencode"])
        #expect(SessionPreset.shell.argv() == [], "empty argv: the host starts the login shell")
        #expect(SessionPreset.custom.argv(customCommand: "  ") == nil)
        #expect(SessionPreset.custom.argv(customCommand: " make test ") == ["/bin/sh", "-c", "make test"])
        #expect(SessionPreset.custom.sessionName(customCommand: "make test") == "make test")
    }
}
