---
title: 'The iPhone pairs with a Mac by scanning its QR code'
type: feature
ticket: '1'
created: '2026-12-02'
status: built
baseline_revision: '567336be2a4efd3df6da8613a79bcc41b62bef8e'
route: full
route_source: auto
risk: high
review: quick
review_source: pinned
lenses_ran: [quick-inline]
review_loop_iteration: 0
followup_review_recommended: false
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-ios-live-terminal/tickets/story-the-iphone-pairs-with-a-mac-by-scanning-its-qr-code.md'
  - '{project-root}/docs/protocol/pairing-v1.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md'
warnings: [oversized]
deferred:
  - summary: >-
      Paired hosts are named "Mac": the QR carries no host name and the Bonjour lookup was dropped.
    evidence: |-
      Naming by dialling every `_tether._tcp` service with the pin would contact unpaired hosts (AD-19, OKR-5).
      A host name in the pairing URI or in Welcome is a contract change for E01; until then Settings could offer
      a rename. Story 2.2 owns Bonjour addresses.
    location: >-
      Packages/TetherClient/Sources/TetherClient/Pairing/DevicePairing.swift (pair(uri:hostName:))
    severity: low
  - summary: >-
      E01 gap: tetherd --loopback-only puts LAN/Tailscale addresses in the pairing QR although it listens on 127.0.0.1 only.
    evidence: |-
      HostDaemon passes no `addresses:` to RemoteListenerConfiguration, so HostAddresses.current() is used.
      Scripts/e2e-ios-pairing.sh rewrites addrs to 127.0.0.1 as a workaround. Host side is out of scope here.
    location: >-
      Packages/TetherHost/Sources/TetherHost/HostDaemon.swift (startRemote)
    severity: low
  - summary: >-
      A remote connection closed by the pinned host before Welcome counts as revoked; a host crash at that exact
      moment would show the revoked screen until the owner pairs again.
    evidence: |-
      The host gives no wire reason for a refused certificate (pairing-v1 §7); TLSConnection.read() returns nil for
      EOF and TLS alerts alike. Surfacing the TLS alert from TetherTransport would make it exact.
    location: >-
      Packages/TetherClient/Sources/TetherClient/HostConnection.swift (connect(to:pin:identity:))
    severity: low (unverified)
---

<intent-contract>

## Intent

**Problem:** The iOS app is a placeholder: it has no device identity, cannot scan or use a pairing QR, and TetherClient can only talk to the host over the local Unix socket, so no iPhone can pair with or reconnect to a Mac.

**Approach:** Give TetherClient the device half of `pairing-v1.md` (device identity in the Keychain, host pins in the Keychain plus a non-secret App Group cache, address racing, `PairComplete`/`PairAccepted`) and a mutual-TLS mode for `HostConnection`; build the iOS pairing welcome, QR scanner, paired-host list, Settings (Add Mac, Remove, Face ID gate) and the revoked state on top, with a DEBUG-only way to inject the QR string in the simulator.

## Boundaries & Constraints

**Always:** TLS 1.3 only with the QR's SPKI pinned before any byte is sent (a mismatching host never receives a proof, INV-3); the device key, host pins and the OTP live only in the Keychain or in memory, never in logs, files or UserDefaults (INV-8, AD-13); identity built in memory with `SecIdentityCreate` (Q-2); addresses raced 250 ms apart, first handshake wins (AD-5); camera permission asked only on Scan; tests use in-memory secret stores and temp directories.

