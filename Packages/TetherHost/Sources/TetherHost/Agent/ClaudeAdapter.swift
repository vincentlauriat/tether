import Foundation
import TetherCore

/// The Claude Code adapter (AD-10, AD-12): the only code that reads Claude Code hook JSON.
///
/// It maps one hook payload to one `AgentEvent` (`docs/contracts/agent-events-v1.md` §2). Only whitelisted,
/// non-secret values reach `attrs`: never `tool_input`, `tool_response`, `prompt`, `last_assistant_message`,
/// notification text or transcript paths.
public enum ClaudeAdapter {
    /// Longest string attribute kept, in UTF-8 bytes.
    static let maxAttributeBytes = 256

    /// Which listener route the payload arrived on.
    public enum Route: Sendable {
        case event
        case permission
    }

    /// The event for `body`, or `nil` when the body is not a JSON object with a string `hook_event_name`
    /// (the permission route assumes `PermissionRequest` when the name is missing).
    public static func event(from body: Data, route: Route, sessionID: WireID?, at: Date) -> AgentEvent? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        let hookName = object["hook_event_name"] as? String ?? (route == .permission ? "PermissionRequest" : nil)
        guard let hookName else { return nil }

        var attrs: [String: JSONValue] = ["hook_event": .string(clip(hookName))]
        copyString("session_id", as: "agent_session_id", from: object, into: &attrs)
        copyString("permission_mode", as: "permission_mode", from: object, into: &attrs)

        let kind: EventKind
        switch route == .permission ? "PermissionRequest" : hookName {
        case "SessionStart":
            kind = .sessionStarted
            copyString("source", as: "source", from: object, into: &attrs)
        case "UserPromptSubmit":
            kind = .promptSubmitted
        case "PostToolUse":
            kind = .toolFinished
            copyString("tool_name", as: "tool", from: object, into: &attrs)
        case "PostToolUseFailure":
            kind = .toolFinished
            copyString("tool_name", as: "tool", from: object, into: &attrs)
            attrs["failed"] = .bool(true)
        case "PermissionRequest":
            kind = .permissionRequested
            copyString("tool_name", as: "tool", from: object, into: &attrs)
        case "Notification":
            let type = object["notification_type"] as? String
            kind = switch type {
            case "permission_prompt": .permissionRequested
            case "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input": .inputNeeded
            case "idle_prompt": .idleReminder
            default: .notification
            }
            copyString("notification_type", as: "notification_type", from: object, into: &attrs)
        case "Stop":
            kind = .turnFinished
        case "SubagentStop":
            kind = .subagentFinished
            copyString("agent_type", as: "agent_type", from: object, into: &attrs)
        case "SessionEnd":
            kind = .sessionEnded
            copyString("reason", as: "reason", from: object, into: &attrs)
        default:
            kind = .other
        }
        return AgentEvent(eventID: WireID.makeV7(now: at), sessionID: sessionID, agentKind: .claudeCode, kind: kind,
                          at: SessionMeta.unixMillis(at), attrs: attrs)
    }

    private static func copyString(_ key: String, as attribute: String, from object: [String: Any],
                                   into attrs: inout [String: JSONValue]) {
        guard let value = object[key] as? String, !value.isEmpty else { return }
        attrs[attribute] = .string(clip(value))
    }

    /// `value` cut to `maxAttributeBytes` UTF-8 bytes on a character boundary.
    static func clip(_ value: String) -> String {
        guard value.utf8.count > maxAttributeBytes else { return value }
        var result = ""
        var bytes = 0
        for character in value {
            let size = character.utf8.count
            guard bytes + size <= maxAttributeBytes else { break }
            result.append(character)
            bytes += size
        }
        return result
    }
}
