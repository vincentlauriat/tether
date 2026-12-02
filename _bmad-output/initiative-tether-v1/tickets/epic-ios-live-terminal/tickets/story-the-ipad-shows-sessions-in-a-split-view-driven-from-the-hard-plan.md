---
title: 'The iPad shows sessions in a split view driven from the hardware keyboard'
type: feature
ticket: '6'
created: '2026-12-02'
status: built
baseline_revision: '4edf3c615c57e5b122b624360b40437a219e0b02'
route: full
route_source: pinned
risk: low
review: quick
review_source: pinned
lenses_ran: [quick-inline]
review_loop_iteration: 0
followup_review_recommended: false
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-ios-live-terminal/tickets/story-the-ipad-shows-sessions-in-a-split-view-driven-from-the-hard.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md'
warnings: [oversized]
deferred: []
---

<intent-contract>

## Intent

**Problem:** On iPad the app is the iPhone tab-and-stack shell: no sidebar, no hardware-keyboard shortcuts, one
selection shared by every window, and the terminal is torn down (Detach, cache wiped) whenever the layout changes.

**Approach:** One reusable, size-class-driven shell: regular width shows a `NavigationSplitView` (sessions grouped by
host + Settings in the sidebar, the selected terminal as detail), compact width the existing iPhone stack. Each
window owns its navigation and its open terminal above that switch, so a layout swap only re-parents the terminal
view. App shortcuts are SwiftUI `Commands` routed to the focused window.

## Boundaries & Constraints

**Always:** AD-15 (only `SwiftTermSurface.swift` imports SwiftTerm); AD-8 size rules untouched; every non-shortcut
key still reaches the terminal (SwiftTerm skips ⌘ chords, so `UIKeyCommand`s win); system modifier remaps are
applied by iPadOS before the app and need no code; the iPhone stack and stories 2.2–2.5 behaviour unchanged; the
existing DEBUG seeding (`DebugTerminal`, relaunch restore) keeps working.

