---
title: 'The iPhone Duo folds and unfolds without losing the session and uses its hinge'
type: feature
ticket: '7'
created: '2026-12-02'
status: built
baseline_revision: 'f38c8149db684fdfc65940ecee7ff918a1396e71'
route: full
route_source: pinned
risk: medium
review: quick
review_source: pinned
lenses_ran: [quick-inline]
review_loop_iteration: 0
followup_review_recommended: true
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-ios-live-terminal/tickets/story-the-iphone-duo-folds-and-unfolds-without-losing-the-session-a.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md'
warnings: [oversized]
deferred: []
---

<intent-contract>

## Intent

**Problem:** On iPhone Duo a fold moves the app between a compact outer display and a large inner one, and the hinge
can be half open; the app has no layout for the inner display beyond the size class, no tabletop posture, and a
fold's burst of view-size changes would send one `Resize` per step.

**Approach:** Extend story 2.6's size-class policy into a pure `layout(width:hinge:fold:)` (TetherUI) that adds a
tabletop flag; read the hinge with `UIHingeInteraction` behind `#available(iOS 27.1, *)`; keep the per-window
terminal across every layout change (2.6); debounce the terminal's view-size sends on iOS so one `Resize` follows a
settled transition.

## Boundaries & Constraints

**Always:** AD-8 unchanged (a non-owner never sends its size; a keystroke still claims at once, cancelling a pending
settle); AD-15; non-Duo devices and iOS 27.0 keep the normal layout; Reduce Motion disables the layout animation;
the 2.6 split view and iPhone stack unchanged; the Mac's resize timing unchanged (debounce is opt-in, iOS only).

**Never:** pixel-size rules (layout comes from size class + hinge + window shape); approvals/Inbox; claiming real
fold behaviour from the simulator (no scriptable fold: no simctl hinge/display operation, powering the outer
display off leaves the inner one dark), so outer/inner/tabletop shots are DEBUG-override driven and real folding is
hitl.

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|----------|--------------|---------------------------|----------------|
| Outer display | compact, hinge closed | stack, no tabletop | — |
| Inner display | regular, fully open | split, no tabletop | — |
| Tabletop | partiallyOpen, fold horizontal, angle 90° | tabletop (terminal top half, keyboard area bottom) | — |
| Book posture | partiallyOpen, fold vertical | normal layout | — |
| Near flat / near shut | partiallyOpen, angle 170° or 10° | normal layout | — |
| No hinge | reading nil / unknown status / iOS 27.0 | normal layout | — |
| Fold burst | 3 view resizes 60 ms apart, owner | one `Resize` with the final size after the settle | — |
| Non-owner burst | not owner | no `Resize` | — |
| Keystroke mid-settle | owner types during settle | `Resize` (fitting) then input at once; pending settle dropped (no duplicate) | — |

</intent-contract>

## Code Map

- `Packages/TetherUI/Sources/TetherUI/Layout/AdaptiveLayout.swift` -- 2.6 `ShellLayoutPolicy.shell(width:)`; extend with hinge types and `layout(width:hinge:fold:)`.
- `Packages/TetherUI/Sources/TetherUI/Terminal/TerminalSessionModel.swift` -- `viewResized` (~586), `claimSize`, `close`; add opt-in `resizeSettle`.
- `Packages/TetherUI/Tests/TetherUITests/SizeOwnershipModelTests.swift` -- `FakeSurface`/`FakeTerminalControl` to reuse.
- `Apps/TetheriOS/AdaptiveShell.swift`, `WindowNavigation.swift` -- the 2.6 shell and per-window state (terminal kept across swaps).
- `Apps/TetheriOS/TerminalScreen.swift` -- terminal canvas; tabletop placement goes here.
- `Apps/TetheriOS/RootView.swift` -- `DebugWindow` (state/command files, `width` override) extended with `hinge`/`fold`/`wait`.
- `Apps/TetheriOS/AppModel.swift` -- `resignedActive` 0.5 s inactive grace.

## Tasks & Acceptance