**Never:** change the host side of pairing or `pairing-v1.md` (gaps go back to E01); the 6-digit code, the Mac "Allow" prompt or manual code entry (UXQ-3); notification permission or push registration (E03 story 4); the session list, live terminal, reconnect backoff and resume (stories 2.2 and 2.3); a third-party scanner library; the DEBUG URI injection in Release builds.

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|----------|--------------|---------------------------|----------------|
| Good code | live QR, host reachable | `PairAccepted`; pin + host id in Keychain, addrs/port/name in cache; "Paired with {host}" | — |
| Expired code | `exp` in the past, or host answers `the pairing code expired` | nothing stored | "This code expired. Show a new one on your Mac." |
| Reused code | host answers `already used` | nothing stored | "This code was already used. Show a new one on your Mac." |
| Wrong proof | host answers `did not verify` | nothing stored | "Your Mac refused this code. Show a new one and scan again." |
| Not a pairing URI | any other string / bad fields | nothing stored, no connection | "This isn't a Tether pairing code." |
| Wrong host | QR `spki` ≠ the host's certificate | TLS handshake fails, no `PairComplete` sent | "Tether couldn't reach your Mac…" |
| Paired relaunch | stored pin + identity | mutual TLS, `Hello.device_id` = own id, `Welcome.host_id` must equal the pin's id | other host id → disconnect, `wrongHost` |
| Revoked | host refuses the certificate (closed or `auth.unauthorized` before `Welcome`) | full-screen "This {device} was removed from {host}." + Pair again; no retry | — |

</intent-contract>

## Code Map

- `Packages/TetherCore/Sources/TetherTransport/TLSTransport.swift` -- `TLSConnection` (add an ordered non-async `send`). Additive only.
- `Packages/TetherCore/Sources/TetherTransport/TLSIdentity.swift` -- reuse `TLSIdentity.loadOrCreate`, `HostKeyStore`, `PeerID`; do not change.
- `Packages/TetherCore/Sources/TetherCore/Pairing/` -- reuse `PairingInvitation(uri:)`, `PairingProof.compute/randomBytes`.
- `Packages/TetherClient/Sources/TetherClient/HostConnection.swift` -- generalise the channel (Unix or TLS), add `connect(to:pin:identity:)` with host-id check and the refused classification.
- `Packages/TetherHost/Tests/TetherHostTests/PairingTests.swift` -- `withPairingServer`, `TestClock` to drive the real `PairingStore` from the client.
- `Packages/TetherUI/Sources/TetherUI/Pairing/PairingModels.swift` -- Mac-side models; the device-side models go next to them.
- `Apps/TetheriOS/` + `project.yml` -- app shell, Info.plist keys, entitlements.

## Tasks & Acceptance

**Execution:**
- [x] `TLSTransport.swift` -- `send` -- one frame channel for `HostConnection`.
- [x] `TetherClient/Identity/SecretStore.swift`, `DeviceIdentity.swift` -- Keychain/in-memory secret store with delete and list; device identity account `device`.
- [x] `TetherClient/Pairing/PairedHostStore.swift` -- pins in Keychain (service `.hosts`), `hosts.json` cache (App Group, else Application Support), add/remove/revoked flag.
- [x] `TetherClient/Pairing/AddressRace.swift`, `DevicePairing.swift` -- race, pairing exchange, refusal mapping.
- [x] `HostConnection.swift` -- remote mode as above.
- [x] `TetherUI/Pairing/DevicePairingModels.swift` -- pairing flow model, failure sentences, host list model, app-lock model.
- [x] `Apps/TetheriOS/*` -- welcome, scanner (VisionKit `DataScannerViewController`), hosts list, Settings, revoked screen, Face ID cover, DEBUG one-shot file `tmp/tether-debug-pairing-uri`; `project.yml` Info.plist `NSFaceIDUsageDescription`, entitlements with `group.fr.lauriat.tether`.
- [x] Tests: TetherClient (store, identity, fake-host pairing, remote connect), TetherHost (real `PairingStore` driven by `DevicePairing`: good, expired, reused, wrong host, revoked), TetherUI (models), TetheriOSTests (plist keys).
- [x] `Scripts/e2e-ios-pairing.sh` -- smoke tetherd + simulator run.

