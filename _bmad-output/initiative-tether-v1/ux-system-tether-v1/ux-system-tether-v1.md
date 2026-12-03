---
title: "Tether v1 — System UX Design"
template: ux-system
version: 1.0.0
category: ux-product
status: draft
created: 2026-12-01
updated: 2026-12-01
sources:
  - ../inputs/product-brief.md
  - ../prd-tether-v1/prd-tether-v1.md
---

# Tether v1 — System UX Design

## Table of Contents

- [Design brief and foundation](#design-brief-and-foundation): form factors, posture, sources
- [Visual identity and tokens](#visual-identity-and-tokens): teal tint, status colours, terminal palettes, SF Mono
- [Information architecture](#information-architecture): iPhone tabs, iPad split, Mac menu bar + cockpit
- [Component and state patterns](#component-and-state-patterns): status vocabulary, approval, connection/resume, empty states
- [Interaction and accessibility](#interaction-and-accessibility): terminal gestures, keyboards, VoiceOver summary
- [Key system flows](#key-system-flows): UJ-1 to UJ-4
- [Artifacts and handoffs](#artifacts-and-handoffs): companions, no mockups yet
- [Decisions recorded](#decisions-recorded): UXD-1 to UXD-10, made headless
- [Open questions](#open-questions)
- [Assumptions](#assumptions)

## Design brief and foundation

This run is the system UX contract for the Tether v1 initiative. It covers E01 to E04 of the [PRD](../prd-tether-v1/prd-tether-v1.md#epic-map) and draws on the [product brief](../inputs/product-brief.md). The two companions are the contracts, and when anything conflicts, they win:

- [DESIGN.md](DESIGN.md): visual tokens (Google Labs format) and component visuals.
- [EXPERIENCE.md](EXPERIENCE.md): IA, behaviour, states, accessibility and key flows.

Form factors are iPhone, iPad (with hardware keyboard), and a Mac that acts as host and client (menu bar extra, cockpit window, local terminal windows, per D-3). The design-system posture is **organic growth on stock SwiftUI and the Apple HIG**, in the iOS/macOS 27 Liquid Glass era. There is no inherited brand kit (`modules.core-tools.design_system` is empty) and no third-party UI kit. This run establishes the first brand layer. Stakes are personal use (PRD D-6).

## Visual identity and tokens

[DESIGN.md](DESIGN.md#colors) defines the identity:

- **Tint.** A single brand tint, Tether teal, for "act here".
- **Status colours.** Paired with SF Symbols. Approval orange is the only attention colour.
- **Terminal palettes.** v1 ships two, Tether Day and Tether Night, with 16 ANSI slots each and a minimum-contrast rendering rule.
- **Typography.** Apple text styles for chrome. SF Mono comes from the system `.monospaced` design, so nothing is bundled or licensed.
- **Shape and depth.** Concentric continuous radii. Liquid Glass is reserved for floating chrome, and the terminal stays opaque.

**Validation.** A Python check parses the DESIGN.md frontmatter and found 47 token references, all resolved, and no hex errors. Every semantic text/surface pair passes ≥ 4.5:1 in light and dark, as do `on-accent` and `on-status-approval`. All terminal ANSI slots except Night ANSI 0 pass against their background, and so does fg on selection. Lowest UI value: accent on `surface-base` 5.4:1.

## Information architecture

See [EXPERIENCE.md#information-architecture](EXPERIENCE.md#information-architecture).
- **iPhone:** a tab bar with Sessions, Inbox and Settings, and the terminal pushed full-screen.
- **iPad:** a split view with the sidebar holding Inbox, sessions by host, and Settings.
- **Mac:** the menu bar extra (host status, sessions, inline approvals), the cockpit window (Inbox, Sessions, Devices), native terminal windows, and a Settings window that holds Devices and pairing.
- **Sessions are started only on the Mac in v1.**

## Component and state patterns

- **Visual anatomy:** [DESIGN.md#components](DESIGN.md#components).
- **Behaviour:** [EXPERIENCE.md#component-patterns](EXPERIENCE.md#component-patterns).
- **States:** [EXPERIENCE.md#state-patterns](EXPERIENCE.md#state-patterns). The core pieces:
  - the display-status vocabulary, mapped from the PRD's Agent and Session states;
  - the approval states, which follow INV-7;
  - the connection and resume table, with the no-data-loss gap marker;
  - permission states;
  - empty and error states.

## Interaction and accessibility

[EXPERIENCE.md#interaction-primitives](EXPERIENCE.md#interaction-primitives) and [#terminal-interaction](EXPERIENCE.md#terminal-interaction) cover:
- the phone accessory bar and terminal gestures;
- the iPad hardware-keyboard map;
- the approval flow with two notification tiers;
- the banned patterns.

[EXPERIENCE.md#accessibility-floor](EXPERIENCE.md#accessibility-floor) covers:
- Dynamic Type up to AX5, with stacked layouts;
- the VoiceOver terminal summary: a Lines rotor, "Read new output" and "Read screen";
- Reduce Motion and Reduce Transparency;
- 44 pt targets.

## Key system flows

[EXPERIENCE.md#key-flows](EXPERIENCE.md#key-flows) gives each PRD journey with Vincent as protagonist, a climax and failure paths:
- **UJ-1:** Start on the Mac, keep going on the phone.
- **UJ-2:** Approve from the Lock Screen.
- **UJ-3:** Which agent needs me?
- **UJ-4:** First pairing.

## Artifacts and handoffs

- Companions: [DESIGN.md](DESIGN.md), [EXPERIENCE.md](EXPERIENCE.md).
- Diagrams are inline Mermaid: the IA map, the status state machine, and the approval-flow references.
- No `mockups/`, `wireframes/` or `imports/`. The run was headless, so no visual explorations were rendered. The first `ux-epic` run (E02 terminal, or E04 cockpit) should render key screens (cockpit, terminal with accessory bar, approval card, pairing). Those mockups stay subordinate to the two companions.
- No external design-tool handoff was used.

## Decisions recorded

These were made headless by Sally on 2026-12-01, for the owner to confirm or overturn.

| Id | Decision | Rationale |
|---|---|---|
| **UXD-1 — Native, not branded** | Stock SwiftUI and Liquid Glass. Tether adds only a tint, a status vocabulary, terminal palettes and a few components | The brief asks for a native Apple feel, and a solo developer should not maintain a custom design system |
| **UXD-2 — One attention colour** | Approval orange marks both "needs approval" and "waiting for input". Red is for errors only, and Deny is never red | OKR-6 (time to spot): a single loud colour is found fastest. Deny is a normal answer, not a destructive one |
| **UXD-3 — Status mapping** | Eight display statuses mapped from the PRD's Agent and Session states. "Error" is derived (non-zero exit, crash, or hook silent > 60 s) | The PRD has no error state, but the brief requires one |
| **UXD-4 — Opaque terminal** | Glass floats above the terminal and is never placed under it | Legibility and GPU cost |
| **UXD-5 — SF Mono from the system** | The `.monospaced` system design. Bundled fonts wait for E13 | Nothing bundled, so INV-6 needs no licence review, and the font has good box-drawing coverage |
| **UXD-6 — Terminal size decoupled from Dynamic Type** | Its own setting, seeded from Dynamic Type at install | Reflowing the grid would change the column count under a running TUI |
| **UXD-7 — No blind approvals** | Approve only on surfaces that show the full request. The generic push tier offers Deny and Open only. Approve requires unlock. No swipe approvals | Keeps the mistaken-approvals counter-metric at 0, and fits INV-2 (content-free push) |
| **UXD-8 — No optimistic success** | Approved or Denied shows only after the host confirms | INV-7, and trust |
| **UXD-9 — Silence means connected; loss is never silent** | No chrome while connected. Capsules appear only for abnormal states. Gap markers inside the grid | The brief asks for "resumed with no data loss" to be visible without nagging |
| **UXD-10 — Sessions start on the Mac only in v1** | iOS attaches but does not create sessions | UJ-1 starts on the Mac, and creating sessions from iOS widens E02 |

## Open questions

| Id | Question | Owner | Revisit when |
|---|---|---|---|
| **UXQ-1 — Background approve** | Can the Approve notification action finish the encrypted answer without opening the app? If not, the fallback (open the app with the answer pre-selected) becomes the main path | Architect / E03 (OQ-6) | E03 spike |
| **UXQ-2 — Detailed push tier** | Can the Notification Service Extension decrypt or fetch the request content within its time budget? This decides how often the generic tier appears | Architect (OQ-2) | Before E03 UI |
| **UXQ-3 — Pairing code format** | 6-digit verification code and the manual-entry fallback, versus whatever OQ-8 selects. **Partly settled 2026-12-03:** the fallback is a pairing link (the QR's exact URI) copied on the Mac and pasted on the device; the 6-digit code and the "Allow {device}?" prompt stay open | Architect / E01-E02 (OQ-8) | During E01 |
| **UXQ-4 — Multi-device PTY sizing** | Is "smallest attached device wins" acceptable when the iPhone and the Mac are attached at once? | E02 `ux-epic` | First dual-attach test |
| **UXQ-5 — Hook-silent threshold** | Is 60 s without hook events the right trigger for Error, or does it produce false alarms during long tool runs? | E03 / E04 | After a week of real use |
| **UXQ-6 — iPad layout slip** | OQ-9 lists the iPad-specific layout as a candidate to slip. If it slips, the iPad uses the compact stack in v1 | Owner | E02 midpoint |

## Assumptions

- [ASSUMPTION: Teal brand tint, approval orange and the hex values are Sally's choices, not confirmed by the owner.]
- [ASSUMPTION: The terminal follows the system appearance by default, and most users switch it to Always Night.]
- [ASSUMPTION: The QR code expires after 5 minutes. The verification code has 6 digits.]
- [ASSUMPTION: The reconnect input queue is capped at 256 bytes and has a 1 s grace before the capsule shows.]
- [ASSUMPTION: Done sessions collapse after 1 h. The inbox history keeps 24 h.]
- [ASSUMPTION: When more than one device is attached, the smallest attached device sets the PTY size.]
- [ASSUMPTION: Pasting more than 5 lines needs confirmation.]
- [ASSUMPTION: The SF Symbol names used (`waveform`, `hand.raised.fill`, `questionmark.bubble.fill`, `pause.circle`, `checkmark.circle.fill`, `exclamationmark.triangle.fill`, `terminal`, `moon.zzz`, `arrow.triangle.2.circlepath`, `person.fill`, `tray`) exist in SF Symbols for OS 27. Verify them in the SF Symbols app during E02/E04.]