**Execution:**
- [x] `Packages/TetherUI/Sources/TetherUI/Layout/AdaptiveLayout.swift` -- `HingeStatus`, `HingeReading`, `FoldAxis`, `WindowLayout`, `layout(width:hinge:fold:)`.
- [x] `Packages/TetherUI/Sources/TetherUI/Terminal/TerminalSessionModel.swift` -- `resizeSettle: Duration?` trailing debounce of view resizes (owner only), cancelled by a claim or close.
- [x] `Packages/TetherUI/Tests/TetherUITests/{AdaptiveLayoutTests,ResizeSettleTests}.swift` -- matrix rows.
- [x] `Apps/TetheriOS/HingeObserver.swift` -- `UIHingeInteraction` → `HingeReading?` (gated 27.1).
- [x] `Apps/TetheriOS/{AdaptiveShell,WindowNavigation,TerminalScreen,AppModel,RootView}.swift` -- window layout from policy (fold axis from window shape), tabletop placement, Reduce Motion, settle on iOS terminals, longer inactive grace right after a hinge/display change, DEBUG hinge/fold overrides.
- [x] `Scripts/e2e-ios-duo.sh` -- iPhone Duo (27.1) e2e: session byte-exact, one SIGWINCH per transition, no re-attach, screenshots `docs/screenshots/ios-duo-{1-outer,2-inner-split,3-tabletop}.png`.
- [x] `_bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md` -- "iPhone Duo" section.

**Acceptance Criteria:**
- Given a session open and owned on the Duo simulator, when the display switches outer → inner (a burst) and back, and the hinge goes tabletop → fully open, then each transition puts exactly one new size on the PTY, the terminal object and the link stay the same, and the transcript continues byte-exact with no replay.
- Given the inner layout, the tabletop posture and the outer layout, when screenshotted, then the shots show split, terminal above the fold with the keyboard area below, and the stack.
- Given a non-Duo simulator, when the existing e2e scripts run, then they still print `e2e: OK`.

## Implementation Notes

- TetherUI: `HingeStatus`/`HingeReading`/`FoldAxis`/`WindowLayout` and `ShellLayoutPolicy.layout(width:hinge:fold:)`
  (tabletop = partially open, fold horizontal, angle 15°–165° when known); `TerminalSessionModel.resizeSettle`
  (trailing debounce of view resizes, owner only; a keystroke with a size still settling claims at once and drops it).
- App: `HingeObserver` (`UIHingeInteraction`, `#available(iOS 27.1, *)`), `AdaptiveShell` computes the window layout
  (fold axis from the whole window's shape, keyboard included), `TabletopLayout` (terminal above the fold, 2×12 pt
  clear band, keyboard area below, keyboard safe area ignored), Reduce Motion drops the layout animation; iOS
  terminals settle 300 ms; `AppModel` stretches the inactive close grace to 3 s for 2 s after a layout/hinge change.
- Surprise 1: in a quick burst of layout swaps an earlier canvas can come back while a later one holds the terminal
  view; the 2.6 "attach only when orphaned" rule then left the visible canvas empty. Replaced by `CanvasPlacement`
  (the view lives in the newest on-screen canvas; containers report window moves).
- Surprise 2: moving the terminal view resigned first responder, so the keyboard slid out and back and the PTY got
  two sizes; the placement now hands first responder back in the same turn.
- Surprise 3: a forced SwiftUI size class does not reach `NavigationSplitView`'s UIKit collapse; the DEBUG `width`
  override sets the root controller's `traitOverrides.horizontalSizeClass` (as a display change does).
- Surprise 5: on the simulator the forced unfold does not always change the grid (the forced split keeps the
  width; whether the keyboard stays decides the rows), so the e2e asserts one SIGWINCH when the grid changed and
  none when it did not — never one per step of the burst. Every recorded run changed it (52x19 → 52x37).
- Surprise 4: the Duo has two displays and `simctl io screenshot` may default to the dark inner one; the e2e picks
  the 1398-wide display.
- On the simulator's outer-sized screen the forced split shows the sidebar over the terminal (the inner display is
  wider); the screenshot is override-driven, as is the tabletop one.

## Plan Change Log

## Review Triage Log

