---
title: 'The owner opens a Mac session on the iPhone in a live terminal'
type: feature
ticket: '2'
created: '2026-12-02'
status: built
baseline_revision: '525697c75644555c48106248784ebb58fea06378'
route: full
route_source: auto
risk: high
review: quick
review_source: pinned
lenses_ran: [quick-inline]
review_loop_iteration: 0
followup_review_recommended: true
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-ios-live-terminal/tickets/story-the-owner-opens-a-mac-session-on-the-iphone-in-a-live-termin.md'
  - '{project-root}/docs/protocol/tsp-v1.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md'
warnings: [oversized]
deferred:
  - summary: >-
      Bonjour discovery is unit-tested (TXT builder, paired-only filter) but not exercised against a live mDNS service.
    evidence: |-
      The e2e runs tetherd --no-bonjour; a run on a real LAN (phone + Mac) would settle it.
    location: >-
      Packages/TetherClient/Sources/TetherClient/Discovery/HostDiscovery.swift
    severity: low
  - summary: >-
      On a real iPhone the first foreground browse raises the Local Network prompt without the "to find your Mac on
      this Wi-Fi" pre-prompt EXPERIENCE.md asks for.
    evidence: |-
      HostDiscovery.start runs in AppModel.becameActive; the simulator shows no prompt. The pre-prompt belongs with
      the permission states (story 2.3 or a UX pass).
    location: >-
      Apps/TetheriOS/AppModel.swift (becameActive)
    severity: low
  - summary: >-
      A real keystroke arriving in the same main-queue turn as a replay chunk is dropped as a replayed answer.
    evidence: |-
      SwiftTermSurface ignores input while historyDepth > 0 (pre-existing, Mac too); the debug typing hit it and now
      waits 500 ms. A user is very unlikely to type within that turn.
    location: >-
      Packages/TetherUI/Sources/TetherUI/Terminal/SwiftTermSurface.swift (feedHistory)
    severity: low
---

<intent-contract>

## Intent

**Problem:** A paired iPhone only shows whether its Macs answered; it cannot list or open their sessions.

**Approach:** Keep one live `HostConnection` per paired host (race of stored addresses plus pin-matched Bonjour services), feed a per-host session list and the shared `TerminalSessionModel`, and give the iOS app a Sessions/Settings tab shell, a session list and a full-screen terminal over a real iOS `SwiftTermSurface` with the accessory bar.

## Boundaries & Constraints

**Always:** AD-15 — only `SwiftTermSurface.swift` imports SwiftTerm; the app talks to `TerminalSurface` (additive members only). AD-6/AD-7 — attach from offset 0, replay/snapshot then live; input numbered by `HostConnection` (exactly once via `InputAck`). AD-8 — the attached terminal sends its cols×rows on live, on rotation and on keyboard show/hide. AD-19 — the client dials only stored addresses and Bonjour services whose TXT `id` is a paired `host_id`, always pinning the host SPKI. UXD-10 — no session creation on iOS. Opaque terminal, glass capsule and accessory bar (DESIGN.md).

**Never:** reconnect backoff, resume capsules, input queue cap UI, gap marker (story 2.3); gestures, paste confirmation, clipboard (2.4); multi-client size ownership (2.5); iPad split view (2.6); agent statuses/attention sort (E04). No change to the Mac Unix-socket path of `HostConnection`.

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|---|---|---|---|
| Race | addresses [silent, live] | live wins ≈250 ms later; silent attempt cancelled | all fail → offline |
| Bonjour | service TXT id = paired host | added to the race, pin checked in TLS | other id / no id → never dialled |
| Sticky Ctrl | tap Ctrl, type `c` | sends 0x03, Ctrl released | double-tap locks until tapped again |
| Alt | tap Alt, type `x` | sends ESC `x` | — |
| Not live | typing while connecting | held, sent once live | — |
| Exited | open exited session | grid + "Exited with status {code} at {time}", Copy output, Close | — |
| Empty | host with 0 sessions | "No sessions on {host}" / "Start one from the Tether menu on your Mac." | — |

</intent-contract>

## Code Map

