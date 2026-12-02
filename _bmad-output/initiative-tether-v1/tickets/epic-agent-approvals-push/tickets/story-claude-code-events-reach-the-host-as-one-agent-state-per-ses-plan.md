---
title: 'Claude Code events reach the host as one agent state per session'
type: feature
ticket: '1'
created: '2026-12-01'
status: done
baseline_revision: '0d4f70ee692ce2a3ceaf1ce19c3cc099afac41c4'
route: full
route_source: auto
risk: high
review: quick
review_source: pinned
lenses_ran: [quick-inline]
review_loop_iteration: 0
followup_review_recommended: false
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-agent-approvals-push/tickets/story-claude-code-events-reach-the-host-as-one-agent-state-per-ses.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md'
  - '{project-root}/docs/protocol/tsp-v1.md'
  - '{project-root}/docs/contracts/host-storage.md'
  - '{project-root}/docs/contracts/hook-api-v1.md'
  - '{project-root}/docs/contracts/agent-events-v1.md'
warnings: [oversized]
deferred:
  - summary: >-
      tetherd does not yet start the hook bridge, the Keychain token or the idle-sleep policy.
    evidence: |-
      Story 1.6 (tetherd wiring) is not built: the Mac app xcodebuild waits on the owner's plugin-trust action.
      AgentBridge.start, HookToken.loadOrCreate(KeychainKeyStore) and IdleSleepPolicy are built and tested at package
      level; the exact wiring is a tickets.py note on E01 story 6.
    location: >-
      Apps/tetherd (story 1.6)
    severity: medium
  - summary: >-
      waiting_for_approval can outlive a permission the user denies at the local prompt with an interrupt.
    evidence: |-
      Claude Code fires no Stop on a user interrupt (hooks docs, Stop), so the state holds until the next prompt and keeps
      the idle-sleep assertion meanwhile. Documented in agent-events-v1.md §3; story 3 resolves Approvals explicitly.
    location: >-
      docs/contracts/agent-events-v1.md §3
    severity: low
  - summary: >-
      HookListener.stop relies on task cancellation to end idle keep-alive connections.
    evidence: |-
      Only exercised at daemon shutdown; the port is verified closed to new connections after stop.
    location: >-
      Packages/TetherHost/Sources/TetherHost/Agent/HookListener.swift
    severity: low
---

<intent-contract>

## Intent

**Problem:** The host has no hook endpoint, no agent events and no agent state, so E04 has nothing to show and E03 stories 2–4 have nothing to build on; Q-3 (empty 2xx / timeout behaviour) was unverified.

**Approach:** Settle Q-3 from the current Claude Code hooks docs, then build in TetherCore the `AgentEvent` model and the `AgentStateMachine`, and in TetherHost a swift-nio loopback listener, `ClaudeAdapter`, an `AgentEventLog` (ev_seq, ring, `events.jsonl`) and an `AgentBridge` entry point that folds events into each `SessionActor` and broadcasts `SessionUpdate`/`Event`, plus hook-silent marking, the idle-sleep policy and the Keychain hook token. tetherd wiring stays with story 1.6.

## Boundaries & Constraints

**Always:** AD-10: bind 127.0.0.1 only (any other bind refused); 401 only for a missing/wrong bearer token, every other outcome 200 with `Content-Length: 0`. AD-12: only `ClaudeAdapter` reads Claude JSON; `AgentEvent{event_id, session_id, agent_kind, kind, at, attrs}`; kinds additive. AD-13: token in the Keychain only (behind `HostKeyStore`; tests use `InMemoryKeyStore`). AD-14: actors own state. AD-17: one idle-sleep assertion while any session is `working`/`waiting_for_approval`, released 2 min after the last leaves; no timers when idle. AD-19: no new outbound destination. `tool_input`, `prompt`, `last_assistant_message`, `message` and the token never enter attrs, `events.jsonl` or logs.

