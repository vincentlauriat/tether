---
type: epic
title: "Multi-agent cockpit (macOS and iOS)"
parent: initiative-tether-v1
covers: [R4]
after: [epic-host-session-daemon]
refined: false
risk: medium
---

# Multi-agent cockpit (macOS and iOS)

## Description

The overview on both apps: every Session on a host with its host-derived Agent state, pending Approvals and a one-tap jump into the session (PRD E04, AD-12). On the Mac it fills the cockpit window and menu bar; on iOS the Sessions and Inbox tabs; on iPad the split view.

## Outcome

With five agents running, the owner spots the one that needs him within 5 s of opening the cockpit (OKR-6 Passable) and sees state changes within 3 s (OKR-7 Passable).

## Done when

- UJ-3 passes on Mac and iPad with OKR-6 and OKR-7 at Passable (timed self-test, 10 trials per app; host and client timestamps over 100 state changes).
- Both cockpits show the same state for the same session (clients never derive Agent state, AD-12).
- A local launch count is recorded for OKR-8 (read 4 weeks after v1), stored locally only.

## Boundaries

- Out: worktrees, tasks and diffs (E14, E06).
- Out: raising and resolving Approvals (epic-agent-approvals-push); this epic displays them and offers the answer surface.

## References

- parent — _bmad-output/initiative-tether-v1/initiative-tether-v1.md, section Requirements (R4)
- prd — _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md, sections Epic map (E04), Journeys (UJ-3)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-3, AD-6, AD-8, AD-12)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#information-architecture
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#agent-and-session-status-vocabulary
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#component-patterns

## Notes

- Waits on epic-host-session-daemon because: the session list and `SessionUpdate` stream.
- Decision: 2026-12-01 The epic gates only on E01 so the Mac cockpit (session list, session-state statuses, inspector) can start in parallel with E02; its entries will carry per-entry `after` on E03 (AgentEvent contract `docs/contracts/agent-events-v1.md`, agent states, approvals) and on E02 (iOS shell and terminal) when refined.
- Decision: 2026-12-01 Left unrefined (refined: false) until E03's AgentEvent and AgentState contract exists.
