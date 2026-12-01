---
id: 3
type: story
title: "A Claude Code approval is answered in the iPhone app and the agent resumes"
parent: epic-agent-approvals-push
covers: [R3]
after: [2, '2.6']
refined: true
hitl: true
risk: high
---

# A Claude Code approval is answered in the iPhone app and the agent resumes

## Description

A permission request in a Tether-hosted session raises an Approval, the iPhone shows it on the shared approval card and answers it, the agent resumes with that decision and every client sees the result; requests nobody can answer get no decision at once. A person runs the live check with a real Claude Code session.

The UJ-2 round-trip with the app open: `ApprovalBroker`, the `Approval*` TSP handlers, the shared approval card in TetherUI and the iOS Inbox tab and approval detail. E04 later places the same card on the Mac and the iPad. A person runs the live check with a real Claude Code session.

## Requirements

1. **A request raises an Approval** (R3)
   **Given** a Tether-hosted session opted in to remote approval (the default for sessions Tether launched) and a paired device with a live connection
   **When** Claude Code posts to `/v1/claude/permission`
   **Then** `ApprovalBroker` raises an Approval with a new `request_id`, a `nonce` and `expires_at`, parks the request, sends `ApprovalRequest` with the host-supplied session name and cwd to every connected client, and the session's agent state becomes `waiting_for_approval`.

2. **No decision at once when nobody can answer** (R3)
   **Given** a request whose session header is missing or unknown, whose session is not opted in or is in local-only mode, whose session is focused in a Mac terminal window, or when no paired device has a live connection or a valid push token
   **When** it arrives
   **Then** the host answers 2xx with an empty body at once and raises nothing, so the local prompt shows.

3. **The card shows the whole request before answering** (R3)
   **Given** an `ApprovalRequest` on the iPhone
   **When** the owner opens it from the Inbox tab, or from a session's terminal where it opens as a sheet
   **Then** the card shows agent, tool, summary and `tool_input` as inert text (no links, no URL opening), plus session name, cwd, host and age, with Approve and Deny enabled
   **And** the decision buttons are named "Approve" and "Deny" for Voice Control, and at accessibility sizes they stack full-width with Deny first.

4. **An answer resumes the agent** (R3)
   **Given** a pending Approval
   **When** the owner taps Approve or Deny
   **Then** the tapped button shows progress and the other disables, the host returns `hookSpecificOutput.decision` with `behavior` `allow` or `deny`, Claude Code continues accordingly, and only after `ApprovalResolved` does the card show "Approved on {device} at {time}" or the denied result
   **And** every connected client receives the same `ApprovalResolved`.

5. **First valid answer wins** (R3)
   **Given** an Approval already answered
   **When** a second answer, a replayed answer, or an answer with a wrong nonce or session arrives
   **Then** the host changes nothing and answers `Error(approval.not_pending)` or rejects it; the second device shows "Already approved on {device} at {time}" or "This request is no longer valid." with no buttons.

6. **Pending approvals follow a reconnect** (R3)
   **Given** a client that connects or resumes while Approvals are pending
   **When** `Welcome` completes
   **Then** the host sends it every pending `ApprovalRequest` (written into `tsp-v1.md` section 9), so a stale card becomes live again.

7. **Unanswered never approves** (R3)
   **Given** a pending Approval nobody answers
   **When** `timeout − 30 s` passes
   **Then** the host returns no decision, marks the Approval `expired`, broadcasts it, and the card shows "Expired. {agent} moved on."

8. **Stale or failed answers stay pending** (R3)
   **Given** the card open while the host is not connected, or an answer that could not be sent
   **When** the owner looks at it or taps a button
   **Then** while disconnected the buttons are disabled with "Waiting for {host}…"; after a failed send the card shows "Couldn't reach {host}. Your answer wasn't sent." with Retry and the Approval stays pending.

9. **Approvals are logged and timed** (R3)
   **Given** any Approval
   **When** it is raised and resolved
   **Then** the host emits `hook.in` and `decision.out` signposts with `metrics.jsonl` lines and records approval-raised and approval-resolved events in `events.jsonl` with who answered, so clients can rebuild history from `Event`s.

10. **Live check with a real Claude Code session** (R3)
   **Given** hooks installed (story 2) and the iPhone app paired and open
   **When** Claude Code asks to run a tool in a Tether session
   **Then** the request appears on the iPhone, Approve lets the tool run and Deny blocks it, and with no device connected the Mac shows the local prompt at once.

## Boundaries

- Out: push for a backgrounded or killed app (story 4); the Inbox history, the Mac and menu bar surfaces and the iPad banner (epic-multi-agent-cockpit).
- Out (v1): answering from a notification (AD-11; parked D-2).
- Must not change: an Approval is never answered by Tether itself, on timeout or otherwise (INV-7).

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-agent-approvals-push/epic-agent-approvals-push.md, section Requirements (R3)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-10, AD-14, AI and probabilistic boundaries, Approval round-trip)
- contract — docs/protocol/tsp-v1.md, section 6 (ApprovalRequest, ApprovalAnswer, ApprovalResolved)
- contract — docs/contracts/hook-api-v1.md (written by story 1)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#approval-states
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#component-patterns
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#interaction-primitives
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#accessibility-floor

## Notes

- Verify: `swift test --package-path Packages/TetherHost` (ApprovalBroker: first valid answer wins, wrong nonce or session refused, late answer `approval.not_pending`, expiry never approves, each no-decision rule), `swift test --package-path Packages/TetherCore` (approval state machine) and `swift test --package-path Packages/TetherUI` (card states); `xcodegen generate`, then `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test`, `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build`, then the iOS tests on a concrete iOS 27.2 simulator picked from `xcrun simctl list devices available`.
- hitl: a person runs the live check with a real Claude Code session on the Mac and the app on a paired simulator or iPhone.
- Every `xcodebuild` check waits on SwiftTerm's build-tool plugin being trusted once in Xcode (story 1.1 is blocked on it).
- Decision: 2026-12-01 This story builds the shared approval card and the iOS approval detail; epic-multi-agent-cockpit places the card elsewhere (both epics' Notes).
- Assumption: the Mac app tells the host which session window is focused with a local-only `host.session_focus{request_id, session_id, focused}` message (host.* range, documented in `tsp-v1.md`), built here for AD-10's focused-session rule.
- Assumption: the Mac's own Unix-socket client does not count as "a paired device with a live connection" for the no-decision rule; only remote devices do, so a request raised while Tether.app is open still shows the local prompt when no phone can answer.
- Handoff: story 4 relies on criterion 6 to show the tapped request; epic-multi-agent-cockpit stories 2 and 3 place this card.
- Risk high: approval integrity (INV-7) and the mistaken-approvals counter-metric. Extra check: two simulators answer the same request within 50 ms and exactly one decision reaches Claude Code.
- Handoff from story 4: when ApprovalBroker raises an Approval, call PushService.notify(.approval, sessionID:, requestID:, connectedDevices:) so the alert carries the real request_id, and use PushService.isReachable(deviceID:) (valid token and key ready) for the no-decision rule (docs/contracts/push-payload.md §2).
