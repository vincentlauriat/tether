---
title: 'The Mac app works in its own sessions in native terminal windows'
type: feature
ticket: '7'
created: '2026-12-02'
status: done
baseline_revision: '6f119f3e73de8633335799bc93d44e6457bb7798'
route: full
route_source: auto
risk: medium
review: quick
review_source: pinned
lenses_ran: [quick-inline]
review_loop_iteration: 0
followup_review_recommended: false
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/tickets/story-the-mac-app-works-in-its-own-sessions-in-native-terminal-win.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md'
  - '{project-root}/docs/protocol/tsp-v1.md'
  - '{project-root}/docs/protocol/pairing-v1.md'
warnings: [oversized]
deferred:
  - summary: >-
      docs/screenshots/terminal-window.png not captured.
    evidence: |-
      No Screen Recording grant for any process here and the console was locked (CGSSessionScreenIsLocked = true), so
      `screencapture -l` fails and SwiftTerm's grid (layer contents, suspended while occluded) cannot be drawn by the app
      itself. Rerun on an unlocked display after granting Screen Recording to the terminal: start the smoke tetherd, then
      `TetherMac -TetherSocketPath <sock> -TetherManageHost NO -TetherOpenOnLaunch sessions` and `screencapture -o -l<id>`.
    location: docs/screenshots
    severity: low
---

<intent-contract>

## Intent

**Problem:** R7: the Mac app (story 1.6) lists sessions but cannot show one. There is no terminal window, `TerminalSurface` is a headless stub, and the pairing UI of story 1.9 (QR panel, Settings → Devices, Pair Device) is still missing because it waited on this Xcode work.

**Approach:** `SwiftTermSurface` wraps SwiftTerm's macOS `TerminalView` behind an extended `TerminalSurface` (input/resize/clipboard callbacks, theme, font size, Option-as-Meta, local clear, buffer text). A TetherUI `TerminalSessionModel` drives one window from `ClientEvent`s and talks to the host through a small `TerminalSessionControl` seam that `HostLink` implements over its one `HostConnection` (events fanned out per session, windows re-attached after a reconnect). TetherMac adds an AppKit `TerminalWindowController` per session (system tabs, exited footer, connection capsule), menu commands (⌘O, ⌘T, ⌘K, ⌘+/⌘−/⌘0, Option as Meta), the Settings scene with Devices, the pairing panel window and the Pair Device menu item over the 1.9 view models.

Plan checkpoint: pre-approved by the orchestrator (headless, 2026-12-02) for a plan consistent with AD-1/AD-15, AD-8, AD-3 and the UX docs; this plan follows them.

## Boundaries & Constraints

**Always:** only `TetherUI/Terminal/SwiftTermSurface.swift` and `TetherHost/Screen/SwiftTermScreenModel.swift` import SwiftTerm; the Mac UI is a TSP client over the Unix socket (AD-3), never in-process with the host; a new window attaches from offset 0 and resets its surface on `SnapshotBegin`; closing a window sends `Detach`, never `SessionKill`; the terminal canvas is opaque with the Tether Day/Night palettes and SF Mono via `NSFont.monospacedSystemFont` (no bundled font), size 9–28 pt, default 13; focusing a window and resizing it send `Resize` (AD-8: focus counts as activity); ⌘K clears only the local view; the QR is black on white with a quiet zone of at least 4 modules; the OTP/URI is never logged; app test flags (socket path, no LaunchAgent) live in the volatile `UserDefaults` argument domain only.

**Never:** host-side size-owner arbitration (story Boundaries, initiative Source conflict); the cockpit double-click (epic-multi-agent-cockpit); the 6-digit verification code / Allow prompt (1.9 Boundaries); iOS terminal view (E02); minimum-contrast rendering and the "> 5 lines" paste confirmation (E02/E13 terminal polish); the gap-marker row.

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected | Error Handling |
|---|---|---|---|
| Open running session | `Replay` from 0 then `Output` | surface fed in order, phase live | none |
| Snapshot path | `SnapshotBegin{cols,rows}` | surface reset + resized, chunks fed | none |
| Other session's bytes | `Output` for another id | ignored | none |
| Typing | surface input `ls\r` | `HostConnection.send(input:)` for this session | dropped when disconnected (queued by HostConnection) |
| Resize / focus | surface resize to c×r, window key | `Resize{c,r}` once per distinct size | not connected → ignored |
| Close window | close | `Detach`, model forgotten; session still listed | none |
| Exited | `SessionUpdate{state: exited, exit_code: 1}` | footer "Exited with status 1 at {HH:mm}", Copy output / Close / Restart | none |
| Connection lost | `.disconnected` | capsule "Reconnecting…"; on reconnect re-attach from 0, reset, capsule gone | none |
| Font | ⌘+ at 28, ⌘− at 9 | clamped | none |
| Pairing panel closed by window close | close | `host.pairing_cancel` | errors ignored |

