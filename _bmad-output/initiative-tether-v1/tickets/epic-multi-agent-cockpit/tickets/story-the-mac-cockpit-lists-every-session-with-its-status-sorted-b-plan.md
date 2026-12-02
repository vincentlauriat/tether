---
title: 'The Mac cockpit lists every session with its status, sorted by attention'
type: feature
ticket: '1'
created: '2026-12-02'
status: built
baseline_revision: '8c050008d44e115c5688a4401e72b94af9d5b553'
route: full
route_source: auto
risk: medium
review: quick
review_source: pinned
lenses_ran: [quick]
review_loop_iteration: 0
followup_review_recommended: false
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md'
  - '{project-root}/docs/protocol/tsp-v1.md'
  - '{project-root}/docs/contracts/agent-events-v1.md'
warnings: [oversized]
deferred: []
---

<intent-contract>

## Intent

**Problem:** The Mac cockpit window is a placeholder and the menu bar uses a stop-gap badge (`SessionBadge`, story 1.6) sorted live-first/newest-first, so the owner cannot spot which of several agents needs him (OKR-6).

**Approach:** One shared display-status mapping and attention order in TetherUI (replacing `SessionBadge`), fed only by host fields; a real cockpit split view (sidebar Sessions / Finished / Devices, session inspector, empty and error states, row context menu, VoiceOver rows) and the menu bar panel both read it from `HostMenuModel`.

## Boundaries & Constraints

**Always:** map only `SessionInfo` host fields (`state`, `agent_state`, `exit_code`, `hook_silent`), never terminal bytes (AD-12); one function in TetherUI for both apps; status = symbol + label + colour token (DESIGN.md hex light/dark pairs); Terminate asks before `SessionKill`; Reduce Motion → cross-fade and static waveform; Swift 6 strict, warnings as errors; SwiftTerm only in the two adapter files.

**Never:** approvals in the cockpit or menu bar (story 4.2, inbox, approval card); iOS cockpit (story 4.3); timings/telemetry (story 4.4); protocol or host changes; changing the menu bar actions or terminal windows of stories 1.6/1.7 beyond extending them; `ApprovalCard` placement.

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|----------|--------------|---------------------------|----------------|
| Agent states | running + agent_state working / waiting_for_approval / waiting_for_input / idle / done / unknown / absent | Running / Needs approval / Waiting for input / Idle / Done / Shell / Shell | unknown open values → Shell |
| Hook silent | running, working, hook_silent true | Error | — |
| Exit | exited, exit_code 0 / non-zero / absent | Done / Error / Error | — |
| Starting | state `starting` (open value), not exited | Starting (ProgressView) | — |
| Sort | mixed | Needs approval, Waiting, Error, Running, Idle/Shell/Starting, Done; most recent activity first in a group | ties: created_at desc, then id |
| Finished | Done and last activity ≥ 1 h ago | in "Finished" section, until dismissed | dismissed ids hidden (in memory) |
| Host down | link fails | "The Tether host isn't running." + Start host + launchd reason | — |
| Zero sessions | host running, no sessions | empty state "No sessions on {host}" + New Session | — |

</intent-contract>

## Code Map

