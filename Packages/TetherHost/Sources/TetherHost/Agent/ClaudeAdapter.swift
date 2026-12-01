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

    /// What an Approval shows of a `PermissionRequest`: the tool, a one-line summary and the raw `tool_input`.
    /// Read only for the `ApprovalBroker`; none of it reaches `attrs`, logs or `events.jsonl`.
    public struct Permission: Sendable, Equatable {
        public var tool: String
        public var summary: String
        public var toolInput: JSONValue?
    }

    /// Longest summary kept, in UTF-8 bytes.
    static let maxSummaryBytes = 1024

    /// The permission request in `body`, or `nil` when the body is not a JSON object.
    public static func permission(from body: Data) -> Permission? {
        struct Payload: Decodable {
            var toolName: String?
            var toolInput: JSONValue?
            enum CodingKeys: String, CodingKey {
                case toolName = "tool_name"
                case toolInput = "tool_input"
            }
        }
        guard (try? JSONSerialization.jsonObject(with: body)) is [String: Any],
              let payload = try? JSONDecoder().decode(Payload.self, from: body) else { return nil }
        let tool = clip(payload.toolName.flatMap { $0.isEmpty ? nil : $0 } ?? "Unknown tool")
        var summary = tool
        if case .object(let input)? = payload.toolInput {
            for key in ["command", "file_path", "notebook_path", "path", "url", "pattern", "query", "description"] {
                if case .string(let value)? = input[key], !value.isEmpty {
                    summary = value
                    break
                }
            }
        }
        return Permission(tool: tool, summary: clip(summary, maxBytes: maxSummaryBytes), toolInput: payload.toolInput)
    }

    private static func copyString(_ key: String, as attribute: String, from object: [String: Any],
                                   into attrs: inout [String: JSONValue]) {
        guard let value = object[key] as? String, !value.isEmpty else { return }
        attrs[attribute] = .string(clip(value))
    }

    /// `value` cut to `maxAttributeBytes` UTF-8 bytes on a character boundary.
    static func clip(_ value: String, maxBytes: Int = maxAttributeBytes) -> String {
        guard value.utf8.count > maxBytes else { return value }
        var result = ""
        var bytes = 0
        for character in value {
            let size = character.utf8.count
            guard bytes + size <= maxBytes else { break }
            result.append(character)
            bytes += size
        }
        return result
    }
}
