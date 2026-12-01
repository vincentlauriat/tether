---
type: epic
title: "Agent hook, events and approval round-trip with serverless push"
parent: initiative-tether-v1
covers: [R3]
sources:
  - _bmad-output/initiative-tether-v1/initiative-tether-v1.md
  - _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md
  - _bmad-output/initiative-tether-v1/inputs/tech-research.md
companions:
  - _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md
  - _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
  - _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md
  - docs/protocol/tsp-v1.md
after: []
refined: true
risk: high
---

# Agent hook, events and approval round-trip with serverless push

## Description

The hook bridge (Claude Code first, PRD D-4) turns agent activity into normalized Agent events on the host. The host raises Approvals, sends content-free APNs alerts signed with the owner's `.p8` key from the Mac, and returns the paired device's decision to the waiting agent (PRD E03, AD-10, AD-11, AD-12). The decision is made in the app, never from the notification, in v1.

## Outcome

No agent waits long on the owner: an approval reaches his iPhone even with the app killed and his answer resumes the agent within p90 10 s, think-time excluded (OKR-3 Passable), with 95% of approval events notified (OKR-4 Passable).

## Requirements

- R1 (parent R3; AD-10, AD-12, AD-17, spine Q-3): Claude Code event hooks posted to the host's loopback listener become normalized `AgentEvent`s; the host folds them into one `AgentState` per session, broadcasts it as `SessionUpdate` and `Event`, logs events to disk, holds idle sleep off while an agent works or waits, and the behaviour of an empty 2xx answer and of a hook timeout is verified and written down.
- R2 (AD-18): The owner installs and removes Tether's Claude Code hooks from the Mac; the installer backs up, merges and writes atomically, is idempotent, and uninstall removes exactly Tether's entries, leaving his other hooks and statusLine untouched.
- R3 (parent R3; AD-10, AD-14, INV-7; UJ-2): A Claude Code permission request in a Tether-hosted session raises an Approval that a paired device answers in the app; the first valid answer wins, the agent resumes with that decision, every client sees the final state, and the request gets "no decision" at once when no device can answer, so the local prompt shows. An unanswered Approval never auto-approves.
- R4 (parent R3; AD-11, AD-19, INV-2, INV-8; UJ-2): Approvals and "needs input" moments reach the iPhone as content-free APNs alerts sent from the Mac with the owner's key, even with the app killed; tapping one opens the app at the real request.
- R5 (OKR-3, OKR-4, OKR-5, mistaken-approvals counter-metric; spine telemetry hooks): Instrumentation: host `hook.in` / `decision.out` and client notification-shown / tap timestamps, a reconciliation of host approval events against client receipts, a p90 round-trip report, a 24 h packet capture with no foreign destination, and a count of mistaken approvals.

## Constraints

- Parent C1 to C8 bind every story; C7 (INV-7) and C8 (INV-8) bind stories 3 and 4 most.
- AD-10: listener on `127.0.0.1:7342` only, bearer token required (401 otherwise); every other failure answers 2xx with an empty body (no decision), never 4xx/5xx; no `onFailure: "block"`.
- AD-11: v1 alerts carry fixed strings, an opaque `request_id` and `thread-id`; no tool, command, path or session name; no notification actions.
- AD-12: agent state is derived only on the host; `AgentEvent` is `{event_id, session_id, agent_kind, kind, at, attrs}`, kinds additive.
- AD-14: `ApprovalBroker` and `PushService` are actors; late or replayed answers get `Error(approval.not_pending)`.
- AD-19: the host's only new outbound destinations are `api.push.apple.com` and `api.sandbox.push.apple.com`.
- Agent-supplied text (`tool`, `summary`, `tool_input`) is rendered inert: no links, no URL auto-open, no deep links (spine AI boundaries).

## Done when

- UJ-2 passes with the app killed on the iPhone, at OKR-3 and OKR-4 Passable (host hook-in/decision-out and client notification/tap logs).
- A 24 h packet capture on host and client shows no destination beyond peers, the tailnet and APNs (OKR-5, AD-20 E03 gate).
- Agent state changes reach a connected client within 3 s (OKR-7 Passable, host side).
- Zero mistaken approvals; an unanswered Approval never auto-approves (INV-7).
- Installing and uninstalling the Claude Code hook leaves the owner's other hooks and statusLine untouched (AD-18).

