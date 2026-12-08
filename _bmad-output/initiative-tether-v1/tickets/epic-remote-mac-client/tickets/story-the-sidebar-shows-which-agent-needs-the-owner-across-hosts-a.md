---
id: 2
type: story
title: "The sidebar shows which agent needs the owner across hosts, and he answers from the app"
parent: epic-remote-mac-client
covers: [R2, R3, R4]
after: [1, "4.3"]
refined: true
hitl: true
risk: medium
---

# The sidebar shows which agent needs the owner across hosts, and he answers from the app

## Description

Every paired host's sessions show as cmux-style tabs with name, folder, agent state and last event line; sessions that need the owner are marked on the tab and ringed on the pane; a notification panel lists pending approvals and attention events, jumps to the latest unread, and answers approvals; New Session, Restart and Delete work per host.

## Requirements

Verify: swift test passes the shared tab-model and attention-ordering tests; on the Mac, with azuredev and minim6 paired, an approval raised on minim6 marks its tab, appears in the panel, is answered with the approval card, and the iPhone shows it answered; New Session with a browsed folder starts a session on azuredev; Delete removes one.

1. **Tabs carry the session's state** (R2)
   **Given** two paired hosts with sessions in mixed states
   **When** the sidebar shows them
   **Then** each tab shows name, folder, the display status of the status vocabulary, and the latest agent event line, sessions grouped under their host and ordered by attention inside each host.

2. **Attention marks** (R2)
   **Given** a session with a pending approval or an agent waiting for input
   **When** the event arrives
   **Then** its tab shows an attention mark and its pane (when visible) a coloured ring, both cleared when the owner answers or focuses it.

3. **Notification panel** (R3)
   **Given** pending approvals and attention events on several hosts
   **When** the owner opens the panel (toolbar button or ⌘⇧I)
   **Then** they are listed newest first with host and session; ⌘⇧U jumps to the most recent unread and selects its session
   **And** an approval is answered from the shared approval card; an approval answered elsewhere turns to "Already answered" as on iOS.

4. **Mac notification while in background** (R3)
   **Given** Tether Remote running but not frontmost
   **When** an approval arrives
   **Then** a macOS local notification is shown (no APNs), and clicking it selects the session.

5. **New Session, Restart, Delete** (R4)
   **Given** a host that lists `session.create`, `session.restart`, `session.remove` and `folder.list`
   **When** the owner starts a session from a preset with a browsed folder, restarts one, or deletes one
   **Then** each works as on iOS, with the same confirmations and failure messages; a host without a feature does not offer it.

## Boundaries

- Must not change: iOS approval and cockpit behaviour (shared card and models).
- Not here: split panes and layout restore (story 3); APNs to the Mac.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-remote-mac-client/epic-remote-mac-client.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#agent-and-session-status-vocabulary
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#component-patterns
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#empty-and-error-states
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#accessibility-floor
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#approval-states
- contract — docs/protocol/tsp-v1.md, section 6 (approvals)
- design reference — https://github.com/manaflow-ai/cmux
