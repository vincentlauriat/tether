---
title: 'Approvals reach the iPhone through APNs even with the app killed'
type: feature
ticket: '4'
created: '2026-12-01'
status: blocked
baseline_revision: 'e99521bfe76a822acc30ac62a02233109278df47'
route: full
route_source: auto
risk: high
review: quick
review_source: pinned
lenses_ran: [quick-inline]
review_loop_iteration: 0
followup_review_recommended: false
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-agent-approvals-push/tickets/story-approvals-reach-the-iphone-through-apns-even-with-the-app-ki.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md'
  - '{project-root}/docs/protocol/tsp-v1.md'
  - '{project-root}/docs/contracts/host-storage.md'
  - '{project-root}/docs/contracts/push-payload.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md'
warnings: [oversized]
deferred:
  - summary: >-
      A backgrounded iOS app whose TLS link has not closed yet counts as connected for up to 25 s, so an alert
      raised in that window is not pushed.
    evidence: |-
      PushService skips devices in TSPServer.connectedDeviceIDs(); the host only learns of a silent iOS suspension
      through the 25 s liveness timeout (Liveness.default). The host cannot tell foreground from background; the
      iOS app should close its TSP connection when its scene goes to background (iOS follow-up, below).
    location: >-
      Packages/TetherHost/Sources/TetherHost/Push/PushService.swift (notify)
    severity: medium
blocked_at: "2026-12-02"
blocked_reason: "hitl only: owner imports his real APNs .p8 in Mac Settings, adds aps-environment and time-sensitive entitlements with his team, checks real-device delivery with the app killed (AC8)"
---

<intent-contract>

## Intent

**Problem:** The host has no way to reach a paired iPhone whose app is killed: no APNs key handling, no device-token registry, no signer, no sender, so approvals and waiting-for-input moments go unseen (R4, OKR-4).

