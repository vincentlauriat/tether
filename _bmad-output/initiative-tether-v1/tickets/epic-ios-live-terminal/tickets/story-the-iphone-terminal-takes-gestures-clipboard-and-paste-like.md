---
id: 4
type: story
title: "The iPhone terminal takes gestures, clipboard and paste like a native terminal"
parent: epic-ios-live-terminal
covers: [R4]
after: [3]
refined: true
hitl: false
risk: medium
---

# The iPhone terminal takes gestures, clipboard and paste like a native terminal

## Description

Touch gestures, selection and copy, OSC 52, bracketed and confirmed paste, IME input, pinch font size and the VoiceOver terminal summary work in the iOS terminal.

The table-stakes terminal features from the PRD's E02 saved notes, built on the live terminal of story 2 and the resume of story 3.

## Requirements

1. **Touch gestures** (R4)
   **Given** an attached terminal
   **When** the owner taps, drags, long-presses, swipes with two fingers or pinches
   **Then** each gesture has the effect EXPERIENCE.md#terminal-interaction gives it (tap shows the keyboard or sends a click under mouse reporting; drag scrolls or sends wheel events; two-finger swipes send one arrow key per 24 pt), and three-finger gestures and the left-edge swipe stay with the system.

2. **Selection and copy** (R4)
   **Given** text on screen or in scrollback
   **When** the owner long-presses
   **Then** a selection starts with handles and a loupe and the edit menu offers Copy, Copy as plain text, Paste and Select line.

3. **New output while scrolled away** (R4)
   **Given** the owner scrolled up while output arrives
   **When** new output is rendered
   **Then** a "↓ New output" pill appears and a tap jumps to live.

4. **OSC 52 clipboard** (R4)
   **Given** a program on the host writes the clipboard with OSC 52
   **When** the sequence arrives
   **Then** the text lands on the iPhone clipboard.

5. **Paste is safe** (R4)
   **Given** text on the clipboard
   **When** the owner pastes from the accessory bar
   **Then** the text is wrapped in bracketed paste when the program asked for it, and more than 5 lines first shows a confirmation with a preview.

6. **IME input** (R4)
   **Given** a Japanese or Chinese keyboard
   **When** the owner composes text
   **Then** marked text shows through the system interface and only the committed text is sent.

7. **Pinch font size** (R4)
   **Given** an attached terminal
   **When** the owner pinches
   **Then** the font size changes and is kept for this device, and the grid reflows and sends its new size only when the pinch ends.

8. **VoiceOver terminal summary** (R4)
   **Given** VoiceOver on
   **When** the owner focuses the terminal
   **Then** it reads a summary header (session, status, last command), offers a Lines rotor through screen and scrollback, a "Read new output" action capped at the last 40 lines with a count of what was skipped, and a "Read screen" action
   **And** new output is not spoken automatically.

## Boundaries

- Out: hardware-keyboard shortcuts and iPad layout (story 6).
- Must not change: resume behaviour from story 3; gestures never send input while the link is reconnecting beyond the capped queue.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-ios-live-terminal/epic-ios-live-terminal.md, section Requirements (R4)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-15)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#terminal-interaction
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#accessibility-floor

## Notes

- Verify: `swift test --package-path Packages/TetherUI` (gesture-to-bytes, paste wrapping and OSC 52 parsing); `xcodegen generate`, then `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build`, then the iOS tests on a concrete iOS 27.2 simulator picked from `xcrun simctl list devices available`; the gesture table and IME entry by hand on the simulator.
- Every `xcodebuild` check waits on SwiftTerm's build-tool plugin being trusted once in Xcode (story 1.1 is blocked on it).
- Risk medium: these are table stakes against Moshi, but none touches data integrity.