- `Packages/TetherCore/Sources/TetherTransport/TLSTransport.swift` -- `TLSClient.connect(host:)` builds an `NWConnection`; add an `NWEndpoint` overload. `TLSListener.Configuration`/`NWListener.Service`: add a TXT record.
- `Packages/TetherHost/Sources/TetherHost/Server/TSPServer.swift` -- `startRemote` advertises TXT `id=<host_id>`.
- `Packages/TetherClient/Sources/TetherClient/Pairing/AddressRace.swift` -- race over strings; generalise to `NWEndpoint`s (strings map to host:port).
- `Packages/TetherClient/Sources/TetherClient/HostConnection.swift` -- `connect(to:pin:identity:)`: add Bonjour endpoints; Unix path untouched.
- `Packages/TetherUI/Sources/TetherUI/Pairing/DevicePairingModels.swift` -- `PairedHostsModel` / `RemoteHostConnector`: grow per-host links.
- `Packages/TetherUI/Sources/TetherUI/Host/HostLink.swift` -- Mac pattern to mirror (ordered command stream, terminal routing, reattach on Welcome).
- `Packages/TetherUI/Sources/TetherUI/Host/HostMenuModel.swift` -- `apply(SessionUpdate)` duplicated in `TerminalSessionModel`; consolidate into one `SessionInfo` extension.
- `Packages/TetherUI/Sources/TetherUI/Terminal/{TerminalSurface,SwiftTermSurface,TerminalSessionModel}.swift` -- iOS branch is headless today.
- `Apps/TetheriOS/{RootView,HostsView,AppModel}.swift` -- current single "Macs" list.

## Tasks & Acceptance

**Execution:**
- [x] `TLSTransport.swift` -- endpoint overload of `TLSClient.connect`; listener TXT record -- Bonjour dial + pin.
- [x] `TSPServer.swift` + test -- advertise `id=<host_id>`.
- [x] `AddressRace.swift`, `Discovery/HostDiscovery.swift` (new), `HostConnection.swift` + tests -- endpoint race (silent first address), NWBrowser filtered by paired ids.
- [x] `TerminalSurface.swift`, `SwiftTermSurface.swift` -- iOS `view`, `send(key:)`, `paste()`, `inputAccessory`; real iOS `TerminalView`.
- [x] `Terminal/TerminalKeyboard.swift` (new) + tests -- sticky Ctrl/Alt state machine and byte transform; key repeat timing.
- [x] `TerminalSessionModel.swift` + tests -- host name in the capsule, keyboard transform, input held until live.
- [x] `Host/RemoteHostLink.swift` (new), `DevicePairingModels.swift`, `Host/SessionInfo+Update.swift` (new) + tests -- per-host session list kept by Welcome/SessionList/SessionUpdate, terminal routing, reattach on Welcome.
- [x] `Apps/TetheriOS/*` -- TabView (Sessions, Settings), session list with sections per host and empty state, capsule header, `TerminalScreen` (tab bar hidden, back = detach, footer actions), UIKit accessory bar (Esc/Ctrl/Tab fixed; ↑↓←→ Alt | ~ / - Paste scrolling; dismiss; long-press repeat; hidden with a hardware keyboard), DEBUG open-and-type hook.
- [x] `Packages/TetherHost/Tests/TetherHostTests/RemoteTerminalTests.swift` (new) -- attach over mutual TLS, typed bytes once, 1 MiB burst byte-for-byte vs `scrollback.log`.
- [x] `Scripts/e2e-ios-terminal.sh` (new) -- simulator e2e + screenshots.

**Acceptance Criteria:**
- Given a paired host with one silent and one live address, when the app connects, then the live one wins within ~1 s and the silent attempt is cancelled.
- Given a connected host, when Sessions shows, then the tab bar has Sessions and Settings and each host lists its sessions (name, cwd basename, Running/Exited) updated by `SessionUpdate`; no control creates a session.
- Given a running session with output, when its row is tapped, then the terminal shows the current screen then live output, tab bar hidden; Back/edge swipe detaches.
- Given the terminal on the simulator, when a command is typed, then its output appears and the PTY received each byte once.
- Given an exited session, when opened, then the footer and Copy output/Close show.
- Given the app launching, when the link is not up, then "Connecting to {host}…" shows and input is held.

## Implementation Notes

