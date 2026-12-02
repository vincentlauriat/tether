---
title: 'The iPhone and iPad cockpit shows which agent needs the owner and jumps there in one tap'
type: feature
ticket: '3'
created: '2026-12-02'
status: built
baseline_revision: '4cd5c4788b4bddc70d1cd770882416d084fa47b6'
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
      The Inbox counts use stock badges: the iOS tab badge stays system red under the Liquid Glass tab bar and the
      iPad sidebar count is grey, where DESIGN.md asks for approval orange.
    evidence: |-
      ios-cockpit-1/4 show a red tab badge although UITabBarItem.appearance().badgeColor is set in TetheriOSApp.init;
      ios-cockpit-6 shows the List .badge in grey. Counts and semantics (pending only) are right.
    location: >-
      Apps/TetheriOS/RootView.swift (MainTabs), Apps/TetheriOS/AdaptiveShell.swift (SplitShell sidebar)
    severity: low
  - summary: >-
      The first connection of each app run replays the host's whole event ring (up to 10 000 events) to rebuild the
      Inbox history.
    evidence: |-
      HostConnection.eventAck is 0 until an event is seen; the host has no time-bounded replay. Resumes replay only
      what was missed.
    location: >-
      Packages/TetherClient/Sources/TetherClient/HostConnection.swift (eventAck)
    severity: low
---

<intent-contract>

## Intent

**Problem:** The iOS Sessions list still sorts live-first/newest-first with a Running/Exited label, iOS has no Inbox and cannot see or answer an Approval, the iPad sidebar has no Inbox and the terminal no approval banner. On the Mac, the menu bar dot (and every cockpit row) stays on "Needs approval" after an Approval is answered, because the host keeps `agent_state: waiting_for_approval` until Claude Code's next hook event.