- `Packages/TetherUI/Sources/TetherUI/Host/HostMenuModel.swift` -- `SessionBadge` (stop-gap, to replace), `HostMenuModel` (state, sessions, `ordered`, menuSessions, glyph), `receive(_:)`/`apply(_:)`. Keep `HostState`, `HostUpdateDecision`, `SessionPreset` untouched.
- `Packages/TetherUI/Sources/TetherUI/Host/SessionInfo+Update.swift` -- `applying(_:)`, `displayTitle`, `cwdBasename` (reuse).
- `Packages/TetherUI/Sources/TetherUI/Host/HostLink.swift` -- link to tetherd; add `killSession(_:)` through `enqueue` (`HostConnection.kill(_:)` exists).
- `Packages/TetherUI/Tests/TetherUITests/HostMenuModelTests.swift` -- existing badge/order tests to migrate.
- `Apps/TetherMac/NewSessionView.swift` -- placeholder `CockpitView` (remove; move to its own file).
- `Apps/TetherMac/MenuBarPanel.swift` -- `SessionRow`, `SessionBadge.Tone.color` (replace with shared badge view).
- `Apps/TetherMac/TetherMacApp.swift` -- scenes; `Window("Cockpit", id: "cockpit")` already has ⌘0; `OpenSessionCommand` (⌘O).
- `Apps/TetherMac/AppController.swift` -- composition; `openTerminal`, `registerHost`, `confirm(...)`, `LaunchOptions` (`-TetherOpenOnLaunch`, `-TetherSnapshotDir`).
- `Apps/TetherMac/SettingsView.swift` -- `DevicesSettingsView`, `OpenSessionView` (uses `SessionRow`).
- `Apps/TetherMac/DevSnapshots.swift` -- PNG of open windows (screenshots without Screen Recording).
- `Packages/TetherClient/Tests/TetherClientTests/PairingE2EHelperTests.swift` -- `create` host action used by the e2e run.

## Tasks & Acceptance

**Execution:**
- [x] `Packages/TetherUI/Sources/TetherUI/Host/SessionStatus.swift` -- new: `SessionStatus` enum (8 cases) with `of(_:)`, label, symbol, tone, `StatusColorToken` light/dark hex from DESIGN.md, attention rank, `announcesChange`, `agentName`/`project` helpers, row accessibility label, elapsed text; `CockpitOrder.arrange(...)` returning attention-sorted active and Finished lists -- the shared mapping (R1.1, R1.2, R1.8).
- [x] `Packages/TetherUI/Sources/TetherUI/Host/HostMenuModel.swift` -- remove `SessionBadge`; track host name and per-session last activity (status-changing updates, created_at seed), dismissed set, `cockpit(now:)`, menu sessions in attention order, announcement callback when a session moves into Needs approval / Waiting for input / Error; glyph from `SessionStatus` -- live model (R1.2, R1.4, R1.5, R1.8).
- [x] `Packages/TetherUI/Sources/TetherUI/Host/HostLink.swift` -- `killSession(_:)` -- Terminate (R1.7).
- [x] `Packages/TetherUI/Tests/TetherUITests/SessionStatusTests.swift` + migrate `HostMenuModelTests.swift` -- mapping table, sort table, Finished after 1 h, dismiss, announcements, accessibility label, colour tokens.
- [x] `Apps/TetherMac/StatusBadge.swift` -- SwiftUI badge (symbol + label, colour token, bounce once / replace, variable-colour waveform, Reduce Motion cross-fade, `ProgressView` for Starting) -- R1.1, R1.5.
- [x] `Apps/TetherMac/CockpitView.swift` -- `NavigationSplitView`: sidebar Sessions / Finished / Devices, rows (badge, agent + project, cwd tail and host, elapsed, attention rule), context menu (Open in new window, Copy cwd, Terminate with confirm, Dismiss on Finished), double-click/Return primary action, inspector (status, agent, cwd, command, last activity, Open Terminal), Devices detail, empty / not-running / connecting states; focused value for ⌘O -- R1.3, R1.6, R1.7, R1.8.
- [x] `Apps/TetherMac/MenuBarPanel.swift`, `SettingsView.swift`, `NewSessionView.swift`, `TetherMacApp.swift`, `AppController.swift` -- shared row/badge in the panel and Open Session; remove placeholder cockpit; ⌘O opens the cockpit selection when the cockpit is key; Dock reopen opens the cockpit; VoiceOver announcements posted; `-TetherOpenOnLaunch cockpit`; terminate/copy actions -- R1.3, R1.4, R1.8.
- [x] `Apps/TetherMacTests/TetherMacTests.swift` -- launch option `cockpit`, colour tokens resolve, terminate confirmation wiring through a fake.

