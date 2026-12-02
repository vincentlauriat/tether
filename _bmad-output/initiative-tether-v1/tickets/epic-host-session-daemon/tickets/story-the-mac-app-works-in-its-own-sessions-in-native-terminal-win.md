---
id: 7
type: story
title: "The Mac app works in its own sessions in native terminal windows"
parent: epic-host-session-daemon
covers: [R7]
after: [6]
refined: true
hitl: false
risk: low
---

# The Mac app works in its own sessions in native terminal windows

## Description

Each local session opens in a native terminal window drawn by TerminalSurface over SwiftTerm, attaching through TSP; closing the window detaches and the session keeps running.

This is the Mac as a first-class client (PRD D-3, Q-5) and the first real user of TerminalSurface, which the iOS app reuses in E02.

## Requirements

1. **Open a session window** (R7)
   **Given** a running session
   **When** the owner picks it in the menu bar, uses ⌘O, or creates it with New Session (double-click in the cockpit comes with epic-multi-agent-cockpit)
   **Then** a native window opens showing the current screen at once, then live output.

2. **Type and resize** (R7)
   **Given** an open session window
   **When** the owner types `ls` and Return and then resizes the window
   **Then** the command runs in the session and the PTY takes the window's new cols×rows.

3. **Closing never stops a session** (R7)
   **Given** a session window with a long-running command
   **When** the owner closes the window and reopens the session 30 s later
   **Then** the session is still running and the window shows the same screen plus everything produced meanwhile.

4. **Terminal conventions** (R7)
   **Given** an open window
   **When** the owner uses ⌘C/⌘V, ⌘+/⌘−, ⌘K and ⌘T
   **Then** they copy, paste (bracketed when the app asked for it), change font size, clear the local view without touching the host, and open a new session tab; Option-as-Meta works per window.

5. **Exited session footer** (R7)
   **Given** a session that exits with status 1
   **When** its window is open
   **Then** the grid stays and a footer reads "Exited with status 1 at {time}" with Copy output, Close and Restart.

6. **One SwiftTerm boundary** (R7)
   **Given** the source tree
   **When** imports of SwiftTerm are listed
   **Then** only `TetherUI/Terminal/SwiftTermSurface.swift` and `TetherHost/Screen/SwiftTermScreenModel.swift` import it.

## Boundaries

- Terminal palettes Tether Day/Night and SF Mono come from DESIGN.md; no bundled fonts (UXD-5).
- Multi-client size arbitration is out (initiative Source conflict).

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/epic-host-session-daemon.md, section Requirements (R7)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md, sections Colors, Typography, Components (terminal canvas)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#terminal-interaction
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#mac
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#empty-and-error-states
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-3, AD-8, AD-15)

## Notes

- Verify commands: `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test`, `grep -rl "import SwiftTerm" Packages Apps` for criterion 6, then the manual checks on the Mac.
- From 1.9 (blocked on UI): build the pairing SwiftUI in TetherMac — QR panel over TetherUI.PairingPanelModel (CoreImage QR, black on white, quiet zone >= 4, countdown, Esc/Cancel), Settings -> Devices list over DevicesListModel with Remove, Pair Device menu item; adapt the daemon connection to TetherUI.PairingControl. Then close 1.9 (AC2, AC4 UI half, AC6 Remove button).
- From 1.6: TetherMac is a MenuBarExtra over AppController/HostLink (TetherUI, Apps/TetherMac); session rows live in MenuBarPanel.SessionRow and are where double-click/Open Terminal hooks in; HostLink owns the HostConnection (local socket).
