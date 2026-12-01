---
id: 1
type: story
title: "The Mac cockpit lists every session with its status, sorted by attention"
parent: epic-multi-agent-cockpit
covers: [R1]
after: ['1.9', '3.2']
refined: true
hitl: false
risk: medium
---

# The Mac cockpit lists every session with its status, sorted by attention

## Description

The Mac cockpit window and menu bar show every session with one display status mapped from the host's state, sorted by attention, with an inspector and a jump into the session's terminal window.

The Mac half of UJ-3 without approvals: the shared display-status mapping and sort order in TetherUI, the cockpit window and the session list in the menu bar extra from story 1.6. It uses the real agent states of epic-agent-approvals-push story 1 and runs while E02 is still in progress.

## Requirements

1. **One display status per session** (R1)
   **Given** a session's `state`, `agent_state`, exit code and hook-silent mark from the host
   **When** TetherUI maps it
   **Then** the result is one of Needs approval, Waiting for input, Error, Running, Idle, Done, Shell or Starting, exactly as EXPERIENCE.md#agent-and-session-status-vocabulary maps it, with its symbol, label and colour token from DESIGN.md
   **And** the mapping reads only host fields and never terminal bytes (AD-12), and the same function serves both apps.

2. **Sorted by attention** (R1)
   **Given** sessions in mixed statuses
   **When** the cockpit lists them
   **Then** the order is Needs approval, Waiting for input, Error, Running, Idle, then Done or exited, most recent activity first within a group
   **And** Done sessions move into a "Finished" section after 1 h and stay until dismissed.

3. **The cockpit window** (R1)
   **Given** the host running
   **When** the owner opens the cockpit (⌘0, menu bar Open Cockpit or the Dock icon)
   **Then** a split view shows Sessions and Devices in the sidebar and, for the selected session, an inspector with status, agent, cwd, command, last activity and Open Terminal
   **And** double-click, ⌘O or Open Terminal opens that session's terminal window from story 1.7.

4. **The menu bar shows the same sessions** (R1)
   **Given** the menu bar extra from story 1.6
   **When** the owner opens its panel
   **Then** it shows the host line (status, paired device count), then up to 8 sessions with their status badges and "Show all in Cockpit" beyond that, and the menu bar glyph follows the status variants of DESIGN.md.

5. **Live and calm** (R1)
   **Given** a `SessionUpdate` that changes a status
   **When** it arrives
   **Then** the row changes at once and its symbol animates once; with Reduce Motion the change cross-fades and the Running waveform is static.

6. **Empty and error states** (R1)
   **Given** zero sessions, or the host not running
   **When** the cockpit opens
   **Then** zero sessions shows the empty state with New Session; a stopped host shows "The Tether host isn't running." with Start host and launchd's reason when it gave one.

7. **Row actions** (R1)
   **Given** a session row
   **When** the owner opens its context menu
   **Then** it offers Open in new window, Copy cwd and Terminate session, which asks for confirmation before sending `SessionKill`.

8. **Accessible rows** (R1)
   **Given** VoiceOver on
   **When** the owner moves through the list
   **Then** each row reads "{agent}, {project} on {host}, {status}, {elapsed}", status changes are announced only into Needs approval, Waiting for input or Error, and every control is reachable from the keyboard.

## Boundaries

- Out: approvals in the cockpit and the menu bar (story 2); iOS (story 3).
- Must not change: the menu bar actions and terminal windows of stories 1.6 and 1.7, which this story only extends.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-multi-agent-cockpit/epic-multi-agent-cockpit.md, section Requirements (R1)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-3, AD-12)
- contract — docs/contracts/agent-events-v1.md (written by story 3.1)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#mac
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#agent-and-session-status-vocabulary
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#component-patterns
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#empty-and-error-states
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#accessibility-floor

## Notes

- Verify: `swift test --package-path Packages/TetherUI` (display-status mapping and sort-order tables); `xcodegen generate`, then `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test`; then five sessions in mixed states by hand on the Mac.
- Every `xcodebuild` check waits on SwiftTerm's build-tool plugin being trusted once in Xcode (story 1.1 is blocked on it).
- Risk medium: a wrong mapping hides the session that needs the owner (OKR-6).
