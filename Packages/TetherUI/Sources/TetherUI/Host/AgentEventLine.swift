import Foundation
import TetherCore

/// The one-line "latest event" under a Tether Remote tab (epic-remote-mac-client story 2), from an agent `Event`
/// (`docs/contracts/agent-events-v1.md` §2).
///
/// It reads only `kind` and the non-secret attributes `tool`, `notification_type`, `outcome`, `agent_type` and
/// `reason`: never a prompt, a tool's input or output, or an approval's summary. The view renders the text with
/// `Text(verbatim:)` (the tool name comes from the agent).
public enum AgentEventLine {
    /// The line for `message`, or `nil` for a kind that says nothing worth a line (`notification`, `other`, an
    /// unknown kind): the tab keeps its previous line.
    public static func text(_ message: EventMessage) -> String? {
        let tool = string(message, "tool")
        switch message.kind {
        case .toolFinished:
            return tool.map { "Finished \($0)" } ?? "Finished a tool"
        case .permissionRequested:
            return tool.map { "Asked to use \($0)" } ?? "Asked for permission"
        case .inputNeeded:
            return "Needs input"
        case .idleReminder:
            return "Waiting for a prompt"
        case .turnFinished:
            return "Finished its turn"
        case .promptSubmitted:
            return "Working on a prompt"
        case .sessionStarted:
            return "Started"
        case .sessionEnded:
            return "Ended"
        case .subagentFinished:
            return "Subagent finished"
        case .approvalRaised:
            return tool.map { "Approval requested: \($0)" } ?? "Approval requested"
        case .approvalResolved:
            let outcome = string(message, "outcome").map(ApprovalOutcome.init(rawValue:))
            let verb = outcome == .approved ? "Approved"
                : outcome == .denied ? "Denied"
                : outcome == .expired ? "Expired"
                : outcome == .cancelled ? "Cancelled"
                : "Approval resolved"
            return tool.map { "\(verb): \($0)" } ?? verb
        default:
            return nil
        }
    }

    private static func string(_ message: EventMessage, _ key: String) -> String? {
        guard case .string(let value)? = message.attrs?[key] else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
