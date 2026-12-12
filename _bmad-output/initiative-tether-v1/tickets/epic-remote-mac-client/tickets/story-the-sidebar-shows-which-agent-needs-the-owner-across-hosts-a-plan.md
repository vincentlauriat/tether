---
title: 'Tether Remote attention: status tabs, marks and ring, notification panel, Mac notification, New/Restart/Delete'
type: feature
ticket: '2'
created: '2026-12-11'
status: built
baseline_revision: '40e4374122de5802d5a0beefb4e762fa67f918db'
route: full
route_source: auto
risk: medium
review: quick
review_source: pinned
lenses_ran: [quick]
review_loop_iteration: 0
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md'
  - '{project-root}/docs/contracts/agent-events-v1.md'
---

<frozen-after-approval reason="human-owned intent — do not modify unless human renegotiates">

## Intent

**Problem:** Tether Remote (story 5.1) lists sessions but does not say which agent needs the owner, cannot answer an approval, and cannot start, restart or delete a session.

**Approach:** Shared, tested models in TetherUI (attention state, event line, session commands, New Session and folder browsing moved out of the iOS app), and thin macOS views in `Apps/TetherRemote` over them: status tabs with an attention mark, a ring on the pane, an inspector notification panel (⌘⇧I) with the shared approval card, ⌘⇧U, a local notification in background, and New Session / Restart / Delete.

## Boundaries & Constraints

**Always:**
- iOS keeps exact behaviour and strings: its views call the moved models; tests assert the iOS sentences as literals.
- Attention is derived from current state (pending approval cards, sessions whose `SessionStatus.needsYou`), never from replayed `Event`s; a read set clears marks. Keys include the entry date so a session that waits again is unread again.
- Agent text is rendered with `Text(verbatim:)`; the event line reads only `kind` and the attrs `tool`, `notification_type`, `outcome`, `agent_type`, `reason`; notifications never carry the approval summary or tool input.
- A host feature not listed in `Welcome.features` is not offered.
- Commits conventional, English, no `Co-Authored-By`.

**Never:**
- Split panes, layout restore, multiple windows, DMG (story 5.3). APNs to the Mac.
- Touch tetherd, TetherHost, TetherMac, the iOS keystroke path, or the owner's stores.
- Drive the owner's UI; checks run through tests, builds and offscreen renders.

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|----------|--------------|---------------------------|----------------|
| Approval raised | `ApprovalRequest` on host B, session not selected | tab marked, panel item unread at top, badge count | — |
| Approval answered elsewhere | `ApprovalResolved` from iPhone while card shown in panel | card reads "Already approved on iPhone…" and stays under Answered | — |
| Waiting for input | session moves into Waiting for input | tab marked; ring if it is the shown pane | — |
| Focus | owner selects the tab, types or clicks in the pane, or the window becomes key on it | mark and ring cleared | — |
| Waits again | same session leaves then re-enters Waiting for input | unread again | — |
| Reconnect | Welcome replays pending approvals already known | no new notification, read state kept | — |
| Background | app inactive, new unread item | one local notification; click selects the session | permission denied → nothing |
| New Session | host lists `session.create` (+`folder.list`) | preset + browsed folder → session opens | launch_failed → iOS sentence |
| Restart/Delete | running session | confirmation as iOS; delete of shown session clears it | iOS failure sentences |

</frozen-after-approval>

## Code Map

- `Packages/TetherUI/Sources/TetherUI/Host/RemoteHostLink.swift` -- `route(.event)`: add per-session latest `EventMessage` (`lastEvent(of:)`, newest `at` wins, retained with sessions). `sessions` already attention ordered; `inbox.pending`, `lastActivity(of:)`, `can*` feature gates, `createSession/restartSession/removeSession/listFolders` reused.
- `Packages/TetherUI/Sources/TetherUI/Host/HostSidebar.swift` -- extend `Tab` with `status`, `eventLine`; groups keep link order.
- `Packages/TetherUI/Sources/TetherUI/Approvals/ApprovalCardModel.swift`, `ApprovalCardView.swift`, `CockpitInbox.swift` -- shared card and inbox; `inbox.card(id)` survives resolution until prune.
- `Packages/TetherUI/Sources/TetherUI/Host/SessionStatus.swift`, `StatusBadge.swift` -- status vocabulary, `needsYou`, `Tone.color`.
- `Apps/TetheriOS/SessionCommands.swift`, `NewSessionSheet.swift`, `FolderBrowserView.swift` -- logic to move into TetherUI; iOS keeps views/navigation.
- `Apps/TetherRemote/*` -- 5.1 shell: `RemoteAppModel` (selection, pane), `RemoteWindow`/`RemoteSidebar`, `RemoteTerminalPane` (`onFocus`), `TetherRemoteApp` (commands, delegate).
- Do not edit: `HostLink.swift`/TetherMac, `TerminalSessionModel` input path, TetherHost.

## Tasks & Acceptance

