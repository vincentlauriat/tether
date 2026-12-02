# Agent events v1 — normalized agent events and the agent state table

Status: canonical (spine contract index, "Agent events", owner E03 story 1).
Governing decisions: arch spine AD-10, AD-12, AD-13, AD-17.
Implemented by `Packages/TetherCore/Sources/TetherCore/Agent/` (`AgentEvent`, `AgentStateMachine`) and
`Packages/TetherHost/Sources/TetherHost/Agent/` (`ClaudeAdapter`, `AgentEventLog`, `AgentBridge`).
`AgentStateTableTests` reads §3 of this file and checks the code against every row.

When this document and the code disagree, that is a bug in one of them.

## 1. Shape

An `AgentEvent` is `{event_id, session_id, agent_kind, kind, at, attrs}` (AD-12):

| Field | Type | Meaning |
|---|---|---|
| `event_id` | uuid | UUIDv7, assigned by the host when the hook arrives |
| `session_id` | uuid | The hosted Tether session (from `X-Tether-Session`) |
| `agent_kind` | string | `claude_code` in v1 (open) |
| `kind` | string | §2 (open; unknown kinds are ignored by clients) |
| `at` | ms | Host receive time, Unix ms |
| `attrs` | object | Non-secret values only, §2 |

On the wire it is the TSP `Event` message (`docs/protocol/tsp-v1.md` §6) plus the host-wide `ev_seq`.
Only the adapter reads vendor JSON; nothing above it does.

**Never in `attrs`, `events.jsonl` or logs:** `tool_input`, `tool_response`, `prompt`, `last_assistant_message`,
notification `message`/`title`, transcript paths, or the hook token. `tool_input` reaches a client only inside an
`ApprovalRequest` (story 3); the approval kinds carry ids, the tool name and the outcome, never the request's summary
or input. The approval kinds are raised by the host itself, not by the adapter, so clients can rebuild approval
history (who answered, and when) from replayed `Event`s.

## 2. Kinds (Claude Code adapter)

| Kind | Claude Code hook | `attrs` |
|---|---|---|
| `session_started` | `SessionStart` | `source` |
| `prompt_submitted` | `UserPromptSubmit` | — |
| `tool_finished` | `PostToolUse`, `PostToolUseFailure` | `tool`, `failed` (bool, failure only) |
| `permission_requested` | `PermissionRequest` (route `/v1/claude/permission`), `Notification` `permission_prompt` | `tool` (PermissionRequest), `notification_type` (Notification) |
| `input_needed` | `Notification` `elicitation_dialog`, `elicitation_url_dialog`, `agent_needs_input` | `notification_type` |
| `idle_reminder` | `Notification` `idle_prompt` | `notification_type` |
| `notification` | any other `Notification` type | `notification_type` |
| `turn_finished` | `Stop` | — |
| `subagent_finished` | `SubagentStop` | `agent_type` |
| `session_ended` | `SessionEnd` | `reason` |
| `other` | any other `hook_event_name` | — |
| `approval_raised` | (host) the `ApprovalBroker` parked a `PermissionRequest` (story 3) | `request_id`, `tool` |
| `approval_resolved` | (host) an Approval ended | `request_id`, `tool`, `outcome` (`approved`, `denied`, `expired`, `cancelled`), `resolved_by` and `resolved_by_name` (when a device answered) |

