---
title: 'Pending approvals are answered from the Mac cockpit and menu bar'
type: feature
ticket: '2'
created: '2026-12-02'
status: built
baseline_revision: 'b00887767deef50874ff4ad728a25ccc392be6e6'
route: full
route_source: auto
risk: medium
review: quick
review_source: pinned
lenses_ran: [quick-inline]
review_loop_iteration: 0
followup_review_recommended: false
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md'
  - '{project-root}/docs/protocol/tsp-v1.md'
  - '{project-root}/docs/contracts/agent-events-v1.md'
  - '{project-root}/docs/contracts/hook-api-v1.md'
warnings: [oversized]
deferred:
  - summary: >-
      The approval history survives only while the host's in-memory event ring covers it: after a tetherd restart or
      past 10 000 events, a newly launched Mac app shows only what it sees live.
    evidence: |-
      AgentEventLog.replay returns a SessionList (no events) when ev_ack is older than the ring; the ring is not
      reloaded from events.jsonl at start. Recorded in tsp-v1.md section 8.
    location: >-
      Packages/TetherHost/Sources/TetherHost/Agent/AgentEventLog.swift:68
    severity: low
---

<intent-contract>

## Intent

**Problem:** E03 story 3 built the approval round-trip and the card state machine (`ApprovalCard`, `ApprovalCardModel`, `ApprovalInboxModel`) but no SwiftUI card and no Mac surface: the Mac never shows or answers an Approval, has no 24 h history, no notification, and never reports terminal-window focus (`host.session_focus`).

**Approach:** A shared SwiftUI `ApprovalCardView` in TetherUI; the inbox model fed by `HostLink` (answers as device `local`) with history rebuilt from replayed `approval_raised`/`approval_resolved` Events (`Hello.ev_ack`); the card placed in the cockpit Inbox, the session inspector and the menu bar panel; ⌘⏎/⌘⌫ on the focused card only; a local Mac notification when the cockpit is closed; terminal-window focus sent to the host.

## Boundaries & Constraints

**Always:** INV-7 — the card shows agent, tool, summary, full `tool_input` (`Text(verbatim:)`, never truncated, scrolls) plus session, cwd, host and age before Approve is usable; Deny leading, Approve trailing, same size, Deny never red (no `.destructive`), neither is `.defaultAction`; "Approved" only from the host's `ApprovalResolved`/event; shortcuts bound to one focused card per window; Return alone does nothing on approval items; badge = pending count only; history = events from the host, last 24 h, greyed, with device and time; AD-10 unchanged (focused session ⇒ no remote approval); Swift 6 strict, warnings as errors; SwiftTerm only in its two adapter files; never real notification authorization in tests or e2e.

**Never:** raising/resolving/pushing approvals or broker rules (E03); iOS Inbox/approval screens and iPad banner (story 4.3); timings (story 4.4); approve-all, swipe, optimistic success; notification actions (AD-11); host-side history storage (ring limit recorded instead).

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|---|---|---|---|
| Approve on Mac | pending card focused, ⌘⏎ or Approve | sending → host `ApprovalResolved` → "Approved on {Mac} at {time}", card stays; hook gets allow JSON | send fails → "Couldn't reach {host}…", Retry |
| Deny on Mac | ⌘⌫ or Deny | deny JSON; "Denied on … at …" | same |
| Answered on phone | `ApprovalResolved` by another device | "Already approved on {device} at {time}", no buttons | later `not_pending` ignored |
| Race | Mac answers, phone answers after | phone gets `approval.not_pending`; one resolution everywhere | — |
| Host down | disconnected / host unavailable | buttons disabled, "Waiting for {host}…" | — |
| History | events of the last 24 h | pending first, then answered/expired/cancelled greyed, newest first; older than 24 h dropped | ev_ack outside the ring → `SessionList`, no history (limit) |
| Cockpit closed, first approval | notifications not decided | ask once, then post; tap opens cockpit on that approval | denied → glyph dot only, Settings warning |
| Terminal focus | session window key / resign / close / app disconnect | `host.session_focus` true / false; host clears focus when the local link drops | — |

</intent-contract>

## Code Map

