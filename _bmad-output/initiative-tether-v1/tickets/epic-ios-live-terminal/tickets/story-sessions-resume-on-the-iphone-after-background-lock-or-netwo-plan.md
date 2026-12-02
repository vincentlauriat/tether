---
title: 'Sessions resume on the iPhone after background, lock or network change with nothing lost'
type: feature
ticket: '3'
created: '2026-12-02'
status: built
baseline_revision: '81075b2d42462917658692a07b3378af496272ad'
route: full
route_source: auto
risk: high
review: quick
review_source: pinned
lenses_ran: [quick-inline]
review_loop_iteration: 0
followup_review_recommended: true
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-ios-live-terminal/tickets/story-sessions-resume-on-the-iphone-after-background-lock-or-netwo.md'
  - '{project-root}/docs/protocol/tsp-v1.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md'
warnings: [oversized]
deferred:
  - summary: >-
      A Bonjour service found after a dial started joins only the loop's next attempt.
    evidence: |-
      The dial reads services once (after a 200 ms settle); a stored LAN address that changed then costs one attempt
      timeout before the loop retries with the service. Live mDNS is not exercised (e2e runs --no-bonjour).
    location: >-
      Packages/TetherUI/Sources/TetherUI/Pairing/DevicePairingModels.swift (RemoteHostConnector.dial)
    severity: low
  - summary: >-
      Input typed but not yet acked when iOS kills the app is lost (the relaunch cache keeps the screen and the output
      cursor, not unacked input).
    evidence: |-
      TerminalScreenCache stores bytes, cursor and line feeds; HostConnection's unacked frames live in memory only. The
      window is the time between a keystroke and its InputAck (one RTT) right before a kill.
    location: >-
      Packages/TetherClient/Sources/TetherClient/Resume/TerminalScreenCache.swift
    severity: low
  - summary: >-
      Closing the links after 0.5 s inactive (simulator delivers background ~8 s late) also drops them for Control
      Center or a pulled-down banner; they resume on return.
    evidence: |-
      Measured in the e2e: background arrives ~7.9 s after inactive when another app opens; real-device timing is a
      hitl check. Face ID (the app's own sheet) is excluded.
    location: >-
      Apps/TetheriOS/AppModel.swift (resignedActive)
    severity: low
---

<intent-contract>

## Intent

**Problem:** The iPhone drops its link on background and, on foreground, dials a brand-new `HostConnection` and re-attaches every terminal from offset 0 (screen wiped, unacked input lost); a dropped link is never retried, any close before `Welcome` marks the host revoked, and the reviewer found races in the connector.

**Approach:** One `HostConnection` per host for the app's lifetime, redialled through `reconnect()` (`Hello.resume` = the attach) by a per-host foreground reconnect loop (AD-5 backoff, NWPathMonitor, client liveness); the terminal keeps its grid, queues input, shows the UX capsules, marks gaps, caches its screen for relaunch, and records OKR-2 timings locally.

## Boundaries & Constraints

**Always:** AD-5 (background = no connection, no timer; foreground backoff 0.1 s ×2 to 5 s ±20 %; path change = immediate reconnect; ping 10 s / dead 25 s). AD-7 / tsp §8 semantics unchanged (one additive optional field only). AD-15 (SwiftTerm only in `SwiftTermSurface.swift`). No-data-loss rule: output replayed or marked, never silently dropped. INV-2: metrics local only.

**Never:** gestures/paste/clipboard (2.4), size ownership (2.5), iPad (2.6), push (E03), Local Network pre-prompt UI (UX pass). No host behaviour change beyond the additive `SnapshotBegin.line_feeds`.

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected | Error handling |
|---|---|---|---|
| Background | scene → background | connection closed at once (host sees it < 2 s), loops cancelled | a connect finishing later is closed, not adopted |
| Foreground | scene → active | `reconnect()` with `Hello.resume`; grid kept; missed bytes replayed | backoff 0.1→5 s ±20 % |
| Path change | NWPathMonitor update while visible | drop + immediate reconnect | — |
| Plain close before Welcome | Mac asleep / tetherd restart / Wi-Fi switch | `.offline`, retried | never `.revoked` |
| Revoked | TLS alert from the host's verify / `auth.unauthorized` | `.revoked` | — |
| Typing while down | ≤ 256 B | queued, "{n} keys queued", Cancel discards, sent once on resume | > 256 B refused + warning haptic |
| Gap > ring | `SnapshotBegin` on a terminal with content | marker "── {n} lines not available ──", "Resumed. Some older output was trimmed." | n unknown (old host / F > H) → "── Earlier output not available ──" |
| Host unreachable | 2 failed attempts | "{host} is asleep or offline. Tether reconnects when it's back." + Retry, input off | keeps retrying at 5 s, no tap needed |
| App killed | relaunch | cached screen dimmed + "Connecting to {host}…", attach from stored cursor | cache not exact → reset + attach from 0 |

</intent-contract>

## Code Map

- `Packages/TetherCore/Sources/TetherTransport/TLSTransport.swift` -- `TLSConnection.read` ends on EOF or error without saying which; `TLSClient.connect` fails on `.waiting` (PolicyDenied during the Local Network prompt).
- `Packages/TetherClient/Sources/TetherClient/HostConnection.swift` -- `reconnect()` already sends `Hello.resume` from `streams`; add services refresh, `restore(...)`, liveness, handshake deadline, endpoint kind; fix `.connectionClosed → refusedByHost`.
- `Packages/TetherClient/Sources/TetherClient/Pairing/AddressRace.swift` -- add caller cancellation; `Discovery/HostDiscovery.swift` keeps one service per id.
- `Packages/TetherUI/Sources/TetherUI/Pairing/DevicePairingModels.swift` -- `RemoteHostConnector` (new connection per connect, no coalescing), `PairedHostsModel.connectAll/disconnectAll`.
- `Packages/TetherUI/Sources/TetherUI/Host/RemoteHostLink.swift` -- `reattachTerminals()` resets and attaches from 0 on every `Welcome`; pump stops at `.disconnected`; commands dropped when `connection == nil`.
- `Packages/TetherUI/Sources/TetherUI/Terminal/{TerminalSessionModel,SwiftTermSurface}.swift` -- link states, held input (silently capped), `historyDepth` drops user keys too (2.2 deferred).
- Host: `Session/SessionActor.swift` (`ring.append` ~332, `snapshot()` ~284), `Session/SessionPhase.swift` `ScreenSnapshot`, `Server/ConnectionActor.swift` `sendSnapshot` ~548; host metrics already exist (`Server/ResumeMetrics.swift`, reuse its line format).
- `Apps/TetheriOS/{AppModel,RootView,TerminalScreen}.swift`; e2e pattern `Scripts/e2e-ios-terminal.sh`; host ring floor 1 MiB via `settings.json` `ring_bytes`.

## Tasks & Acceptance

**Execution:**
- [x] Connection hardening (own commit): TLS end reason (alert vs EOF), PolicyDenied bounded wait, race cancellation, all matching Bonjour services, handshake deadline, `revoked` only on TLS alert/`auth.unauthorized`; connector keeps one `HostConnection` per host, one in-flight connect per host, background epoch, fresh services per attempt; tests fail without each fix.
- [x] `SwiftTermSurface.swift` -- `TerminalView` subclass drops only engine answers while history is fed; user keys always pass (own commit, test).
- [x] Host `line_feeds`: counted at `ring.append`, carried by `ScreenSnapshot` → `SnapshotBegin.line_feeds` (optional); `tsp-v1.md`; test.
- [x] TetherClient: `ReconnectBackoff`, `NetworkPathWatcher`, `ClientMetrics` (signposts `resume.start`/`first.frame`, `metrics.jsonl`), `TerminalScreenCache`; HostConnection liveness + `restore`.
- [x] TetherUI: `TerminalSessionModel` (states connecting/live/reconnecting/offline, 1 s grace, resumed capsules 2 s, queue 256 B + Cancel + refusal callback, gap marker, line-feed count, cache bytes); `RemoteHostLink` resume (no reset/attach on resumed `Welcome`, persistent pump, ordered commands kept while down); `PairedHostsModel` per-host foreground reconnect loop + Retry + path changes + background close.
- [x] iOS: capsule (symbol, queued count, Cancel, Retry), haptic, dimmed cached screen, `beginBackgroundTask` around the close, relaunch reopens the cached terminal, DEBUG transcript recorder.
- [x] `Scripts/resume-report.sh` (p90 per address kind), `Scripts/e2e-ios-resume.sh` (+ screenshots `docs/screenshots/ios-resume-*.png`).

**Acceptance Criteria:**
- Given an attached terminal, when the app is backgrounded, then the host sees the device disconnected within 2 s and no attempt runs until foreground.
- Given output produced while backgrounded/terminated, when the app returns, then the bytes the client fed equal `scrollback.log` from its base with nothing missing or repeated, and the counter session has no gap or repeat.
- Given output beyond the ring while away, when resumed, then the grid shows the gap marker and the trimmed capsule.
- Given a resume, then `metrics.jsonl` gains a line (time, kind, duration) and `resume-report.sh` prints p90 per kind.
- Given tetherd stopped (SIGSTOP), when the app is visible, then the offline capsule shows and the app resumes on its own after SIGCONT.

## Implementation Notes

Plan checkpoint: pre-approved by the orchestrator (headless, 2026-12-02) for a plan consistent with AD-7 (byte offsets, ring, snapshot fallback, input dedupe), AD-5, the PRD OKR-2 definition and EXPERIENCE connection states (Reconnecting with queued keys, "Resumed. Nothing was lost.", in-terminal gap marker, never silent drop). This plan follows them; approval recorded.
Run mode: the caller asked for no sub-agents; implementation and the quick review are inline.
Coordinator review defects (00e2f1c..81075b2): transport/client-level fixes in their own commit; the connector fixes (coalescing, epoch, reuse) land with the resume commit since the reconnect loop is built on them. Each has a test that fails with the fix reverted (checked by reverting the fix line):
- HIGH 1 revoked-on-close: `TLSConnection.end` records a TLS alert vs a plain close; `HostConnection` maps only the alert (the host's verify block refusal) or `auth.unauthorized` to `refusedByHost`, a plain close is `connectionClosed` → `.offline` (`ConnectionHardeningTests`: revoked → refused; accept-then-close → connectionClosed, fails with the old mapping).
- HIGH 2 double dial / orphan: `RemoteHostConnector` keeps one `HostConnection` per host for the app's lifetime and one in-flight dial per host (`concurrentConnectsShareOneDial`: 1 handshake; fails without coalescing: 2).
- MED Bonjour fallback: `HostDiscovery.endpoints(for:settle:)` waits up to 200 ms after a browse starts (paid on each foreground resume of a Tailscale-only host); every dial of the loop reads fresh services.
- MED connect after background: epoch bumped by `disconnectAll`, in-flight dials cancelled, a late success closed (`aDialInFlightWhenBackgroundedIsDiscarded`).
- MED no deadline: `HostConnection` handshake deadline (10 s → `timedOut`), `DevicePairing.answer` deadline (→ `unreachable`).
- MED no reconnect()/unacked input lost/commands dropped: redial = `reconnect(host:services:)` on the same connection (`aRedialReusesTheHostsConnection`); `RemoteHostLink` keeps its connection across drops, so input queued while down is numbered and resent after the host's `InputAck`.
- MED PolicyDenied: `TLSClient` keeps waiting (bounded by its timeout) while the path is unsatisfied (Local Network prompt, policy denied); TLS errors and refusals on a usable path still fail at once. Not exercised on a device (hitl).
- LOW race cancellation: `AddressRace` honours caller cancellation (`aCancelledCallerEndsItsRaceAtOnce`: 21 s without the fix, < 1 s with it). LOW discovery: every matching service is dialled.

Implementation:
- Resume path: one `HostConnection` per host; `PairedHostsModel` runs a per-host foreground loop (immediate, then `ReconnectBackoff` 0.1 s ×2 → 5 s ±20 %), marks the host offline after 2 failed attempts (terminal capsule with Retry, input off), restarts at once on a lost link, a `NetworkPathWatcher` change or Retry; background cancels loops and closes every link. Client liveness: ping 10 s, dead after 25 s.
- `RemoteHostLink` no longer resets/re-attaches on `Welcome`: attached terminals ride `Hello.resume` (`resuming()`), others attach from their cached cursor or 0.
- `TerminalSessionModel`: states connecting/live/reconnecting/offline, 1 s grace, "Resumed. Nothing was lost." (replay non-empty or gap > 10 s) / "Resumed. Some older output was trimmed." for 2 s, queue ≤ 256 B with "{n} keys queued", Cancel, refusal callback (warning haptic), gap marker fed into the grid before a snapshot (the repaint starts with `ESC[2J`, so the marker is pushed into the scrollback just above it; old output kept, never reset), line-feed count, relaunch cache record.
- Host: `SnapshotBegin.line_feeds` (optional, additive; tsp-v1 §5/§8), counted at `ring.append`; the marker reads "── {host LF − client LF} lines not available ──", else "── Earlier output not available ──".
- Keystroke lost during a replay (2.2 deferred): fixed in `SwiftTermSurface` with a `TerminalView` subclass that drops only the engine's answers (`send(source: Terminal, …)`, called synchronously inside `feed`) while replayed bytes parse; user keys take another path and always pass (test fails on the old surface).
- Leaving the foreground: the simulator delivers `background` ~8 s after `inactive` when another app opens, so the links close after 0.5 s inactive (not while Face ID is up), or at once on `background`; the close runs under a background task begun synchronously. Host saw the link closed 0.96–2.05 s after backgrounding in the e2e (was up to 25 s: E03.4 push window).
- Relaunch: the open terminal's screen (bytes since the last reset point, ≤ 2 MiB, cursor, line feeds) is saved in Caches after the links close; at launch the app reopens it dimmed under "Connecting to {host}…" and attaches from the stored cursor (an over-limit cache is shown, then reset + attach from 0).
- Metrics: `ClientMetrics` signposts `resume.start`/`first.frame` and appends `{metric: resume, at, trigger, address_kind, path, replayed_bytes, duration_ms}` to `Documents/metrics.jsonl`; `Scripts/resume-report.sh` prints n/median/p90 per address kind against 3 s LAN / 5 s Tailscale. Host metrics already existed (`ResumeMetrics`).
- hitl (not automatable here): the OKR-2 trials (50 resumes Tailscale + 50 LAN), Wi-Fi ↔ cellular ×10 and app kill ×10 on a real iPhone, the battery reading, and the Local Network prompt behaviour; export `Documents/metrics.jsonl` via Xcode's container download and run `Scripts/resume-report.sh`.

## Plan Change Log

## Review Triage Log

### 2026-12-02 — Review pass
- verdicts: 7 findings — high 1, medium 2, low 4, false 0, maybe-false 0
- findings:
  - `[high]` `patch` The links stayed open ~8 s after backgrounding on the simulator (scene `background` arrives late after `inactive`): host saw no close within 2 s — links now close after 0.5 s inactive (not during Face ID) or at once on `background`, under a background task begun synchronously; e2e: closed 0.40–0.89 s after the background.
  - `[medium]` `patch` Relaunch cache saved before the links closed, so bytes drawn after the save were redrawn from the stored cursor in the transcript of the new process — the save now runs after the close; the transcript check treats the relaunch as a restart from the cursor (the killed app's screen is gone).
  - `[medium]` `patch` The first e2e transcript check compared against a journal still buffered by tetherd (64 KiB flush threshold) — tetherd is stopped (flushes) before the comparison; the code was right, the check was wrong (verified by reading `JournalWriter.flushThreshold`).
  - `[low]` `patch` Bonjour settle of 500 ms was paid on every foreground resume of a Tailscale-only host (OKR-2) — cut to 200 ms; later services join the loop's next attempt (deferred note).
  - `[low]` `defer` A Bonjour service found after a dial started joins only the next attempt (see `deferred`).
  - `[low]` `defer` Unacked input is lost when iOS kills the app (see `deferred`).
  - `[low]` `defer` Inactive-grace close also fires for Control Center / banners (see `deferred`).

## Design Notes

- Revocation signal: the host rejects an unpinned client in its TLS verify block, so a revoked device sees a TLS alert on its first read; a plain EOF/reset (sleep, restart, network) is `.offline`. `auth.unauthorized` stays revoked.
- Resume = `HostConnection.reconnect()`; attached streams ride `Hello.resume`, so the link sends no `Attach` and does not reset the grid; only terminals not attached on the connection (opened offline, relaunch) send `Attach` from their cursor.
- Gap marker: before a snapshot on a terminal that already shows output, feed the marker then `rows` newlines so it lands in scrollback just above the repaint (the repaint begins `ESC[H ESC[2J`). n = host `line_feeds` at `snap_seq` − client line feeds at its offset (counted as bytes render); ≤ 0 or unknown → generic marker.
- Relaunch cache: bytes fed since the last reset point (0 or a snapshot), capped at 2 MiB; exact when uncapped → restore + attach from cursor; otherwise shown dimmed, then reset + attach from 0.
- Address kind: 100.64/10, fd7a:115c:a1e0::/48, `*.ts.net` → tailscale; loopback → loopback; else lan.

## Verification

**Commands:**
- `swift test --package-path Packages/{TetherCore,TetherHost,TetherClient,TetherUI}` -- all pass.
- `Scripts/check-boundaries.sh && Scripts/check-licenses.sh && Scripts/check-telemetry.sh` (+ self-tests) -- pass.
- `xcodegen generate`; TetheriOS `generic/platform=iOS Simulator` build; `Scripts/test-ios.sh`; TetherMac build + test -- exit 0.
- `Scripts/e2e-ios-resume.sh --shots docs/screenshots` -- background/terminate/snapshot/SIGSTOP runs byte-exact; screenshots looked at.
- `Scripts/resume-report.sh <metrics.jsonl>` on the e2e's exported file.

## Auto Run Result

Status: built

- Summary: the iPhone resumes a session after background, lock, network change or a kill with nothing lost. One `HostConnection` per host for the app's lifetime, redialled through `reconnect()` (`Hello.resume`, unacked input resent) by a per-host foreground loop (immediate, then 0.1 s ×2 → 5 s ±20 %; offline capsule with Retry after 2 failures; NWPathMonitor and a lost link restart it at once; nothing runs in the background). The terminal keeps its grid across a resume, queues ≤ 256 B of input ("{n} keys queued", Cancel, warning haptic over the cap), shows "Reconnecting…" after 1 s, "Resumed. Nothing was lost." / "Resumed. Some older output was trimmed." for 2 s, marks a gap past the ring in the grid ("── {n} lines not available ──", n from the host's new optional `SnapshotBegin.line_feeds`), reopens on its cached screen dimmed after a kill and goes live from the stored cursor, and records `resume.start`/`first.frame` signposts plus `metrics.jsonl` lines read by `Scripts/resume-report.sh`. The links close within ~1 s of leaving the foreground (E03.4 push window). Coordinator review defects fixed (see Implementation Notes); the 2.2 keystroke-during-replay deferred item fixed.
- Commits: `fix(client)` (transport/client hardening), `fix(terminal)` (keystroke during replay), `feat(ios)` (resume, connector fixes, host line_feeds, app, scripts, screenshots).
- Files: TetherCore `TetherTransport/TLSTransport.swift`, `Protocol/StreamMessages.swift`; TetherClient `HostConnection.swift`, `AddressKind.swift`, `Pairing/{AddressRace,DevicePairing}.swift`, `Discovery/HostDiscovery.swift`, `Resume/{ReconnectBackoff,NetworkPathWatcher,ClientMetrics,TerminalScreenCache}.swift` + tests `ConnectionHardeningTests`, `AddressRaceTests`; TetherHost `Session/{SessionActor,SessionPhase}.swift`, `Server/ConnectionActor.swift` + `LocalAttachTests`; TetherUI `Host/RemoteHostLink.swift`, `Pairing/DevicePairingModels.swift`, `Terminal/{TerminalSessionModel,SwiftTermSurface}.swift` + tests (`RemoteHostConnectorTests` new, model/link/surface/loop tests); `Apps/TetheriOS/{AppModel,RootView,SessionsView,TerminalScreen}.swift`; `Scripts/{e2e-ios-resume,resume-report}.sh`; `docs/protocol/tsp-v1.md`; `docs/screenshots/ios-resume-{1-resumed,2-relaunch,3-trimmed,4-offline}.png`.
- Review: quick, inline (caller asked for no sub-agents). Patches 4 (high 1, medium 2, low 1), deferred 3 (low), rejected 0.
- Follow-up review recommended: true — a high was patched; the unverified risk is real-device lifecycle timing (inactive/background delivery, the background task finishing the close, the Local Network prompt with `.waiting`), which the simulator cannot show.
- Verification: `e2e-ios-pairing.sh` (revoked path) and `e2e-ios-terminal.sh` rerun: OK. `swift test` TetherCore 20+97, TetherHost 175, TetherClient 33, TetherUI 72 — pass; each review-defect test fails with its fix reverted (revoked mapping, race cancellation, coalescing/reuse/epoch, keystroke); gates OK + self-test 25/25; `xcodegen generate`; TetheriOS simulator build OK; `Scripts/test-ios.sh` TEST SUCCEEDED (exit 0); TetherMac build + test TEST SUCCEEDED (exit 0). `Scripts/e2e-ios-resume.sh` OK (smoke tetherd, memory keystore, temp dir, loopback only, ring 1 MiB, dedicated simulator created/deleted): host saw the link closed 0.40–0.89 s after each background; resume after background, after a kill (cached screen dimmed, then live from the stored cursor), past the ring (1 snapshot, marker "── 120219 lines not available ──" in the grid, trimmed capsule), and after SIGSTOP/SIGCONT (offline capsule with Retry, back without a tap); transcript 931 segments / 1 942 840 bytes byte-equal to `scrollback.log`, contiguous, counter without gap or repeat; app `metrics.jsonl` 4 resume lines, `resume-report.sh` read them (loopback; the SIGSTOP run is ~58 s by design). Screenshots looked at.
- Residual risks (hitl): OKR-2 trials on a real iPhone (50 Tailscale + 50 LAN, p90 ≤ 5 s / ≤ 3 s), Wi-Fi ↔ cellular ×10 and kill ×10 with the counter session, battery < 2 %/day, Local Network prompt. Export `Documents/metrics.jsonl` (Xcode → Devices → Download Container) and run `Scripts/resume-report.sh`.
