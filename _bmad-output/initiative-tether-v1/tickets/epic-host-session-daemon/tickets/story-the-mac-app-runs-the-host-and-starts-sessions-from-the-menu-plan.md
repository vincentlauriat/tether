---
title: 'The Mac app runs the host and starts sessions from the menu bar'
type: feature
ticket: '6'
created: '2026-12-02'
status: done
baseline_revision: 'f0c4d4aa5300698f7a56b93346716c25d4936ca9'
route: full
route_source: auto
risk: medium
review: quick
review_source: pinned
lenses_ran: [inline-quick]
review_loop_iteration: 0
followup_review_recommended: false
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md'
warnings: [oversized]
deferred:
  - summary: 'TetherMac polls the socket every 2 s while the host is down; could watch launchd/the socket instead'
    location: 'Packages/TetherUI/Sources/TetherUI/Host/HostLink.swift'
    severity: low
  - summary: '"Push ready" host.* read and host.settings_* are not wired (E03.4 follow-up, Settings window)'
    severity: low
---

<intent-contract>

## Intent

**Problem:** `tetherd` only logs "booted": none of the host pieces built by stories 1.3–1.9 and E03.1–E03.4 (local socket, remote mTLS listener, pairing, hook bridge, approvals, push, idle-sleep policy) run in a real process, and TetherMac is a placeholder window, so the owner has no daily entry point (UJ-1 step 1).

**Approach:** Compose the host in TetherHost (`HostDaemon.Options` + `HostDaemon.start` → `RunningHost.stop`), make `tetherd` a thin signal-waiting `main`, ship a `SMAppService.agent` LaunchAgent plist inside Tether.app, and replace the placeholder with a menu bar extra (host line, sessions, New Session, Open Cockpit, Quit Host, update gating) whose logic lives in TetherUI models and talks to tetherd only over TSP (AD-3).

## Boundaries & Constraints

**Always:**
- Boot order from the 1.8/1.9/E03 notes: settings (+CLI overrides) → identity `TLSIdentity.loadOrCreate(KeychainKeyStore(), hostAccount)` → `HookToken.loadOrCreate(KeychainKeyStore(service: HookToken.keychainService))` → `IdleSleepPolicy` if `preventIdleSleep` → `SessionRegistry(storage:settings:hookToken:idleSleep:)` → `TSPServer(hostID: identity.id, hostVersion: <app build>)`.start() → `PairingStore(...).load()` → `startRemote(RemoteListenerConfiguration(identity:pairing:port: tspPort))` → `AgentBridge.start(registry:server:token:)` (127.0.0.1:hook_port) → `PushService(hostID:devices:credentials:transport: DirectAPNsTransport(credentials: nil)).start()` + `server.servePush`. Shutdown: bridge.stop → server.stop → policy.releaseNow → registry.shutdown.
- Keychain decision: login keychain, generic-password items, no access group, no `kSecUseDataProtectionKeychain` (works for an ad-hoc or Developer-ID signed, non-sandboxed tetherd with no entitlements). Tests and the smoke run use `InMemoryKeyStore` for all three stores (identity, hook token, APNs).
- The app only connects to the socket; it never creates the data dir, never writes the keychain, and skips SMAppService calls when hosted by XCTest.
- Quit Host = `SMAppService.unregister()` (KeepAlive would respawn a killed process); Start host = `register()`.
- Update gating (AD-4): Welcome `host_version` carries the app's `CFBundleVersion`; mismatch with 0 running sessions → re-register silently; with N → offer "Restart host: N sessions will end", never automatic.