## Boundaries

- Out (v1): encrypted push, Notification Service Extension and notification Approve/Deny actions (spine D-2; owner decision below). Alerts open the app; the decision happens in-app.
- Out: Codex and OpenCode adapters (PRD D-4, spine D-4); the adapter seam stays.
- Out: the Inbox with history, the Mac cockpit and menu bar approval surfaces and the iPad banner (epic-multi-agent-cockpit). This epic builds the shared approval card and the iOS approval detail; E04 places the card on its surfaces.
- Touch point: `~/.claude/settings.json` (merge-only installer) and Apple APNs — owner: this epic.
- Touch point: TSP `Event`, `Approval*`, `PushRegister`, `host.key_import` messages are already in `docs/protocol/tsp-v1.md` (owner: epic-host-session-daemon); this epic implements their handlers and writes `docs/contracts/hook-api-v1.md`, `docs/contracts/agent-events-v1.md` and `docs/contracts/push-payload.md`.

## References

- parent — _bmad-output/initiative-tether-v1/initiative-tether-v1.md, section Requirements (R3)
- prd — _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md, sections Epic map (E03), Journeys (UJ-2), OKRs (OKR-3, OKR-4, OKR-5, OKR-7)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-10, AD-11, AD-12, AD-14, AD-17, AD-18, AD-19, Contract index, Approval round-trip)
- contract — docs/protocol/tsp-v1.md, sections 5 and 6 (Agents, approvals, devices)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#approval-states
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#approval-flow
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#permission-states
- research — _bmad-output/initiative-tether-v1/inputs/tech-research.md, sections 5 and 6

## Notes

- Decision: 2026-12-01 Left unrefined (refined: false): open decisions below must be settled before stories are cut.
- Decision: 2026-12-01 Superseded: refined now, with the owner's calls below supplied by the caller.
- Decision: 2026-12-01 Notification answers: AD-11 wins over EXPERIENCE.md UJ-2 / UXD-7 (owner): v1 alerts are content-free and carry no Approve/Deny actions; the owner decides in the app. Closes the initiative Source conflict for v1; UXQ-1, UXQ-2 and OQ-6 move with D-2.
- Decision: 2026-12-01 APNs (owner): the `.p8` key is imported into the macOS Keychain; the hook is Claude Code's `PermissionRequest` http hook on `127.0.0.1:7342` with a `TETHER_SESSION_ID` header; an unknown session or no reachable device gets "no decision" at once; installers merge settings and never overwrite.
- Decision: 2026-12-01 Q-3 is verified inside story 1 against the current Claude Code hooks docs (owner), with a live check on a real session marked hitl in story 3; no separate spike.
- Decision: 2026-12-01 Approval surfaces: E03 builds the shared approval card (TetherUI) and the iOS approval detail opened from a notification; E04 places the same card in the Inbox, the Mac cockpit, the menu bar and the iPad banner. Same line in epic-multi-agent-cockpit.
- Decision: 2026-12-01 The epic-level gates on all of E01 and E02 are dropped from this file; each entry pins the E01 and E02 stories it needs, so host-only hook work does not wait on the iPad story.
- Decision: 2026-12-01 Personal stakes (PRD D-6): no prd-epic, ux-epic or arch-epic; the spine and the ux-system settle this epic.
- Decision: 2026-12-01 Five stories, each sized for one bmad-build run, in build order: events and state, hook installer, in-app approval round-trip, APNs push, measured two-week run.
- Parked: Encrypted push payload with a Notification Service Extension and Approve (unlock) / Deny notification actions (spine D-2, UXQ-1, UXQ-2, OQ-6). A later story after v1, written when OKR-3 Good (≤ 4 s) is targeted; kept out of this epic's tickets so it does not hold the epic open.
- Open question: UXQ-5 whether 60 s without hook events while the agent's PTY is alive is the right trigger for the Error status; story 1 ships 60 s as a `host.json` setting, read again after a week of real use.
- Assumption: Push kinds in v1 are "needs approval" and "waiting for input" (on by default) plus "error" (on); "turn finished" and "done" stay off by default, as EXPERIENCE.md#agent-and-session-status-vocabulary marks them optional.