- `Packages/TetherCore/Sources/TetherCore/Agent/ApprovalCard.swift` -- pure card reducer (states, `statusText`, `buttons`, `buttonOrder`, `buttonName`, `toolInputText`); reuse, small additions only.
- `Packages/TetherUI/Sources/TetherUI/Approvals/ApprovalCardModel.swift` -- `ApprovalCardModel`, `ApprovalInboxModel` (append-only `cards`, no history, fixed hostName): extend.
- `Packages/TetherUI/Sources/TetherUI/Host/HostLink.swift` -- `connectOnce` (Welcome skipped by `route`), `enqueue` (drops silently when disconnected — not for answers), terminals.
- `Packages/TetherUI/Sources/TetherUI/Host/HostMenuModel.swift` -- `glyph` (attention from `needsApproval` only), `hostUnavailable`.
- `Packages/TetherClient/Sources/TetherClient/HostConnection.swift` -- `connect(socketPath:resume:)` builds `Hello` without `evAck`; `answerApproval`, `setSessionFocus` exist.
- `Packages/TetherHost/Sources/TetherHost/Server/TSPServer.swift` (`remove(_:)`, `.hostSessionFocus`), `Agent/ApprovalBroker.swift` (`setFocused`) -- local `readyDevices` already includes `local`; `canReachDevice` counts remote/push only (AD-10); focus never cleared on local disconnect.
- `Apps/TetherMac/{CockpitView,MenuBarPanel,AppController,TetherMacApp,SettingsView,TerminalWindowController,MenuBarGlyph,DevSnapshots}.swift`, `Apps/TetherMacTests/TetherMacTests.swift`.
- `Scripts/e2e-mac-cockpit.sh` (pattern), `Scripts/fixtures/window-id.swift`, `Packages/TetherClient/Tests/TetherClientTests/PairingE2EHelperTests.swift` (helper pattern, 1 min limit), `DevicePairingTests.swift` (`DevicePairing` + `InMemorySecretStore`).

## Tasks & Acceptance

**Execution:**
- [x] `Packages/TetherClient/.../HostConnection.swift` -- `connect(socketPath:resume:evAck:)` passes `Hello.ev_ack` -- history replay.
- [x] `Packages/TetherHost/.../TSPServer.swift`, `ApprovalBroker.swift` + `ApprovalTests.swift` -- clear focus when the last local connection closes; test: the local socket's answer resolves a parked request (allow JSON) and a dropped local link un-focuses.
- [x] `Packages/TetherUI/Sources/TetherUI/Approvals/ApprovalCardModel.swift` -- inbox: host name/connection updates, `hostUnavailable`, history entries from approval events (24 h, newest first, pending excluded), pruning of finished cards after 24 h, `items(now:)` pending-first, `pendingCount`, `pending(for: session)`.
- [x] `Packages/TetherUI/Sources/TetherUI/Approvals/ApprovalCardView.swift` (new) -- shared card (DESIGN `approval-card`, decision buttons, AX stacking, Voice Control names, `shortcutsEnabled` flag for ⌘⏎/⌘⌫).
- [x] `Packages/TetherUI/Sources/TetherUI/Host/HostLink.swift` -- own an `ApprovalInboxModel` (device `local`), feed it every event, Welcome and host-down; track last `ev_seq` and send `ev_ack`; throwing answer sender; `setSessionFocus` (+ re-send after Welcome).
- [x] `Packages/TetherUI/Sources/TetherUI/Host/HostMenuModel.swift` -- glyph attention also when approvals are pending.
- [x] `Packages/TetherUI/Tests/TetherUITests/ApprovalInboxTests.swift` (new) -- ordering, 24 h history, badge, answered elsewhere, host-down, pruning, glyph.
- [x] `Apps/TetherMac/ApprovalViews.swift` (new) -- Mac wrappers: focus-gated shortcuts, inbox rows, history card, menu bar inline card.
- [x] `Apps/TetherMac/CockpitView.swift` -- Inbox section (pending + greyed history, count), approval detail, pending cards in the session inspector, Review action, Return ignores approval items, initial selection prefers the oldest pending approval.
- [x] `Apps/TetherMac/MenuBarPanel.swift` -- Approvals section with inline cards.
- [x] `Apps/TetherMac/ApprovalNotifier.swift` (new), `AppController.swift`, `TetherMacApp.swift`, `SettingsView.swift` -- notifier behind a protocol (UN center / inert / fake), cockpit visibility, tap → cockpit selection, Settings → Notifications warning when denied, `-TetherNotifications off`.
- [x] `Apps/TetherMac/TerminalWindowController.swift` -- key/resign/close → `setSessionFocus`.
- [x] `Apps/TetherMac/DevSnapshots.swift`, `AppController.swift` -- DEBUG `-TetherScriptDir`: `approvals.txt` state dump and `answer` command file (same path as the buttons).
- [x] `Apps/TetherMacTests/TetherMacTests.swift` -- notifier policy with a fake, shortcut gating helper, launch options.
- [x] `Packages/TetherClient/Tests/TetherClientTests/ApprovalE2EHelperTests.swift` (new), `Scripts/e2e-mac-approvals.sh` (new) -- phone helper (pair, mTLS, answer on command) and the Mac e2e with screenshots `docs/screenshots/mac-approval-*.png`.
- [x] `docs/protocol/tsp-v1.md`, `docs/contracts/agent-events-v1.md` -- note the Mac's `ev_ack` use and the focus reset on local disconnect.

