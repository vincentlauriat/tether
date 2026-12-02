---
title: 'Paired devices reach the host over mutually authenticated TLS'
type: feature
ticket: '8'
created: '2026-12-01'
status: done
baseline_revision: '83cc645d0502133c2960a6f969c0744c49696879'
route: full
route_source: auto
risk: high
review: quick
review_source: pinned
lenses_ran: [quick-inline]
review_loop_iteration: 0
followup_review_recommended: false
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/tickets/story-paired-devices-reach-the-host-over-mutually-authenticated-tl.md'
  - '{project-root}/spikes/mtls/README.md'
  - '{project-root}/docs/protocol/tsp-v1.md'
  - '{project-root}/docs/contracts/host-storage.md'
warnings: [oversized]
deferred:
  - summary: >-
      KeychainKeyStore is not exercised by any test.
    evidence: |-
      Tests must never touch the login keychain, so only InMemoryKeyStore runs. Whether a signed tetherd uses
      the file-based login keychain or the data-protection keychain (needs a keychain-access-group entitlement,
      -34018 otherwise) is decided and verified in story 1.6.
    location: >-
      Packages/TetherCore/Sources/TetherTransport/TLSIdentity.swift (KeychainKeyStore)
    severity: medium
  - summary: >-
      AC6 (dns-sd -B _tether._tcp) and AC8 (lsof on a running tetherd) need a real tetherd process.
    evidence: |-
      tetherd boot wiring is story 1.6 (needs Xcode). In-process proxies pass: Bonjour registration plus
      NWBrowser discovery (BonjourTests); the listener opens no outbound connection by construction.
    location: >-
      Apps/tetherd (story 1.6)
    severity: medium
---

<intent-contract>

## Intent

**Problem:** tetherd only serves TSP on the local Unix socket (1.5). R8 needs remote devices to reach the same TSP over mutual TLS 1.3 on TCP 7341 with pinned P-256 identities, discoverable as `_tether._tcp`, with every unpaired or mismatched identity dropped before the TSP server reads a byte (INV-3).

**Approach:** TetherTransport gains the spike's identity recipe (key in a `HostKeyStore`, cert minted in memory, `SecIdentityCreate`), base32 ids, a mutable pinned-peer set, a TLS listener (Bonjour) and a TLS client, all behind a byte-stream protocol that `UnixSocketConnection` also adopts. `TSPServer.startRemote(...)` feeds post-handshake TLS connections to the same `ConnectionActor`, now told whether it is local or remote (device id, `host.local_only`, Hello device-id check, 25 s dead-peer watchdog).

Plan checkpoint: pre-approved by the orchestrator (headless, 2026-12-01) for a plan consistent with AD-5, AD-6, AD-9, AD-14, AD-19, Q-2, `tsp-v1.md` and `spikes/mtls/README.md`. This plan follows them; approval recorded.

## Boundaries & Constraints

**Always:** TLS 1.3 min and max; `peer_authentication_required` on both sides; SPKI SHA-256 pin checked in the verify block (no `SecTrustEvaluate`), and re-checked on the server after `.ready` from the TLS metadata peer chain (fail closed); a `ConnectionActor` exists only for a `.ready`, re-verified connection; a device counts as authenticated only after Hello/Welcome; only the raw x963 private key is persisted, via `HostKeyStore`; tests use `InMemoryKeyStore` and never touch the login keychain; ephemeral ports in tests; `@unchecked Sendable` only in TetherTransport with a reason; boundary gate unchanged (TetherTransport deps stay `{TetherCore, X509}`; CryptoKit + transitive SwiftASN1 import, probed OK).

**Never:** pairing, `devices.json`, revoke-closes-live-connections, pairing-mode connections (story 1.9); tetherd boot/LaunchAgent wiring and `host.json` writing (1.6); `HostConnection` TLS dialling (E02); QUIC/WebSocket/SSH (AD-5); TLS session tickets (unproven that the verify block runs on resumption; deviation from AD-5, revisit in E02); watchdog on the Unix socket; editing gate scripts.

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected | Error Handling |
|---|---|---|---|
| Paired device | client pins host SPKI, host has client SPKI | TLS 1.3, Hello/Welcome, attach, output, Input/InputAck | none |
| Wrong host pin | client pins rogue SPKI | client connect fails; host never creates a connection | handshake error |
| Unknown client | host lacks client SPKI | client may reach `.ready`, first read fails, no Welcome; `openConnections()` empty | handshake rejected host-side |
| Revoked then reused | SPKI removed from set after a good session | next connection refused like unknown | same |
| Hello device_id ≠ SPKI id | | `Error(auth.unauthorized, fatal)`, close | fatal |
| `host.*` over TCP | e.g. `host.device_list` | `Error(host.local_only, ref: request_id, fatal: false)`; Ping→Pong still works | non-fatal |
| Garbage frame over TLS | | fatal `Error`, close | existing decoder path |
| Silent peer | no frame for the timeout | host closes | watchdog |
| Live peer | Ping every interval < timeout | stays open | none |