Every event also carries `hook_event` (the Claude Code `hook_event_name`) and, when present, `agent_session_id`
(Claude Code's own `session_id`, not a secret) and `permission_mode`. String attributes are cut to 256 bytes.

## 3. Agent state table

`AgentStateMachine` folds a session's events in arrival order. The next state depends only on the kind, from
every state; "unchanged" kinds never change the state. When the session's PTY exits the state becomes `done` and
stays `done` whatever arrives later.

| Kind | Next state |
|---|---|
| `session_started` | `idle` |
| `prompt_submitted` | `working` |
| `tool_finished` | `working` |
| `permission_requested` | `waiting_for_approval` |
| `input_needed` | `waiting_for_input` |
| `idle_reminder` | `idle` |
| `turn_finished` | `idle` |
| `notification` | unchanged |
| `subagent_finished` | unchanged |
| `session_ended` | `done` |
| `other` | unchanged |
| `approval_raised` | unchanged |
| `approval_resolved` | unchanged |
| (PTY exited) | `done` |

Notes:

- A session has no `agent_state` (clients show "Shell", i.e. `unknown`) until its first agent event. That event
  also sets `agent_kind` to `claude_code`.
- `session_started` after `session_ended` (Claude Code `/clear`, or a new `claude` in the same shell) goes back to
  `idle`.
- `Stop` does not fire on a user interrupt (Claude Code hooks docs, "Stop"). A turn the user interrupts, or a
  permission the user denies at the local prompt, stays `working` / `waiting_for_approval` until the next prompt;
  the hook-silent mark (§4) covers the `working` case.
- An approval answered at the local prompt leaves `waiting_for_approval` on the tool's `PostToolUse` (allowed) or
  on the next prompt.
- An Approval answered on a device (Tether's `ApprovalBroker`, approved or denied) leaves `waiting_for_approval`
  for `working` at once, once no other Approval of that session is pending: the broker applies
  `AgentStateMachine.approvalAnswered()` and the host sends `SessionUpdate{agent_state: working}` (the
  `approval_resolved` event itself stays "unchanged" in the table above). Every cockpit row and the Mac's menu bar dot
  then stop showing Needs approval (AD-12). An `expired` or `cancelled` Approval leaves the state: the hook returned no
  decision and Claude Code's local prompt is showing, so the owner is still needed at the Mac (EXPERIENCE.md's diagram
  also lists `expired`; the host keeps Needs approval for that reason).

## 4. Hook-silent mark

While a session is `working` and its PTY is alive, the host arms one timer for `host.json` `hook_silent_seconds`
(default 60, UXQ-5). When no agent event for that session arrives before it fires, the host sends
`SessionUpdate{hook_silent: true}`; the next event of that session sends `hook_silent: false`. Leaving `working`
or the PTY exiting clears the mark the same way. No timer runs for a session that is not `working` (AD-17).
Clients map the mark to the Error status (epic-multi-agent-cockpit story 1).

## 5. Sequence, ring, log and replay

- `ev_seq` is host-wide, starts at 0 and survives restarts: at start the host reads the last line of
  `events.jsonl` (or of `events.1.jsonl` when the current file is empty) and continues after it.
- The host keeps the last 10 000 events in memory. `Welcome.ev_seq` is the next number it will assign.
- `Hello.ev_ack` (exclusive): when the ring still holds `ev_ack`, the host sends every `Event` from `ev_ack` up to
  `Welcome.ev_seq`, then live ones; when `ev_ack` is older than the ring or newer than the head, it sends a fresh
  `SessionList` instead. With no `ev_ack` it sends live events only.
- A client never sees an `ev_seq` twice on one connection, and never a gap between the replay and live events.
- Approval history: clients rebuild the Inbox's last 24 h from `approval_raised` / `approval_resolved` (the Mac app
  replays from `ev_ack` 0 at launch, `docs/protocol/tsp-v1.md` §8). `resolved_by_name` for the Mac's own socket
  (`local`) is the host's display name (`--host-name`, else the computer name), the same name `Welcome` carries.
- `events.jsonl` (`docs/contracts/host-storage.md` §4): one `Event` JSON object per line (TSP keys, `ev_seq`
  included). Before a line would take the file past 16 MiB, the file is renamed `events.1.jsonl` (replacing the
  previous one) and a new file starts.

## 6. Observed, not hosted

A post whose `X-Tether-Session` is missing, empty, not a UUID, or names a session that is not live on this host is
answered at once (`docs/contracts/hook-api-v1.md`) and recorded only in the host's in-memory "observed" table
(keyed by `agent_session_id`, with its last kind and time). It changes no hosted session, assigns no `ev_seq` and
is not written to `events.jsonl`.

## 7. Power

`tetherd` holds one idle-sleep assertion (`kIOPMAssertPreventUserIdleSystemSleep`) while at least one live session
is `working` or `waiting_for_approval`, and releases it 2 minutes after the last one leaves those states (AD-17).
`host.json` `prevent_idle_sleep: false` turns it off.
