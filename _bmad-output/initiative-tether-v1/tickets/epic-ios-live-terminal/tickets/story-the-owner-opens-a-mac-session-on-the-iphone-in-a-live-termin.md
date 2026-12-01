---
id: 2
type: story
title: "The owner opens a Mac session on the iPhone in a live terminal"
parent: epic-ios-live-terminal
covers: [R2]
after: [1, '1.7']
refined: true
hitl: false
risk: high
---

# The owner opens a Mac session on the iPhone in a live terminal

## Description

A paired iPhone connects to its host over mutual TLS on the fastest stored address, lists the host's sessions and opens one in a live terminal that shows the current screen at once and takes typing from the keyboard and accessory bar.

Steps 3 to 5 of UJ-1 on the iPhone: TetherClient's `HostConnection` gains the mutual-TLS transport and the address race, and the iOS app gains its tab shell, a plain session list and the terminal view over the shared `TerminalSurface`. Story 3 then makes it survive disconnects.

## Requirements

1. **Fastest address wins** (R2)
   **Given** a paired host with several stored addresses (LAN, Tailscale `100.x`, MagicDNS, Bonjour-resolved), one of them unreachable
   **When** the app connects
   **Then** it starts one attempt per address 250 ms apart, the first to complete mutual TLS and `Welcome` wins, and the others are cancelled.

2. **LAN discovery stays inside paired hosts** (R2)
   **Given** Local Network allowed
   **When** the app browses `_tether._tcp`
   **Then** a discovered service is used only after its TLS certificate matches a stored host pin
   **And** the app opens no connection to any address that is not a paired host's (AD-19).

3. **Tab shell and session list** (R2)
   **Given** a connected host
   **When** the app shows Sessions
   **Then** the tab bar holds Sessions and Settings, and Sessions lists the host's sessions with name, cwd basename and running or exited state, kept current by `SessionUpdate`
   **And** with no sessions it shows "No sessions on {host}" and "Start one from the Tether menu on your Mac."
   **And** nothing in the app creates a session (UXD-10).

4. **Current screen first, then live** (R2)
   **Given** a running session that has produced output
   **When** the owner taps its row
   **Then** the terminal is pushed onto the stack with the tab bar hidden, shows the session's current screen before any live byte, then shows new output as the session produces it
   **And** the back button and the left-edge swipe return to Sessions and detach.

5. **Typing reaches the session once** (R2)
   **Given** an attached terminal with the software keyboard up
   **When** the owner types and uses the accessory bar
   **Then** every byte reaches the PTY exactly once (checked against `InputAck`), and the accessory bar has Esc, Ctrl and Tab fixed, the scrolling group of EXPERIENCE.md, and a dismiss key
   **And** Ctrl and Alt are one-shot on tap and locked on double-tap, a long-pressed arrow repeats, and the bar is hidden when a hardware keyboard is attached.

6. **The session follows the phone's size** (R2)
   **Given** an attached terminal
   **When** the phone rotates or the keyboard shows or hides
   **Then** the app sends the new cols×rows and the session's grid follows (single attached client, as in E01).

7. **Exited session footer** (R2)
   **Given** a session that has exited
   **When** the owner opens it
   **Then** the grid stays with the footer "Exited with status {code} at {time}" and the actions Copy output and Close.

8. **First connect is visible** (R2)
   **Given** the app launching with a paired host
   **When** the connection is not yet up
   **Then** the Sessions header and an opened terminal show the capsule "Connecting to {host}…" and input is held until the link is live.

## Boundaries

- Out: reconnect, resume capsules, input queue and gap marker (story 3); gestures, paste and clipboard (story 4); agent statuses and sort by attention (epic-multi-agent-cockpit).
- Must not change: the Mac's local Unix-socket path in `HostConnection` (stories 1.5 and 1.7) and the shared `TerminalSurface` API, beyond additive members.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-ios-live-terminal/epic-ios-live-terminal.md, section Requirements (R2)
- contract — docs/protocol/tsp-v1.md, sections 1, 8 and 9
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-5, AD-6, AD-14, AD-15)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#iphone-compact-width
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#component-patterns
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#terminal-interaction
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#empty-and-error-states

## Notes

- Verify: `swift test --package-path Packages/TetherClient` (address race and attach over TLS against an in-process host); `swift test --package-path Packages/TetherUI`; `xcodegen generate`, then `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build`, then the iOS tests on a concrete iOS 27.2 simulator picked from `xcrun simctl list devices available`, paired to a loopback test host.
- Every `xcodebuild` check waits on SwiftTerm's build-tool plugin being trusted once in Xcode (story 1.1 is blocked on it).
- Handoff: epic-multi-agent-cockpit story 3 turns this plain session list into the cockpit.
- Risk high: it is the first real remote attach. Extra check: a byte-for-byte comparison of the rendered transcript with the session's `scrollback.log` for a 1 MiB output burst.