**Acceptance Criteria:**
- Given a fresh install, when the app starts twice, then the same `device_id` is reported and the private key is only in the Keychain.
- Given no paired host, when the app opens, then the welcome shows the three strings of AC2 and the camera is not requested until Scan.
- Given a live QR from a smoke tetherd, when its URI is injected in the simulator, then the app shows "Paired with {host}", `host.device_list` lists the device, and a relaunch completes Hello/Welcome.
- Given a device revoked on the host, when the app connects, then it shows the revoked screen and does not retry.
- Given two paired hosts, when one is removed in Settings, then only its pin and cache entry go.
- Given Face ID required, when the app returns to the foreground, then a cover hides content until authentication succeeds.
- Given a debug pairing run, when the app container, App Group and logs are searched for the OTP, then it is absent.

## Implementation Notes

Plan checkpoint: pre-approved by the orchestrator (headless, 2026-12-02) for a plan consistent with AD-5, AD-9, AD-13, INV-*, `pairing-v1.md` and UX UJ-4 (permission and revoked states). This plan follows them; approval recorded.
Run mode: the caller asked for no sub-agents (implementation and the quick review are done inline), which overrides the workflow's subagent steps.

- Host refusals: once a code is used, expired or cancelled the host's pairing window closes, so a second device (or a late one) is refused in the TLS handshake and never sees `pair.failed`; the device maps "closed without answer" to `noLiveCode` ("This code is no longer valid…"). An expired code is caught locally first from `exp`, which gives the AC4 sentence. The contract's `pair.failed` messages are still mapped (fake-host tests).
- Bonjour host-name lookup dropped (advisor): dialling every `_tether._tcp` service would contact unpaired hosts (AD-19/OKR-5) and `--no-bonjour` runs never exercise it. The host is named "Mac"; deferred below. No Bonjour browsing in this story; story 2.2 owns Bonjour addresses (R2).
- `TLSConnection.send(_:)` added (additive, TetherTransport) so `HostConnection` queues frames on TLS like on the Unix socket.
- DEBUG injection: a one-shot file `tmp/tether-debug-pairing-uri` in the app container, read then deleted. The first harness run used `SIMCTL_CHILD_*`; the simulator's launch services logged the child environment, code included, so the e2e leak check failed. The app itself logs nothing secret.
- E01 gap (host side, not changed here): with `--loopback-only` the QR still advertises `HostAddresses.current()` (LAN/Tailscale), addresses the 127.0.0.1-bound listener does not serve. The e2e harness rewrites `addrs` to `127.0.0.1` (addrs are not bound by the proof). Fix belongs to E01 (pass `addresses: { ["127.0.0.1"] }` when loopbackOnly).
- Paired screen: the host list now reloads on Continue, so "Paired with {host}" stays on screen (first e2e screenshot showed the list instead).
- Files: TetherTransport `TLSTransport.swift`; TetherClient `HostConnection.swift`, `Identity/SecretStore.swift`, `Pairing/{AddressRace,DevicePairing,PairedHostStore}.swift`, tests `DevicePairingTests.swift`, `PairingE2EHelperTests.swift`; TetherHost tests `DevicePairingTests.swift`; TetherUI `Pairing/DevicePairingModels.swift` + tests; `Apps/TetheriOS/*`, `Apps/TetheriOSTests`; `project.yml`; `Scripts/e2e-ios-pairing.sh`; `docs/screenshots/ios-pairing-*.png`.

## Plan Change Log

## Review Triage Log

### 2026-12-02 — Review pass
- verdicts: 4 findings — high 0, medium 1, low 3, false 0, maybe-false 0
- findings:
  - `[medium]` `patch` "Paired with {host}" was skipped: `onPaired` reloaded the host list, which swapped the root view to the list at once (first e2e screenshot) — reload moved to Continue (`finishPairing`); rerun screenshot shows "Paired with Mac".
  - `[medium→patch]` `patch` DEBUG injection through `SIMCTL_CHILD_*` put the code in the simulator log (launch services log the child environment) — replaced by a one-shot file read and deleted by the app; e2e leak check now clean over 40 MB of log.
  - `[low]` `patch` "Pair again" with other hosts left raised no sheet / with none left set a stale sheet flag — sheet only when hosts remain.
  - `[low]` `defer` revoked classification can misfire on a host crash between `.ready` and `Welcome` — deferred (see `deferred`).