### 2026-12-02 — Review pass
- verdicts: 3 findings — high 0, medium 2, low 0, false 1, maybe-false 0
- findings:
  - `[medium]` `[patch]` The fold axis came from the GeometryReader size, which shrinks with the keyboard: a portrait window with the keyboard up read as landscape and a half-open hinge would flip to tabletop — the axis now uses the whole window (size + safe-area insets).
  - `[medium]` `[patch]` (found by the e2e) a burst of swaps left the terminal view in a canvas no longer on screen, and the move dropped the keyboard (two PTY sizes) — `CanvasPlacement` + first-responder hand-back.
  - `[false]` `[reject]` "the settle can send a size after the client lost ownership" — the settle task re-checks `isSizeOwner` before sending.

## Design Notes

- Plan checkpoint approved under the caller's delegated authority (consistent with the spine, EXPERIENCE.md and
  AD-8). Route pinned full; implemented in the main session without subagents (caller rule); quick review inline.
- Debounce is a trailing settle on view resizes, opt-in per terminal (iOS sets 300 ms). A transition-window API was
  considered (advisor), but the first resize of a fold can arrive before any hinge or size-class signal, so a window
  opened by those signals would let it through; the trailing settle needs no signal.
- UIKit gives no fold geometry. Assumption (book-style inner display): the fold is horizontal when the window is
  landscape. The policy takes the axis as input so a real-device check can flip the rule.
- A fold may pass the scene through `inactive`; the 0.5 s close grace is stretched to 3 s for 2 s after a hinge or
  layout change. Not observable in the simulator: hitl.

## Verification

**Commands:**
- `swift test --package-path Packages/{TetherCore,TetherHost,TetherClient,TetherUI}` -- all pass
- gates + `Scripts/tests/run-gate-tests.sh` -- pass
- `xcodegen generate && xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build`; `Scripts/test-ios.sh`; TetherMac test -- pass
- `TETHER_IOS_RUNTIME=27.1 TETHER_IOS_DEVICE='iPhone Duo' Scripts/e2e-ios-duo.sh --shots …` and the six other iOS e2e -- `e2e: OK`

## Auto Run Result

Status: built

- Summary: iPhone Duo support. Pure window-layout policy (size class + hinge status/angle + fold axis → stack / split /
  tabletop), `UIHingeInteraction` reader gated on iOS 27.1, tabletop layout (terminal above the fold, keyboard area
  below), Reduce Motion, iOS resize settle (one `Resize` after a burst; AD-8 unchanged), terminal view kept in the
  newest on-screen canvas with the keyboard, longer inactive grace right after a fold, EXPERIENCE.md "iPhone Duo".
- Files: `Packages/TetherUI/Sources/TetherUI/Layout/AdaptiveLayout.swift`, `.../Terminal/TerminalSessionModel.swift`,
  tests `AdaptiveLayoutTests.swift` (HingeLayoutTests) + `ResizeSettleTests.swift`; `Apps/TetheriOS/HingeObserver.swift`
  (new), `AdaptiveShell/WindowNavigation/TerminalScreen/AppModel/RootView.swift`; `Scripts/e2e-ios-duo.sh`;
  `docs/screenshots/ios-duo-{1-outer,2-inner-split,3-tabletop}.png`; `EXPERIENCE.md`.
- Review: 2 patches (medium: fold axis vs keyboard; canvas placement + first responder), 1 rejected (false).
  Follow-up review recommended: true — the canvas placement and first-responder hand-back are new UIKit plumbing
  proven only by the simulator e2es; a real-device fold should confirm them.
- Verification: `swift test` TetherCore 117, TetherHost 178, TetherClient 33, TetherUI 112 — pass (one pre-existing
  100 ms timing test flaked once at load ~800 and passed on rerun); gates + self-test 25/25; `xcodegen generate`;
  TetheriOS sim build; `Scripts/test-ios.sh` TEST SUCCEEDED; TetherMac test TEST SUCCEEDED (16); e2e duo (iPhone Duo,
  iOS 27.1) OK — unfold, tabletop, flat, fold each one SIGWINCH, same terminal, link live, no resume logged,
  transcript continuous; ipad, pairing, terminal, resume, clipboard, size — all `e2e: OK`. Screenshots looked at.
- Residual risks (hitl): real fold/unfold (display switch, `inactive` passage, hinge angle updates), the book-style
  fold-axis assumption, and the split view on the real inner display are unverified on hardware; the simulator
  screenshots are DEBUG-override driven (forced split on the outer-sized screen shows the sidebar over the terminal).