**Acceptance Criteria:**
- Given five sessions in mixed states on a test tetherd, when the cockpit opens, then the rows read Needs approval, Waiting for input, Error, Running, Idle, Done in that order and the menu bar panel lists the same order with the host line.
- Given the cockpit is open, when a hook event changes a session's agent state, then its row status changes without reopening the window.
- Given zero sessions or a stopped host, when the cockpit opens, then the empty state with New Session, or "The Tether host isn't running." with Start host and the reason, shows.
- Given a selected session, when the owner presses ⌘O, double-clicks or clicks Open Terminal, then that session's terminal window opens.
- Given a session row's context menu, when Terminate session is chosen, then a confirmation appears before `SessionKill` is sent.

## Implementation Notes

- Deviation (caller's order): implemented and reviewed inline in the main session, no subagents, although route `full` and the quick lens call for them; the caller (headless orchestrator, owner's delegated autonomy) forbade spawning them. The branch is `feat/e01-host-daemon`, as the caller named.
- `SessionBadge` replaced by `SessionStatus` (`Packages/TetherUI/Sources/TetherUI/Host/SessionStatus.swift`) with `CockpitLists.arrange` and `SessionRowText`; `HostMenuModel` keeps the static `ordered` (live first, newest first) only for the iOS list (`RemoteHostLink`), which story 3 moves over (ticket note added on entry 3).
- Last activity: status-relevant `SessionUpdate`s at the client's clock, plus agent `Event.at` (host time) so both apps order a group alike; seeded from `created_at`. After an app relaunch a long-running Done session can therefore land in Finished at once.
- Mac app: `CockpitView.swift` (split view, rows, inspector, context menu, empty / host-down / connecting states, first session selected on open), `StatusBadge.swift` (DESIGN tokens as dynamic `NSColor`, bounce once, variable-colour waveform, Reduce Motion cross-fade); ⌘O opens the cockpit selection via a focused scene value; Dock reopen and `-TetherOpenOnLaunch cockpit` go through `openWindow` captured by the menu bar label; Copy cwd, Terminate confirmation and `SessionKill` are injectable (tests never touch the pasteboard or show alerts).
- E2E: `Scripts/e2e-mac-cockpit.sh` (smoke tetherd, 8 sessions posting real hook events with their exported token, `hook_silent_seconds` 3) checks the app's own rows (`cockpit-order*.txt` written by `-TetherSnapshotDir`) and captures the window with `screencapture -l` (`Scripts/fixtures/window-id.swift`); the app's `cacheDisplay` snapshot leaves the glass sidebar blank. `PairingE2EHelperTests` `info` now also reports name, state, agent state, hook-silent and exit code.
- Not changed: approvals (story 2), iOS (story 3), protocol and host.

## Plan Change Log

## Review Triage Log

