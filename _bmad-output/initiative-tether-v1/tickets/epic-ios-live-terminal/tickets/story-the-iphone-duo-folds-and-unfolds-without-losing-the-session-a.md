---
id: 7
type: story
title: "The iPhone Duo folds and unfolds without losing the session and uses its hinge"
parent: epic-ios-live-terminal
covers: [R6]
after: [6]
refined: true
hitl: true
risk: medium
---

# The iPhone Duo folds and unfolds without losing the session and uses its hinge

## Description

Owner request 2026-12-04. iPhone Duo is Apple's foldable iPhone: a 5.4" outer display (1398×2034 @460 ppi) and a
7.6" inner folding display (1878×2670 @430 ppi). Folding moves the app between the two displays; the app must keep
its session through it, give the inner display the iPad split layout of story 6 when its size class allows, and use
the hinge (UIKit iOS 27.1 `UIHinge` / `UIHingeInteraction`) for a tabletop posture.

## Requirements

1. **Fold and unfold keep the session** (R6, AD-8)
   **Given** a session open in the terminal
   **When** the owner folds or unfolds the device (outer ↔ inner display)
   **Then** the connection is neither dropped nor dialled again, the scrollback position and the input queue are kept,
   and the terminal sends one `Resize` once the transition settles (debounced), only while this client owns the size
   (AD-8 unchanged unless the owner types).

2. **Inner display uses the split layout** (R6)
   **Given** the inner display
   **When** its size class is regular width
   **Then** the story 6 split view shows (sessions sidebar + terminal); the outer display shows the iPhone layout.

3. **Tabletop posture** (R6)
   **Given** the hinge partially open with the device held laptop-style (fold horizontal)
   **When** a terminal is open
   **Then** the terminal takes the top half above the hinge and the accessory bar / keyboard area the bottom half,
   nothing is drawn across the fold, the normal layout returns when the hinge is fully open or closed, and the
   transition respects Reduce Motion.

4. **Every other device is unchanged** (R6)
   **Given** a device without a hinge (no hinge, or an unknown status) or iOS 27.0 without the API
   **When** the app runs
   **Then** it uses the normal layout.

## Boundaries

- Out: approvals, the Inbox and the iPad approval banner (as in story 6).
- Must not change: AD-8 size ownership, the iPhone stack, the iPad split view and the terminal behaviour of stories 2 to 6.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-ios-live-terminal/epic-ios-live-terminal.md, section Requirements (R6)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#iphone-duo
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#ipad-regular-width
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-8)
- sdk — iPhoneSimulator27.1.sdk UIKit headers `UIHinge.h`, `UIHingeInteraction.h`

## Notes

- Verify: `swift test --package-path Packages/TetherUI` passes the layout-policy (size class + hinge status/angle +
  fold axis → layout) and resize-debounce tests; `Scripts/e2e-ios-duo.sh` on the `iPhone Duo` simulator (iOS 27.1
  runtime) against a smoke tetherd keeps the session byte-exact across display and hinge changes with one `Resize`
  per transition, and writes `docs/screenshots/ios-duo-*.png` (outer, inner split, tabletop).
- The simulator has no scriptable fold (no `simctl` hinge or display-switch operation; powering the outer display
  off leaves the inner one dark), so the e2e drives a DEBUG-only display and hinge override. Real folding, the hinge
  angle and the tabletop posture are checked by a person on a real iPhone Duo (hitl).
- Deployment target iOS 27: the hinge API is gated with `if #available(iOS 27.1, *)`.
- Assumption: the inner display folds like a book (fold vertical in portrait), so laptop-style means the window is
  landscape; the layout policy takes the fold axis as an input so a real-device check can correct it.
