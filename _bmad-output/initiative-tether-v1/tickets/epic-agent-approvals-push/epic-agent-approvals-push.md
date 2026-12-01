---
type: epic
title: "Agent hook, events and approval round-trip with serverless push"
parent: initiative-tether-v1
covers: [R3]
after: [epic-host-session-daemon, epic-ios-live-terminal]
refined: false
risk: high
---

# Agent hook, events and approval round-trip with serverless push

## Description

The hook bridge (Claude Code first, PRD D-4) turns agent activity into normalized Agent events on the host. The host raises Approvals, sends content-free APNs alerts signed with the owner's `.p8` key from the Mac, and returns the paired device's decision to the waiting agent (PRD E03, AD-10, AD-11, AD-12).

## Outcome

No agent waits long on the owner: an approval reaches his iPhone even with the app killed and his answer resumes the agent within p90 10 s, think-time excluded (OKR-3 Passable), with 95% of approval events notified (OKR-4 Passable).

## Done when

- UJ-2 passes with the app killed on the iPhone, at OKR-3 and OKR-4 Passable (host hook-in/decision-out and client notification/tap logs).
- A 24 h packet capture on host and client shows no destination beyond peers, the tailnet and APNs (OKR-5, AD-20 E03 gate).
- Agent state changes reach a connected client within 3 s (OKR-7 Passable, host side).
- Zero mistaken approvals; an unanswered Approval never auto-approves (INV-7).
- Installing and uninstalling the Claude Code hook leaves the owner's other hooks and statusLine untouched (AD-18).

## Boundaries

- Out: encrypted push, Notification Service Extension and notification Approve/Deny actions (spine D-2), unless the Source conflict below is settled otherwise.
- Out: Codex and OpenCode adapters (PRD D-4, spine D-4).
- Touch point: `~/.claude/settings.json` (merge-only installer) and Apple APNs — owner: this epic.

## References

- parent — _bmad-output/initiative-tether-v1/initiative-tether-v1.md, section Requirements (R3)
- prd — _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md, sections Epic map (E03), Journeys (UJ-2)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-10, AD-11, AD-12, AD-18, AD-19, Contract index)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#approval-states
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#approval-flow
- research — _bmad-output/initiative-tether-v1/inputs/tech-research.md, sections 5 and 6

## Notes

- Waits on epic-host-session-daemon because: hosted sessions with `TETHER_SESSION_ID`, TSP and paired devices.
- Waits on epic-ios-live-terminal because: the device identity, connection and in-app surface where the answer is given.
- Decision: 2026-12-01 Left unrefined (refined: false): open decisions below must be settled before stories are cut.
- Open question: Notification answers, AD-11 (no actions in v1) vs EXPERIENCE.md UJ-2 / UXD-7 (Deny/Open, Approve with unlock); tied to UXQ-1, UXQ-2, OQ-6 (initiative Source conflict).
- Open question: Q-3 whether an empty 2xx means "no decision" and a timed-out http hook falls back to the local prompt; a spike in this epic answers it first.
- Open question: UXQ-5 the 60 s hook-silent threshold for the Error status.
