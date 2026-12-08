---
id: 3
type: story
title: "Split panes, restored layout and a notarized DMG"
parent: epic-remote-mac-client
covers: [R5, R6]
after: [2]
refined: true
hitl: true
risk: medium
---

# Split panes, restored layout and a notarized DMG

## Description

The terminal area splits into side-by-side and stacked panes, one session each, across hosts; windows, panes and selections come back at next launch; Tether Remote ships as a notarized Developer ID DMG.

## Requirements

Verify: On the Mac, two sessions of two hosts run side by side, keyboard shortcuts move focus and close panes, quitting and relaunching restores the layout; release/TetherRemote-<version>.dmg passes notarytool (Accepted), stapler validate and spctl, and runs on a Mac that never had Tether.

1. **Split panes** (R5)
   **Given** a selected session
   **When** the owner splits right (⌘D) or down (⌘⇧D) and picks a session for the new pane (from the same or another host)
   **Then** both terminals run live side by side, each sized to its pane; ⌘⌥ arrows move focus; ⌘W closes the focused pane, never the session.

2. **Restored layout** (R5)
   **Given** windows with split panes on sessions of two hosts
   **When** the owner quits and relaunches Tether Remote
   **Then** the windows, panes and their sessions come back; a session gone meanwhile leaves its pane on the empty state with a picker.

3. **Several windows** (R5)
   **Given** an open window
   **When** the owner opens a new one (⌘N)
   **Then** it has its own sidebar selection and panes, and a session may be shown in only one pane at a time (selecting it elsewhere focuses the existing pane).

4. **Notarized DMG** (R6)
   **Given** a version and build number bumped
   **When** the release script runs
   **Then** `release/TetherRemote-<version>.dmg` is Developer ID signed, `notarytool submit --wait` answers Accepted for that DMG, `stapler validate` and `spctl -a -t exec -vv` pass, and the app runs on a Mac that never had Tether.

## Boundaries

- Must not change: session lifetime — closing a pane or window never ends a session.
- Not here: built-in browser, sidebar git/PR/port metadata.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-remote-mac-client/epic-remote-mac-client.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#agent-and-session-status-vocabulary
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#component-patterns
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#empty-and-error-states
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#accessibility-floor
- design reference — https://github.com/manaflow-ai/cmux
