---
type: epic
title: "Multi-agent cockpit (macOS and iOS)"
parent: initiative-tether-v1
covers: [R4]
sources:
  - _bmad-output/initiative-tether-v1/initiative-tether-v1.md
  - _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md
companions:
  - _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md
  - _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
  - _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md
  - docs/protocol/tsp-v1.md
after: []
refined: true
risk: medium
---

# Multi-agent cockpit (macOS and iOS)

## Description

The overview on both apps: every Session on a host with its host-derived Agent state, pending Approvals and a one-tap jump into the session (PRD E04, AD-12). On the Mac it fills the cockpit window and menu bar; on iOS the Sessions and Inbox tabs; on iPad the split view.

## Outcome

With five agents running, the owner spots the one that needs him within 5 s of opening the cockpit (OKR-6 Passable) and sees state changes within 3 s (OKR-7 Passable).

## Requirements

- R1 (parent R4; AD-3, AD-12; UXD-2, UXD-3; UJ-3 Mac): The Mac cockpit window and menu bar list every session on the host with one display status mapped from the host's session and agent state, sorted by attention, with an inspector and a one-click jump into the session's terminal window.
- R2 (parent R4; AD-11, INV-7; UJ-2, UJ-3 Mac): On the Mac, pending Approvals appear in the cockpit Inbox, the cockpit detail and the menu bar panel with 24 h of greyed history, and are answered there with the shared approval card; the Mac notifies when the cockpit is closed.
- R3 (parent R4; AD-12; UJ-3 iPad and iPhone): On iPhone and iPad, the Sessions tab or sidebar lists every session grouped by host with its display status, sorted by attention, with a Review shortcut, and the Inbox shows pending approvals with a count badge and history; one tap opens the session or the approval card.
- R4 (OKR-6, OKR-7 display side, OKR-8 launch count; spine telemetry hooks): Instrumentation: `state.change` / `state.shown` timestamps on host and client with a lag report over 100 state changes, a timed time-to-spot trial on Mac and iPad, and a local launch count kept on each device.

## Constraints

- Parent C1 to C8 bind every story.
- AD-12: clients render `SessionUpdate.agent_state` and never infer it from terminal bytes; the display-status mapping is one shared function in TetherUI used by both apps.
- EXPERIENCE.md#interaction-primitives: no swipe-to-approve, no approve-all, badges only for pending approvals; decisions are confirmed by the host before the UI shows success (UXD-8).
- AD-19: launch counts and metrics stay on the device; nothing is uploaded.

## Done when

- UJ-3 passes on Mac and iPad with OKR-6 and OKR-7 at Passable (timed self-test, 10 trials per app; host and client timestamps over 100 state changes).
- Both cockpits show the same state for the same session (clients never derive Agent state, AD-12).
- A local launch count is recorded for OKR-8 (read 4 weeks after v1), stored locally only.
- The TetherMac build-and-test and the TetheriOS simulator build pass; `swift test` passes in TetherUI and TetherClient.

## Boundaries

- Out: worktrees, tasks and diffs (E14, E06).
- Out: raising, resolving and pushing Approvals, and the shared approval card itself (epic-agent-approvals-push). This epic places that card on the Inbox, the Mac cockpit, the menu bar and the iPad banner.
- Out: the terminal itself and the iPad split-view shell (epic-ios-live-terminal); this epic fills the shell's sidebar and Sessions tab.
- Out: Live Activities and Lock Screen status (E11).

## References

- parent — _bmad-output/initiative-tether-v1/initiative-tether-v1.md, section Requirements (R4)
- prd — _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md, sections Epic map (E04), Journeys (UJ-3), OKRs (OKR-6, OKR-7, OKR-8)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-3, AD-6, AD-8, AD-12)
- contract — docs/protocol/tsp-v1.md, section 6 (SessionInfo, SessionUpdate, Event, Approval*)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#information-architecture
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#agent-and-session-status-vocabulary
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#component-patterns
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#approval-states

## Notes

- Decision: 2026-12-01 The epic gates only on E01 so the Mac cockpit (session list, session-state statuses, inspector) can start in parallel with E02; its entries will carry per-entry `after` on E03 (AgentEvent contract `docs/contracts/agent-events-v1.md`, agent states, approvals) and on E02 (iOS shell and terminal) when refined.
- Decision: 2026-12-01 Left unrefined (refined: false) until E03's AgentEvent and AgentState contract exists.
- Decision: 2026-12-01 Superseded: refined now under the caller's delegated headless authority. Story 1 waits on E03 stories 1 and 2 (real agent states, and story 2's edits of the TetherMac Settings window), not on E02, so it still runs in parallel with E02; stories needing approvals pin E03 entries. The epic-level gate on all of E01 is dropped from this file; entries pin 1.7 and 1.9 instead, so the cockpit does not wait on the hitl soak (1.10).
- Decision: 2026-12-01 Approval surfaces: E03 builds the shared approval card (TetherUI) and the iOS approval detail opened from a notification; E04 places the same card in the Inbox, the Mac cockpit, the menu bar and the iPad banner. Same line in epic-agent-approvals-push.
- Decision: 2026-12-01 Personal stakes (PRD D-6): no prd-epic, ux-epic or arch-epic; the ux-system settles this epic.
- Decision: 2026-12-01 Four stories, each sized for one bmad-build run, in build order: Mac cockpit list, Mac approvals, iOS cockpit, measured UJ-3. Story 1 runs in parallel with E02; stories 2 to 4 follow E03 story 4 to avoid parallel edits of the TetherMac and TetheriOS shells.
- Assumption: The "Error" display status's hook-silent part comes from the host (E03 story 1 flags it on the session); clients only map it.
