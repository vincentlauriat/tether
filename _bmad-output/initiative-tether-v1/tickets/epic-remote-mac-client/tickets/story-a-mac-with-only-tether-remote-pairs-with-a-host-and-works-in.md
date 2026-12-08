---
id: 1
type: story
title: "A Mac with only Tether Remote pairs with a host and works in a live terminal"
parent: epic-remote-mac-client
covers: [R1]
after: ["2.3"]
refined: true
hitl: true
risk: high
---

# A Mac with only Tether Remote pairs with a host and works in a live terminal

## Description

Tracer bullet: the new TetherRemote app pairs with a host from a pasted link, lists its sessions in a vertical sidebar grouped under the host, and opens a live, resumable terminal in the window's main area.

## Requirements

Verify: xcodebuild builds TetherRemote; swift tests for the shared models pass; on the MacBook (no host role used by the app), pasting a link from 'tetherd pair' on azuredev pairs it, its sessions appear, one opens and takes input, and it resumes after Wi-Fi off/on.

1. **App target with its own identity** (R1)
   **Given** a clean checkout
   **When** `xcodegen` and `xcodebuild -scheme TetherRemote` run
   **Then** a `Tether Remote.app` (bundle id `fr.lauriat.tether.remote`, macOS 27) builds, embeds no tetherd, hooks or LaunchAgent, and on first launch creates its own device identity and paired-host store under its own Application Support
   **And** TetherMac's identity and store are untouched.

2. **Pair by pasted link** (R1)
   **Given** `tetherd pair` running on a host (azuredev or minim6) and its `tether://` link copied
   **When** the owner chooses Add Host (⌘⇧N, also the empty-window button) and pastes the link
   **Then** the host is paired and appears in the sidebar under its name with its sessions
   **And** an expired, used or malformed link shows the same messages as iOS (pairing-v1 §5), and nothing is stored.

3. **cmux-style window, tracer** (R1, R2 groundwork)
   **Given** a paired host with sessions
   **When** the window opens
   **Then** a vertical sidebar lists the host as a group header with a connection dot and its sessions as tabs (name, folder), and selecting a tab shows its live terminal in the main area
   **And** with no host the window shows the empty state "No hosts yet" with Add Host.

4. **Live, resumable terminal** (R1)
   **Given** an open session
   **When** the owner types, resizes the window, or Wi-Fi goes off and back on
   **Then** input reaches the session, the size follows the pane, and after the network returns the terminal resumes from where it was without duplicated or lost output (same resume as iOS, story 2.3)
   **And** the host comes back on launch without asking again.

5. **Shared code, not copied** (C: reuse over copy)
   **Given** the iOS app's host connection and session list logic
   **When** Tether Remote needs the same behaviour
   **Then** it uses TetherClient/TetherUI types (moving the iOS shell's platform-neutral parts into TetherUI where needed) and the iOS app and its tests still pass.

## Boundaries

- Must not change: the iOS app's behaviour and tests; TetherMac and tetherd.
- Not here: attention marks, notification panel, New/Restart/Delete (story 2); split panes, restore, DMG (story 3).

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-remote-mac-client/epic-remote-mac-client.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#agent-and-session-status-vocabulary
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#component-patterns
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#empty-and-error-states
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#accessibility-floor
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md
- contract — docs/protocol/pairing-v1.md
- contract — docs/protocol/tsp-v1.md
