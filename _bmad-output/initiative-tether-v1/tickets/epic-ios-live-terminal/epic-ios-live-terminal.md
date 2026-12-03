---
type: epic
title: "iOS/iPadOS client: live terminal and resume"
parent: initiative-tether-v1
covers: [R2]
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
risk: high
---

# iOS/iPadOS client: live terminal and resume

## Description

The iPhone/iPad app that pairs with a Mac host over LAN or Tailscale, renders a live interactive terminal for a Session through the shared TerminalSurface, and resumes it instantly after background, lock or network change. It owns the client side of Pairing (PRD E02, D-2) and the host-and-client rule for terminal size when several clients are attached (AD-8).

## Outcome

The owner picks up an agent session on his iPhone exactly where it was, within 3 s on LAN and 5 s over Tailscale at p90 (OKR-2 Passable), with nothing lost.

## Requirements

- R1 (parent R2; AD-9, AD-13, INV-3, INV-8; UJ-4): The iPhone pairs with a Mac host by scanning the host's QR code: it generates its own identity once, pins the host SPKI, sends the pairing proof and keeps its identity and host pins in its Keychain; a paired device reconnects without scanning again.
- R2 (parent R2; AD-5, AD-6, AD-15; UJ-1): A paired iPhone reaches its host over mutual TLS on any stored address (LAN, Tailscale, Bonjour), lists the host's sessions and opens one in a live terminal that shows the current screen at once, then live output, and accepts typing from the software keyboard and the accessory bar.
- R3 (parent R2; AD-5, AD-7, UXD-9): After background, lock, network change or a client kill the terminal resumes on its own with no lost or duplicated output or keystrokes; abnormal link states show in a connection capsule, queued input is capped and visible, and any unreplayable output is marked by a gap marker.
- R4 (PRD E02 saved notes; EXPERIENCE terminal interaction): The terminal behaves like a native iOS terminal: touch gestures, selection and copy, OSC 52 clipboard, bracketed and confirmed paste, IME/CJK input, pinch font size and the VoiceOver terminal summary.
- R5 (AD-8; initiative Decision on PTY size): With several clients attached to one session, the client that last sent input or resized owns the PTY size; the others render the owner's grid letter-boxed, and ownership changes reach every client.
- R6 (UX information architecture iPad; EXPERIENCE hardware keyboard; OQ-9/UXQ-6): On iPad the app uses a split view with hardware-keyboard shortcuts, Option-as-Meta and one session per window, falling back to the iPhone stack at compact width.
- R7 (OKR-2, OKR-5 client share, iPhone battery counter-metric; spine telemetry hooks): Instrumentation: the client records `resume.start` and `first.frame` signposts and local `metrics.jsonl` lines, a report reads p90 resume over 50 resumes, the backgrounded client does not poll, and the client contacts only paired host addresses.

## Constraints

- Parent C1 to C8 bind every story; INV-8: the device key, host pins and pairing secrets live only in the iPhone's Keychain.
- AD-5: a backgrounded iOS client does not reconnect; foreground backoff 0.1 s doubling to 5 s with ±20% jitter; addresses raced 250 ms apart, first TLS handshake wins; TLS 1.3 only.
- AD-9 and spine Q-2: a connection counts as authenticated only after `Hello`/`Welcome`; identity built in memory with `SecIdentityCreate`, no Keychain identity item (E01 Notes).
- AD-12: the client never derives Agent state from terminal bytes.
- AD-15: only `TetherUI/Terminal/SwiftTermSurface.swift` imports SwiftTerm; app code talks to `TerminalSurface`.
- AD-19: the client's only outbound destinations are paired host addresses.
- UXD-10, spine D-7: iOS attaches to sessions, it never creates them.

## Done when

