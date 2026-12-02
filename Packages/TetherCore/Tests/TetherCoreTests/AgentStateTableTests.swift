import Foundation
import Testing
@testable import TetherCore

/// AC 5 of E03 story 1: `AgentStateMachine` follows the table of `docs/contracts/agent-events-v1.md` §3, row by row,
/// from every starting state.
@Suite struct AgentStateTableTests {
    static let allStates: [AgentStateName] = [.unknown, .working, .waitingForInput, .waitingForApproval, .idle, .done]

    /// The §3 rows as `(kind, next state or nil for unchanged)`.
    static func documentedRows() throws -> [(EventKind, AgentStateName?)] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("docs/contracts/agent-events-v1.md"), encoding: .utf8)
        guard let start = text.range(of: "## 3. Agent state table"), let end = text.range(of: "## 4.") else {
            throw TimedOutError()
        }
        var rows: [(EventKind, AgentStateName?)] = []
        for line in text[start.upperBound..<end.lowerBound].split(separator: "\n") {
            let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count == 2, cells[0].hasPrefix("`"), cells[0].hasSuffix("`") else { continue }
            let kind = EventKind(rawValue: String(cells[0].dropFirst().dropLast()))
            let next: AgentStateName? = cells[1] == "unchanged"
                ? nil : AgentStateName(rawValue: cells[1].trimmingCharacters(in: CharacterSet(charactersIn: "`")))
            rows.append((kind, next))
        }
        return rows
    }

    struct TimedOutError: Error {}

    @Test func theDocumentListsEveryV1Kind() throws {
        let kinds = Set(try Self.documentedRows().map(\.0))
        let v1: Set<EventKind> = [.sessionStarted, .promptSubmitted, .toolFinished, .permissionRequested, .inputNeeded,
                                  .idleReminder, .notification, .turnFinished, .subagentFinished, .sessionEnded, .other,
                                  .approvalRaised, .approvalResolved]
        #expect(kinds == v1)
    }

    @Test(arguments: allStates)
    func everyRowFromEveryState(start: AgentStateName) throws {
        for (kind, next) in try Self.documentedRows() {
            var machine = AgentStateMachine(state: start)
            let changed = machine.apply(kind)
            #expect(machine.state == (next ?? start), "\(start.rawValue) + \(kind.rawValue)")
            #expect(changed == ((next ?? start) == start ? nil : next), "\(start.rawValue) + \(kind.rawValue) change")
        }
    }

    @Test func unknownKindsChangeNothing() {
        var machine = AgentStateMachine(state: .working)
        #expect(machine.apply(EventKind(rawValue: "task_created")) == nil)
        #expect(machine.state == .working)
    }

    @Test(arguments: allStates)
    func ptyExitIsDoneForGood(start: AgentStateName) throws {
        var machine = AgentStateMachine(state: start)
        #expect(machine.ptyExited() == (start == .done ? nil : .done))
        for (kind, _) in try Self.documentedRows() {
            #expect(machine.apply(kind) == nil)
            #expect(machine.state == .done)
        }
    }

    @Test func aRealisticTurn() {
        var machine = AgentStateMachine()
        let script: [(EventKind, AgentStateName)] = [
            (.sessionStarted, .idle), (.promptSubmitted, .working), (.toolFinished, .working),
            (.permissionRequested, .waitingForApproval), (.notification, .waitingForApproval),
            (.toolFinished, .working), (.subagentFinished, .working), (.inputNeeded, .waitingForInput),
            (.promptSubmitted, .working), (.turnFinished, .idle), (.idleReminder, .idle),
            (.sessionEnded, .done), (.sessionStarted, .idle),
        ]
        for (kind, expected) in script {
            machine.apply(kind)
            #expect(machine.state == expected, "after \(kind.rawValue)")
        }
    }

    @Test func anAnsweredApprovalLeavesOnlyWaitingForApproval() {
        var machine = AgentStateMachine()
        machine.apply(.permissionRequested)
        #expect(machine.approvalAnswered() == .working && machine.state == .working)
        #expect(machine.approvalAnswered() == nil, "already working")
        for kind in [EventKind.inputNeeded, .turnFinished, .sessionEnded] {
            var other = AgentStateMachine()
            other.apply(kind)
            let before = other.state
            #expect(other.approvalAnswered() == nil && other.state == before, "\(kind.rawValue) is unchanged")
        }
        var exited = AgentStateMachine()
        exited.apply(.permissionRequested)
        exited.ptyExited()
        #expect(exited.approvalAnswered() == nil && exited.state == .done)
    }

    @Test func eventMessageCarriesTheEvent() throws {
        let sid = WireID.makeV7()
        let event = AgentEvent(eventID: WireID.makeV7(), sessionID: sid, agentKind: .claudeCode, kind: .toolFinished,
                               at: 1_764_547_200_123, attrs: ["tool": .string("Bash")])
        let message = EventMessage(evSeq: 42, event: event)
        #expect(message.evSeq == 42 && message.eventID == event.eventID && message.sessionID == sid)
        #expect(message.kind == .toolFinished && message.agentKind == .claudeCode && message.at == event.at)
        #expect(message.attrs == ["tool": .string("Bash")])
        let bare = EventMessage(evSeq: 0, event: AgentEvent(eventID: event.eventID, sessionID: nil, agentKind: .claudeCode,
                                                            kind: .other, at: 0))
        #expect(bare.attrs == nil)
    }
}
