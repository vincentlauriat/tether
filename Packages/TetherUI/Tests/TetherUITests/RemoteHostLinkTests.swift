import Foundation
import Testing
import TetherClient
import TetherCore
@testable import TetherUI

@MainActor @Suite struct RemoteHostLinkTests {
    let shell = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0, createdAt: 2,
                            name: "build-shell", cwd: "/tmp/project")
    let tests = SessionInfo(sessionID: WireID.makeV7(), state: .exited, cols: 80, rows: 24, outSeq: 0, createdAt: 3,
                            name: "tests", cwd: "/tmp/project", exitReason: .processExited, exitCode: 3)

    func welcome(_ sessions: [SessionInfo], name: String? = "Studio Mac") -> ClientEvent {
        .welcome(Welcome(proto: 1, hostID: "h1", hostVersion: "1", sessions: sessions, evSeq: 0, hostName: name))
    }

    @Test func welcomeListsSessionsByAttentionAndUpdatesKeepItCurrent() {
        let link = RemoteHostLink(hostID: "h1", name: "Mac")
        #expect(link.connectingText == "Connecting to Mac…")
        link.route(welcome([shell, tests]))
        #expect(link.isLive)
        #expect(link.name == "Studio Mac", "Welcome names the host")
        #expect(link.sessions.map(\.name) == ["tests", "build-shell"], "Error (exit 3) before Shell (story 4.3)")

        link.route(.sessionUpdate(SessionUpdate(sessionID: shell.sessionID, state: .exited, exitCode: 0)))
        #expect(link.sessions.allSatisfy { $0.state == .exited })
        link.route(.sessionUpdate(SessionUpdate(sessionID: tests.sessionID, removed: true)))
        #expect(link.sessions.map(\.name) == ["build-shell"])
    }

    @Test func restartAndDeleteShowOnlyForAHostThatListsThem() async {
        let link = RemoteHostLink(hostID: "h1", name: "Mac")
        link.route(welcome([shell]))
        #expect(!link.canRestartSessions && !link.canRemoveSessions, "an older host lists no features")
        link.route(.welcome(Welcome(proto: 1, hostID: "h1", hostVersion: "1", sessions: [shell], evSeq: 0,
                                    features: [HostFeature.sessionRestart, HostFeature.sessionRemove])))
        #expect(link.canRestartSessions && link.canRemoveSessions)
        link.route(.disconnected)
        #expect(!link.canRestartSessions && !link.canRemoveSessions, "not while the link is down")
        await #expect(throws: HostConnectionError.notConnected) { _ = try await link.restartSession(shell.sessionID) }
    }

    @Test func folderBrowsingShowsOnlyForAHostThatListsIt() async {
        let link = RemoteHostLink(hostID: "h1", name: "Mac")
        link.route(.welcome(Welcome(proto: 1, hostID: "h1", hostVersion: "1", sessions: [], evSeq: 0,
                                    features: [HostFeature.sessionCreate])))
        #expect(!link.canListFolders, "a host without folder.list gets the typed field only")
        link.route(.welcome(Welcome(proto: 1, hostID: "h1", hostVersion: "1", sessions: [], evSeq: 0,
                                    features: [HostFeature.sessionCreate, HostFeature.folderList])))
        #expect(link.canListFolders)
        link.route(.disconnected)
        #expect(!link.canListFolders)
        await #expect(throws: HostConnectionError.notConnected) { _ = try await link.listFolders("~") }
    }

    @Test func newSessionShowsOnlyForAHostThatListsIt() async {
        let link = RemoteHostLink(hostID: "h1", name: "Mac")
        link.route(welcome([]))
        #expect(!link.canCreateSessions, "an older host lists no features")
        #expect(link.emptyMessage == "Start one from the Tether menu on your Mac.")
        link.route(.welcome(Welcome(proto: 1, hostID: "h1", hostVersion: "1", sessions: [], evSeq: 0,
                                    features: [HostFeature.sessionCreate])))
        #expect(link.canCreateSessions)
        #expect(link.emptyMessage == "Tap + to start one.")
        link.route(.disconnected)
        #expect(!link.canCreateSessions, "not while the link is down")
        await #expect(throws: HostConnectionError.notConnected) {
            _ = try await link.createSession(.shell)
        }
    }

    @Test func anEmptyHostSaysSoInTheSpecWords() {
        let link = RemoteHostLink(hostID: "h1", name: "Mac")
        link.route(welcome([], name: "Studio Mac"))
        #expect(link.sessions.isEmpty)
        #expect(link.emptyTitle == "No sessions on Studio Mac")
        #expect(link.emptyMessage == "Start one from the Tether menu on your Mac.")
    }

    @Test func aTerminalOpenedBeforeTheLinkIsUpWaitsThenShowsTheStream() {
        let link = RemoteHostLink(hostID: "h1", name: "Studio Mac")
        let surface = FakeSurface()
        let terminal = link.terminal(for: shell, surface: surface)
        terminal.open()
        #expect(terminal.capsuleText == "Connecting to Studio Mac…")
        surface.onInput?(Array("ls\r".utf8))

        link.route(welcome([shell]))
        link.route(.replay(sessionID: shell.sessionID, seq: 0, bytes: Data("$ ".utf8)))
        link.route(.output(sessionID: shell.sessionID, seq: 2, bytes: Data("ls\r\n".utf8)))
        #expect(surface.history == [Array("$ ".utf8)], "the current screen first")
        #expect(surface.live == [Array("ls\r\n".utf8)], "then live output")
        #expect(terminal.link == .live)

        var ended: [String] = []
        link.onDisconnected = { ended.append($0) }
        link.route(.disconnected)
        #expect(terminal.link == .reconnecting)
        #expect(!link.isLive)
        #expect(ended == ["h1"])
    }

    /// Story 2.3: a resumed connection's `Welcome` does not repaint the open terminal; `Hello.resume` stands for the
    /// attach and the replay continues the grid.
    @Test func aResumedWelcomeKeepsTheGridAndTheReplayContinuesIt() {
        let link = RemoteHostLink(hostID: "h1", name: "Studio Mac")
        let surface = FakeSurface()
        let terminal = link.terminal(for: shell, surface: surface)
        terminal.open()
        link.route(welcome([shell]))
        link.route(.replay(sessionID: shell.sessionID, seq: 0, bytes: Data("$ ".utf8)))
        #expect(surface.resets == 1, "the first attach starts a fresh grid")

        link.route(.disconnected)
        #expect(terminal.link == .reconnecting)
        link.route(welcome([shell]))
        #expect(surface.resets == 1, "no reset on the resumed Welcome")
        #expect(terminal.link == .reconnecting, "live again only with the first replayed frame")
        link.route(.replay(sessionID: shell.sessionID, seq: 2, bytes: Data("ls\r\n".utf8)))
        #expect(surface.history == [Array("$ ".utf8), Array("ls\r\n".utf8)])
        #expect(terminal.link == .live)
        #expect(terminal.notice == .resumed)
    }

    @Test func anUnreachableHostReachesTheOpenTerminal() {
        let link = RemoteHostLink(hostID: "h1", name: "Studio Mac")
        let terminal = link.terminal(for: shell, surface: FakeSurface())
        terminal.open()
        link.route(welcome([shell]))
        link.route(.replay(sessionID: shell.sessionID, seq: 0, bytes: Data("$ ".utf8)))
        link.route(.disconnected)
        link.setUnreachable(true)
        #expect(terminal.link == .offline)
        link.route(welcome([shell]))
        #expect(!link.isUnreachable)
        #expect(terminal.link == .reconnecting)
    }

    @Test func theSharedMergeCoversEveryField() {
        let update = SessionUpdate(sessionID: shell.sessionID, state: .exited, name: "n", cwd: "/c", agentKind: .claudeCode,
                                   agentState: .working, cols: 100, rows: 30, sizeOwner: "d", exitReason: .killed,
                                   exitCode: 9, hookSilent: true)
        let merged = shell.applying(update)
        #expect(merged.state == .exited && merged.name == "n" && merged.cwd == "/c")
        #expect(merged.agentKind == .claudeCode && merged.agentState == .working && merged.hookSilent == true)
        #expect(merged.cols == 100 && merged.rows == 30 && merged.sizeOwner == "d")
        #expect(merged.exitReason == .killed && merged.exitCode == 9)
        #expect(shell.applying(SessionUpdate(sessionID: shell.sessionID)) == shell, "absent fields change nothing")
        #expect(merged.displayTitle == "n" && merged.cwdBasename == "c")
    }
}