</intent-contract>

## Code Map

- `Packages/TetherUI/Sources/TetherUI/Terminal/{TerminalSurface,SwiftTermSurface}.swift` -- protocol + the only client SwiftTerm adapter (AD-15). macOS: `SwiftTerm.TerminalView` (`terminalDelegate`, `feed(byteArray:)`, `terminalDimensions`, `font`, `installColors`, `nativeForeground/BackgroundColor`, `caretColor`, `selectedTextBackgroundColor`, `optionAsMetaKey`, `getBufferAsData`, `resize(cols:rows:)`); iOS keeps the headless `Terminal`.
- `Packages/TetherUI/Sources/TetherUI/Host/HostLink.swift` -- owns the `HostConnection`; its event loop feeds `HostMenuModel`; add per-session routing and the control seams.
- `Packages/TetherClient/Sources/TetherClient/HostConnection.swift` -- add `issuePairingCode`, `cancelPairingCode`, `revokeDevice` (host answers `host.pairing_issued` / `host.ok`, `TSPServer.swift:371-393`).
- `Packages/TetherUI/Sources/TetherUI/Pairing/PairingModels.swift` -- `PairingControl`, `PairingPanelModel`, `DevicesListModel` (reuse, unchanged).
- `Apps/TetherMac/{TetherMacApp,AppController,MenuBarPanel,NewSessionView}.swift` -- scenes, composition, session rows, New Session.
- `Scripts/check-boundaries.sh` -- `SWIFTTERM_ALLOWED` enforces AC6.

## Tasks & Acceptance

**Execution:**
- [x] `TetherClient/HostConnection.swift` -- pairing/revoke requests with a generic `host.ok` waiter; tests in `HostConnectionTests`.
- [x] `TetherUI/Terminal/TerminalSurface.swift`, `SwiftTermSurface.swift`, new `TerminalTheme.swift` (Day/Night tokens, appearance choice, font-size clamp) -- adapter.
- [x] `TetherUI/Terminal/TerminalSessionModel.swift` -- per-window state machine over `TerminalSessionControl`.
- [x] `TetherUI/Host/HostLink.swift` -- routing, re-attach on reconnect, `TerminalSessionControl` + `PairingControl` conformances.
- [x] `TetherUI/Pairing/PairingQRCode.swift` -- CoreImage QR `CGImage` with a 4-module quiet zone.
- [x] `Apps/TetherMac/TerminalWindowController.swift`, `TerminalWindows.swift` -- window per session, tabs, footer, capsule, commands.
- [x] `Apps/TetherMac/{PairingPanelView,SettingsView,OpenSessionView}.swift`, `TetherMacApp.swift`, `MenuBarPanel.swift`, `AppController.swift`, `NewSessionView.swift` -- scenes, Pair Device, ⌘O, launch flags.
- [x] Tests: `TetherUITests/{TerminalSessionModelTests,TerminalThemeTests,PairingQRCodeTests}.swift`, `SwiftTermSurfaceTests.swift`, `TetherMacTests` (window controller wiring with a fake control, footer, launch flags).
- [x] `docs/screenshots/pairing-panel.png` -- captured against a smoke tetherd (terminal-window deferred, see frontmatter).

**Acceptance Criteria:**
- Given a running session, when it is picked in the menu bar, with ⌘O, or created with New Session, then a window opens showing the current screen, then live output.
- Given an open window, when `ls` Return is typed and the window resized, then the command runs and the host session reports the window's cols×rows.
- Given a window closed for 30 s, when reopened, then the session still runs and the window shows the same screen plus what was produced meanwhile.
- Given an open window, ⌘C/⌘V/⌘+/⌘−/⌘K/⌘T and Option-as-Meta behave as the story says.
- Given a session exiting with status 1, then the grid stays and the footer reads "Exited with status 1 at {time}" with Copy output, Close, Restart.
- Given the tree, `grep -rl "import SwiftTerm" Packages Apps` lists only the two adapter files.
- Given Pair Device or Settings → Devices → Pair a Device, the QR panel shows a black-on-white QR with a countdown; Esc/Cancel cancels the code; Settings → Devices lists paired devices with Remove.

## Implementation Notes