### 2026-12-02 — Review pass
- verdicts: 3 findings — high 0, medium 0, low 1, false 2, maybe-false 0
- findings:
  - `[low]` `reject` "Open in New Window" brings an already open terminal window to the front instead of a second window — story 1.7 keeps one window per session (`TerminalWindows.open`), which this story must not change; rejected as a by-design limit.
  - `[false]` `reject` the cockpit might not refresh on a `SessionUpdate` because the list is built inside a `TimelineView` — `lists(at:)` reads the observed `sessions`/`activity`/`dismissed`, so Observation re-renders; the e2e's second screenshot shows the row moved while the window stayed open.
  - `[false]` `reject` killed sessions without an exit code show Error rather than Done — EXPERIENCE.md maps only exit status 0 to Done; no code means not a clean exit (unchanged from story 1.6's mapping).

## Design Notes

- `SessionInfo` has no activity time or argv. Last activity = when this client last saw a status-relevant change (state, agent_state, hook_silent, exit), seeded with `created_at`; kept across reconnects for known ids. Command = argv the app started (`AppController.startedArgv`), else the session name. No protocol change (Never: host changes).
- Shell and Starting are live, not attention: they sort with Idle (rank 4). Done and exited-with-0 rank 5; exited non-zero is Error (rank 2).
- Finished = status Done and last activity ≥ 1 h before `now`; the view re-evaluates on a 60 s `TimelineView`. Dismiss is in-memory (the host prunes exited sessions itself).
- `SessionBadge` is replaced, not wrapped (its doc comment says this story replaces it); `SessionStatus.Tone` keeps the five tones.
- Menu glyph stays: attention only for Needs approval (DESIGN.md: orange dot when approvals are pending); no paused variant (no paused host state exists).
- Owner autonomy: plan checkpoint approved by the agent under the owner's delegated full autonomy (headless run, 2026-12-02).

## Verification

**Commands:**
- `swift test --package-path Packages/TetherUI` -- expected: all pass, including SessionStatusTests.
- `swift test --package-path Packages/TetherCore`, `Packages/TetherHost`, `Packages/TetherClient` -- expected: pass (unchanged).
- `Scripts/check-boundaries.sh`, `Scripts/check-licenses.sh`, `Scripts/check-telemetry.sh`, `Scripts/tests/run-gate-tests.sh` -- expected: OK.
- `xcodegen generate` then `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test` -- expected: TEST SUCCEEDED.
- TetheriOS simulator build and `Scripts/test-ios.sh` -- expected: pass.

**Manual checks (if no CLI):**
- Smoke tetherd (temp data dir/socket, memory keystore, no Bonjour, loopback only) with six sessions driven through the hook listener with their `TETHER_HOOK_TOKEN`; the app launched with `-TetherSocketPath`, `-TetherManageHost NO`, `-TetherOpenOnLaunch cockpit`; snapshots `docs/screenshots/mac-cockpit-*.png` show the attention order.

## Auto Run Result

Status: built

- Summary: shared display-status mapping and attention order in TetherUI (`SessionStatus`, `CockpitLists`, `SessionRowText`), live activity/announcements/dismiss in `HostMenuModel`, a real Mac cockpit (split view, rows, inspector, context menu, empty and host-down states, ⌘O, Dock reopen) and the menu bar panel in the same order.
- Files: `Packages/TetherUI/Sources/TetherUI/Host/{SessionStatus,HostMenuModel,HostLink}.swift`; `Apps/TetherMac/{CockpitView,StatusBadge,AppController,TetherMacApp,MenuBarPanel,NewSessionView,DevSnapshots}.swift`; tests `SessionStatusTests`, `HostMenuModelTests`, `TetherMacTests` (CockpitTests); `Scripts/e2e-mac-cockpit.sh`, `Scripts/fixtures/window-id.swift`; `PairingE2EHelperTests` (`info` fields); `docs/screenshots/mac-cockpit-{0-empty,1-attention,2-live,3-host-down}.png`.
- Review (quick, inline): 0 patches, 0 deferred, 3 rejected (see triage log). Follow-up review recommended: false (no patched entries).
- Verification (2026-12-02, real exit codes): `swift test` TetherCore 0 (97+20 tests), TetherHost 0 (178), TetherClient 0 (33), TetherUI 0 (122); check-licenses 0, check-telemetry 0, check-boundaries 0, run-gate-tests 0 (25/25); `xcodegen generate` 0; `xcodebuild -scheme TetherMac build test` 0 (21 tests, TEST SUCCEEDED); TetheriOS simulator build 0; `Scripts/test-ios.sh` 0; `Scripts/e2e-mac-cockpit.sh` 0 (zero sessions: empty cockpit and menu; order Needs approval, Waiting for input, Error, Error, Running, Idle, Shell, Done, menu bar panel in the same order; live permission prompt moved web-app to the top; host-down state captured; screenshots via `screencapture -l`, Screen Recording available).
- Residual risks / needs a person: VoiceOver reading and announcements, Reduce Motion, full keyboard access, ⌘O and double-click into the terminal window, Dock-icon reopen, the menu bar panel's look, and Terminate's alert were not exercised by hand (headless run); last activity is client-observed plus agent events, not a host field.