**Never:** installing hooks (E03 story 2); raising/answering Approvals or ever returning a decision (story 3); push (story 4); Codex/OpenCode adapters; new TSP messages (only the optional `hook_silent` field); new third-party packages; xcodebuild or the Mac app.

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|---|---|---|---|
| Hosted event | POST /v1/claude/event, good token, `X-Tether-Session` = live session | 200 empty; Event (next ev_seq) + SessionUpdate(agent_state) broadcast; line in events.jsonl | — |
| No/wrong token | any route | 401 empty | nothing recorded |
| Unknown/empty/past session header | good token | 200 empty at once | recorded "observed, not hosted"; no session changes, no Event |
| Permission request | POST /v1/claude/permission, hosted | 200 empty at once (no decision); session → waiting_for_approval | — |
| Bad JSON / unknown route / GET / body > 8 MiB | good token | 200 empty | dropped |
| Unknown `hook_event_name` | hosted | 200 empty; Event kind `other`, no state change | — |
| Hook-silent | working, PTY alive, no event for threshold | SessionUpdate hook_silent=true; next event → false | timer only while working |
| Non-loopback bind | host "0.0.0.0" / LAN IP | `HookListenerError.nonLoopbackBind` | — |

</intent-contract>

## Code Map

- `Packages/TetherCore/Sources/TetherCore/Protocol/{SessionMessages,AgentMessages,EventKind,AgentStateName}.swift` -- wire types; add `hook_silent` to `SessionInfo`/`SessionUpdate`, `EventMessage(evSeq:event:)`.
- `Packages/TetherCore/Sources/TetherCore/Agent/` (new) -- `AgentEvent`, `EventKind` constants, `AgentStateMachine`.
- `Packages/TetherHost/Sources/TetherHost/Agent/` (new) -- `ClaudeAdapter`, `HookToken`, `HookListener` (NIOPosix+NIOHTTP1), `AgentEventLog`, `AgentBridge`, `IdleSleepPolicy` (+ IOKit assertion).
- `Packages/TetherHost/Sources/TetherHost/Session/SessionActor.swift` -- owns the per-session machine, hook-silent timer, emits via `onChange`; `info` carries agent fields.
- `Packages/TetherHost/Sources/TetherHost/Session/SessionRegistry.swift` -- `hookToken` → `TETHER_HOOK_TOKEN` env; optional `IdleSleepPolicy` fed from `onChange`.
- `Packages/TetherHost/Sources/TetherHost/Server/{TSPServer,ConnectionActor}.swift` -- Event broadcast; `Welcome.ev_seq` = log head; `Hello.ev_ack` replay or fresh `SessionList`; buffer sends during Hello (fixes pre-Welcome frames).
- `Packages/TetherHost/Sources/TetherHost/Storage/{HostSettings,HostStorage}.swift` -- `hook_port` 7342, `hook_silent_seconds` 60, `prevent_idle_sleep` true; `eventsURL`.
- `Packages/TetherHost/Package.swift`, `Scripts/check-boundaries.sh` -- add `NIOPosix`/`NIOCore` products of the already-pinned swift-nio (same licence row).
- `docs/contracts/hook-api-v1.md`, `docs/contracts/agent-events-v1.md` (new), `docs/protocol/tsp-v1.md`, `docs/contracts/host-storage.md` -- contracts.

## Tasks & Acceptance

**Execution:**
- [x] `docs/contracts/hook-api-v1.md` -- Q-3 quotes (URL, date), routes, auth, answers, header rules, SessionStart caveat.
- [x] TetherCore `Agent/` + wire field -- event model, state table, `hook_silent`; row-by-row folding tests.
- [x] TetherHost `ClaudeAdapter` -- recorded payload per event → `AgentEvent`; attrs whitelist.
- [x] TetherHost `HookListener` + `HookToken` -- NIO server, bearer check (constant time), loopback guard.
- [x] TetherHost `AgentEventLog` + `AgentBridge` + `SessionActor`/`Registry` changes -- fold, log, broadcast, observed table, hook-silent.
- [x] `TSPServer`/`ConnectionActor` -- Event broadcast, ev_seq head, ev_ack replay.
- [x] `IdleSleepPolicy` -- fake-backend tests, IOKit backend.
- [x] `docs/contracts/agent-events-v1.md`, tsp-v1 §6, host-storage §3/§4 -- table, kinds, field, keys, rotation.
- [x] Tests: HTTP POSTs on an ephemeral loopback port (URLSession + one raw chunked request), every AC below.
- [x] `tickets.py note` on E01 story 6 (wiring) and E03 story 2 (SessionStart is command-only).

