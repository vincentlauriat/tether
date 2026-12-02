---
id: 1
type: story
title: "Claude Code events reach the host as one agent state per session"
parent: epic-agent-approvals-push
covers: [R1]
after: ['1.6', '1.9']
refined: true
hitl: false
risk: high
---

# Claude Code events reach the host as one agent state per session

## Description

Claude Code event hooks posted to the loopback listener become normalized agent events folded into one agent state per session and broadcast to clients; the story first checks the current Claude Code hooks docs for the empty-2xx and timeout behaviour and writes the hook and event contracts.

The host half of the hook bridge, with no device involved: it settles Q-3 before any code relies on it, writes `docs/contracts/hook-api-v1.md` and `docs/contracts/agent-events-v1.md`, and gives E04 real agent states to display.

## Requirements

1. **Q-3 is settled from the current docs first** (R1)
   **Given** the current Claude Code hooks page at https://code.claude.com/docs/en/hooks
   **When** the story starts
   **Then** `docs/contracts/hook-api-v1.md` records, each with a quote, the URL and the date read: what Claude Code does with a 2xx answer with an empty body to a `PermissionRequest` http hook, what it does when an http hook times out, and what non-2xx answers and connection failures do
   **And** if the docs contradict AD-10 (empty 2xx means no decision, the local prompt shows), the build stops and records a `Source conflict:` line in the epic instead of building on it.

2. **Loopback listener with a bearer token** (R1)
   **Given** `tetherd` running
   **When** a request reaches `127.0.0.1:7342`
   **Then** a missing or wrong `Authorization: Bearer` token gets 401 and every other failure gets 2xx with an empty body
   **And** the port is not reachable from any other interface, and the 256-bit token lives only in the Keychain.

3. **Sessions carry the hook environment** (R1)
   **Given** a session launched by the host
   **When** its environment is read
   **Then** it holds `TETHER_HOOK_TOKEN` and `TETHER_SESSION_ID` with that session's id.

4. **Events become normalized agent events** (R1)
   **Given** recorded Claude Code payloads for `SessionStart`, `UserPromptSubmit`, `PostToolUse`, `Notification`, `Stop`, `SubagentStop` and `SessionEnd`
   **When** they are posted to `/v1/claude/event` with a session header
   **Then** `ClaudeAdapter` turns each into an `AgentEvent` `{event_id, session_id, agent_kind, kind, at, attrs}` and no code above the adapter sees Claude Code JSON
   **And** a post with a missing or unknown session id is recorded as "observed, not hosted" and changes no hosted session.

5. **One agent state per session** (R1)
   **Given** a sequence of agent events and PTY liveness
   **When** the host folds them
   **Then** `AgentStateMachine` in TetherCore yields one of `unknown`, `working`, `waiting_for_input`, `waiting_for_approval`, `idle`, `done`, following the table written in `docs/contracts/agent-events-v1.md`, and the folding is tested row by row.

6. **State changes reach clients fast** (R1)
   **Given** a connected client
   **When** an event changes a session's agent state
   **Then** the client receives a `SessionUpdate` with the new `agent_state` and an `Event` with the next `ev_seq` within 1 s in the in-process test (OKR-7 host side)
   **And** events are appended to `events.jsonl` (rotated at 16 MiB), kept in a ring of the last 10 000, and replayed from `Hello.ev_ack`.

7. **Hook-silent sessions are flagged** (R1)
   **Given** a session whose agent state is `working` and whose PTY is alive
   **When** no hook event arrives for the `host.json` threshold (default 60 s)
   **Then** the host marks the session hook-silent in its `SessionUpdate` (a new optional field documented in `tsp-v1.md`) and clears the mark on the next event.

8. **Permission requests get no decision for now** (R1)
   **Given** a post to `/v1/claude/permission`
   **When** it arrives before story 3 exists
   **Then** the host answers 2xx with an empty body at once, so the local prompt shows.

9. **Sleep follows agent states** (R1)
   **Given** the power assertion from story 1.6
   **When** an agent is `working` or `waiting_for_approval`
   **Then** `tetherd` holds the idle-sleep assertion, and releases it 2 minutes after the last session leaves those states, replacing story 1.6's PTY-output stand-in (AD-17).

10. **Nothing secret is logged** (R1)
   **Given** a run with recorded payloads
   **When** the logs are searched
   **Then** neither the hook token nor any `tool_input` text appears above `.debug`.

## Boundaries

- Out: installing hooks into `~/.claude/settings.json` (story 2); raising and answering Approvals (story 3); Codex and OpenCode adapters (spine D-4).
- Must not change: the TSP v1 catalogue beyond the one optional `SessionUpdate`/`SessionInfo` field; existing must-ignore rules keep older clients working.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-agent-approvals-push/epic-agent-approvals-push.md, section Requirements (R1)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-10, AD-12, AD-13, AD-17, Contract index, Open questions Q-3)
- research — _bmad-output/initiative-tether-v1/inputs/tech-research.md, section 6 (Claude Code)
- research — https://code.claude.com/docs/en/hooks
- contract — docs/protocol/tsp-v1.md, section 6 (Event, SessionInfo agent_state)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#agent-and-session-status-vocabulary

## Notes

- Verify: `swift test --package-path Packages/TetherHost` (hook listener with recorded Claude Code payloads, broadcast, `events.jsonl`, power assertion) and `swift test --package-path Packages/TetherCore` (AgentState folding table); `xcodegen generate`, then `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test`.
- Decision: 2026-12-01 Q-3 is answered from the current docs in this story (owner); story 3 adds the live check with a real Claude Code session.
- Open question: UXQ-5 the 60 s hook-silent threshold is a `host.json` setting, read again after a week of real use.
- Handoff: the hook-silent mark is mapped by epic-multi-agent-cockpit story 1 and used for the error alert in story 4; it replaces story 1.6's power-assertion stand-in.
- Risk high: a wrong no-decision answer either parks sessions Tether does not host or blocks the Mac user. Extra check: with the daemon stopped, a real Claude Code session still shows its local prompt.