- UJ-1 passes on iPhone over Tailscale with resume at OKR-2 Passable (p90 over 50 resumes from client-side timestamps).
- The OKR-1 network-change part (Wi-Fi↔cellular ×10, client app killed ×10) passes with an iPhone attached.
- The client contacts only paired host addresses (OKR-5 share, AD-19).
- A backgrounded client does not poll; Tether's share of iPhone battery stays under 2% per day.
- `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build` and `swift test` in TetherClient, TetherUI and TetherHost pass.

## Boundaries

- Out: creating sessions from iOS (UXD-10, spine D-7).
- Out: agent statuses, sort by attention, Inbox and approval answers (epic-multi-agent-cockpit, epic-agent-approvals-push). This epic's session list shows session name, cwd and running/exited state only; E04 turns it into the cockpit.
- Out: push registration and notifications (epic-agent-approvals-push).
- Out until the initiative Source conflict on the pairing ceremony is settled: the 6-digit verification code, the Mac "Allow {device}?" prompt and manual code entry (UXQ-3).
- Touch point: TSP v1 (`docs/protocol/tsp-v1.md`) and pairing-v1 (`docs/protocol/pairing-v1.md`, written by story 1.9) — owner: epic-host-session-daemon. Story 5 changes the host's size rule inside TSP v1 without a new message type.

## References

- parent — _bmad-output/initiative-tether-v1/initiative-tether-v1.md, section Requirements (R2)
- prd — _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md, sections Epic map (E02), Journeys (UJ-1, UJ-4), OKRs (OKR-2, counter-metrics)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-5 to AD-9, AD-14, AD-15, AD-19, AD-20, Capability map, Owner resolutions Q-2)
- contract — docs/protocol/tsp-v1.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#information-architecture
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#terminal-interaction
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#connection-and-resume
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#permission-states
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#key-flows

## Notes

- Decision: 2026-12-01 Left unrefined (refined: false) in this headless run; refine it once E01 stories 3, 8 and 9 have landed, since its stories build directly on their contracts.
- Decision: 2026-12-01 Superseded: refined now under the caller's delegated headless authority, with stories 3, 5 and 8 of E01 done and 9 in build. Stories cite `docs/protocol/pairing-v1.md` as written by story 1.9 and wait on it.
- Decision: 2026-12-01 PTY size with several clients: AD-8 wins over UXQ-4 (owner decision via the caller): the last active client owns the size. Story 5 builds it.
- Decision: 2026-12-01 The epic-level gate on all of E01 is dropped from this file; each entry pins the E01 stories it needs (1.7, 1.8, 1.9), so the epic does not wait on the hitl soak (1.10).
- Decision: 2026-12-01 Personal stakes (PRD D-6): no prd-epic, ux-epic or arch-epic; the spine, ux-system and the TSP spec settle this epic.
- Decision: 2026-12-01 Six stories, each sized for one bmad-build run (as in E01), in build order: pair, live terminal, resume, terminal input, size ownership, iPad. Resume comes third because it carries OKR-2, the riskiest promise; the iPad story is last so it can slip under UXQ-6 without breaking the slice.
- Decision: 2026-12-01 Set check: story 5 shares TetherMac terminal-window and host broadcast code with stories 3.1 and 4.1, which have no dependency path to it. Run them one after another; a pin is not used because it would make E02 wait on E04 (order conflict).
- Open question: OQ-9 / UXQ-6 whether the iPad-specific split layout slips to the compact stack in v1; owner's call at the E02 midpoint (story 6 is droppable).
- Open question: Pairing UX additions (6-digit code, manual code entry) from EXPERIENCE.md UJ-4 vs AD-9 (initiative Source conflict, UXQ-3); stories build the AD-9 core only.
- Assumption: Face ID gating (PRD E02 saved note) is an app setting "Require Face ID to open Tether", off by default, checked when the app comes to the foreground; the device key itself stays readable without biometry so resume stays inside OKR-2.
- Assumption: With the camera denied the app explains why, links to the system settings and offers the pasted pairing link (UXQ-3 fallback, decided 2026-12-03); a typed short code stays out until UXQ-3 is fully settled.