**Execution:**
- [x] `Packages/TetherUI/Sources/TetherUI/Host/AgentEventLine.swift` + `RemoteHostLink.swift` -- event text per kind; link keeps latest event per session -- tab's event line.
- [x] `Packages/TetherUI/Sources/TetherUI/Host/AttentionModel.swift` -- `@Observable` `AttentionModel`: `update(links:now:) -> [Item]` (newly seen unread items), `items` newest first, `isUnread(route)`, `markRead(hostID:sessionID:)`, `mostRecentUnread`, `unreadCount`, `answered` (recently resolved approval ids, cleared by `clearAnswered()`) -- marks, ring, panel, ⌘⇧U, notifications.
- [x] `Packages/TetherUI/Sources/TetherUI/Host/HostSidebar.swift` -- `Tab.status`, `Tab.eventLine`.
- [x] `Packages/TetherUI/Sources/TetherUI/Host/SessionCommands.swift` -- `SessionCommandHost` protocol (RemoteHostLink conforms); public `SessionCommand` (moved texts) with `perform(on:) async -> Outcome`; `NewSessionModel`; `FolderBrowserModel` (generation guard, notice/failure, `join`, `lastComponent`).
- [x] `Packages/TetherUI/Tests/TetherUITests/AttentionModelTests.swift`, `SessionCommandsTests.swift`, `HostSidebarTests.swift` (extend) -- red first; iOS sentences as literals; fake `SessionCommandHost`.
- [x] `Apps/TetheriOS/SessionCommands.swift`, `NewSessionSheet.swift`, `FolderBrowserView.swift` -- use shared types; same behaviour.
- [x] `Apps/TetherRemote/RemoteAppModel.swift` -- attention model fed by observation tracking; select/jump/markRead; local notifications (`UNUserNotificationCenter`, inactive app only); key/mouse monitor marks shown session read.
- [x] `Apps/TetherRemote/RemoteWindow.swift` -- tab row (status badge, event line, mark), host "+" and tab context menu (Restart/Delete with confirmations and failure alert), toolbar bell with count, inspector panel.
- [x] `Apps/TetherRemote/NotificationPanel.swift`, `NewSessionView.swift` -- panel (Needs you: approval cards with host/session + Show; attention rows; Answered section with Clear), New Session sheet with folder browser sheet.
- [x] `Apps/TetherRemote/RemoteTerminalPane.swift`, `TetherRemoteApp.swift` -- ring overlay; commands ⌘⇧I, ⌘⇧U, New Session ⌘N; delegate sets notification delegate.
- [x] `README.md`, `ARCHITECTURE_EN.md`, `ARCHITECTURE.md` -- 5.2 features and attention decision.

**Acceptance Criteria:**
- Given two hosts with mixed sessions, when the sidebar shows them, then each tab shows name, folder, status label and symbol and the latest event line, in attention order per host.
- Given a pending approval or a waiting session, when it arrives, then its tab is marked and the shown pane ringed; selecting/typing/answering clears both.
- Given approvals on several hosts, when the panel opens (toolbar or ⌘⇧I), then they are listed newest first with host and session, answerable with the shared card; an approval answered elsewhere reads as already answered; ⌘⇧U selects the most recent unread.
- Given the app inactive, when an approval arrives, then one local notification is posted and its click selects the session.
- Given a host with the features, when the owner creates (with browsed folder), restarts or deletes, then it works with iOS confirmations and messages; without a feature it is not offered.
- Given the iOS app, when built and TetheriOSTests run, then both pass.

## Implementation Notes

