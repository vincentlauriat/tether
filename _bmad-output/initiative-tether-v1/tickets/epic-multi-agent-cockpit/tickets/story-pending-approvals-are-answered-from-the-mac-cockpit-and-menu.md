---
id: 2
type: story
title: "Pending approvals are answered from the Mac cockpit and menu bar"
parent: epic-multi-agent-cockpit
covers: [R2]
after: [1, '3.4']
refined: true
hitl: false
risk: medium
---

# Pending approvals are answered from the Mac cockpit and menu bar

## Description

On the Mac, pending approvals show in the cockpit Inbox, the cockpit detail and the menu bar panel on the shared approval card, are answered there with the keyboard shortcuts, keep 24 h of greyed history, and raise a Mac notification when the cockpit is closed.

Places the shared approval card from epic-agent-approvals-push story 3 on the Mac's Inbox, cockpit detail and menu bar panel. The Mac answers as the always-paired local device.

## Requirements

1. **Cockpit Inbox** (R2)
   **Given** pending and resolved approvals on the host
   **When** the owner opens Inbox in the cockpit sidebar
   **Then** pending approvals come first, then the last 24 h of answered and expired ones, greyed, each saying who answered on which device
   **And** the Inbox badge counts pending approvals only, and history is rebuilt from the host's events, so it matches every other client.

2. **Answer from the cockpit** (R2)
   **Given** a pending approval selected
   **When** the card has focus
   **Then** ⌘⏎ approves and ⌘⌫ denies, Return alone does nothing, and the card shows the host-confirmed result inline instead of vanishing.

3. **Answer from the menu bar** (R2)
   **Given** a pending approval
   **When** the owner opens the menu bar panel
   **Then** it lists the approval with inline Deny and Approve, and the menu bar glyph shows its orange dot while any approval is pending.

4. **Answered elsewhere** (R2)
   **Given** an approval the owner already answered on the iPhone
   **When** the Mac shows it
   **Then** its card reads "Already approved on {device} at {time}" with no buttons.

5. **Mac notification when the cockpit is closed** (R2)
   **Given** the cockpit window closed
   **When** the first approval arrives
   **Then** the Mac asks for notification permission and then posts a local notification that opens the approval; if notifications are denied, the orange dot still works and Settings shows a warning.

## Boundaries

- Out: raising, resolving and pushing approvals (epic-agent-approvals-push).
- Must not change: AD-10's rule that a session focused in a Mac terminal window gets no remote approval.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-multi-agent-cockpit/epic-multi-agent-cockpit.md, section Requirements (R2)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-10, AD-11, AD-12)
- contract — docs/protocol/tsp-v1.md, section 6 (ApprovalRequest, ApprovalAnswer, ApprovalResolved)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#mac
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#component-patterns
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#approval-states
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#permission-states

## Notes

- Verify: `swift test --package-path Packages/TetherUI` (Inbox ordering and 24 h history); `xcodegen generate`, then `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test`; then by hand: approve from the menu bar panel with ⌘⏎ and watch a paired simulator's card turn to "Already approved on Mac".
- Every `xcodebuild` check waits on SwiftTerm's build-tool plugin being trusted once in Xcode (story 1.1 is blocked on it).
- Risk medium: an answer surface; integrity is enforced by the host (story 3.3), so a UI bug cannot approve twice.