</intent-contract>

## Code Map

- `Packages/TetherCore/Sources/TetherTransport/UnixSocket.swift` -- `UnixSocketConnection` (read/write/close) adopts the new stream protocol; no behaviour change.
- `Packages/TetherCore/Sources/TetherTransport/TransportIdentity.swift` -- placeholder; replaced by the identity types (keep `TransportIdentityTests` meaningful).
- `Packages/TetherHost/Sources/TetherHost/Server/ConnectionActor.swift` -- `socket: UnixSocketConnection`, `deviceID = "local"`, `handle(_:)` default branch for host.*, `handleHello` -- generalise.
- `Packages/TetherHost/Sources/TetherHost/Server/TSPServer.swift` -- `accept`, `connections`, `broadcast`, `stop` -- add the remote listener beside the Unix one.
- `Packages/TetherHost/Sources/TetherHost/Storage/HostSettings.swift` -- add `tsp_port`.
- `Packages/TetherHost/Tests/TetherHostTests/AttachTestSupport.swift` -- `withServer`, reuse for remote tests.
- `spikes/mtls/Sources/SpikeMTLS/{Identity,main}.swift` -- reference recipe (cert extensions, x963 key, verify block, `.waiting` handling).
- `Packages/TetherCore/Sources/TetherCore/Protocol/{TetherError,MessageType,HostMessages,TSPMessage}.swift` -- `.hostOnly` = `host.local_only`, `isHostOnly`, `requestID`s; read-only.

## Tasks & Acceptance

**Execution:**
- [x] `Packages/TetherCore/Sources/TetherTransport/ByteStream.swift` -- `TSPByteStream` protocol (`read`, `write`, `close`); `UnixSocketConnection` conforms.
- [x] `Packages/TetherCore/Sources/TetherTransport/TLSIdentity.swift` -- `TLSIdentity` (key, cert DER minted in memory, SPKI hash, `id`, `secIdentity()`), `PeerID.base32` (RFC 4648 lowercase, unpadded, first 16 bytes), `SPKIPin.of(certificate:)`; `HostKeyStore` protocol, `KeychainKeyStore` (generic password, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), `InMemoryKeyStore`; `TLSIdentity.loadOrCreate(store:account:)`.
- [x] `Packages/TetherCore/Sources/TetherTransport/TLSTransport.swift` -- `PinnedPeers` (Mutex set), `MutualTLS.parameters`, `TLSConnection` (NWConnection stream, `peerPin`), `TLSListener` (port, loopback option, Bonjour service, yields only `.ready` + re-verified connections, handshake timeout), `TLSClient.connect`.
- [x] `Packages/TetherHost/Sources/TetherHost/Server/ConnectionActor.swift` -- stream protocol, `ConnectionKind` (`.local`, `.remote(deviceID)`), host.* → non-fatal `host.local_only` on remote, Hello device-id check on remote, watchdog + host Ping on remote.
- [x] `Packages/TetherHost/Sources/TetherHost/Server/TSPServer.swift` -- `RemoteListenerConfiguration`, `startRemote` returning the bound port, `stopRemote`, stop() also stops it.
- [x] `Packages/TetherHost/Sources/TetherHost/Storage/HostSettings.swift` + `docs/contracts/host-storage.md` §3 -- `tsp_port` (default 7341).
- [x] `docs/protocol/tsp-v1.md` §1 -- remote rules: device-id match, watchdog, no session tickets in v1.
- [x] Tests: `TetherTransportTests/TLSTransportTests.swift` (base32 vector, identity persistence via in-memory store, loopback handshake, wrong pin both ways, revoked-then-reused, Bonjour registration); `TetherHostTests/RemoteTSPTests.swift` (matrix above end to end).

**Acceptance Criteria:**
- Given a first start with an empty store, when the identity is created twice from the same store, then both have the same `host_id` (26 lowercase base32 chars) and only the store holds key bytes.
- Given a paired test identity, when it connects to the listener, then TLS 1.3 completes, Hello/Welcome round-trips and an attached session's output and InputAck arrive.
- Given an unknown, revoked, or wrong-host-pin client, when it connects, then the host never creates a connection and no Welcome arrives.
- Given a running remote listener with a service name, when registration completes, then `_tether._tcp` is registered with that name.

## Implementation Notes