**Acceptance Criteria:**
- Given the hooks page, when read, then `hook-api-v1.md` quotes empty-2xx, timeout, non-2xx and connection-failure behaviour with URL and date, and they agree with AD-10.
- Given the listener on an ephemeral port, when a request lacks the right bearer token, then 401; any other failure 200 with an empty body; a bind to a non-loopback address is refused and the port is unreachable on a LAN address.
- Given a registry with a hook token, when a session is launched, then its environment holds `TETHER_HOOK_TOKEN` and `TETHER_SESSION_ID`.
- Given recorded payloads for SessionStart, UserPromptSubmit, PostToolUse, Notification, Stop, SubagentStop and SessionEnd, when posted with the session header, then each becomes the documented `AgentEvent`; unknown session → observed, no hosted change.
- Given the state table, when folded row by row, then `AgentStateMachine` yields the documented state.
- Given a connected TSP client, when an event changes state, then it gets `SessionUpdate(agent_state)` and `Event(next ev_seq)` within 1 s; events land in `events.jsonl` (rotation at 16 MiB tested with a small cap), ring 10 000, replay from `Hello.ev_ack`.
- Given a working session, when no event arrives for the threshold (short in tests), then `hook_silent` true, cleared on the next event.
- Given `/v1/claude/permission`, then 200 empty at once.
- Given the policy, when sessions enter/leave working/waiting_for_approval, then the assertion is held and released after the grace.
- Given sentinel strings in `tool_input` and the token, when the run ends, then neither appears in `events.jsonl` nor in this process's log entries above debug.

## Implementation Notes

