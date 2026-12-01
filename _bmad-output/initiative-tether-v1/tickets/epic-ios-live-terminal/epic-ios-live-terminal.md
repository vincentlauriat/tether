---
type: epic
title: "iOS/iPadOS client: live terminal and resume"
parent: initiative-tether-v1
covers: [R2]
after: [epic-host-session-daemon]
refined: false
risk: high
---

# iOS/iPadOS client: live terminal and resume

## Description

The iPhone/iPad app that pairs with a Mac host over LAN or Tailscale, renders a live interactive terminal for a Session through the shared TerminalSurface, and resumes it instantly after background, lock or network change. It owns the client side of Pairing (PRD E02, D-2).

## Outcome

The owner picks up an agent session on his iPhone exactly where it was, within 3 s on LAN and 5 s over Tailscale at p90 (OKR-2 Passable), with nothing lost.

## Done when

- UJ-1 passes on iPhone over Tailscale with resume at OKR-2 Passable (p90 over 50 resumes from client-side timestamps).
- The OKR-1 network-change part (Wi-Fi↔cellular ×10, client app killed ×10) passes with an iPhone attached.
- The client contacts only paired host addresses (OKR-5 share, AD-19).
- A backgrounded client does not poll; Tether's share of iPhone battery stays under 2% per day.

## Boundaries

- Out: creating sessions from iOS (UXD-10, spine D-7).
- Out: push registration, approval answers and notifications (epic-agent-approvals-push); the cockpit list and Inbox (epic-multi-agent-cockpit).
- Touch point: TSP v1 and pairing-v1 contracts — owner: epic-host-session-daemon.

## References

- parent — _bmad-output/initiative-tether-v1/initiative-tether-v1.md, section Requirements (R2)
- prd — _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md, section Epic map (E02)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-5 to AD-9, AD-14, AD-15, AD-20, Capability map)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#information-architecture
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#terminal-interaction
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#connection-and-resume
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#key-flows

## Notes

- Waits on epic-host-session-daemon because: it needs the mutual-TLS endpoint (E01 story 8), TSP v1 (story 3) and host-side pairing (story 9).
- Decision: 2026-12-01 Left unrefined (refined: false) in this headless run; refine it once E01 stories 3, 8 and 9 have landed, since its stories build directly on their contracts.
- Open question: Multi-client PTY size rule, AD-8 vs UXQ-4 (initiative Source conflict); owner or Sally/Winston settle it before the dual-attach story.
- Open question: OQ-9 / UXQ-6 whether the iPad-specific split layout slips to the compact stack in v1; owner's call at the E02 midpoint.
- Open question: Pairing UX additions (6-digit code, manual code entry) from EXPERIENCE.md UJ-4 vs AD-9 (initiative Source conflict, UXQ-3).
- Assumption: Planned story order, for refinement: pair an iPhone by QR (client pins, Keychain identity, Face ID gating); live terminal attach with the accessory bar and gestures; resume after background or network change with capsules, input queue, gap marker and OKR-2 timing; iPad layout, hardware keyboard and dual-attach sizing.