**Never:** ⌘I, the Inbox and the iPad approval banner (story Boundaries; epic-multi-agent-cockpit story 3). The
caller asked for an ⌘⇧A placeholder: it is listed, disabled, and does nothing until E03/E04 add approvals. No
iPhone Duo / hinge work (story 2.7).

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|----------|--------------|---------------------------|----------------|
| Regular width | iPad full screen | Split: sidebar (hosts → sessions, Settings), detail terminal or "Select a session" | — |
| Compact width | Slide Over / narrow split / iPhone | Existing tab + stack | — |
| Swap with a terminal open | regular ↔ compact | Same terminal object, no Detach/Attach, cache kept | — |
| ⌘n | 9 sessions listed, n ≤ count | Session n in sidebar order opens | n > count: nothing |
| ⌘[ / ⌘] | current = first / last | Previous / next, wrapping | no current: ⌘] first, ⌘[ last |
| ⌘+ ⌘− ⌘0 | terminal open | Font ±1 pt / reset, clamped, saved for the device | no terminal: disabled |
| ⌘K / ⌘. | terminal open | Local clear only / sends ESC (0x1B) | no terminal: disabled |
| ⌘⇧A | any | Listed, disabled (placeholder) | — |
| Option-as-Meta | Settings → Terminal, default on | Applied to every open and new terminal | — |
| Two windows | Stage Manager | Each keeps its own selection; one window backgrounded does not close links while another is active | — |

</intent-contract>

## Code Map

- `Apps/TetheriOS/TetheriOSApp.swift` -- scene; gets `.commands`, the app-level `scenePhase` handling (moved from RootView).
- `Apps/TetheriOS/RootView.swift` -- `MainTabs` (compact shell), `DebugTerminal` seeding via `app.sessionsPath`.
- `Apps/TetheriOS/AppModel.swift` -- `sessionsPath` (shared today), `restoreTerminal`, `terminalClosed`.
- `Apps/TetheriOS/SessionsView.swift` -- stack list, `HostSection`, `SessionRoute`, `SettingsView`.
- `Apps/TetheriOS/TerminalScreen.swift` -- `@State TerminalScreenState`, `onDisappear` closes; `TerminalCanvas.attach` re-parents.
- `Packages/TetherUI/Sources/TetherUI/Terminal/TerminalSurface.swift` -- `clearLocalView`, `fontSize`, `optionAsMeta`, `send(key: .escape)` already exist.
- `Packages/TetherUI/Sources/TetherUI/Terminal/TerminalTheme.swift` -- `TerminalFontSize.bigger/smaller/phoneDefault`.
- `project.yml` -- TetheriOS info properties (multi-scene key).

## Tasks & Acceptance

**Execution:**
- [x] `Packages/TetherUI/Sources/TetherUI/Layout/AdaptiveLayout.swift` -- pure `ShellLayout` policy (size class → stack/split, extensible for 2.7) and `SessionOrder` (⌘n, ⌘[ ⌘] targets) -- testable with `swift test`.
- [x] `Packages/TetherUI/Tests/TetherUITests/AdaptiveLayoutTests.swift` -- matrix rows for policy and order.
- [x] `Packages/TetherUI/Sources/TetherUI/Terminal/TerminalInput.swift` -- `TerminalOptionAsMetaPreference` (default on).
- [x] `Apps/TetheriOS/WindowNavigation.swift` -- per-window path/settings selection, owns the open `TerminalScreenState`, closes it only when the route leaves; shortcut actions.
- [x] `Apps/TetheriOS/AdaptiveShell.swift` -- size-class shell (`SplitSessionsView` + `MainTabs`), `TetherCommands`, focused value.
- [x] `Apps/TetheriOS/{RootView,AppModel,SessionsView,TerminalScreen,TetheriOSApp}.swift` -- wire window state, one-shot open request seed, Settings → Terminal toggle, app-level scene phase.
- [x] `project.yml` -- `UIApplicationSceneManifest.UIApplicationSupportsMultipleScenes: true`.
- [x] `Scripts/e2e-ios-ipad.sh` -- iPad simulator e2e: split screenshot, shortcut actions through a DEBUG command file, layout swap keeps the terminal.

**Acceptance Criteria:**
- Given an iPad simulator at regular width with a paired smoke host, when the app opens, then the sidebar lists the host's sessions and Settings, and selecting a session shows its live terminal as detail (screenshot `docs/screenshots/ios-ipad-1-split.png`).
- Given a terminal open, when the ⌘1 / ⌘] / ⌘[ / ⌘+ / ⌘− / ⌘0 / ⌘K / ⌘. actions run, then the selection, font, local view and the PTY (ESC byte) change as the matrix states.
- Given two windows, when each selects a different session, then each keeps its own.
- Given the app, when built and its tests run, then all existing iOS e2e scripts still print `e2e: OK`.

## Implementation Notes

- Window state: `WindowNavigation` (per window, `@State` in `RootView`) owns the path and the open
  `TerminalScreenState`; `TerminalScreen` no longer closes on disappear. `TerminalCanvas.updateUIView` attaches only
  an orphaned view, so the outgoing canvas never takes the terminal back during a swap. `app.sessionsPath` became the
  one-shot `app.openRequest` (relaunch restore, DEBUG terminal script).
- Scene phase moved to the App (aggregate across windows); `UIApplicationSupportsMultipleScenes` added.
- Shortcuts: `TetherCommands` (`CommandMenu` Session / Terminal) on `@FocusedValue(\.tetherWindow)`; ⌘⇧A listed,
  disabled. Option-as-Meta: `TerminalOptionAsMetaPreference` + Settings → Terminal toggle via `app.optionAsMeta`.
- `DebugWindow` (DEBUG only): per-window state file and command file; `width compact|regular|auto` override; `new-window`.
- Surprise: the host lists sessions newest first, so the e2e reads the sidebar order from the app instead of assuming it.
- One run of the second-window step saw window 2 not live within 20 s; the next two full runs passed (both windows
  live). Not reproduced; noted as residual risk.

## Plan Change Log

## Review Triage Log

### 2026-12-02 — Review pass
- verdicts: 2 findings — high 0, medium 1, low 0, false 1, maybe-false 0
- findings:
  - `[medium]` `[patch]` A window closed in Stage Manager released its `WindowNavigation` without closing its terminal, leaving the session attached in the link — added `isolated deinit { screen?.close() }`.
  - `[false]` `[reject]` "Back no longer clears the relaunch cache" — the path pop runs `syncScreen`, which closes the screen and calls `onTerminalClosed` → `app.terminalClosed()`.

## Design Notes

- Plan checkpoint approved by the caller's delegated authority (consistent with the arch spine, EXPERIENCE.md iPad
  section and AD-8). Route pinned to full by the caller; implemented in the main session, no subagents (caller rule
  overrides the workflow's subagent mandate; quick review done inline).
- Branch `feat/e01-host-daemon` already carries E02 2.1–2.5; continuing there per the caller.
- `app.sessionsPath` becomes a one-shot `openRequest` consumed by the first window that sees it.
- Shortcuts are `Commands` (they appear in the ⌘-hold overlay) acting on `@FocusedValue` window navigation; ⌘C/⌘V
  stay with the responder chain (SwiftTerm copy, the surface's paste override).
- Real hardware-key presses cannot be scripted on a headless simulator (no Simulator.app); the e2e drives the same
  action functions through a DEBUG file. Key routing itself is covered by SwiftTerm skipping ⌘ chords.

## Verification

**Commands:**
- `swift test --package-path Packages/{TetherCore,TetherHost,TetherClient,TetherUI}` -- all pass
- `Scripts/check-boundaries.sh && Scripts/check-licenses.sh && Scripts/check-telemetry.sh` (+ self-tests) -- pass
- `xcodegen generate && xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build` -- succeeds
- `Scripts/test-ios.sh` and `xcodebuild -scheme TetherMac -destination 'platform=macOS' test` -- pass
- `Scripts/e2e-ios-{pairing,terminal,resume,clipboard,size,ipad}.sh --shots …` -- each `e2e: OK`

## Auto Run Result

Status: built

- Summary: size-class-driven `AdaptiveShell` (split view at regular width, iPhone stack otherwise) with per-window
  navigation that owns the terminal across layout swaps; hardware-keyboard `Commands` (⌘1–9, ⌘[ ⌘], ⌘+ ⌘− ⌘0, ⌘K,
  ⌘., ⌘⇧A placeholder disabled); Option-as-Meta setting; multi-window support; app-level scene phase.
- Files: `Packages/TetherUI/Sources/TetherUI/Layout/AdaptiveLayout.swift` (policy, session order),
  `.../Terminal/TerminalInput.swift` (Option-as-Meta preference), `Apps/TetheriOS/{WindowNavigation,AdaptiveShell}.swift`
  (new), `RootView/AppModel/SessionsView/TerminalScreen/TetheriOSApp.swift`, `project.yml` + `Info.plist`,
  `Scripts/e2e-ios-ipad.sh`, `docs/screenshots/ios-ipad-{1-split,2-compact,3-second-window}.png`.
- Review: 1 patch (medium, window-close deinit), 1 rejected (false). Follow-up review recommended: false (one medium patched).
- Verification: `swift test` TetherCore 117, TetherHost 178, TetherClient 33, TetherUI 104 — pass; boundaries,
  licences, telemetry gates + self-test 25/25 pass; `xcodegen generate`; TetheriOS sim build succeeded;
  `Scripts/test-ios.sh` TEST SUCCEEDED; TetherMac test TEST SUCCEEDED (16 tests); e2e pairing, terminal, resume,
  clipboard, size, ipad — all `e2e: OK`. Screenshots looked at (split with sidebar, compact stack, second window).
- Residual risks: real hardware-key routing (UIKeyCommand vs SwiftTerm) and the ⌘-hold overlay checked only by
  design, not by a pressed key (headless simulator); the second-window live flake seen once.

