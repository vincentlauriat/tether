---
id: 3
type: story
title: "The iPhone and iPad cockpit shows which agent needs the owner and jumps there in one tap"
parent: epic-multi-agent-cockpit
covers: [R3]
after: [2, '2.6']
refined: true
hitl: false
risk: medium
---

# The iPhone and iPad cockpit shows which agent needs the owner and jumps there in one tap

## Description

The iOS Sessions tab and iPad sidebar list every session grouped by host with its display status, sorted by attention, with Review, swipe and context actions, and the Inbox shows pending approvals with a count badge, history and the iPad approval banner.

Turns the plain session list of epic-ios-live-terminal story 2 and the iPad sidebar of its story 6 into the cockpit of UJ-3, and gives the Inbox tab its history and badge.

## Requirements

1. **Sessions by host, by attention** (R3)
   **Given** several paired hosts with sessions in mixed statuses
   **When** the owner opens Sessions on the iPhone or the iPad sidebar
   **Then** sessions are grouped by host and sorted by attention with the shared display status of story 1, and rows that need the owner have a Review button that opens the approval card.

2. **Row actions without blind decisions** (R3)
   **Given** a session row on iOS
   **When** the owner swipes it or opens its context menu
   **Then** the swipe offers only Detach and Copy last output, never Approve or Deny; the context menu offers Open in new window (iPad) and Copy cwd.

3. **Inbox tab** (R3)
   **Given** pending and resolved approvals
   **When** the owner opens Inbox
   **Then** pending approvals come first, then 24 h of greyed history with who answered where, the tab badge counts pending only, and with nothing pending it shows "Nothing needs you." above any history.

4. **iPad sidebar and banner** (R3)
   **Given** an iPad at regular width
   **When** the app opens
   **Then** the sidebar shows Inbox with its count, then sessions by host, then Settings, and the selected session's terminal shows a banner for its pending approval
   **And** ⌘I opens the Inbox and ⌘⇧A the oldest pending approval.

5. **Offline hosts stay honest** (R3)
   **Given** a host that went offline
   **When** the owner looks at the cockpit
   **Then** its rows are greyed with their last known status, its header shows `moon.zzz` and "Last seen {age}", and while reconnecting the header shows "Updated {age}".

6. **Accessible rows** (R3)
   **Given** VoiceOver or accessibility text sizes
   **When** the owner uses the list
   **Then** each row is one element reading "{agent}, {project} on {host}, {status}, {elapsed}" with the custom actions Open, Review approval and Copy last output, and at accessibility sizes rows stack the badge above the title.

## Boundaries

- Out: the terminal and the split-view shell (epic-ios-live-terminal); the approval card itself and its states (epic-agent-approvals-push story 3).
- Must not change: the swipe and decision bans of EXPERIENCE.md#interaction-primitives.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-multi-agent-cockpit/epic-multi-agent-cockpit.md, section Requirements (R3)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-12)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#information-architecture
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#component-patterns
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#agent-and-session-status-vocabulary
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#empty-and-error-states
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#accessibility-floor
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#key-flows

## Notes

- Verify: `swift test --package-path Packages/TetherClient` (multi-host cache) and `swift test --package-path Packages/TetherUI`; `xcodegen generate`, then `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build`, then the iOS tests on a concrete iPad simulator (iOS 27.2) picked from `xcrun simctl list devices available`; then five test sessions by hand on the iPad simulator.
- Every `xcodebuild` check waits on SwiftTerm's build-tool plugin being trusted once in Xcode (story 1.1 is blocked on it).
- Risk medium: the surface OKR-6 is timed on.
- From story 1: the iOS list (RemoteHostLink) still sorts with HostMenuModel.ordered (live first, newest first); switch it to SessionStatus.of and CockpitLists.arrange in TetherUI/Host/SessionStatus.swift, which the Mac cockpit uses, and drop HostMenuModel.ordered.