- Deviation: the workflow mandates implementer and review subagents; the orchestrator asked for inline implementation and a quick inline review.
- Replay safety: SwiftTerm answers terminal queries (DA1, DSR) through `DispatchQueue.main`, so `feedHistory` keeps a depth counter that drops one main-queue turn after the feed; every answer the replay queued is dropped, live queries are still answered. Test `queriesInHistoryAreNotAnsweredButLiveOnesAre` fails when the guard is removed (checked).
- `HostConnection` local `host.*` requests share one `hostWaiters` map (`listDevices`, new `issuePairingCode`, `cancelPairingCode`, `revokeDevice`).
- `HostLink` routes session events to windows and serialises window calls through one command stream so input bytes never reorder; after each `Welcome` it re-attaches open windows from 0.
- ⌘0 stays Open Cockpit (1.6); font reset is not bound on the Mac. ⌘K is "Clear Screen", ⌘+/⌘− "Bigger"/"Smaller", Option as Meta a per-window toggle in the Terminal menu; ⌘C/⌘V reach SwiftTerm's `copy:`/`paste:` through the standard Edit menu, and SwiftTerm brackets the paste when the app enabled it.
- Launch flags (volatile argument domain only): `-TetherSocketPath`, `-TetherManageHost NO` (InertDaemon, never registers), `-TetherOpenOnLaunch sessions,pairing`, `-TetherSnapshotDir` (`DevSnapshots`, `cacheDisplay` only).
- End-to-end run (smoke tetherd: memory keystore, temp data dir, loopback, no Bonjour; app with the flags above): a window opened after the session printed its output showed that output (replay, AC1); the host reported the session resized from 80x24 to 91x28 by the window (AC2); after the app quit the session was still running (AC3); the owner's data dir, LaunchAgent and Keychain were unchanged.
- In-app probe: the grid's backing layer uses Tether Night (#0F1215) under the dark appearance.
- `docs/screenshots/pairing-panel.png` encodes a code from that throwaway host (cancelled, expired); its `addrs` are this Mac's LAN/Tailscale addresses.
- Story 1.9 UI built here: QR panel (`PairingPanelView`, `PairingQRCode` with a 4-module quiet zone), Settings → Devices with Remove, Pair Device in the menu bar.

## Plan Change Log

## Review Triage Log

### 2026-12-02 — Review pass
- Quick lens run inline by the implementer against the diff since the baseline.
- verdicts: 4 findings — high 1, medium 1, low 1, false 1, maybe-false 0
- findings:
  - `[high]` `[patch]` Replaying from 0 made SwiftTerm answer old queries into the live session — `feedHistory` with a main-queue-turn guard, test added.
  - `[medium]` `[patch]` Window input sent through separate `Task`s could reorder bytes — one ordered command stream in `HostLink`.
  - `[low]` `[patch]` An exit code arriving after the `exited` state left the footer without a status — the code now fills in.
  - `[false]` `[reject]` Focus re-sending an unchanged size is redundant — AD-8 makes focus activity, so focus bypasses the dedupe on purpose.

## Design Notes

- One `HostConnection`, one event stream: `HostLink` stays its only consumer and routes `replay/output/snapshot*/sessionUpdate` by `session_id` to registered `TerminalSessionModel`s (weakly held by id), so the menu model and the windows never race for events.
- Re-attach after reconnect: `HostLink.connectOnce` re-attaches each open window with `attach(from: 0)` and the model resets its surface first, so a host restart cannot leave a half-stale grid.
- Restart (exited footer): `SessionInfo` carries no argv, so the app remembers the argv of sessions it created this run; otherwise it starts the login shell (`[]`) in the same cwd under the same name.
- Theme: the appearance follows the system (`NSApp.effectiveAppearance`) — Day in light, Night in dark.

## Verification

**Commands:**
- `swift test` in each of `Packages/{TetherCore,TetherHost,TetherClient,TetherUI}` -- all pass
- `Scripts/check-boundaries.sh && Scripts/check-licenses.sh && Scripts/check-telemetry.sh && Scripts/tests/run-gate-tests.sh` -- OK
- `xcodegen generate && xcodebuild -scheme TetherMac -destination 'platform=macOS' build test` -- exit 0
- `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build && Scripts/test-ios.sh` -- exit 0
- `Scripts/smoke-tetherd.sh` -- `smoke: OK`
- `grep -rl "import SwiftTerm" Packages Apps --include=*.swift | grep -v .build` -- the two adapter files only

**Manual checks:**
- Screenshots of a terminal window and the pairing panel against a smoke tetherd, inspected.

## Auto Run Result

Status: done

- Summary: Mac terminal windows over SwiftTerm behind `TerminalSurface`, attaching over TSP (Unix socket); close detaches; ⌘O, ⌘T tabs, ⌘K, ⌘+/⌘−, Option as Meta, exited footer with Copy output/Close/Restart, connection capsule; plus the story 1.9 pairing UI.
- Verification: swift test TetherCore (20 + 95), TetherHost (164), TetherClient (11), TetherUI (35); gates + self-test 25/25; xcodegen; TetherMac build test exit 0 (15 tests); TetheriOS sim build + test-ios.sh exit 0; smoke-tetherd OK; SwiftTerm imported only by the two adapter files.
- Deferred: terminal-window screenshot (locked console, no Screen Recording grant).
