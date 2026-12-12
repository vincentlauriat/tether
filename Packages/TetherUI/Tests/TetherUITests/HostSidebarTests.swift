import Foundation
import Synchronization
import Testing
import TetherClient
import TetherCore
@testable import TetherUI

private final class SidebarDirectory: PairedHostDirectory {
    let stored: Mutex<[PairedHost]>

    init(_ hosts: [PairedHost]) { stored = Mutex(hosts) }

    func pairedHosts() throws -> [PairedHost] { stored.withLock { $0 } }
    func removeHost(_ hostID: String) throws { stored.withLock { $0.removeAll { $0.hostID == hostID } } }
    func markRevoked(_ hostID: String, _ revoked: Bool) throws {
        stored.withLock { hosts in
            for index in hosts.indices where hosts[index].hostID == hostID { hosts[index].revoked = revoked }
        }
    }
}

/// Answers each host's dial from a table; never hands out a live connection (the tests feed the link's events).
private struct SidebarConnector: HostConnector {
    let outcomes: [String: HostStatus]

    func connect(_ host: PairedHost) async -> HostStatus { outcomes[host.hostID] ?? .offline }
    func disconnect(_ hostID: String) async {}
}

@MainActor @Suite struct HostSidebarTests {
    let studio = PairedHost(hostID: "h1", name: "Studio", addresses: ["127.0.0.1"], port: 7341, pairedAt: 1)
    let azure = PairedHost(hostID: "h2", name: "azuredev", addresses: ["127.0.0.1"], port: 7341, pairedAt: 2)
    let laptop = PairedHost(hostID: "h3", name: "Laptop", addresses: ["127.0.0.1"], port: 7341, pairedAt: 3,
                            revoked: true)
    let build = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0, createdAt: 2,
                            name: "build", cwd: "/home/vincent/tether")
    let agent = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0, createdAt: 3,
                            cwd: "/home/vincent/api", agentKind: .claudeCode, agentState: .working)

    func welcome(_ hostID: String, _ sessions: [SessionInfo]) -> ClientEvent {
        .welcome(Welcome(proto: 1, hostID: hostID, hostVersion: "1", sessions: sessions, evSeq: 0))
    }

    @Test func theDotIsConnectedOnlyOnceTheLinkIsLive() {
        #expect(HostSidebar.dot(.connected(sessions: 2), isLive: false) == .connecting, "dialled, no Welcome yet")
        #expect(HostSidebar.dot(.connected(sessions: 2), isLive: true) == .connected)
        #expect(HostSidebar.dot(.connecting, isLive: false) == .connecting)
        #expect(HostSidebar.dot(.offline, isLive: false) == .offline)
        #expect(HostSidebar.dot(.revoked, isLive: false) == .revoked)
        #expect(HostSidebar.Dot.offline.label == "Offline", "a dot never stands alone: it has a label")
    }

    @Test func hostsAreGroupedInPairingOrderWithTheirDots() async {
        let model = PairedHostsModel(directory: SidebarDirectory([studio, azure, laptop]),
                                     connector: SidebarConnector(outcomes: ["h1": .connected(sessions: 1),
                                                                            "h2": .offline]))
        await model.connectAll()
        var groups = HostSidebar.groups(rows: model.rows, links: model.links)
        #expect(groups.map(\.hostID) == ["h1", "h2", "h3"])
        #expect(groups.map(\.name) == ["Studio", "azuredev", "Laptop"])
        #expect(groups.map(\.dot) == [.connecting, .offline, .revoked], "h1 dialled but no Welcome yet")

        model.link("h1")?.route(welcome("h1", [build]))
        groups = HostSidebar.groups(rows: model.rows, links: model.links)
        #expect(groups.first?.dot == .connected)
    }

    @Test func tabsCarryTheSessionNameAndFolder() {
        let model = PairedHostsModel(directory: SidebarDirectory([studio]),
                                     connector: SidebarConnector(outcomes: [:]))
        model.reload()
        model.link("h1")?.route(welcome("h1", [build, agent]))
        let tabs = HostSidebar.groups(rows: model.rows, links: model.links).first?.tabs ?? []
        #expect(Set(tabs.map(\.title)) == ["build", "Claude Code, api"], "a name wins; otherwise agent and project")
        #expect(tabs.first { $0.title == "build" }?.folder == "/home/vincent/tether")
        #expect(tabs.allSatisfy { $0.route.hostID == "h1" })
        #expect(tabs.first { $0.title == "build" }?.route == SessionRoute(hostID: "h1", session: build))
    }

    func event(_ kind: EventKind, _ session: SessionInfo, at: Int64, _ attrs: [String: JSONValue] = [:]) -> ClientEvent {
        .event(EventMessage(evSeq: UInt64(at), eventID: WireID.makeV7(), kind: kind, at: at,
                            sessionID: session.sessionID, attrs: attrs))
    }

    @Test func tabsCarryStatusAndLatestEventInAttentionOrderPerHost() {
        let model = PairedHostsModel(directory: SidebarDirectory([studio, azure]),
                                     connector: SidebarConnector(outcomes: [:]))
        model.reload()
        let waiting = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0,
                                  createdAt: 1, cwd: "/srv/web", agentKind: .claudeCode, agentState: .waitingForInput)
        let done = SessionInfo(sessionID: WireID.makeV7(), state: .exited, cols: 80, rows: 24, outSeq: 0,
                               createdAt: 4, name: "old", exitCode: 0)
        model.link("h1")?.route(welcome("h1", [build, agent]))
        model.link("h2")?.route(welcome("h2", [done, waiting]))
        model.link("h1")?.route(event(.toolFinished, agent, at: 10, ["tool": .string("Bash")]))
        model.link("h1")?.route(event(.toolFinished, agent, at: 5, ["tool": .string("Read")]))
        model.link("h1")?.route(event(.notification, agent, at: 20, ["notification_type": .string("other")]))
        model.link("h2")?.route(event(.inputNeeded, waiting, at: 30,
                                      ["notification_type": .string("elicitation_dialog")]))

        let groups = HostSidebar.groups(rows: model.rows, links: model.links)
        #expect(groups.map(\.hostID) == ["h1", "h2"])
        #expect(groups[0].tabs.map(\.title) == ["Claude Code, api", "build"], "Running before Shell")
        #expect(groups[0].tabs.map(\.status) == [.running, .shell])
        #expect(groups[0].tabs[0].eventLine == "Finished Bash", "the newest event with a line wins")
        #expect(groups[0].tabs[1].eventLine == nil)
        #expect(groups[1].tabs.map(\.status) == [.waitingForInput, .done], "attention order inside the host")
        #expect(groups[1].tabs[0].eventLine == "Needs input")
        #expect(groups[1].tabs[0].status.label == "Waiting for input")
        #expect(groups[1].tabs[0].status.symbol == "questionmark.bubble.fill")

        model.link("h2")?.route(.sessionUpdate(SessionUpdate(sessionID: waiting.sessionID, removed: true)))
        #expect(model.link("h2")?.lastEvent(of: waiting.sessionID) == nil, "kept only with the session")
    }

    @Test func theEventLineReadsOnlyTheKindAndSafeAttributes() {
        func line(_ kind: EventKind, _ attrs: [String: JSONValue] = [:]) -> String? {
            AgentEventLine.text(EventMessage(evSeq: 0, eventID: WireID.makeV7(), kind: kind, at: 0,
                                             attrs: attrs.isEmpty ? nil : attrs))
        }
        let tool: [String: JSONValue] = ["tool": .string("Bash"), "tool_input": .string("rm -rf /secret"),
                                         "prompt": .string("my secret prompt")]
        #expect(line(.toolFinished, tool) == "Finished Bash")
        #expect(line(.toolFinished) == "Finished a tool")
        #expect(line(.permissionRequested, tool) == "Asked to use Bash")
        #expect(line(.permissionRequested, ["notification_type": .string("permission_prompt")])
            == "Asked for permission")
        #expect(line(.inputNeeded) == "Needs input")
        #expect(line(.idleReminder) == "Waiting for a prompt")
        #expect(line(.turnFinished) == "Finished its turn")
        #expect(line(.promptSubmitted, ["prompt": .string("my secret prompt")]) == "Working on a prompt")
        #expect(line(.sessionStarted) == "Started")
        #expect(line(.sessionEnded, ["reason": .string("clear")]) == "Ended")
        #expect(line(.subagentFinished, ["agent_type": .string("Explore")]) == "Subagent finished")
        #expect(line(.approvalRaised, tool) == "Approval requested: Bash")
        #expect(line(.approvalRaised) == "Approval requested")
        #expect(line(.approvalResolved, ["tool": .string("Bash"), "outcome": .string("approved")]) == "Approved: Bash")
        #expect(line(.approvalResolved, ["tool": .string("Bash"), "outcome": .string("denied")]) == "Denied: Bash")
        #expect(line(.approvalResolved, ["tool": .string("Bash"), "outcome": .string("expired")]) == "Expired: Bash")
        #expect(line(.approvalResolved, ["outcome": .string("cancelled")]) == "Cancelled")
        #expect(line(.approvalResolved, ["tool": .string("Bash")]) == "Approval resolved: Bash", "no outcome: neutral")
        #expect(line(.approvalResolved, ["outcome": .string("withdrawn")]) == "Approval resolved")
        #expect(line(.notification) == nil)
        #expect(line(.other) == nil)
        #expect(line(EventKind(rawValue: "from_the_future")) == nil)
    }

    @Test func aHostWithNoSessionsHasNoTabs() {
        let model = PairedHostsModel(directory: SidebarDirectory([studio]),
                                     connector: SidebarConnector(outcomes: [:]))
        model.reload()
        model.link("h1")?.route(welcome("h1", []))
        #expect(HostSidebar.groups(rows: model.rows, links: model.links).first?.tabs == [])
    }

    @Test func theSessionCacheRoundTripsAndDropsUnpairedHosts() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "sidebar-\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: HostSessionCache.fileName)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var stale = HostSessionCache()
        stale.record("gone", sessions: [build], seenAt: Date(timeIntervalSince1970: 10))
        try stale.save(to: url)

        let before = PairedHostsModel(directory: SidebarDirectory([studio]),
                                      connector: SidebarConnector(outcomes: [:]))
        before.reload()
        before.link("h1")?.route(welcome("h1", [build, agent]))
        try before.saveSessionCache(to: url)
        #expect(HostSessionCache.load(from: url).hosts.keys.sorted() == ["h1"], "a host no longer paired is dropped")

        let after = PairedHostsModel(directory: SidebarDirectory([studio]),
                                     connector: SidebarConnector(outcomes: [:]))
        after.reload()
        after.seedSessions(from: url)
        let link = try #require(after.link("h1"))
        #expect(!link.isLive)
        #expect(Set(link.sessions.map(\.sessionID)) == [build.sessionID, agent.sessionID], "greyed until Welcome")
        #expect(link.lastSeen != nil)
        let tabs = HostSidebar.groups(rows: after.rows, links: after.links).first?.tabs ?? []
        #expect(tabs.count == 2)
    }
}