- Plan checkpoint: pre-approved by the caller (2026-12-01) as consistent with AD-10/12/14/17/19, the epic, tsp-v1 and research §6. Implemented inline without subagents and reviewed quick-inline, as the caller instructed (overrides the workflow's subagent rule).
- Q-3 read from https://code.claude.com/docs/en/hooks (Markdown copy `hooks.md`) on 2026-12-01; quotes in `docs/contracts/hook-api-v1.md` §1. No Source conflict. SessionStart is command/mcp_tool-only: note on E03 story 2.
- swift-nio already pinned (2.105.2, Apache-2.0); added its `NIOCore`/`NIOPosix` products, so `Scripts/check-boundaries.sh` expects them for TetherHost. `Package.resolved` unchanged; licence gate passes.
- `ConnectionActor.handleHello` used `evSeq: 0` and could enqueue a broadcast before `Welcome`; it now buffers broadcasts during Hello and dedupes Events by `ev_seq`.
- Test proofs: the secrecy test fails when a mutant logs the body at `.info`; the loopback test fails when the listener binds `0.0.0.0`.
- Notes added: E01 story 6 (tetherd wiring: token, policy, `AgentBridge.start`), E03 story 2 (SessionStart command hook, no `onFailure`).

## Plan Change Log

## Review Triage Log

- Pass 1 (quick-inline, 2026-12-01): high 0, medium 0 patched, low 2 patched, 3 deferred, 1 false.
  - patch (low): `AgentBridge.start` left the event stream open when the listener failed to bind; now closes the log on failure.
  - patch (low): `tokenIsCreatedOnceInTheKeyStore` asserted the Keychain service with an `||` that always passed; now exact.
  - defer (medium): tetherd wiring of the bridge, token and policy waits on story 1.6 (note recorded).
  - defer (low): stuck `waiting_for_approval` after a local deny with interrupt (documented; story 3).
  - defer (low): `HookListener.stop` and live keep-alive connections.
  - false: "SessionUpdate deltas can precede Welcome": refuted, broadcasts during Hello are buffered (`helloPending`) and delivered after Welcome and the replay.

## Design Notes

- Q-3 (read 2026-12-01): empty 2xx = success with no output → no decision; timeout → canceled, "renders no decision"; non-2xx and connection failure → non-blocking error, the action goes ahead; default http timeout 600 s. Agrees with AD-10 — no Source conflict. Discrepancy (not the stop condition): SessionStart accepts only `command`/`mcp_tool` hooks, so story 2 must forward it with a command hook; the listener still accepts it.
- Kinds and table live in `agent-events-v1.md`. The adapter maps Notification types to kinds (`permission_prompt` → `permission_requested`, `idle_prompt` → `idle_reminder`, `elicitation_*`/`agent_needs_input` → `input_needed`, else `notification`), so the machine reads kinds only. PTY exit → `done`, sticky.
- `agent_state` stays absent (= unknown, "Shell") until a session's first agent event; then `agent_kind` = `claude_code`.
- ev_seq survives restarts: the log reads its last line at start. Connection dedupe: messages sent while Hello is in progress are buffered and Events below the replay head are dropped, so no gap or duplicate between Welcome and live frames.
- Malformed HTTP framing closes the connection (no 400): Claude Code counts it a connection failure, a non-blocking error.

## Verification

**Commands:**
- `swift test --package-path Packages/TetherCore` -- all pass
- `swift test --package-path Packages/TetherHost` (twice) -- all pass both runs
- `swift test --package-path Packages/TetherClient` and `--package-path Packages/TetherUI` -- all pass
- `Scripts/check-licenses.sh && Scripts/check-boundaries.sh && Scripts/check-telemetry.sh && Scripts/tests/run-gate-tests.sh` -- pass; Package.resolved pins unchanged

## Auto Run Result

Status: done

- Summary: Q-3 settled from the current Claude Code hooks docs (agrees with AD-10). TetherCore gained `AgentEvent`, the v1 kinds and `AgentStateMachine` (table in `agent-events-v1.md`, tested row by row from every state) and the optional `hook_silent` field. TetherHost gained the swift-nio loopback `HookListener` (bearer token, 401 only, else 200 empty, 127.0.0.1 only), `HookToken` (Keychain via `HostKeyStore`, exported as `TETHER_HOOK_TOKEN`), `ClaudeAdapter`, `AgentEventLog` (ev_seq surviving restarts, 10 000 ring, `events.jsonl` rotated at 16 MiB), `AgentBridge` (fold into `SessionActor`, observed-not-hosted, entry point `AgentBridge.start`), hook-silent marking from `host.json`, `IdleSleepPolicy` with an IOKit backend, and TSP Event broadcast with `Welcome.ev_seq` and `Hello.ev_ack` replay.
- Files: `Packages/TetherCore/Sources/TetherCore/Agent/*` (event model, state machine); `Protocol/SessionMessages.swift` (`hook_silent`); `Packages/TetherHost/Sources/TetherHost/Agent/*` (listener, token, adapter, log, bridge, power); `Session/SessionActor.swift` (fold, timer); `Session/SessionRegistry.swift` (token env, policy feed); `Server/TSPServer.swift`, `Server/ConnectionActor.swift` (events, replay, Hello buffering); `Storage/HostSettings.swift`, `Storage/HostStorage.swift` (keys, rotated log URL); `Package.swift`, `Scripts/check-boundaries.sh` (NIOCore/NIOPosix); tests `AgentStateTableTests`, `AgentBridgeTests`, `AgentTestSupport`, `MessageSamples`; docs `hook-api-v1.md`, `agent-events-v1.md`, `tsp-v1.md`, `host-storage.md`.
- Review: 2 low patches, 3 deferred (see frontmatter), 1 false (Welcome ordering, refuted by `helloPending`).
- Follow-up review recommended: false (no high or medium patch).
- Verification: `swift test` TetherCore 81+19 pass; TetherHost 92 pass, run twice; TetherClient 7 and TetherUI 6 pass; `check-licenses`, `check-boundaries`, `check-telemetry` OK; `run-gate-tests.sh` 16/16. No xcodebuild (owner Xcode trust pending, per caller).
- Residual risks: tetherd wiring (story 1.6); the live check with a real Claude Code session (story 3, hitl); AC 2/9 are met at package level, with the daemon-level part in the 1.6 note.