**Approach:** Build the host-side push library in `TetherHost` (this run's scope): `.p8` credentials kept only in the Keychain with an import command, a cached ES256 JWT signer, a content-free request builder, per-device token registry in `devices.json` (via `PushRegister`), and a `PushService` actor driven by `SessionUpdate`s that sends over one reused `URLSession` behind a `PushTransport` seam. iOS registration/UI, Mac Settings row and real delivery stay hitl (Xcode trust pending): story ends `blocked`.

## Boundaries & Constraints

**Always:**
- AD-11: payload = fixed strings in `aps.alert`, `aps.thread-id` = opaque host id, `interruption-level` `time-sensitive` for approvals, plus a peer key `tether` with `kind` and opaque `session_id` (and `request_id` when known). No tool, command, path, cwd, project or session name.
- AD-13 / INV-8: the `.p8` key lives only in the Keychain (service `fr.lauriat.tether.apns`); `APNsCredentials` and JWTs have redacted descriptions; nothing secret in `os.Logger`, files under the storage root, or the repo.
- AD-19: only `https://api.push.apple.com` and `https://api.sandbox.push.apple.com`, chosen by each token's environment; the telemetry gate enforces an outbound-host allowlist on Swift sources.
- JWT: header `{alg: ES256, kid}`, claims `{iss: team id, iat: seconds}`, signature = raw r‖s (64 bytes) base64url; reused 40 min, never re-minted sooner than 20 min.
- Tests use `InMemoryKeyStore` and a fake HTTP transport; never the login Keychain or the network.

**Never:**
- Notification actions, `mutable-content`, encrypted payloads, NSE (D-2).
- Changing story 3's in-app answer path; `ApprovalBroker` belongs to story 3 (ref 3.3) — `PushService` accepts an optional `request_id` it can pass later.
- Linking TetherHost from an app target; a real APNs call from any test or e2e (the smoke host records pushes instead); the owner's Keychain, launchd host or data dir.
- Per-kind push toggles the host does not honour (no control without effect).

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|---|---|---|---|
| Approval | `SessionUpdate{agent_state: waiting_for_approval}`, device token valid, device not connected | One POST `/3/device/<token>`, headers `apns-push-type: alert`, `apns-topic: <bundle_id>`, `apns-priority: 10`, `apns-expiration`, `apns-collapse-id`, `authorization: bearer <jwt>`; golden body | — |
| Input | `agent_state: waiting_for_input` | Same, `interruption-level: active`, input string | — |
| Error | `hook_silent: true`, or `state: exited` with `exit_code ≠ 0` and reason `process_exited` | Priority 5, error string | Exit by `killed` / `host_restarted` sends nothing |
| Connected | device has a live remote TSP connection | No push (it sees the update in-app) | — |
| No credentials | key never imported | Nothing sent; `pushReady == false` | logged once, no secret |
| Dead token | 400 `BadDeviceToken`, 410 `Unregistered`/`ExpiredToken`, 400 `DeviceTokenNotForTopic` | token marked invalid in `devices.json`; no further sends | — |
| Stale JWT | 403 `ExpiredProviderToken` | JWT re-minted (if ≥ 20 min old) and the send retried once | else give up, logged |
| Too many token updates | 429 `TooManyProviderTokenUpdates` | keep current JWT, no retry | logged |
| Throttled | 429 `TooManyRequests` | device backed off 60 s | — |
| Rate limit | > 6 pushes per device in 60 s | extra pushes dropped | counted, logged |
| Duplicate | same session+kind within 30 s | not resent | — |
| Provider key refused | 403 `InvalidProviderToken`, `BadEnvironmentKeyIdInToken`, `UnrelatedKeyIdInToken` | push marked not ready; nothing sent until a re-import | logged |
| Re-import | new key imported | cached JWT dropped, `URLSession` recreated | — |
| Bad `PushRegister` | token not even-length hex 16…200 bytes, bundle id not `fr.lauriat.tether.*`, environment not sandbox/production, or sent on local/pairing connection | ignored, nothing stored | logged without the token; connection kept |
| Bad import | PEM not a P-256 PKCS#8 key, ids not 10 `[A-Z0-9]` | refused, nothing stored | message never echoes the key |

</intent-contract>

## Code Map

- `Packages/TetherCore/Sources/TetherTransport/TLSIdentity.swift` -- reuse `HostKeyStore`, `KeychainKeyStore(service:)`, `InMemoryKeyStore`.
- `Packages/TetherHost/Sources/TetherHost/Pairing/PairingStore.swift` -- `PairedDevice` / `devices.json`; add optional `push` registration, `registerPush`, `invalidatePush`, `pushTargets`.
- `Packages/TetherHost/Sources/TetherHost/Server/TSPServer.swift` -- `hostRequest` (add `host.key_import`), updates broadcast loop (feed `PushService`), connection table (is a device connected).
- `Packages/TetherHost/Sources/TetherHost/Server/ConnectionActor.swift` -- `ConnectionHooks`; route `.pushRegister` from remote devices.
- `Packages/TetherCore/Sources/TetherCore/Protocol/{AgentMessages,HostMessages,PushEnvironment}.swift` -- `PushRegister`, `HostKeyImport` already exist (TSP §5/§6); no core change.
- `Packages/TetherHost/Sources/TetherHost/Agent/HookInstallerCLI.swift`, `Sources/tether-hooks/main.swift` -- CLI pattern to mirror for `tether-push`.
- `Scripts/check-telemetry.sh`, `Scripts/tests/run-gate-tests.sh`, `Scripts/fixtures/` -- gate + self-test.

## Tasks & Acceptance

**Execution:**
- [x] `Packages/TetherHost/Sources/TetherHost/Push/APNsCredentials.swift` -- credentials (team id, key id, P256 key), PEM parsing/validation, `APNsCredentialStore` over `HostKeyStore` (JSON blob, account `apns`), redacted descriptions.
- [x] `Packages/TetherHost/Sources/TetherHost/Push/APNsJWT.swift` -- `APNsTokenSigner`: mint, 40-min reuse, 20-min floor on forced refresh, injectable clock.
- [x] `Packages/TetherHost/Sources/TetherHost/Push/APNsRequest.swift` -- `PushAlertKind`, fixed strings, payload builder, `APNsEnvironment` hosts, URLRequest builder, response reason parsing.
- [x] `Packages/TetherHost/Sources/TetherHost/Push/PushTransport.swift` -- `APNsHTTPClient` protocol + `URLSession` impl (one ephemeral session), `PushTransport` protocol + `DirectAPNsTransport`.
- [x] `Packages/TetherHost/Sources/TetherHost/Push/PushService.swift` -- the actor: triggers from `SessionUpdate`, connected check, dedupe, rate limit, backoff, token invalidation, `importKey`, `register`.
- [x] `Packages/TetherHost/Sources/TetherHost/Push/PushKeyCLI.swift` + `Sources/tether-push/main.swift` + `Package.swift` -- `tether-push import-key --team-id --key-id --p8 PATH`, `tether-push status`.
- [x] `PairingStore.swift`, `TSPServer.swift`, `ConnectionActor.swift` -- registry and wiring (`servePush`).
- [x] `Packages/TetherHost/Tests/TetherHostTests/PushTests.swift` -- all ACs below.
- [x] `Scripts/check-telemetry.sh`, `Scripts/fixtures/telemetry-host/`, `Scripts/tests/run-gate-tests.sh` -- outbound-host allowlist + fail fixture.
- [x] `docs/contracts/push-payload.md` (new), `docs/contracts/host-storage.md` §2/§4, `docs/protocol/tsp-v1.md` §5/§6 -- contracts.
- [x] `Packages/TetherCore/Sources/TetherCore/Protocol/{MessageType,TSPMessage,HostMessages}.swift` -- `host.push_status_get` (0x010C, `HostRequest`) and `host.push_status` (0x010D: `request_id`, `state` `not_configured|ready|rejected`, optional `key_id`, `team_id`); round-trip tests.
- [x] `Packages/TetherHost/Sources/TetherHost/Push/PushService.swift`, `Server/TSPServer.swift`, `Server/ConnectionActor.swift` -- `status()` and the `host.push_status_get` handler (local socket only, as every `host.*`).
- [x] `Packages/TetherHost/Sources/TetherHost/Push/PushTransport.swift`, `HostDaemon.swift` -- `RecordingPushTransport` and `tetherd --push-record FILE`: every alert appended to a JSONL file, no network (smoke runs and e2es only).
- [x] `Packages/TetherClient/Sources/TetherClient/HostConnection.swift` -- `importAPNsKey`, `pushStatus` (both with a timeout), `registerPush`.
- [x] `Packages/TetherUI/Sources/TetherUI/Push/PushKeyModel.swift` + `HostLink` wrappers -- the Mac row's state (ready / not set up / rejected / host down), import from a `.p8` file with team id and key id, plain errors; tests with a fake.
- [x] `Apps/TetherMac/SettingsView.swift` (Notifications) -- "iPhone push" section: status, Team ID, Key ID, Choose .p8 File… (`NSOpenPanel`), Import; DEBUG driver `push import|refresh` and `push.txt`.
- [x] `Packages/TetherUI/Sources/TetherUI/Push/PushRegistration.swift` -- device token → hex, environment (sandbox in DEBUG), bundle id; the notification payload parser (`thread-id` host id, `tether.kind`, `session_id`, `request_id`); tests.
- [x] `Apps/TetheriOS/PushCoordinator.swift`, `TetheriOSApp.swift`, `AppModel.swift`, `RemoteHostLink.swift` -- app delegate adaptor, permission state, registration, `PushRegister` after every `Welcome`, tap → the approval card (or the session), delivered alerts of resolved requests removed after a live `Welcome`; DEBUG token file and tap command.
- [x] `Apps/TetheriOS/PairingFlowView.swift` -- the one-line pre-prompt "Get approval requests even when Tether is closed" with Turn On Notifications on "Paired with {host}"; the system prompt only on that tap.
- [x] `Apps/TetheriOS/CockpitViews.swift`, `SettingsView` (iOS) -- the Inbox's dismissible "Notifications are off…" row with a link to the system settings; Settings → Notifications lists what is pushed (approvals, waiting for input, errors on; turn finished, done off) read-only.
- [x] (not done — owner step) `project.yml` -- `aps-environment` (development) and the time-sensitive entitlement on TetheriOS if the simulator build and install still pass with ad-hoc signing.
- [x] `Scripts/e2e-mac-push.sh`, `Scripts/e2e-ios-push.sh` -- key import through the Mac row with a throwaway P-256 key (ready after an app relaunch, refused key, no secret in output); iOS registration reaching the smoke host's `devices.json`, a content-free recorded alert with the app killed, and the DEBUG tap opening that approval.
- [x] `docs/protocol/tsp-v1.md`, `docs/contracts/push-payload.md` -- the new messages, `--push-record`, the iOS side.

**Acceptance Criteria:**
- Given Mac Settings → Notifications with no key, when the owner enters a team id and key id, picks a `.p8` and clicks Import, then the app sends `host.key_import` and the row reads "Push ready" with the key id; after the app relaunches it still reads "Push ready" (from `host.push_status`); a bad key reads a plain error and nothing is stored (story AC1).
- Given a just-paired iPhone, when "Paired with {host}" shows, then it carries the pre-prompt "Get approval requests even when Tether is closed" and asks for permission only when tapped; once authorized and registered, every `Welcome` is followed by `PushRegister` with the hex token, `sandbox` in DEBUG builds and the bundle id, and the host's `devices.json` holds it (story AC2).
- Given a push for an approval, when the owner taps it, then the app opens on that approval's card (or its result if answered), and delivered alerts of resolved requests are removed on the next live connection (story AC6).
- Given notifications denied, when the Inbox shows, then its first row reads "Notifications are off. You'll only see approvals while Tether is open." with a link to the system settings, dismissible; Settings → Notifications lists approvals, waiting for input and errors as on and turn finished and done as off (story AC7).
- Given imported credentials, when a JWT is minted, then its header/claims decode as `{alg: ES256, kid}` / `{iss, iat}` and its signature verifies with the key's CryptoKit public key.
- Given a minted JWT, when 39 min pass then 41 min pass, then the first reuses it and the second mints a new one; a forced refresh at 10 min does not re-mint.
- Given each push kind, when the request is built, then method, URL host/path, headers and body equal the goldens and the body contains no session name, cwd, argv or tool.
- Given a `SessionUpdate` stream through `PushService`, when states change, then pushes follow the matrix (connected, dedupe, rate limit, exit reasons).
- Given each APNs reason in the matrix, when it comes back, then the token/JWT/backoff handling matches and `devices.json` shows the token invalid.
- Given `PushRegister` from a paired remote device over TLS, when received, then `devices.json` holds `{token, environment, bundle_id}` for that device and a rewrite (revoke of another device) keeps it.
- Given `host.key_import` on the local socket or `tether-push import-key`, when the key is valid, then the store holds it, the answer is `host.ok` / exit 0, and neither output nor the OS log for subsystem `fr.lauriat.tether` contains the PEM body or a JWT (mutant: adding a log of the key makes the test fail).
- Given a Swift source with `https://<other host>`, when the telemetry gate runs, then it fails naming the host; the real tree passes.

## Implementation Notes

- Workflow override (caller instruction): implemented inline in this session, no implementing or review subagent;
  review was a quick inline pass (`lenses_ran: [quick-inline]`), as for story 2.
- Files: `Push/APNsCredentials.swift` (credentials, PEM validation, `APNsCredentialStore` over `HostKeyStore`,
  Keychain service `fr.lauriat.tether.apns`), `Push/APNsJWT.swift` (`APNsJWT`, `APNsTokenCache`),
  `Push/APNsRequest.swift` (`PushAlertKind`, `APNsNotification`, `APNsEndpoint`, `APNsOutcome`),
  `Push/PushTransport.swift` (`APNsHTTPClient`, `URLSessionAPNsClient`, `PushTransport`, `DirectAPNsTransport`),
  `Push/PushService.swift` (`PushRegistration`, the actor), `Push/PushKeyCLI.swift` + `Sources/tether-push/main.swift`;
  `PairingStore` (`push` record, `registerPush`, `invalidatePush`, `pushTargets`), `TSPServer` (`servePush`,
  `host.key_import`, update loop feeds the service), `ConnectionActor` (`PushRegister` from remote devices only);
  `TetherError.pushKeyInvalid` + `HostKeyImport` redacted description (TetherCore); gate + fixture; contracts.
- No new package dependency: CryptoKit (system) signs; `Package.resolved` unchanged.
- Surprise: the existing pairing test feeds `"push":{"token":"future"}` in `devices.json`; a strict decode made the
  whole file unreadable (pairing lost). `PairedDevice` now drops an unreadable `push` record instead.
- Surprise: `OSLogStore` does not hold `.debug` entries, so a debug-level JWT log mutant survived the log scan. Added
  `pushLogLinesInterpolateOnlyNonSecretValues` (allowlist of every value interpolated into a `logger` call under
  `Push/`, any level).
- Mutant runs (each reverted, `grep MUTANT` = 0 afterwards): log the PEM at info → log scan failed (2 issues);
  log the JWT at info → log scan failed; log the JWT at debug → log scan passed, allowlist test failed.
- Telemetry gate: new `--sources DIR` outbound-host scan of shipped Swift (`Packages/*/Sources`, `Apps`), allowed
  hosts = the two APNs servers + loopback (`HookListener.loopbackHost`); fixture `Scripts/fixtures/telemetry-host/`
  with three self-test cases (literal host, interpolated host, clean copy).
- hitl / Xcode follow-ups (not done; blocked on the owner and on the SwiftTerm plugin trust):
  1. Owner provides Team ID (10 chars), Key ID (10 chars) and the `.p8` (Apple Developer → Keys, APNs enabled), then
     runs `swift run --package-path Packages/TetherHost tether-push import-key --team-id <TEAM> --key-id <KEY> --p8
     ~/Downloads/AuthKey_<KEY>.p8` and `tether-push status` ("Push ready"). Keychain caveat: a login-keychain item
     created by `tether-push` lists that binary in its ACL, so `tetherd` may prompt once on first read; the Mac
     Settings path (`host.key_import` into `tetherd`) avoids it.
  2. `project.yml`: TetheriOS entitlements `aps-environment` (development for debug, production for TestFlight) and
     `com.apple.developer.usernotifications.time-sensitive`; the owner's team as `DEVELOPMENT_TEAM`.
  3. iOS: after pairing, the pre-prompt "Get approval requests even when Tether is closed", `requestAuthorization`,
     `registerForRemoteNotifications`, send `PushRegister{token hex, environment (sandbox in DEBUG), bundle_id}` on
     every connect; close the TSP connection on scene background (see `deferred`); tap → resume TSP and open the
     session/approval from `tether.session_id` / `tether.request_id`; remove delivered alerts for resolved
     requests on launch; Inbox row "Notifications are off. You'll only see approvals while Tether is open." when
     denied; Settings → Notifications defaults (approvals, input, errors on; turn finished, done off).
  4. Mac: Settings → Notifications import row sends `host.key_import`; a wire query for "Push ready" after relaunch
     (`PushService.isReady`) does not exist yet — add a `host.*` read with story 1.6's handlers.
  5. `tetherd` boot (story 1.6): `PushService(hostID:, devices: pairing, credentials: .keychain(), transport:
     DirectAPNsTransport(credentials: nil))`, `await start()`, `server.servePush(_:)`.
  6. Real-device check (AC8, INV-2 risk): dump each sent body (`PushService.dispatches()`) during the run and confirm
     none contains the session's cwd or command.
- Story 3 handoff recorded with `tickets.py note`: `notify(.approval, …, requestID:)` and `isReachable(deviceID:)`.


### 2026-12-02 — App pass
- Deviation (caller): implemented inline, no subagents; quick review inline (`quick-inline`).
- Wire: `host.push_status_get` (0x010C) / `host.push_status` (0x010D) — local only, documented in `tsp-v1.md` §5/§6 (the spec-coverage test checks the rows); `HostConnection` host requests for import and status time out (10–15 s) because an older tetherd ignores unknown `host.*`.
- `tetherd --push-record FILE` (`RecordingPushTransport`): smoke runs and both e2es never reach Apple.
- Mac: Settings → Notifications gains "iPhone push" (`PushKeyModel` in TetherUI, `PushKeySection`, `NSOpenPanel`); the DEBUG driver gets `push import|refresh` and `push.txt`; in-app snapshots now force a display pass first (a first snapshot showed a stale row).
- iOS: `PushCoordinator` (permission, token, `PushRegister` through `PairedHostsModel.pushRegistration` → every `RemoteHostLink` after each `Welcome`, tap routing, tidy of delivered alerts 3 s after a live `Welcome`), `TetherAppDelegate` for the APNs callbacks, pre-prompt on "Paired with {host}", Inbox denied row, read-only Settings → Notifications list, `ApprovalDetail` shows "Connecting…" or the recorded result when the card is gone.
- Deviation: AC7's per-kind settings are shown read-only (the host takes no per-device choice; no control without effect).
- Surprise: with `aps-environment` and the time-sensitive entitlement added under ad-hoc signing, the simulator's `notificationSettings()` never answered; the entitlements stay an owner step with his team (as the first pass planned). Even without them a freshly created simulator's usernotificationsd often never answers (IDS fatal errors in its log), so the permission can read `unknown`; the pre-prompt therefore shows for `unknown` as for `notDetermined`, and the e2e accepts either (never `allowed` without a tap).
- Surprise: a cold-launch tap reached the coordinator before the scene's `.task` wired the model, and a sheet raised during launch was dropped; the coordinator is now wired from `AppModel.init` (a tap before that is queued) and the tap opens the Inbox on that card (navigation, not a sheet).
- Local-only mode toggle (task item from the caller, story 3 follow-up): not built — no AC and no EXPERIENCE.md surface; noted in story 3's plan.

## Plan Change Log

### 2026-12-02 — Resumed for the app side (owner autonomy, recorded by the caller)
- Trigger: the Xcode blocker is gone (story 1.1 done, vendored SwiftTerm without plugin; E04 4.1–4.3 built through xcodebuild) and E01 story 1.6 boots `PushService` in `tetherd`. Plan `blocked` → `ready-for-dev` → `in-progress`; checkpoint approved by the caller under the owner's full autonomy.
- Amended **Never**: the Xcode/app ban and the "no tetherd boot" line were the build gate; replaced by: no TetherHost in apps, no real APNs call from tests or e2es, nothing of the owner's, no toggle without effect.
- Added the wire query the first pass asked for (`host.push_status_get` / `host.push_status`), a recording transport for smoke runs, and the iOS and Mac tasks.
- `baseline_revision` moved from `17f74faafee4b7c53a63dcaf1826971829da0e81` (first pass) to `e99521bfe76a822acc30ac62a02233109278df47` (after story 2's UI pass).
- KEEP: the host push library, its payloads and its tests are unchanged in behaviour.

## Review Triage Log

### 2026-12-01 — Review pass
- verdicts: 4 findings — high 0, medium 1, low 2, false 1, maybe-false 0
- findings:
  - `[low]` `[patch]` `host.key_import` answered `push.key_invalid` for a Keychain failure — `TSPServer.hostRequest` now maps `APNsCredentialError.keyStore` to `internal` (non-fatal); host tests re-run green.
  - `[medium]` `[defer]` A backgrounded iOS app's lingering TLS link (≤ 25 s) suppresses a push — the host cannot see foreground state; recorded in `deferred` with the iOS follow-up (close the connection on background).
  - `[low]` `[reject]` `PushRegistration` equality includes `registered_at`, so every re-register rewrites `devices.json` — one small atomic write per app connect; not worth a special case.
  - `[false]` `[reject]` `publish` might stall `SessionUpdate` broadcasts on APNs — refuted: the broadcast happens first and `PushService` only awaits the in-memory `PairingStore`; HTTP runs in child tasks (`send`).

### 2026-12-02 — App pass, quick inline review
- verdicts: 4 findings — high 0, medium 2, low 2
- findings:
  - `[medium]` `[patch]` A cold-launch tap was lost (delegate set by the scene's `.task`, sheet dropped during launch) — coordinator wired from `AppModel.init`, early taps queued, tap opens the Inbox card by navigation; e2e step 4 now passes.
  - `[medium]` `[patch]` Fresh simulators leave the permission `unknown` (usernotificationsd never answers), which hid the pre-prompt — the pre-prompt shows for `unknown` too; the e2e accepts either but never `allowed`.
  - `[low]` `[patch]` Host requests to an older tetherd waited forever — `hostRequest(timeout:)` throws `.timedOut`, shown as "The Tether host didn't answer. Nothing was stored."
  - `[low]` `[defer]` Per-kind push choices are read-only — the host has no per-device preference message; a later story.

## Design Notes

- Trigger source is `SessionUpdate` (already the derived agent state, AD-12), not raw events: `TSPServer`'s single updates loop calls `push.sessionUpdated(_:)` before broadcasting. Story 3 will call `PushService.notifyApproval(sessionID:requestID:)` with a real `request_id`; until then the reference is the opaque `session_id`.
- Expiry: approval and input 600 s (stale after), error 3600 s. Collapse id `<kind>.<session_id>` (≤ 64 bytes).
- Golden approval body (sorted keys): `{"aps":{"alert":{"body":"A session needs your approval"},"interruption-level":"time-sensitive","sound":"default","thread-id":"<host_id>"},"tether":{"kind":"approval","session_id":"<uuid>"}}`.
- Keychain from a CLI: legacy login-keychain items carry the creating binary in their ACL, so `tetherd` may prompt on first read of a key imported by `tether-push`; the Mac app path (`host.key_import` into `tetherd`) avoids it. Recorded as a hitl follow-up.

### Doc sources (verified 2026-12-01, Apple developer documentation JSON)
- Token auth: <https://developer.apple.com/documentation/usernotifications/establishing-a-token-based-connection-to-apns> — ES256 only; `kid` 10-char key id; `iss` team id; `iat` epoch s; "Refresh your token no more than once every 20 minutes and no less than once every 60 minutes"; `authorization: bearer <token>`; `ExpiredProviderToken` (403) past one hour.
- Requests: <https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns> — HTTP/2, `api.sandbox.push.apple.com:443` / `api.push.apple.com:443`, `/3/device/<hex token>`, `apns-push-type`, `apns-topic` (bundle id), `apns-priority` 10/5/1, `apns-expiration` epoch s, `apns-collapse-id` ≤ 64 bytes, payload ≤ 4096 bytes.
- Responses: <https://developer.apple.com/documentation/usernotifications/handling-notification-responses-from-apns> — `{"reason"}` body; do not retry `BadDeviceToken`, `DeviceTokenNotForTopic`, `ExpiredToken`, `Unregistered`, `PayloadTooLarge`; `TooManyProviderTokenUpdates` (429), `TooManyRequests` (429) retry with delay; 5xx after 15 min.
- Payload keys: <https://developer.apple.com/documentation/usernotifications/generating-a-remote-notification> — `alert`, `thread-id`, `interruption-level` (`passive`, `active`, `time-sensitive`, `critical`), custom keys as peers of `aps`.

### Plan checkpoint
Approved by caller pre-authorization (2026-12-01): consistent with AD-11 (direct APNs, content-free, no actions, in-app decision), AD-13 (key only in Keychain), AD-19 (APNs hosts only) and the Apple docs above.

## Verification

UI pass commands (in addition to the first pass's):
- `xcodegen generate`; `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test`; `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build`; `Scripts/test-ios.sh`
- `Scripts/e2e-mac-push.sh --shots DIR`, `Scripts/e2e-ios-push.sh --shots DIR`, regressions `Scripts/e2e-mac-approvals.sh` and `Scripts/e2e-ios-cockpit.sh`

**Commands:**
- `swift test --package-path Packages/TetherCore` / `TetherHost` / `TetherClient` / `TetherUI` -- expected: all pass.
- `Scripts/check-telemetry.sh && Scripts/check-licenses.sh && Scripts/check-boundaries.sh` -- expected: OK.
- `Scripts/tests/run-gate-tests.sh` -- expected: 0 failed, including the new host-allowlist case.
- `git status --porcelain` after commit -- expected: clean (no leftovers).

## Auto Run Result

Status: blocked
Blocking condition: hitl only — the owner imports his real APNs .p8 (Mac Settings → Notifications → iPhone push), adds the `aps-environment` and time-sensitive entitlements with his team in project.yml (ad-hoc simulator signing hangs `notificationSettings()` with them), and checks real delivery on an iPhone with the app killed (AC8).

- Summary: app side of R4 — Mac "iPhone push" row (key import, "Push ready" read back over `host.push_status_get` after relaunch), iOS permission pre-prompt after pairing, APNs token → `PushRegister` to every paired host after each Welcome, a tapped content-free alert opens the approval card (or the session), delivered alerts tidied, denied row, read-only notification settings; iPad/Duo sidebar rows no longer truncate and badges use the attention orange.
- Verification (2026-12-02): swift test TetherCore 20+98, TetherHost 185, TetherClient 37, TetherUI 148 pass; check-boundaries/licenses/telemetry OK, gate self-test 25/25; xcodegen; TetherMac build test 32 tests/8 suites; TetheriOS simulator build; e2e-mac-push, e2e-mac-hooks, e2e-ios-push (key import, PushRegister in devices.json, recorded content-free alert with the app killed, tap → card → approve), e2e-ios-cockpit (iphone, ipad, duo) pass; screenshots reviewed.
- Not done (blocked part): AC8 real delivery; AC1 with the owner's real key; entitlements.


### Previous run (2026-12-01, host library)
Blocking condition: Host push library built and tested; remaining is hitl/Xcode: the owner must import his APNs .p8 key (team id, key id), add the aps-environment and time-sensitive entitlements with his team in project.yml, and every xcodebuild (iOS registration/PushRegister, notification prompt and tap, Mac key-import row) waits on SwiftTerm's build-tool plugin being trusted in Xcode; real delivery needs a real iPhone with the app killed.

- Summary: host side of R4 — `.p8` credentials kept only in the Keychain (`tether-push import-key`, `host.key_import`), ES256 provider token reused 40 min (20-min floor), content-free alert requests (approval time-sensitive, input, error), per-device tokens in `devices.json` from `PushRegister`, and a `PushService` actor fed by `SessionUpdate`s (connected-device skip, 30 s dedupe, 6/min/device, TooManyRequests backoff, dead-token invalidation, rejected-key stop) over one `URLSession` behind `PushTransport`. The telemetry gate now refuses any shipped outbound host other than the two APNs servers.
- Files: `Packages/TetherHost/Sources/TetherHost/Push/*` (6 new), `Sources/tether-push/main.swift`, `Package.swift` (product), `PairingStore.swift`, `TSPServer.swift`, `ConnectionActor.swift`; TetherCore `TetherError.swift` (`push.key_invalid`), `HostMessages.swift` (redacted `HostKeyImport`); `PushTests.swift` (24 tests); `Scripts/check-telemetry.sh`, `Scripts/tests/run-gate-tests.sh`, `Scripts/fixtures/telemetry-host/`; `docs/contracts/push-payload.md` (new), `host-storage.md`, `tsp-v1.md`.
- Verification: `swift test` TetherCore (19 + 81), TetherHost (140), TetherClient (7), TetherUI (6) all pass; `check-telemetry`, `check-licenses`, `check-boundaries` OK; gate self-test 19/19.
- Review: 1 patch applied (Keychain failure no longer reported as `push.key_invalid`); 1 deferred (lingering iOS link suppresses a push, medium); 2 rejected (re-register rewrite, low: negligible; broadcast stall: false, HTTP runs in child tasks).
- Not done (blocked part): story ACs 1 (Mac row UI), 2 (iOS prompt and registration), 6 (tap opens the request), 7 (iOS settings and denial row), 8 (real delivery); see Implementation Notes, hitl follow-ups 1–6.
