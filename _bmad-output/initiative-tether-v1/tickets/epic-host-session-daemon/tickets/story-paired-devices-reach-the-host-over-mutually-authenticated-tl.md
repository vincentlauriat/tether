---
id: 8
type: story
title: "Paired devices reach the host over mutually authenticated TLS"
parent: epic-host-session-daemon
covers: [R8]
after: [2, 5, 6]
refined: true
hitl: false
risk: high
plan_checkpoint: true
---

# Paired devices reach the host over mutually authenticated TLS

## Description

tetherd listens on TCP 7341 with TLS 1.3 and pinned host and device identities chosen by the spike, advertises _tether._tcp over Bonjour, and serves the same TSP to an authenticated device.

This is the encrypted endpoint E02 connects to (INV-3). The identity mechanism is the one the spike (story 2) settled: a generated P-256 key and swift-certificates certificate rebuilt in memory as a `SecIdentity`. It builds on story 6's tetherd boot and `host.json`, and hands the pairing-mode connection hook to story 9.

## Requirements

1. **Host identity exists and stays local** (R8)
   **Given** a first host start
   **When** TetherTransport creates the host identity
   **Then** the raw P-256 private key is stored only in the Keychain (generic password), the identity is rebuilt in memory at launch with `SecIdentityCreate`, `host_id` is the lowercase base32 of the first 16 bytes of its SPKI SHA-256, and no key material is written to any file.

2. **Paired device connects** (R8)
   **Given** a test device identity recorded as paired
   **When** it connects to port 7341 and both sides verify each other's pinned identity
   **Then** the TLS 1.3 handshake completes and the device completes `Hello`/`Welcome` and attaches to a session as in story 5.

3. **Anyone else is dropped first** (R8)
   **Given** a client with an unknown identity, or one presenting the wrong host pin
   **When** it connects
   **Then** the connection closes during the handshake and the TSP server never reads a byte from it (story 9 adds the one exception: a pairing-mode connection while a live code exists).

4. **Authenticated only after Welcome** (R8)
   **Given** a client whose certificate the host rejects
   **When** the client's connection reaches `.ready` (TLS 1.3 finishes client-side before the host verifies)
   **Then** the host has rejected it, the client fails on its first read, and no device is treated as authenticated until `Hello`/`Welcome` has completed.

5. **Local-only control stays local** (R8)
   **Given** an authenticated TCP device
   **When** it sends a `host.*` message
   **Then** it receives a typed error and nothing changes.

6. **Discoverable on the LAN** (R8)
   **Given** a running host
   **When** `dns-sd -B _tether._tcp` runs on the same network
   **Then** the host is listed; the port is 7341 unless `host.json` overrides it.

7. **Liveness** (R8)
   **Given** an authenticated connection whose peer stops answering
   **When** 25 s pass without a frame
   **Then** the host closes it; a live peer's `Ping` every 10 s keeps it open.

8. **Only allowed destinations** (R8)
   **Given** tetherd running for 60 s with one peer attached
   **When** `lsof -nP -i -a -p $(pgrep tetherd)` runs
   **Then** it lists only the 7341 listener, the accepted peer connections and the loopback hook port if present, and no outbound connection (AD-19, OKR-5).

## Boundaries

- Pairing itself (QR, proof, storing a new device, revoke) is story 9; tests here seed the paired list directly.
- No QUIC, WebSocket or SSH (AD-5).

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/epic-host-session-daemon.md, section Requirements (R8)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-5, AD-6, AD-9, AD-19, Consistency conventions)
- spike — _bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/tickets/spike-can-a-generated-key-and-certificate-serve-as-a-mutual-tls-id.md
- spike — spikes/mtls/README.md, sections Recipe, Pitfalls observed
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md, section Owner resolutions (Q-2)

## Notes

- Verify commands: `swift test --package-path Packages/TetherCore` (loopback handshake, wrong-pin rejection) and `swift test --package-path Packages/TetherHost`; `dns-sd -B _tether._tcp` on the Mac.
- Risk high: a hole here breaks INV-3. Extra check: a test that a revoked-then-reused identity is refused.