**Acceptance Criteria:**
- Given a real PermissionRequest on the smoke tetherd with a paired phone connected, when the Mac approves (then, on a second request, denies) from its card, then the hook's HTTP response is exactly the allow (then deny) JSON and the Mac card reads "Approved/Denied on {Mac} at {time}" without vanishing.
- Given the Mac answered first, when the phone answers the same request, then the phone gets `approval.not_pending`; given the phone answered first, then the Mac's card reads "Already approved on Test iPhone at {time}" with no buttons.
- Given pending and answered approvals, when the Inbox opens, then pending come first, then the last 24 h greyed with device and time, and the badge counts pending only; the menu bar panel lists the pending one inline with Deny and Approve, and the glyph has its dot.
- Given the cockpit closed and a fake notifier, when the first approval arrives, then authorization is asked, a notification is posted, and its tap selects that approval; when denied, Settings shows the warning.

## Implementation Notes

- Deviation (caller's order): route `full` calls for an implementing subagent and review subagents; the headless orchestrator (owner's delegated autonomy) forbade spawning them, so the plan was implemented and quick-reviewed inline. Plan checkpoint self-approved under that autonomy (2026-12-02).
- Prerequisite 3.4 (APNs) is still `blocked` on hitl work; this story needs none of it (the Mac notification is local), so it was built anyway on the caller's order.
- Host: the Mac's own socket already received every `ApprovalRequest` and could answer as `local` (new test `theMacAnswersOverItsSocketAndADroppedLinkClearsFocus`). Two small host changes: `ApprovalBroker.clearFocus()` when the Mac's last local connection closes (a quit or crash never leaves a session local-only; test proven to fail without it), and `resolved_by_name` for `local` is the host's display name (`--host-name`, else the computer name) so devices read "Approved on {host}".
- Client: `HostConnection.connect(socketPath:resume:evAck:)`; `HostLink` sends `ev_ack` 0 first, last seen `ev_seq`+1 after, owns the `ApprovalInboxModel` (device `local`), routes approval traffic, answers straight to the connection (throws → Retry), re-sends terminal focus after `Welcome`.
- `ApprovalInboxModel`: `ApprovalRecord` history from `approval_raised`/`approval_resolved` events and live `ApprovalResolved` (first resolution wins), 24 h window, `prune`, `pendingCount`, `pending(for:)`, host name from `Welcome`, `hostUnavailable`.
- `ApprovalCardView` (TetherUI, builds for iOS too): header, full inert request scrolling inside a bounded area (layout test proves it bounded and that the test fails unbounded), cwd and age, status line, Deny (bordered, neutral) then Approve (teal, prominent), AX stacking, Voice Control names; ⌘⏎/⌘⌫ only while that card or its buttons have focus; no default action.
- Mac: cockpit Inbox section (pending, "Nothing needs you.", greyed 24 h history, orange count), approval detail (card focused on appear; history rows without a card show the event facts), pending cards in the session inspector, Review action/context item, Return ignores approval rows, initial selection prefers the oldest pending approval; menu bar panel Approvals section with inline cards; glyph dot also while approvals are pending; `ApprovalNotifier` (system center / inert / test fake), Settings → Notifications with the denied warning; terminal key/resign → `host.session_focus`; DEBUG `-TetherScriptDir` driver (`ApprovalScript`) and `-TetherNotifications off`.
- E2E `Scripts/e2e-mac-approvals.sh` with `ApprovalE2EHelperTests` (paired "Test iPhone" over mTLS). SwiftPM holds the package build lock for a whole `swift test`, so the phone helper starts after the session is created.
- Not exercised: the ticket's manual check with a paired simulator card (no iOS approval card exists yet, story 4.3) — the phone helper stands in for it; real ⌘⏎/⌘⌫ key presses, VoiceOver, the real notification prompt and click, and the menu bar panel's look need a person.
- Screenshots `docs/screenshots/mac-approval-{1..4}.png` come from the first green e2e run; the resolved-card header ("asked for approval") was polished after it and later runs could not capture (display asleep), so shots 2 and 3 still show "needs approval" on resolved cards.

## Plan Change Log

## Review Triage Log

### 2026-12-02 — Review pass
- verdicts: 3 findings — high 0, medium 0, low 2, false 0, maybe-false 1
- findings:
  - `[low]` `[patch]` A resolved card kept the header "{agent} needs approval" — header now reads "{agent} asked for approval" once the card is closed.
  - `[maybe-false]` `[patch]` `.frame(maxHeight:)` followed by `.fixedSize(vertical:)` might let a long request grow the card unbounded (menu bar panel taller than the screen) — settled with `ApprovalCardLayoutTests.aLongRequestScrollsInsideABoundedCard` (bounded at 140 pt; the test fails with an unbounded height).
  - `[low]` `[defer]` History after a host restart or beyond the 10 000-event ring is lost for a newly launched app — pre-existing ring design (agent-events §5); recorded in `deferred` and tsp-v1.md §8.

