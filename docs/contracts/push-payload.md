# Push payload v1 — the content-free APNs alerts the host sends

Status: canonical (spine contract index, "Push payload", owner E03 story 4).
Governing decisions: arch spine AD-11 (direct APNs, content-free alerts, no notification actions in v1), AD-13 and
INV-8 (the `.p8` key only in the Keychain), AD-19 (the host's only outbound destinations are the two APNs servers),
INV-2 (no readable content through a third party).
Implemented by `Packages/TetherHost/Sources/TetherHost/Push/` (`APNsCredentials`, `APNsJWT`, `APNsRequest`,
`PushTransport`, `PushService`, `PushKeyCLI`).

When this document and the code disagree, that is a bug in one of them.

## 1. Sources

Apple developer documentation, read 2026-12-01:

- "Establishing a token-based connection to APNs" — ES256 only; header `alg`, `kid` (10-character key id); claims
  `iss` (10-character team id), `iat` (epoch seconds); "Refresh your token no more than once every 20 minutes and no
  less than once every 60 minutes"; `authorization: bearer <token>`; a token older than one hour gets
  `ExpiredProviderToken` (403).
- "Sending notification requests to APNs" — HTTP/2 and TLS 1.2+ to `api.sandbox.push.apple.com:443` (development)
  or `api.push.apple.com:443` (production); path `/3/device/<hex token>`; headers `apns-push-type`, `apns-topic`
  (bundle id), `apns-priority` (10, 5, 1), `apns-expiration` (epoch s; 0 = once), `apns-collapse-id` (≤ 64 bytes);
  payload ≤ 4096 bytes.
- "Handling notification responses from APNs" — error body `{"reason": …}`; the reason table used in §5.
- "Generating a remote notification" — `aps.alert`, `aps.thread-id`, `aps.interruption-level` (`passive`, `active`,
  `time-sensitive`, `critical`), custom keys as peers of `aps`.

## 2. When the host pushes

`PushService` reads the host's `SessionUpdate`s (the derived agent state, AD-12):

| Trigger (`SessionUpdate`) | Kind | Body (fixed) | `interruption-level` | `apns-priority` | Lifetime |
|---|---|---|---|---|---|
| an Approval raised by the `ApprovalBroker` (story 3); without a broker, `agent_state: waiting_for_approval` | `approval` | "A session needs your approval" | `time-sensitive` | 10 | 600 s |
| `agent_state: waiting_for_input` | `waiting_for_input` | "A session is waiting for your input" | `active` | 10 | 600 s |
| `hook_silent: true`, or `state: exited` with `exit_reason: process_exited` and `exit_code ≠ 0` | `error` | "A session stopped with an error" | `active` | 5 | 3600 s |

Nothing else pushes in v1. "Turn finished" and "Done" are off by default (EXPERIENCE.md) and not built. An exit
by `killed` or `host_restarted` is not an error alert.

Each alert goes to every paired device whose token is valid and that has no live TSP connection (a connected app
already shows the change). Rules, per host:

- the same session and kind is not pushed again within 30 s;
- a device gets at most 6 pushes in any 60 s; more are dropped and logged;
- after `TooManyRequests` a device gets nothing for 60 s.

Approval alerts come only from the `ApprovalBroker` (E03 story 3), through `PushService.notify(.approval, sessionID:,
requestID:, connectedDevices:)`, so each carries the Approval's real `request_id`. Once a broker is attached the
server no longer pushes `approval` for a `waiting_for_approval` state change: a request that gets "no decision"
(nobody can answer, local-only, focused on the Mac) raises no alert. The broker's no-decision rule asks
`PushService.reachableDeviceIDs()`, the devices `isReachable(deviceID:)` holds for (key ready, token valid).

## 3. Request

```
POST https://api.push.apple.com/3/device/<token>        (sandbox tokens: api.sandbox.push.apple.com)
authorization: bearer <JWT>
apns-push-type: alert
apns-topic: <bundle_id from PushRegister>
apns-priority: 10 | 5
apns-expiration: <now + lifetime, epoch s>
apns-collapse-id: <kind>.<session_id>
content-type: application/json
```

Body (keys sorted; golden of the approval kind):

```json
{"aps":{"alert":{"body":"A session needs your approval"},"interruption-level":"time-sensitive","sound":"default","thread-id":"<host_id>"},"tether":{"kind":"approval","session_id":"<uuid>"}}
```

- `aps.thread-id` is the opaque `host_id` (AD-9), so one host's alerts group together.
- `tether` is a peer of `aps`: `kind`, `session_id`, and `request_id` when known. All are opaque ids.
- The payload never holds a tool, command, path, cwd, project, session name or agent text (INV-2). A test feeds a
  real PermissionRequest hook through the host and checks the body for each of them.
- No `mutable-content`, no `category`, no actions (D-2).

## 4. Provider token

- Header `{"alg":"ES256","kid":"<key id>"}`, claims `{"iss":"<team id>","iat":<epoch s>}`, both base64url; the
  signature is the raw 64-byte `r‖s` of ECDSA P-256 / SHA-256 over `header.claims`, base64url.
- One token is reused for 40 minutes, then a new one is minted on the next push. A forced refresh (after
  `ExpiredProviderToken`) happens only when the token is at least 20 minutes old.
- Importing a key drops the cached token and the open connections (APNs refuses a new `kid` on a connection
  that used another: `UnrelatedKeyIdInToken`).

## 5. Answers

| Reason (status) | Host behaviour |
|---|---|
| none (200) | delivered |
| `BadDeviceToken` (400), `DeviceTokenNotForTopic` (400), `Unregistered` (410), `ExpiredToken` (410), any 410 | the token is marked invalid in `devices.json` (`invalid_at`); the device is not reachable by push until it sends `PushRegister` again |
| `ExpiredProviderToken` (403) | re-mint (if ≥ 20 min old) and retry once |
| `InvalidProviderToken`, `BadEnvironmentKeyIdInToken`, `UnrelatedKeyIdInToken`, `MissingProviderToken` (403) | push stops (not "Push ready") until the owner imports a key again |
| `TooManyProviderTokenUpdates` (429) | keep the token; no retry |
| `TooManyRequests` (429) | that device is backed off for 60 s |
| anything else (4xx, 5xx), or no answer | logged; not retried in v1 |

## 6. Key, tokens and destinations

- **Key**: imported once with `tether-push import-key --team-id <TEAM ID> --key-id <KEY ID> --p8 <path>` or, from
  the Mac app, `host.key_import` on the local socket (`docs/protocol/tsp-v1.md` §6; a refused key answers
  `Error(push.key_invalid)`, non-fatal). The PEM must be a PKCS#8 P-256 key; ids are 10 characters `A–Z0–9`. It is
  stored only in the login Keychain, generic password service `fr.lauriat.tether.apns`, account `apns`, as
  `{team_id, key_id, key}` (raw scalar, base64url). The `.p8` file is not modified or copied; nothing about the key
  is written under the storage root, printed or logged.
- **Tokens**: `PushRegister` is accepted only from a paired remote device (never the local socket or a pairing
  link). The token must be even-length hex of 16–200 bytes (stored lowercase), the environment `sandbox` or
  `production`, the bundle id `fr.lauriat.tether.*`. Anything else is ignored and logged without the token. The
  host keeps it per device in `devices.json` (`docs/contracts/host-storage.md` §4).
- **Destinations**: `URLSessionAPNsClient` sends only to `https://api.push.apple.com` and
  `https://api.sandbox.push.apple.com`, over one reused ephemeral `URLSession` (HTTP/2, no cookies, no cache).
  `Scripts/check-telemetry.sh` fails when shipped Swift names any other http(s)/ws(s) host.

## 7. The apps (E03 story 4, second pass)

- **Mac, Settings → Notifications → iPhone push**: Team ID, Key ID and a `.p8` chosen with the open panel; Import
  sends `host.key_import` and never keeps or shows the key. The row reads "Push ready" with the key and team ids,
  "Push is not set up.", "Apple refused the push key." or "The Tether host isn't running.", from
  `host.push_status_get` / `host.push_status` (`tsp-v1.md` §5, §6), so it is right again after a relaunch.
- **iPhone**: after pairing, "Paired with {host}" carries the one-line pre-prompt "Get approval requests even when
  Tether is closed" and a Turn On Notifications button; the system prompt appears only on that tap (options alert
  and sound; no categories, no actions). Once allowed, the app registers at every launch and sends `PushRegister`
  (lowercase hex token, `sandbox` for debug builds, `production` otherwise, the bundle id) to each paired Mac after
  every `Welcome`. In the foreground no banner is shown (the cockpit already shows the request).
- **Tap**: `aps.thread-id` names the host and `tether.request_id` the approval; the app opens that approval's card
  (its result when answered meanwhile; "Connecting to {host}…" until the link is live). An input or error alert
  opens its session. Three seconds after each `Welcome`, delivered alerts whose request is no longer pending, or
  whose session no longer waits, are removed.
- **Denied**: the Inbox's first row reads "Notifications are off. You'll only see approvals while Tether is open."
  with Open Settings, and can be dismissed. Settings → Notifications lists approvals, waiting for input and errors
  as on and turn finished and done as off; v1 has no per-kind switch because the host takes no per-device choice.
- **Smoke runs**: `tetherd --push-record FILE` swaps the APNs transport for `RecordingPushTransport`, which appends
  each alert (`device_id`, `token`, `environment`, `bundle_id`, `collapse_id`, `payload`) to `FILE` and sends
  nothing. `Scripts/e2e-mac-push.sh` and `Scripts/e2e-ios-push.sh` use it with a throwaway P-256 key; the iOS
  DEBUG build reads a stand-in token from `tmp/tether-debug-push-token` and a tap from `tmp/tether-debug-push-open`.