- Deviation: the workflow mandates review subagents; the orchestrator forbids spawning. Review lenses run inline by the implementer.
- Deviation: AD-5 session tickets left off (see Never).
- Mutation checks (each test proved to fail against its bug): disabling both pin checks fails the unknown and revoked tests in TetherTransportTests; disabling the watchdog deadline fails `aSilentPeerIsClosedAndAPingingPeerStaysOpen`. The refused-client read is bounded (3 s), so an accepted rogue fails instead of hanging.
- `TransportIdentity` placeholder kept unchanged: `HostConnection.transportIdentity` still uses it (E02 replaces it).
- Host Welcome on TCP carries `host_id` = `TLSIdentity.id`; on the Unix socket it stays `TSPServerConfiguration.hostID` (1.6 sets it to the same id).
- The host also pings remote peers every 10 s (TSP Ping goes both ways), so a live client always has a frame to answer.
- Note for 1.6 recorded with `tickets.py note` (story 6): tetherd calls `TSPServer.startRemote(RemoteListenerConfiguration(identity: TLSIdentity.loadOrCreate(store: KeychainKeyStore(), account: KeychainKeyStore.hostAccount), pairedDevices:, port: settings.tspPort))`, sets `hostID` to the identity id, and verifies AC6/AC8 plus the keychain flavour.

## Plan Change Log

## Review Triage Log

### 2026-12-01 — Review pass
- Quick lens run inline by the implementer (the orchestrator forbids subagents), against the full diff since the baseline.
- verdicts: 6 findings — high 0, medium 2, low 1, false 1, maybe-false 0, out-of-scope 2
- findings:
  - `[medium]` `[defer]` KeychainKeyStore never runs in tests — cannot without touching the login keychain; deferred to 1.6 with the keychain-flavour decision.
  - `[medium]` `[defer]` AC6/AC8 need a running tetherd — deferred to 1.6; in-process Bonjour registration and browse pass.
  - `[low]` `[reject]` `TLSConnection.write` after close throws `.handshake("connection closed")`, a misleading case name — cosmetic, no caller distinguishes it.
  - `[false]` `[reject]` `TLSListener.stop()` uses `queue.sync` and could deadlock — only called from the TSPServer actor and tests, never on the listener queue.
  - `[reject]` Revoking a pin does not close the device's live connections — the story's Boundaries assign this to 1.9.
  - `[reject]` Local Welcome still says `host_id` `local` by default — tetherd configuration is 1.6; noted there.

## Design Notes

- Server-side `.ready` in TLS 1.3 happens after the client's Certificate/Finished, so yielding only `.ready` connections means a rejected client never reaches TSP. The post-ready metadata check covers revocation between handshake and ready.
- Remote watchdog: last-frame deadline, checked by a timer task; default timeout 25 s, host Ping every 10 s (both injectable). The Unix socket keeps no watchdog (HostConnection does not ping).
- Identity: certificate re-minted at each launch from the stored key; the pin is the SPKI, so it is stable (spike pitfall 4).

## Verification

**Commands:**
- `swift test --package-path Packages/TetherCore` -- all pass
- `swift test --package-path Packages/TetherHost` (twice) -- all pass both runs
- `swift test --package-path Packages/TetherClient`, `swift test --package-path Packages/TetherUI` -- pass
- `Scripts/check-boundaries.sh && Scripts/check-licenses.sh && Scripts/check-telemetry.sh && Scripts/tests/run-gate-tests.sh` -- OK
- `pgrep -fl xctest; ls /tmp/tth-*.sock` -- nothing left

## Auto Run Result

Status: done

- Summary: mutual-TLS 1.3 remote endpoint for TSP. TetherTransport: `TLSIdentity` (P-256 key in a `HostKeyStore`, cert minted in memory, `SecIdentityCreate`), `PeerID` base32 ids, `PinnedPeers`, `MutualTLS` options (TLS 1.3 only, peer auth required, SPKI pin in the verify block, tickets off), `TLSConnection`, `TLSClient`, `TLSListener` (Bonjour `_tether._tcp`, yields only ready and re-verified peers, handshake timeout). TetherHost: `ConnectionActor` over `TSPByteStream` with a `.local`/`.remote` kind (SPKI device id, Hello device-id check, non-fatal `host.local_only`, 25 s watchdog and 10 s host Ping), `TSPServer.startRemote`/`stopRemote`, `HostSettings.tsp_port`.
- Files: `Packages/TetherCore/Sources/TetherTransport/{ByteStream,TLSIdentity,TLSTransport}.swift` (new); `Packages/TetherCore/Tests/TetherTransportTests/TLSTransportTests.swift` (new); `Packages/TetherHost/Sources/TetherHost/Server/{ConnectionActor,TSPServer}.swift`, `Storage/HostSettings.swift`; `Packages/TetherHost/Tests/TetherHostTests/RemoteTSPTests.swift` (new); `docs/protocol/tsp-v1.md` §1; `docs/contracts/host-storage.md` §1 and §3.
- Verification: `swift test` TetherCore (68 + 19 tests), TetherHost twice (58 tests, both green), TetherClient (7), TetherUI (2); check-boundaries, check-licenses, check-telemetry OK; gate self-test 16/16; no leftover test processes or sockets.
- Review: 0 patches, 2 deferred (Keychain store untested; AC6/AC8 on a real tetherd, both story 1.6), 4 rejected (cosmetic error case name; `queue.sync` deadlock is false; revocation closing live connections is 1.9; local `host_id` is 1.6).