## Design Notes

- History from events (not local card state) so every client agrees. `HostLink` sends `ev_ack` 0 on the first connect, last seen `ev_seq`+1 after; a host past 10 000 events or restarted answers with a `SessionList` and the Mac shows only what it sees live (recorded limit; no host storage change).
- The Mac answers as `local`: the host already sends it every `ApprovalRequest` and accepts its answer; approvals are only raised when a remote device is reachable (AD-10), so the e2e connects a paired phone helper first.
- Shortcuts: `.keyboardShortcut(.return, modifiers: .command)` / `(.delete, modifiers: .command)` only on the card whose `@FocusState` is set (cockpit detail card is focused when an approval is selected).
- Owner autonomy: plan checkpoint approved by the agent under the owner's delegated full autonomy (headless run, 2026-12-02); implemented and reviewed inline, no subagents, by the caller's order.

## Verification

**Commands:**
- `swift test --package-path Packages/TetherUI` (ApprovalInboxTests), `Packages/TetherCore`, `Packages/TetherHost`, `Packages/TetherClient` -- all pass.
- `Scripts/check-boundaries.sh`, `check-licenses.sh`, `check-telemetry.sh`, `Scripts/tests/run-gate-tests.sh` -- exit 0.
- `xcodegen generate`; `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test` -- TEST SUCCEEDED, swift-testing count reported.
- TetheriOS simulator build; `Scripts/test-ios.sh` -- pass.
- `Scripts/e2e-mac-approvals.sh --shots docs/screenshots` -- exit 0 (allow/deny JSON, race, answered elsewhere, screenshots).

**Manual checks (if no CLI):**
- ⌘⏎/⌘⌫ by hand, VoiceOver order, real notification prompt and tap (needs a person).

## Auto Run Result

Status: built

- Summary: the shared SwiftUI approval card (TetherUI) placed in the Mac cockpit Inbox, approval detail and session inspector and inline in the menu bar panel; ⌘⏎/⌘⌫ on the focused card only; 24 h greyed history rebuilt from the host's approval events (`Hello.ev_ack`); Inbox badge = pending; glyph dot while approvals are pending; local Mac notification when the cockpit is closed with a Settings warning when denied; terminal-window focus sent as `host.session_focus` and cleared by the host when the Mac's link drops.
- Files: TetherClient `HostConnection.swift` (ev_ack); TetherHost `TSPServer.swift`, `ApprovalBroker.swift` (+ `ApprovalTests`); TetherUI `Approvals/ApprovalCardModel.swift`, `Approvals/ApprovalCardView.swift` (new), `Host/HostLink.swift`, `Host/HostMenuModel.swift` (+ `ApprovalInboxTests`); TetherMac `ApprovalViews.swift`, `ApprovalNotifier.swift`, `ApprovalScript.swift` (new), `CockpitView`, `MenuBarPanel`, `AppController`, `SettingsView`, `TerminalWindowController` (+ tests); `Scripts/e2e-mac-approvals.sh`, `ApprovalE2EHelperTests.swift`; docs tsp-v1 §6/§8, hook-api §6, agent-events §5; 4 screenshots.
- Review (quick, inline): 2 patches (low, maybe-false), 1 deferred (low), 0 rejected. Follow-up review recommended: false (no high, no medium patched).
- Verification (2026-12-02, real exit codes): `swift test` TetherCore 0 (97+20), TetherHost 0 twice (179), TetherClient 0 (34), TetherUI 0 (129); check-boundaries 0, check-licenses 0, check-telemetry 0, run-gate-tests 0 (25/25); `xcodegen generate` 0; `xcodebuild -scheme TetherMac build test` 0 (26 swift-testing tests, TEST SUCCEEDED; XCTest "Executed 0"); TetheriOS simulator build 0; `Scripts/test-ios.sh` 0 (4 tests); `Scripts/e2e-mac-cockpit.sh` 0 (regression); `Scripts/e2e-mac-approvals.sh` 0 three times (allow JSON and deny JSON exact, race → phone `approval.not_pending` with one resolution by `local`, "Already approved on Test iPhone", badge 1 → 0, relaunch rebuilds history newest first).
- Residual risks / needs a person: real ⌘⏎/⌘⌫ presses and focus ring, VoiceOver, the real notification prompt/click, menu bar panel look (not screenshotted: untitled MenuBarExtra window), live check with a real Claude Code session and an iOS card (story 4.3); history limited by the in-memory event ring (deferred).