## Design Notes

- Revocation has no wire message: the host refuses the certificate after TLS 1.3 `.ready`. A remote connection that closes, or answers `auth.unauthorized`, before `Welcome` is classified `refused` → revoked state. Unreachable (no handshake on any address) stays offline.
- Host name: the QR has none; the host is stored as "Mac" (Bonjour naming deferred, see Implementation Notes).
- Local Network denied: racing every QR address lets the Tailscale ones win; a static Settings footer explains it.
- Face ID gate is a UI cover only; connections keep running behind it.

## Verification

**Commands:**
- `swift test --package-path Packages/{TetherCore,TetherHost,TetherClient,TetherUI}` -- all pass.
- `Scripts/check-boundaries.sh && Scripts/check-licenses.sh && Scripts/check-telemetry.sh` (+ their self-tests) -- pass.
- `xcodegen generate && xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build` -- succeeds; `Scripts/test-ios.sh` exit 0; `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test` -- succeeds.
- `Scripts/e2e-ios-pairing.sh` -- pairs the simulator app with a loopback smoke tetherd, device listed, screenshot taken, OTP absent from containers and logs.

**Manual checks (hitl):**
- Real iPhone: set `DEVELOPMENT_TEAM`, run on device, Mac → Settings → Devices → Pair a Device, tap "Scan code on your Mac", allow camera, scan; expect "Paired with {Mac}" and the iPhone in the Mac's list; then Remove on the Mac and relaunch: revoked screen.

## Auto Run Result

Status: built

- Summary: TetherClient gains the device half of pairing-v1 (device identity and host pins in a Keychain `SecretStore`, non-secret `hosts.json` in the App Group, 250 ms address racing with the QR SPKI pinned, `PairComplete`/`PairAccepted`, refusal mapping) and a mutual-TLS mode for `HostConnection` (Hello with the device id, Welcome only from the pinned host id, revoked vs offline). TetherUI holds the pairing, host-list and Face ID models; TetheriOS shows the welcome, VisionKit scanner, camera-denied state, "Paired with {host}", the Macs list, Settings (Add Mac, Remove, Face ID gate, device id) and the revoked screen.
- Files: see Implementation Notes (Files line).
- Review: quick, inline (caller asked for no sub-agents). Patches 3 (medium 2, low 1), deferred 1 finding plus 2 notes, rejected 0.
- Follow-up review recommended: false (no high patched; the two medium patches were each re-verified by the e2e rerun).
- Verification: `swift test` TetherCore 20+95, TetherHost 172, TetherClient 23, TetherUI 45 — all pass; check-boundaries/licenses/telemetry OK, gate self-test 25/25; `xcodegen generate`; TetheriOS generic simulator build OK; `Scripts/test-ios.sh` exit 0 (TEST SUCCEEDED); TetherMac build + test exit 0; `Scripts/e2e-ios-pairing.sh` OK: smoke tetherd (memory keystore, temp dir, loopback), dedicated simulator created/deleted, device listed by `host.device_list`, relaunch "Connected" (mutual TLS + Welcome), revoke → "This iPhone was removed from Mac.", code absent from data + App Group containers and the simulator log. Screenshots in `docs/screenshots/ios-pairing-*.png`.
- Residual risks / hitl: real-iPhone camera scan (set `DEVELOPMENT_TEAM`, App Group `group.fr.lauriat.tether` must be registered for the team, run on device, Mac → Settings → Devices → Pair a Device, tap Scan, allow camera, scan; expect "Paired with Mac" and the iPhone in the Mac's list; Remove on the Mac, relaunch → revoked screen); Face ID prompt only checkable on a device; host name fixed to "Mac".