Plan checkpoint: pre-approved by the orchestrator (headless, 2026-12-02) for a plan consistent with AD-1/AD-15 (SwiftTerm only behind `TerminalSurface`), AD-6/AD-7, AD-8, `tsp-v1.md` and DESIGN/EXPERIENCE (opaque terminal, accessory bar with sticky Ctrl/Alt, Esc/Tab/arrows, capsule, sessions list). This plan follows them; approval recorded.
Run mode: the caller asked for no sub-agents; implementation and the quick review are inline (overrides the workflow's subagent steps).
Before the story (separate commits, Step 0 of the run): loopback-only QR advertises 127.0.0.1 only; host display name in the QR (`name`) and `Welcome.host_name`; `host.devices.last_seen_at` so the pairing e2e waits for the reconnect instead of a 4 s timer (the committed "Connecting…" shot came from that timer; two diagnostic relaunches reached Connected in 1–2 s, no app bug reproduced).

- Tracer bullet first: per-host `RemoteHostLink` (sessions + terminal routing, mirrors the Mac `HostLink`) adopted by `PairedHostsModel` after each connect; iOS `SwiftTermSurface` is now a real `TerminalView` (no `isOpaque`: SwiftTerm paints the background through its layer and needs a non-opaque view, the first e2e shot was black).
- `TerminalSessionModel` holds input while not live (≤ 256 bytes, flushed after the size on live, cleared on close); the Mac's terminal windows get the same rule (test expectation updated: input after the live resize).
- `AddressRace` races `NWEndpoint`s and cancels in-flight losers (`TLSClient.connect(to:)` cancels its `NWConnection` with the task); proven by a silent loopback listener that sees EOF ≈ at once (test fails with cancellation removed).
- Bonjour: `HostServiceTXT` (`id=<host_id>`) advertised by `TSPServer.startRemote`; `HostDiscovery` (NWBrowser, foreground only) keeps paired services and `RemoteHostConnector` adds the match to the race. Not exercised live (e2e is `--no-bonjour`).
- DEBUG terminal hook: `tmp/tether-debug-terminal.json` opens the named session like a row tap and types through `surface.send(key:)` (SwiftTerm view → delegate → `onInput` → model → link). The script is loaded in the tab shell's task (loading it in the root task raced the open).
- Files: TetherCore `Protocol/HostServiceTXT.swift`, `TetherTransport/TLSTransport.swift`; TetherHost `Server/TSPServer.swift`, tests `RemoteTerminalTests.swift`; TetherClient `HostConnection.swift`, `Pairing/AddressRace.swift`, `Discovery/HostDiscovery.swift`, tests `AddressRaceTests.swift`, `PairingE2EHelperTests.swift`; TetherUI `Host/{RemoteHostLink,SessionInfo+Update,HostMenuModel}.swift`, `Pairing/DevicePairingModels.swift`, `Terminal/{TerminalSurface,SwiftTermSurface,TerminalSessionModel,TerminalKeyboard,TerminalTheme}.swift` + tests; `Apps/TetheriOS/{AppModel,RootView,SessionsView,TerminalScreen}.swift`; `Scripts/e2e-ios-terminal.sh`; `docs/protocol/tsp-v1.md`; `docs/screenshots/ios-terminal-*.png`.

## Plan Change Log

## Review Triage Log

### 2026-12-02 — Review pass
- verdicts: 6 findings — high 1, medium 1, low 4, false 0, maybe-false 0
- findings:
  - `[high]` `patch` iOS terminal rendered black (dark text unreadable): `isOpaque = true` on SwiftTerm's view, which paints its background through the layer — removed; layer and canvas take the theme background; e2e screenshot re-checked.
  - `[medium]` `patch` DEBUG typing was dropped: sent while the replay was still drawing (`historyDepth`) — typed 500 ms after live; e2e: command echoed 1, `42` x1.
  - `[low]` `patch` input held while connecting survived `close()` and would flush into a reopened terminal — cleared on close.
  - `[low]` `defer` Bonjour discovery not exercised live (see `deferred`).
  - `[low]` `defer` Local Network prompt without the UX pre-prompt (see `deferred`).
  - `[low]` `defer` keystroke in the same main turn as a replay chunk is dropped (pre-existing; see `deferred`).

## Design Notes

- Race winner = first pinned TLS handshake; losing attempts still in flight are cancelled at once (not left to their 10 s timeout). `Welcome` is not raced: every candidate is the same pinned host, so the first handshake is also the first `Welcome`; a pinned host that then refuses is the revoked case of 2.1.
- Bonjour: the host advertises TXT `id=<host_id>` (tsp-v1 §1); the client browses only in the foreground (AD-5) and dials only services whose `id` is a paired host, pinning its SPKI. Tests cover the TXT builder and the filter, not live mDNS.
- Sticky Ctrl/Alt drive SwiftTerm's own `controlModifier`/`metaModifier` (applied to the next typed character only, so query answers and pastes are untouched) through additive `TerminalSurface` members; the one-shot/locked state machine lives in TetherUI and re-arms on reset when locked.
- `SessionInfo.applying(_:)` replaces the two copies of the `SessionUpdate` merge (union of fields: agent state, `hook_silent`, cols/rows).
- DEBUG hook (simulator only): a one-shot file opens a session and types through the surface's input callback, the path a keystroke takes.
- e2e isolation: smoke tetherd with `HOME`/`SHELL=/bin/sh` in the temp dir; session created with a temp `cwd` and a name; typed `echo $((6*7))` must print `42` (host `scrollback.log` and screenshot).

## Verification

**Commands:**
- `swift test --package-path Packages/{TetherCore,TetherHost,TetherClient,TetherUI}` -- all pass.
- `Scripts/check-boundaries.sh && Scripts/check-licenses.sh && Scripts/check-telemetry.sh` (+ self-tests) -- pass.
- `xcodegen generate`; TetheriOS `generic/platform=iOS Simulator` build; `Scripts/test-ios.sh`; TetherMac build + test -- exit 0.
- `Scripts/e2e-ios-terminal.sh --shots docs/screenshots` -- pairs, opens a host session, types, sees output; screenshots `ios-terminal-*.png`.

## Auto Run Result

Status: built

- Summary: a paired iPhone keeps one mutual-TLS `HostConnection` per host (stored addresses then a pin-matched Bonjour service raced 250 ms apart, in-flight losers cancelled); a per-host `RemoteHostLink` lists the host's sessions (Welcome/SessionList/SessionUpdate) and routes the open terminal; the iOS app has a Sessions/Settings tab shell, sessions per host with the empty state, and a full-screen terminal over a real iOS `SwiftTermSurface` (current screen then live, tab bar hidden, Back detaches, capsule "Connecting to {host}…" with input held, exited footer with Copy output/Close, accessory bar Esc/Ctrl/Tab + scrolling ↑↓←→ Alt | ~ / - Paste + dismiss, sticky Ctrl/Alt, arrow repeat, hidden with a hardware keyboard). No session creation on iOS.
- Files: see Implementation Notes (Files line).
- Review: quick, inline (caller asked for no sub-agents). Patches 3 (high 1, medium 1, low 1), deferred 3 (low), rejected 0.
- Follow-up review recommended: true — a high was patched; the specific unverified risk is the iOS terminal on a real device (keyboard/accessory layout, rotation resize) beyond the simulator screenshot.
- Verification: `swift test` TetherCore 20+97, TetherHost 175 (incl. RemoteTerminalTests: attach over mTLS, typed once via InputAck, >1 MiB burst byte-for-byte vs scrollback.log), TetherClient 27 (incl. race with a silent loopback address: live wins ~250 ms, loser EOF at once; fails with cancellation removed), TetherUI 56 — all pass; gates OK, self-test 25/25; `xcodegen generate`; TetheriOS simulator build OK; `Scripts/test-ios.sh` TEST SUCCEEDED; TetherMac build + test TEST SUCCEEDED (exit 0); `Scripts/e2e-ios-terminal.sh` OK (smoke tetherd, memory keystore, temp dir/HOME, /bin/sh, loopback-only, dedicated simulator created/deleted): Sessions lists Running + Exited, the app opened `build-shell` and typed `echo $((6*7)); stty size`, host scrollback shows the command once, `42` once and a PTY of 54x27 (the iPhone grid above the keyboard and accessory bar, AD-8; full screen would be ~55 rows); `Scripts/e2e-ios-pairing.sh` rerun at the story's HEAD: OK; screenshots `docs/screenshots/ios-terminal-{1-sessions,2-live}.png` (loopback only, no personal names or paths).
- Residual risks: real-iPhone run (keyboard, rotation, Local Network prompt), live Bonjour, reconnect/resume (story 2.3).