**Approach:** `RemoteHostLink` gets the cockpit model the Mac has (attention order via `CockpitLists`, activity, an `ApprovalInboxModel` answering with this device's TLS id, `ev_ack` history, last-seen age), a cross-host inbox aggregate and a small per-host session cache in TetherClient; the iOS app renders shared status badges, Review/swipe/context/VoiceOver row actions, an Inbox tab (badge, pending, greyed 24 h history, "Nothing needs you."), the iPad sidebar Inbox and the terminal banner, all on the shared `ApprovalCardView`. The host leaves `waiting_for_approval` for `working` when an Approval is approved or denied.

## Boundaries & Constraints

**Always:** AD-12 — state only from host fields; INV-7 — approve/deny only on the full shared card (tool, summary, full `tool_input`, session, host, cwd, age), "Approved" only from the host's `ApprovalResolved`/event, Deny never red; badge = pending count only; swipe offers only Detach and Copy last output; Swift 6 strict, warnings as errors; SwiftTerm only in its two adapter files; AD-5 unchanged (no connection in background); copy actions go through an injectable writer (tests and e2e never write the pasteboard).

**Never:** swipe-to-approve, approve-all, decisions from rows or the banner; terminal/split-shell redesign (E02); the card's states (E03.3); timings and launch counts (story 4.4); notification/APNs work (E03.4); host-side history storage; Mac cockpit changes beyond the shared badge move.

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|---|---|---|---|
| Attention order | two hosts, mixed statuses | per host: Needs approval, Waiting, Error, Running, Idle/Shell/Starting, Done; recent activity first | — |
| Review | row Needs approval with a pending card on that host | Review opens the card (iPhone sheet, iPad detail) | no card (Waiting for input) → no Review; tap opens terminal |
| Approve on iOS | pending card, Approve | sending → host `ApprovalResolved` → "Approved on {this iPhone} at …"; hook gets allow JSON | send throws → "Couldn't reach {host}…", Retry |
| Answered elsewhere | Mac answered | "Already approved on {host} at …", no buttons | — |
| Inbox | pending + resolved events | pending oldest first, then greyed 24 h history newest first; tab badge = pending; none → "Nothing needs you." above history | ring past `ev_ack` → `SessionList`, live-only history |
| Offline host | link lost, retries failed | rows greyed with last status; header `moon.zzz` "Last seen {age}" | reconnecting with cached rows → "Updated {age}" |
| ⌘I / ⌘⇧A | keyboard | Inbox / oldest pending approval (tab or sidebar) | none pending → ⌘⇧A disabled |
| Host state after answer | approve/deny | `agent_state` → `working` if no other pending Approval of that session | expired/cancelled → unchanged |

</intent-contract>

## Code Map

- `Packages/TetherCore/Sources/TetherCore/Agent/AgentStateMachine.swift` -- add the approval-answered transition.
- `Packages/TetherHost/Sources/TetherHost/Agent/ApprovalBroker.swift` (`announce`, `pending`), `Session/SessionActor.swift` (`applyAgentEvent`, `armSilenceTimer`) -- host fix.
- `Packages/TetherClient/Sources/TetherClient/HostConnection.swift` -- `connect(to:…)`/`reconnect` lack `evAck`; event dispatch at the `.event` case.
- `Packages/TetherUI/Sources/TetherUI/Host/RemoteHostLink.swift` -- iOS link: `route`, `HostMenuModel.ordered` uses, `enqueue` (drops when disconnected — not for answers).
- `Packages/TetherUI/Sources/TetherUI/Host/{HostMenuModel,SessionStatus,HostLink}.swift` -- `ordered` (to delete), activity logic to mirror, `ApprovalRelay` pattern.
- `Packages/TetherUI/Sources/TetherUI/Approvals/{ApprovalCardModel,ApprovalCardView}.swift` -- inbox (deviceID `let`), shared card.
- `Packages/TetherUI/Sources/TetherUI/Pairing/DevicePairingModels.swift` -- `PairedHostsModel` creates links, `maintain`/`connectionEnded`, `RemoteHostConnector.dial`.
- `Apps/TetherMac/StatusBadge.swift` -- badge to move to TetherUI (Mac `Tone.color` would clash).
- `Apps/TetheriOS/{SessionsView,AdaptiveShell,RootView,WindowNavigation,TerminalScreen,AppModel}.swift` -- rows, sidebar, tabs, `DebugWindow`, shortcuts (⌘⇧A placeholder), terminal overlay.
- `Scripts/e2e-ios-ipad.sh`, `e2e-ios-duo.sh`, `e2e-mac-approvals.sh` -- e2e patterns (smoke tetherd, pairing via `DebugPairing`, window command file, hook curl with exported token).

## Tasks & Acceptance

**Execution:**
- [x] `AgentStateMachine.swift`, `SessionActor.swift`, `ApprovalBroker.swift`, tests -- `approvalAnswered()` moves `waitingForApproval` → `working` after an approve/deny when the session has no other pending Approval; `SessionUpdate` sent, silence timer armed; expiry unchanged -- Mac dot bug.
- [x] `docs/contracts/agent-events-v1.md` §3, `hook-api-v1.md` §6 -- document it.
- [x] `HostConnection.swift` + test -- remember the last `ev_seq`; remote connect/reconnect send `ev_ack` (0, then last+1).
- [x] `Packages/TetherClient/.../HostSessionCache.swift` (new) + tests -- per-host sessions + `seenAt` JSON in the App Group dir; save/load/remove for several hosts.
- [x] `HostMenuModel.swift`/`SessionStatus.swift` -- extract activity tracking (`SessionActivity`) shared by both models; drop `ordered`.
- [x] `RemoteHostLink.swift` -- attention order, activity, `inbox` (device id set on adopt), approval routing and direct answers (throwing), `lastSeen`, cache seed, `lastOutput(of:)`.
- [x] `Approvals/CockpitInbox.swift` (new) -- cross-host pending (oldest first) + history (newest first) + badge; `oldestPending`.
- [x] `TetherUI/Host/StatusBadge.swift` (moved, shared) -- Mac uses it.
- [x] TetherUI tests -- order on iOS link, inbox via link (device id, answer path, host-down), aggregate, offline header text, `ordered` gone.
- [x] `Apps/TetheriOS/CockpitViews.swift` (new), `SessionsView.swift`, `AdaptiveShell.swift`, `RootView.swift`, `WindowNavigation.swift`, `TerminalScreen.swift`, `AppModel.swift` -- rows (badge, rule, Review, swipe, context menu, AX element and actions, AX-size stacking, greyed offline), host headers, Inbox tab with badge and approval sheet, iPad sidebar Inbox + approval detail, banner, ⌘I/⌘⇧A, Open in new window, cache save/load, DEBUG `inbox`/`approve`/`deny`/`review` commands and inbox state.
- [x] `Apps/TetheriOSTests/TetheriOSTests.swift` -- window commands for ⌘I/⌘⇧A, copy writer.
- [x] `Scripts/e2e-ios-cockpit.sh` (new) -- smoke tetherd, iPhone + iPad + iPhone Duo (inner), screenshots `docs/screenshots/ios-cockpit-*.png`; `e2e-mac-approvals.sh` asserts the glyph returns to normal.

**Acceptance Criteria:**
- Given four sessions with real hook events (permission, input, working, idle) on a smoke tetherd, when the iPhone opens Sessions, then the order is Needs approval, Waiting for input, Running, Idle, and the Needs approval row has Review.
- Given a real PermissionRequest, when the simulator approves (then denies a second one) from the card, then the hook's HTTP answer is exactly the allow (then deny) JSON, the card reads "Approved/Denied on {device} at …" only after that, and the session leaves Needs approval.
- Given pending and answered approvals, when the Inbox opens, then pending come first, then greyed history with who answered where; the tab/sidebar badge counts pending only; with none pending it reads "Nothing needs you.".
- Given an iPad (and iPhone Duo inner display) at regular width, when the app opens, then the sidebar shows Inbox with its count, sessions by host, Settings; ⌘⇧A opens the oldest approval in the detail; the selected session's terminal shows the approval banner.
- Given the Mac approves a request, then the menu bar glyph returns to normal (host `agent_state` working).

## Implementation Notes

- Deviation (caller's order): route `full` calls for an implementing subagent and review subagents; the headless orchestrator (owner's delegated autonomy) forbade spawning them, so the plan was implemented and quick-reviewed inline. Plan checkpoint self-approved under that autonomy (2026-12-02).
- Prerequisite E03.3 (`blocked` on hitl/plugin trust) never built the iOS card placement; this story places the shared `ApprovalCardView` on iOS itself (Inbox detail, Review sheet, iPad detail).
- Mac dot bug, host fix: `AgentStateMachine.approvalAnswered()` + `SessionActor.approvalAnswered()`, called by `ApprovalBroker.announce` for approved/denied when no other Approval of the session is pending. `ApprovalAgentStateTests` (3 tests) fail without it (checked by disabling the call: "Expectation failed … == .working"). `agent-events-v1.md` §3 keeps `approval_resolved` "unchanged" in the event table (the doc-driven `AgentStateTableTests` parse it) and documents the broker transition in the notes; `e2e-mac-approvals.sh` step 3 now waits for `glyph normal`.
- Client: `HostConnection.lastEventSeq`/`eventAck`; remote `connect(to:…, evAck:)` and `reconnect()` send it (connector passes `eventAck` on first dial). `HostSessionCache` (TetherClient, `sessions-cache.json`, 0600, App Group) saved on background, seeded at launch.
- TetherUI: `SessionActivity` extracted and shared by `HostMenuModel` and `RemoteHostLink`; `HostMenuModel.ordered` removed. `RemoteHostLink`: attention order, announcements, `inbox` (device id set on adopt), direct throwing answers (`RemoteApprovalRelay`), `lastSeen`, `seed`/`cacheSnapshot`, `header(_:now:)` ("Connecting to…", "Updated {age} ago", `moon.zzz` "Last seen {age} ago"), `pendingApproval(for:)`, `holdsTerminal`/`lastOutput`. `CockpitInbox` merges hosts (pending oldest first, history newest first, badge). `StatusBadge` moved to TetherUI and shared by the Mac.
- iOS: `CockpitViews.swift` (rows with rule, badge, Review, AX element + custom actions, AX-size stacking, greyed when not live; Inbox list; approval detail with haptics; banner; Copier; Open in New Window via `NSUserActivity` declared in `NSUserActivityTypes`), Inbox tab with badge, iPad sidebar Inbox with count and Inbox/approval detail, Review sheet, ⌘I and ⌘⇧A (enabled when something is pending), swipe Detach/Copy last output only, context menu Open in New Window/Copy cwd. DEBUG window driver: `approve|deny <rid|oldest>`, `review|copy-cwd|copy-output|detach|open-new-window <name>`, `tab`, `close-sheet`, cockpit state.
- Surprise: a path-bound `NavigationStack` in the split view's Inbox detail trapped SwiftUI (`NavigationColumnState.boundPathChange`, crash report) when the detail swapped to a terminal; the split detail now switches on `inboxPath` without a bound path.
- Surprise: "Copy last output" read the terminal buffer on every row render; rows now only check `holdsTerminal`, the text is read when the action runs.
- Surprise: the first full chained cockpit run stalled ~90 min on `simctl io screenshot` while the Mac's display slept; `shot()` now gives up after 60 s and the verification ran under `caffeinate -dims` (process-scoped). The final screenshots come from the green per-device runs (iPhone, iPad, Duo); shot 7 predates the added `live` wait and shows the terminal still connecting under the banner.
- `TetherMacTests.statusColoursResolvePerAppearance` now reads the shared TetherUI token (`NSColor(Tone.color)`).
- Not done / limits: the tab bar badge stays system red under the Liquid Glass tab bar (`UITabBarItem.appearance().badgeColor` is ignored there) and the sidebar count is the stock grey badge, not DESIGN's orange; first-run history replay costs up to the 10 000-event ring once per app run (deferred); real taps, swipes, VoiceOver, AX5 layouts, real ⌘I/⌘⇧A presses and Open in New Window on a device need a person.

## Plan Change Log

## Review Triage Log

### 2026-12-02 — Review pass
- verdicts: 4 findings — high 0, medium 0, low 3, false 0, maybe-false 1
- findings:
  - `[low]` `[patch]` The split view's Inbox detail used a path-bound NavigationStack that trapped SwiftUI when the detail swapped to a terminal (crash report `NavigationColumnState.boundPathChange`, found by the iPad e2e) — the split detail now switches on `inboxPath` with an Inbox back button; `select` clears `inboxPath`; iPad e2e green after.
  - `[low]` `[patch]` Rows read the terminal buffer (`outputText`) on every render to decide "Copy last output" — rows now check `holdsTerminal`; the text is read when the action runs.
  - `[low]` `[defer]` Inbox badges are stock red/grey, not DESIGN's orange (`badgeColor` ignored by the Liquid Glass tab bar) — recorded in `deferred`.
  - `[maybe-false]` `[reject]` A second PermissionRequest of the same session folded between one Approval's resolution and its announce could be overwritten to `working` while the new one is pending — needs two permission requests of one session inside one broker turn (Claude Code serializes permission prompts); if real it is low and the fix adds locking across bridge and broker, so rejected with this note.

## Design Notes

- Host fix over a client-only glyph fix: a client fix would leave rows on "Needs approval" on every cockpit (AD-12 forbids clients deriving state). EXPERIENCE's diagram has `NeedsApproval → Running: approved / denied / expired`; expired keeps `waiting_for_approval` because the hook then returns no decision and Claude Code shows its local prompt (the owner really is needed at the Mac).
- Activity: one `SessionActivity` value type used by `HostMenuModel` and `RemoteHostLink` (consolidate instead of a second copy).
- iOS answers go straight to the connection (like the Mac's `ApprovalRelay`), never through `enqueue`.
- History needs replay: remote `Hello.ev_ack` 0 on the first connect costs up to the 10 000-event ring once per app run (deferred risk, recorded).
- "Copy last output" only when this device holds the session's terminal (open or cached); otherwise omitted. Detach only when the session is open in this window.
- Open in new window: a `UISceneSessionActivationRequest` carrying a user activity with the route; the new window reads it.
- Owner autonomy: plan checkpoint approved by the agent under the owner's delegated full autonomy (headless run, 2026-12-02); implemented and reviewed inline, no subagents, by the caller's order.

## Verification

**Commands:**
- `swift test` in `Packages/TetherCore`, `TetherHost`, `TetherClient`, `TetherUI` -- all pass.
- `Scripts/check-boundaries.sh`, `check-licenses.sh`, `check-telemetry.sh`, `Scripts/tests/run-gate-tests.sh` -- exit 0.
- `xcodegen generate`; `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test` -- TEST SUCCEEDED.
- TetheriOS simulator build; `Scripts/test-ios.sh` -- pass.
- `Scripts/e2e-ios-cockpit.sh --shots docs/screenshots` (new), regressions `e2e-ios-terminal.sh`, `e2e-ios-ipad.sh`, `e2e-mac-approvals.sh` -- exit 0.

**Manual checks (if no CLI):**
- Real swipes, VoiceOver, AX5 stacking, Open in new window on a device, real keyboard ⌘I/⌘⇧A (need a person).

## Auto Run Result

Status: built

- Summary: iOS cockpit on the shared models — Sessions by host in the 4.1 attention order with shared status badges, orange rule, Review (opens the shared card as a sheet), swipe Detach/Copy last output only, context menu Open in New Window/Copy cwd, one VoiceOver element with Open/Review approval/Copy last output, AX-size stacking, greyed rows with "Updated/Last seen {age}" headers backed by a per-host session cache; Inbox tab (badge = pending, pending oldest first, greyed 24 h history with who answered where, "Nothing needs you."), iPad/Duo sidebar Inbox with count, approval detail, terminal approval banner, ⌘I/⌘⇧A. Approvals answered in-app as this device (direct, throwing sends; "Approved" only from the host). Mac dot bug fixed on the host: an approved/denied Approval moves the session to `working` (expired/cancelled unchanged).
- Files: TetherCore `AgentStateMachine` (+test); TetherHost `ApprovalBroker`, `SessionActor` (+`ApprovalAgentStateTests`); TetherClient `HostConnection` (ev_ack), `HostSessionCache` (+tests); TetherUI `SessionStatus` (`SessionActivity`), `HostMenuModel` (`ordered` removed), `RemoteHostLink`, `CockpitInbox`, `StatusBadge` (moved), `ApprovalCardModel` (device id), `DevicePairingModels` (+`IOSCockpitTests`); iOS `CockpitViews` (new), `SessionsView`, `AdaptiveShell`, `RootView`, `WindowNavigation`, `TerminalScreen`, `AppModel`, `TetheriOSApp`, Info.plist/project.yml (`NSUserActivityTypes`) (+tests); Mac `StatusBadge`, tests; `Scripts/e2e-ios-cockpit.sh` (new), `e2e-mac-approvals.sh` (glyph assertion); docs agent-events §3, hook-api §6, tsp-v1 §8; `docs/screenshots/ios-cockpit-1…8.png`.
- Review (quick, inline): 2 patches (low), 1 deferred (low; plus the ring-replay cost recorded in `deferred`), 1 rejected (maybe-false race, reason in triage log). Follow-up review recommended: false (no high, no medium patched).
- Verification (2026-12-02, real exit codes): `swift test` TetherCore 0 (98+20), TetherHost 0 (182), TetherClient 0 (37), TetherUI 0 (134; one earlier run hit the pre-existing grace-timer test `connectionLossShowsTheCapsuleAfterTheGraceAndReattachResets`, green on rerun); check-boundaries/licenses/telemetry 0, run-gate-tests 0 (25/25); `xcodegen generate` 0; TetherMac `build test` 0 (26 swift-testing tests, TEST SUCCEEDED; owner's running app PID untouched); TetheriOS simulator build 0; `Scripts/test-ios.sh` 0 (7 tests); `e2e-ios-cockpit.sh` 0 per device (`--only iphone`, `--only ipad`, `--only duo`: exact allow/deny JSON four times, rows order, badge, history, Copy cwd, ⌘⇧A, banner, Open in New Window); regressions `e2e-ios-terminal.sh` 0, `e2e-ios-ipad.sh` 0, `e2e-mac-approvals.sh` 0 (now asserts the glyph returns to normal).
- Residual risks / needs a person: real taps on Review inside a row, swipes, VoiceOver and AX5 layouts, real ⌘I/⌘⇧A, Open in New Window and haptics on a device; badge colours (deferred); a single full three-device run of `e2e-ios-cockpit.sh` without `--only` did not complete (display-sleep stall, now guarded) and was not repeated.