- `AttentionModel` tracks each waiting episode from the first update that sees it (start = the session's last activity then, kept until the status changes), so a `notification`/`subagent_finished` event while still waiting does not make a new key.
- Two arrival orders are handled and tested both ways: a card that arrives for a Needs approval already shown continues the same item (no second notification, read carries over); a Needs approval left behind by a card approved or denied in this episode (before the host's `SessionUpdate{working}`) is not an item. Expired or cancelled cards leave the Needs approval item (the agent's own prompt shows on the host).
- `RemoteHostLink.lastEvents` keeps only events that have a line (`AgentEventLine.text != nil`), so `notification`/`other` do not blank a tab's line; kept only for listed sessions.
- Reading by input follows the frozen matrix ("types or clicks in the pane"): the local `NSEvent` monitor reads only when the terminal is first responder (keys) or the click lands in the pane's host view; a sidebar click reads through selection instead.
- `sessionCommandDialogs` / `sessionCommandFailureAlert` moved to TetherUI with `SessionCommand` (identical text); iOS keeps `run(on:navigation:follow:)` as an extension over `perform(on:)`, so `SessionsView` and `TerminalScreen` are unchanged.
- `NewSessionModel.begin(on:)` and `FolderBrowserModel.open(_:)` set `starting` / `loading` (and the generation) synchronously before the host call, as the iOS views did; `start(on:)` / `load(_:)` are their awaited forms.
- A clicked notification whose session is not listed yet (launch by the click, or before the host's `Welcome`) is kept and selected once the session appears; the notification delegate is set in `applicationWillFinishLaunching`.
- `SessionStatus.ColorToken.onStatusApproval` added in TetherUI for the bell's count (DESIGN.md `on-status-approval`).

## Plan Change Log

- 2026-12-11: `tool_finished` renders "Finished {tool}" only. The Design Notes' "{tool} failed" needs the `failed` attr, which the frozen Always list does not allow the event line to read; the frozen block wins.
- 2026-12-11: the toolbar bell counts pending approvals only, and shows `bell.badge` only while one is pending (EXPERIENCE.md: "Badge = pending count only", badges for anything else banned); `unreadCount` drives the bell's accessibility label and ⌘⇧U.
- 2026-12-11: Tool-less fallbacks added to the event line ("Finished a tool", "Asked for permission", "Approval requested", bare outcome verb).

## Review Triage Log

### 2026-12-11 — Review pass (quick)
- verdicts: 5 findings — high 0, medium 3, low 2, false 0, maybe-false 0
- findings:
  - `[medium]` `[patch]` ⌘⇧U did nothing when the newest unread item had no listed session (`mostRecentUnread.route == nil`) although older routable unread items existed — patched: `mostRecentUnread` takes the newest unread item with a route.
  - `[low]` `[patch]` `AgentEventLine` read a missing or unknown `approval_resolved` outcome as "Cancelled" — patched: only `cancelled` reads "Cancelled"; otherwise "Approval resolved".
  - `[medium]` `[patch]` `NewSessionModel.begin` reset `starting` on success before the caller dismissed, re-enabling Start for a main-actor hop (iOS kept it disabled until dismiss) — patched: `starting` stays true on success.
  - `[medium]` `[patch]` Sessions seeded from the launch cache of a host not yet live became attention items (marks, panel rows, ⌘⇧U) — patched: session items only for hosts seen live in this run.
  - `[low]` `[reject]` `resolvedSeenAt` keyed by request id only, not host — request ids are UUIDv7 minted per host; a cross-host collision is not a realistic case, and the fix adds keying churn.

## Design Notes

Decisions taken under the owner's autonomy grant (no human in this run):
- Attention items: one per open approval card (key `requestID`, date `createdAt`) and one per session in Waiting for input, or Needs approval with no card (key session + episode start, the session's `lastActivity` when first seen). Error is not an attention item (story names approvals and waiting agents).
- Read = focus: selection (sidebar, panel, ⌘⇧U, notification), the window becoming key on the pane, a key or mouse down in the window while the session is shown. No hook in the shared input path.
- Panel = SwiftUI `inspector`, sections "Needs you" and "Answered" (approvals that left pending while this run watched them, card kept via `inbox.card(id)`, Clear button).
- Notifications for every new unread item while `NSApp.isActive == false`; title "{agent} needs approval" / "{agent} is waiting for input", body "{session} on {host}"; authorization asked once after load.
- Event line: `tool_finished` "Finished {tool}" ("{tool} failed"), `permission_requested` "Asked to use {tool}", `input_needed` "Needs input", `idle_reminder` "Waiting for a prompt", `turn_finished` "Finished its turn", `prompt_submitted` "Working on a prompt", `session_started` "Started", `session_ended` "Ended", `subagent_finished` "Subagent finished", `approval_raised` "Approval requested: {tool}", `approval_resolved` "{Approved|Denied|Expired|Cancelled}: {tool}", others nil.

## Verification

**Commands:**
- `swift test --package-path Packages/TetherUI` -- all pass, new suites included.
- `swift test --package-path Packages/TetherClient` -- all pass.
- `xcodegen generate` then `xcodebuild -derivedDataPath <scratch>/dd -scheme TetherRemote|TetherMac -configuration Debug build` -- BUILD SUCCEEDED.
- `xcodebuild ... -scheme TetheriOS -destination 'platform=iOS Simulator,name=<iPhone>' test` -- TEST SUCCEEDED.
- Offscreen `ImageRenderer` snapshots of tab row, ring and panel row (scratch test, not committed) -- look right.

**Run rules:**
- `-derivedDataPath /private/tmp/claude-501/s/334338310127/scratchpad/dd` for every xcodebuild; the iOS simulator may be booted for TetheriOSTests.
- Never launch Tether Remote or any app on the owner's screen, never script his UI (System Events, osascript, cmux-cua), never touch `~/Library/Application Support` data or tetherd. Visual checks: offscreen `ImageRenderer` PNGs in the scratchpad only.
- Do not commit; the orchestrating session commits.

**Manual checks (owner, hitl):**
- azuredev + minim6 paired: approval on minim6 marks tab, panel answer, iPhone shows answered; background notification click; New Session with browsed folder on azuredev; Delete.

## Auto Run Result

Status: built

- Verification after review patches: TetherUI 206 tests pass, TetherClient 42 pass; TetherRemote and TetherMac Debug builds succeed; TetheriOS tests (10) pass on iPhone 18 Pro simulator.
- Review: quick lens, 4 patches (3 medium, 1 low), 1 rejected low, 0 deferred.
- Residual: app-level focus, notifications and inspector checked only by build and offscreen renders; owner hitl checks remain. Tests written with the code (mutation check of the race rules instead of red-first).
