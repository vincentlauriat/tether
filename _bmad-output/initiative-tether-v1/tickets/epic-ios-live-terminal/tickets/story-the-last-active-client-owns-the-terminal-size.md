---
id: 5
type: story
title: "The last active client owns the terminal size"
parent: epic-ios-live-terminal
covers: [R5]
after: [4, '1.9']
refined: true
hitl: false
risk: medium
---

# The last active client owns the terminal size

## Description

With the Mac and the iPhone attached to one session, the host applies only the size of the client that last typed, resized or focused it, announces the owner to all clients, and the others letter-box the owner's grid.

Applies AD-8, which the owner chose over UXQ-4's "smallest device wins". It changes the host rule E01 left at "single attached client" and the rendering of non-owner clients on both apps, inside TSP v1 (no new message type).

## Requirements

1. **Activity transfers ownership** (R5)
   **Given** the Mac and an iPhone attached to one session
   **When** one of them sends `Input` or `Resize`
   **Then** that client becomes the size owner, the host applies its size to the PTY, and a `SessionUpdate` with `size_owner` reaches every attached client.

2. **A non-owner cannot resize** (R5)
   **Given** the iPhone is not the owner and has sent nothing since the Mac typed
   **When** the Mac keeps typing while the iPhone stays idle
   **Then** the PTY keeps the Mac's size, and a `Resize` sent by the iPhone makes it the owner and applies its size (AD-8: the last `Input` or `Resize` sender owns the size).

3. **Focusing a Mac window counts** (R5)
   **Given** the iPhone owns the size
   **When** the owner focuses the session's Mac terminal window
   **Then** the window sends a `Resize` with its size and the Mac becomes the owner.

4. **Non-owners letter-box** (R5)
   **Given** a client that does not own the size
   **When** it renders the session
   **Then** it draws the owner's cols×rows letter-boxed or scaled down to fit, without reflowing the grid.

5. **Owner leaving keeps the size** (R5)
   **Given** the owner detaches
   **When** the other client stays attached
   **Then** the size stays as it was until a remaining client sends input or a resize.

6. **Single-client behaviour is unchanged** (R5)
   **Given** one attached client
   **When** it resizes
   **Then** the PTY follows it as before (story 1.5 tests still pass).

## Boundaries

- Must not change: the TSP v1 message catalogue; `size_owner` is already an optional `SessionInfo` field.
- Out: the "attached on another device" glyph in the cockpit row (epic-multi-agent-cockpit).

## References

- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- parent — _bmad-output/initiative-tether-v1/tickets/epic-ios-live-terminal/epic-ios-live-terminal.md, section Requirements (R5)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-8)
- contract — docs/protocol/tsp-v1.md, sections 4 and 6 (Resize, SessionUpdate size_owner)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#agent-and-session-status-vocabulary
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#terminal-interaction

## Notes

- Verify: `swift test --package-path Packages/TetherHost` (two-client ownership suite) and `swift test --package-path Packages/TetherClient`; `xcodegen generate`, then `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test` and `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build`; then the Mac and a simulator attached together by hand.
- Every `xcodebuild` check waits on SwiftTerm's build-tool plugin being trusted once in Xcode (story 1.1 is blocked on it).
- Decision: 2026-12-01 AD-8 wins over UXQ-4 (owner via the caller).
- Decision: 2026-12-01 Read AD-8 literally: a `Resize` from any client makes it the owner (spine AD-8 rule bullet 1); the message table's "applied only if the sender owns the size" holds because sending makes it the owner.
- Decision: 2026-12-01 Do not run this story in parallel with epic-multi-agent-cockpit story 1 or epic-agent-approvals-push story 1 (shared TetherMac terminal-window and host SessionUpdate broadcast code); not encoded as `after` because an E02 story cannot wait on an E04 story without reversing the epic order.
- Assumption: when the owner detaches, the size stays until another client acts (criterion 5); AD-8 does not say, and this avoids a resize storm under a running TUI.
- Risk medium: a wrong rule garbles a running TUI on one screen but loses no data.
