---
id: 6
type: story
title: "The iPad shows sessions in a split view driven from the hardware keyboard"
parent: epic-ios-live-terminal
covers: [R6]
after: [5]
refined: true
hitl: false
risk: low
---

# The iPad shows sessions in a split view driven from the hardware keyboard

## Description

On iPad the app becomes a split view with a sessions sidebar and the terminal as detail, takes the hardware-keyboard shortcuts and Option-as-Meta, allows one session per window, and falls back to the iPhone stack at compact width.

The iPad layout the PRD lists as a slip candidate (OQ-9, UXQ-6); it is last so the owner can drop it at the E02 midpoint without breaking the slice. E04 story 3 later adds the Inbox and attention sort to its sidebar.

## Requirements

1. **Split view at regular width** (R6)
   **Given** an iPad at regular width
   **When** the app opens
   **Then** a `NavigationSplitView` shows sessions grouped by host and Settings in the sidebar and the selected session's terminal as detail
   **And** at compact width (Slide Over, narrow split) the app falls back to the iPhone stack.

2. **Hardware keyboard goes to the terminal** (R6)
   **Given** a hardware keyboard attached
   **When** the owner types
   **Then** every key goes to the terminal except the app shortcuts, the accessory bar is hidden, Option acts as Meta (on by default, Settings → Terminal), and system modifier remaps such as Caps Lock as Esc are respected.

3. **App shortcuts** (R6)
   **Given** a hardware keyboard
   **When** the owner presses ⌘1 to ⌘9, ⌘[ ⌘], ⌘+ ⌘− ⌘0, ⌘C ⌘V, ⌘K or ⌘.
   **Then** each acts as EXPERIENCE.md#terminal-interaction states (⌘K clears only the local view, ⌘. sends Esc), and holding ⌘ shows the overlay listing them.

4. **One session per window** (R6)
   **Given** Stage Manager
   **When** the owner opens a second window
   **Then** each window keeps its own selected session.

## Boundaries

- Out: ⌘I and ⌘⇧A (they need the Inbox; epic-multi-agent-cockpit story 3) and the iPad approval banner.
- Must not change: the iPhone stack and the terminal behaviour of stories 2 to 4.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-ios-live-terminal/epic-ios-live-terminal.md, section Requirements (R6)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#ipad-regular-width
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#terminal-interaction
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#responsive--platform

## Notes

- Verify: `xcodegen generate`, then `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build`, then the iOS tests on a concrete iPad simulator (iOS 27.2) picked from `xcrun simctl list devices available`; shortcuts by hand with the simulator's hardware keyboard.
- Every `xcodebuild` check waits on SwiftTerm's build-tool plugin being trusted once in Xcode (story 1.1 is blocked on it).
- Open question: UXQ-6 / OQ-9 the owner may drop this story at the E02 midpoint; if dropped, repoint epic-agent-approvals-push story 3's `after` and epic-multi-agent-cockpit story 3's `after` from 2.6 to 2.5, and drop that story's iPad criterion (4).
- Risk low: pure layout and input mapping.