**Never:**
- Call `SMAppService.register`, install LaunchAgents/login items, or touch the real `~/Library/Application Support/Tether` or Keychain in any automated check (owner's hitl step).
- The full display-status mapping, sort order and cockpit content (epic-multi-agent-cockpit story 1, E04.1); Pair Device and Settings → Devices (story 1.9 follow-up / story 9 UI); terminal windows (story 1.7); `host.settings_*` and a "Push ready" `host.*` read (E03.4 follow-up).
- Import TetherHost from TetherMac (boundary gate).

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|----------|--------------|---------------------------|----------------|
| Boot | temp dir, memory keys, ports 0 | socket, TLS and hook listeners bound; `Welcome.host_id` = identity id | — |
| Bad flag | `--tsp-port x` / unknown flag | usage on stderr, exit 64 | no listener started |
| Port taken | hook port in use | boot fails, stopped pieces closed, exit 1 | logged; launchd retries (KeepAlive) |
| Host down | socket connect fails | slashed glyph, "The Tether host isn't running.", Start host, SMAppService reason | — |
| Versions differ | app build 2, host build 1, N running | N=0 silent re-register; N>0 "Restart host: N sessions will end" | — |
| Quit Host | N live sessions | confirm "N sessions will end"; cancel keeps them | N=0 quits without prompt |

</intent-contract>

## Code Map

- `Packages/TetherHost/Sources/TetherHost/HostDaemon.swift` -- replace stub with `Options` (parse argv/env), `start`, `RunningHost`, `runUntilSignalled`.
- `Packages/TetherCore/Sources/TetherTransport/TLSIdentity.swift` -- `KeychainKeyStore`: keep query, document the login-keychain decision.
- `Packages/TetherHost/Sources/TetherHost/Server/TSPServer.swift`, `Agent/AgentBridge.swift`, `Pairing/PairingStore.swift`, `Push/*` -- reuse as is.
- `Packages/TetherClient/Sources/TetherClient/HostConnection.swift` -- add `listDevices()` (host.device_list → host.devices) for the paired-device count.
- `Packages/TetherUI/Sources/TetherUI/Host/` (new) -- `HostMenuModel` (state, host line, ≤8 sessions, minimal badge, quit confirmation, update decision), `NewSessionRequest` presets.
- `Apps/TetherMac/` -- `TetherMacApp` (MenuBarExtra, New Session window ⌘N, Cockpit window), `DaemonService` (SMAppService behind a protocol), `MenuBarGlyph`, `LaunchAgents/fr.lauriat.tether.daemon.plist`.
- `Apps/tetherd/main.swift` -- parse options, run until SIGTERM/SIGINT.
- `project.yml` -- exclude `LaunchAgents/` from sources, copy the plist to `Contents/Library/LaunchAgents`.
- `Scripts/smoke-tetherd.sh` (new) + `Packages/TetherClient/Tests/TetherClientTests/DaemonSmokeTests.swift` (env-gated).

## Tasks & Acceptance

**Execution:**
- [x] `HostDaemon.swift` + `HostDaemonTests.swift` -- composition, options parsing, boot/stop test on temp dir with memory keys and port 0, Welcome over the socket.
- [x] `Apps/tetherd/main.swift` -- thin main; host version from the enclosing app's Info.plist.
- [x] `TLSIdentity.swift` -- doc the keychain decision.
- [x] `HostConnection.swift` + test -- `listDevices()`.
- [x] `TetherUI/Host/*` + tests -- model tables (host down, ≤8 sessions, badges, quit text, update decision, presets).
- [x] `Apps/TetherMac/*`, `project.yml`, `TetherMacTests` -- menu bar extra, New Session, Cockpit, LaunchAgent plist + embed test.
- [x] `Scripts/smoke-tetherd.sh` + `DaemonSmokeTests.swift` -- headless smoke of the built binary.

**Acceptance Criteria:**
- Given the built `tetherd` run with `--data-dir/--socket/--tsp-port/--hook-port/--keystore memory/--no-bonjour/--loopback-only`, when the smoke script runs, then lsof shows the socket, 127.0.0.1:7342 and the TSP port, a TetherClient creates and attaches a session and reads its output, SIGTERM exits 0, and no process, listener or socket is left.
- Given the TetherMac build, when inspected, then `Contents/Library/LaunchAgents/fr.lauriat.tether.daemon.plist` has Label `fr.lauriat.tether.daemon`, BundleProgram `Contents/MacOS/tetherd`, KeepAlive and RunAtLoad true (AC1 package half).
- Given the menu model, when fed host-down / sessions / quit / version states, then it yields the EXPERIENCE.md copy for AC2–AC6 (model tests).
- AC1 (approval + launchctl), AC6 (bumped build live), AC7 (pmset), AC8 (Activity Monitor) are the owner's hitl checks below.

## Implementation Notes

- Plan checkpoint: pre-approved by the caller when consistent with AD-3 (single tetherd LaunchAgent via SMAppService, UI is a TSP client over the Unix socket), AD-4 (no PTY survival across restart; update gating), AD-17 (assertion only while working/waiting via `IdleSleepPolicy`) and the UX system. This plan stays within all three: approved 2026-12-02.
- Workflow deviation: the caller asked for no subagents and a quick inline review; implemented and reviewed inline instead of the workflow's subagent dispatch.
- Keychain decision recorded on `KeychainKeyStore` (login keychain, no access group, no data-protection flag); `--keystore memory` puts identity, hook token and APNs on `InMemoryKeyStore`.
- `--loopback-only` uses Network.framework's `requiredInterfaceType = .loopback`: lsof shows `*:7341`, but only lo0 is accepted. The hook listener binds 127.0.0.1 (checked by the smoke script).
- `Welcome.host_version` is the enclosing app's `CFBundleVersion`, read by `tetherd` from `../Info.plist` ("0" outside the bundle); the app re-registers silently at most once per launch so a never-matching version cannot loop.
- First launch (agent `notRegistered`) registers; after Quit Host the next app launch registers again. Hosted by XCTest the app uses `InertDaemon` and never dials the socket.
- Listener teardown is asynchronous (NIO / Network.framework): the boot test polls until both ports refuse.
- Note added on story 7 (menu session rows / HostLink). Story 9 already has a plan, so its note was refused; Pair Device goes in `MenuBarPanel`'s running section.
- Pre-existing `/tmp/tth-*.sock` files dated 2026-12-01 20:24/20:38 predate this run (earlier test sessions); this run left none.
- Files: `Packages/TetherHost/Sources/TetherHost/HostDaemon.swift`, `Apps/tetherd/main.swift`, `Packages/TetherCore/Sources/TetherTransport/TLSIdentity.swift`, `Packages/TetherClient/Sources/TetherClient/HostConnection.swift`, `Packages/TetherUI/Sources/TetherUI/Host/{HostMenuModel,HostLink}.swift`, `Apps/TetherMac/{TetherMacApp,AppController,DaemonService,MenuBarGlyph,MenuBarPanel,NewSessionView}.swift`, `Apps/TetherMac/LaunchAgents/fr.lauriat.tether.daemon.plist`, `project.yml`, `Scripts/smoke-tetherd.sh`, tests in TetherHost, TetherClient, TetherUI, TetherMacTests.

## Plan Change Log

## Review Triage Log

### 2026-12-02 — Quick inline review
- verdicts: 4 findings — high 0, medium 1, low 3, false 0, maybe-false 0
- findings:
  - `[medium]` `[patch]` A version that never matches (tetherd outside the bundle reports "0") would re-register on every connect — `AppController` re-registers silently at most once per launch.
  - `[low]` `[patch]` SIGTERM during boot killed tetherd without cleanup — `TerminationSignals` is installed before `HostDaemon.start`.
  - `[low]` `[patch]` Boot test asserted closed ports right after `stop()`, failing under a loaded parallel run — now polls with `waitUntil`.
  - `[low]` `[defer]` The app polls the socket every 2 s while the host is down (app-side, not tetherd's idle budget, AD-17) — acceptable; a launchd/socket watch could replace it later.

## Design Notes

- Before E03 the vocabulary is Starting/Shell/Done/Error; E03.1 already reports agent states, so the minimal badge maps `agent_state` when present (working → Running, waiting_for_approval → Needs approval, …) and otherwise Shell/Done/Error. E04.1 replaces it with the shared mapping and sort.
- Owner's manual steps (hitl) are recorded under Verification.

## Verification

**Commands:**
- `swift test --package-path Packages/TetherCore|TetherHost|TetherClient|TetherUI` -- all pass.
- `Scripts/check-boundaries.sh && Scripts/check-licenses.sh && Scripts/check-telemetry.sh && Scripts/tests/run-gate-tests.sh` -- exit 0.
- `xcodegen generate && xcodebuild -scheme TetherMac -destination 'platform=macOS' build test` -- exit 0.
- `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build && Scripts/test-ios.sh` -- exit 0.
- `Scripts/smoke-tetherd.sh` -- exit 0, "smoke: OK".

**Manual checks (owner, hitl):**
1. Build and launch Tether.app from Xcode (or the built product); the menu bar shows the slashed glyph with "Approve Tether in System Settings → General → Login Items".
2. Approve "Tether" in System Settings → General → Login Items; first keychain read may prompt once for tetherd ("Always Allow").
3. `launchctl print gui/$(id -u)/fr.lauriat.tether.daemon` shows `state = running`; quit Tether.app, tetherd keeps running (AC1).
4. ⌘N → Shell, pick a folder → the session appears in the menu within 1 s (AC4); Quit Host confirms with the count (AC5).
5. Bump `CURRENT_PROJECT_VERSION`, rebuild, relaunch with a session running → PID unchanged, "Restart host: 1 session will end" offered (AC6).
6. Run Claude Code in a session: `pmset -g assertions` lists one Tether PreventUserIdleSystemSleep while it works; gone 2 min after it idles (AC7).
7. No client for 10 min: `top -l 2 -stats pid,command,idlew -pid $(pgrep tetherd)` ≈ 0 idle wake-ups, Activity Monitor not "High" (AC8).

## Auto Run Result

Status: done
- Commit 8e6f6a3cf (feat: run tetherd as a LaunchAgent and drive it from the menu bar).
- Verified: swift test on all four packages, the 3 gates and the gate self-test, `xcodebuild TetherMac build test` (exit 0), TetheriOS simulator build plus `Scripts/test-ios.sh`, and `Scripts/smoke-tetherd.sh` → "smoke: OK". The smoke run left no process, listener or socket behind, and the real data dir, launchd and Keychain were unchanged.
- Non-hitl ACs are met. Still owner hitl: AC1 (Login Item approval + launchctl), AC6 live build bump, AC7 pmset, AC8 Activity Monitor. See Manual checks.
