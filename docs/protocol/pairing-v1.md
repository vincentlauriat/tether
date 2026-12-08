# Pairing v1 — QR code, pairing connection, proof and revocation

Status: canonical (spine contract index, "Pairing URI and proof", owners E01 host side, E02 device side).
Governing decisions: arch spine AD-9, AD-13, AD-14, INV-3, INV-7, INV-8; transport rules in `tsp-v1.md` §1.
Implemented by `Packages/TetherCore/Sources/TetherCore/Pairing/` (URI codec, proof),
`Packages/TetherCore/Sources/TetherTransport/TLSTransport.swift` (pairing admission) and
`Packages/TetherHost/Sources/TetherHost/Pairing/` (`PairingStore`, `HostAddresses`).

When this document and the code disagree, that is a bug in one of them.

## 1. Overview

1. The owner opens Settings → Devices → Pair a Device (or Pair Device in the menu bar). The Mac UI sends
   `host.pairing_issue` on the local socket; the host makes a one-time code and answers the URI of §2.
2. The Mac shows the URI as a QR code with a 5-minute countdown. On expiry it issues a new code (the old one dies);
   Esc or Cancel sends `host.pairing_cancel`, which kills the code at once.
3. The device scans the QR, connects over mutual TLS 1.3 to one of `addrs` on `port`, pins `spki`, and presents
   its own certificate (§3).
4. It sends `PairComplete` with the proof of §4. The host verifies it, records the device in `devices.json`, pins
   its SPKI, answers `PairAccepted` and closes the connection. A device the host already pins takes the same steps on
   a normal connection (re-pair, §3).
5. The device reconnects as a paired device (`Hello`/`Welcome`, `tsp-v1.md` §1).

A device that cannot scan pastes the same URI instead (the Mac panel's "Copy Pairing Link"); nothing in the protocol
changes. Out of v1 (initiative Source conflict AD-9 vs EXPERIENCE.md UJ-4, UXQ-3): the 6-digit verification code on both
screens, the Mac "Allow {device}?" prompt and manual code entry. Adding them later is additive (a new message after
`PairComplete`); the URI and the proof below stay unchanged.

## 2. The URI

```text
tether://pair?v=1&host=<host_id>&spki=<b64u>&addrs=<a,b,…>&port=<p>&otp=<b64u>&exp=<unix s>[&name=<text>]
```

| Field | Type | Rule |
|---|---|---|
| `v` | int | `1`. Any other value: refuse the code (`unsupportedVersion`) |
| `host` | devid | `host_id`: lowercase base32 (RFC 4648, unpadded) of the first 16 bytes of `spki`, 26 characters. The device checks it matches `spki` |
| `spki` | b64u | SHA-256 of the host certificate's DER SubjectPublicKeyInfo, 32 bytes: the pin |
| `addrs` | list | Comma-separated host addresses in dialling order: LAN IPv4, LAN IPv6 (stable global unicast; temporary, deprecated and CLAT46 addresses are left out), then Tailscale IPv4 (100.64.0.0/10) and IPv6 (fd7a:115c:a1e0::/48); the 464XLAT block 192.0.0.0/24 is never listed. At most 6, two of them kept for Tailscale. Each element percent-encoded, no brackets. At least one. `Welcome.host_addrs` (`tsp-v1.md` §6) keeps them current after pairing. A loopback-only host (`tetherd --loopback-only`, tests and smoke runs) advertises `127.0.0.1` alone, the only address its listener serves |
| `port` | u16 | TCP port of the mutual-TLS listener (`host.json` `tsp_port`, 7341 by default), not 0 |
| `otp` | b64u | The one-time code: 16 random bytes (system CSPRNG) |
| `exp` | int | Expiry, Unix **seconds**: issue time + 300. (`host.pairing_issued.expires_at` carries the same instant in ms) |
| `name` | text | **Optional**, written last. The host's display name (the Mac's computer name), shown in "Paired with {name}" and in the device's host list. The reader drops control characters, trims, keeps at most 64 characters and treats an empty value as absent; without it the device names the host "Mac". It is display-only: it is not part of the proof and never refuses a code. A device that predates it ignores it (unknown parameter); `Welcome.host_name` (`tsp-v1.md` §6) keeps it current after a rename |

- The host writes the parameters in this order; a reader accepts any order, ignores unknown parameters and keeps the
  first value of a repeated one.
- Values are percent-encoded except RFC 3986 unreserved characters (base64url and dotted IPv4 need none).
- The URI carries the secret. It is rendered as a QR code (black on white, quiet zone ≥ 4 modules, DESIGN.md) and is
  never logged, written to a file, or put in an error message, on either side (AC7). `PairingInvitation.description`
  redacts `otp`.

## 3. The pairing connection

- **Admission.** While a code is live and unexpired, the host's TLS verify block also accepts a certificate whose SPKI
  is not paired. The check runs again once the handshake completes; the connection is then tagged *pairing*. With no
  live code an unknown certificate is dropped during the handshake, exactly as in `tsp-v1.md` §1. A paired SPKI is
  always a normal connection, even while a code is live.
- **Device side.** TLS 1.3 only, the device's own self-signed P-256 certificate, the host SPKI from the QR pinned in
  `sec_protocol_options_set_verify_block`. As for any TLS 1.3 client, `.ready` does not mean the host accepted the
  certificate: wait for the answer.
- **One frame.** The device sends no `Hello`. Its first and only frame is `PairComplete`:
  `{device_name string R, nonce b64u R, proof b64u R}`. `device_name` is shown in Settings → Devices; the host trims
  it, drops control characters and keeps at most 64 characters (`Device` when empty).
- **Answer.** `PairAccepted{host_id, device_id, paired_at (ms)}` on success, `Error(pair.failed, fatal)` otherwise;
  then the host closes. Any other first frame on a pairing connection gets `Error(auth.unauthorized, fatal)`. A pairing connection that sends
  nothing is closed after 25 s (the liveness timeout).
- **Re-pair.** A paired device that forgot the host (app reinstalled, host removed on the device) is admitted as a
  normal connection. If its first frame is `PairComplete` instead of `Hello`, the host handles it exactly as on a
  pairing connection: same live code, proof, refusals and answer, then close. On success the device keeps its
  `device_id` and push registration; its name and `paired_at` are updated.
- `PairComplete` on a normal connection after `Hello` is `Error(auth.unauthorized, fatal)`.

## 4. The proof

```text
proof = HMAC-SHA256(key = otp, message = "tether-pair-v1" ‖ host_spki ‖ device_spki ‖ nonce)
```

| Part | Bytes | Value |
|---|---|---|
| label | 14 | ASCII `tether-pair-v1` |
| `host_spki` | 32 | SHA-256 of the host certificate SPKI (the QR's `spki`) |
| `device_spki` | 32 | SHA-256 of the device certificate SPKI. The host takes it from the certificate the TLS handshake verified, never from the payload |
| `nonce` | 16 | Random, chosen by the device for this attempt, sent in `PairComplete.nonce` |

- `‖` is plain concatenation; every part has a fixed length. The host refuses a nonce of any other length.
- `proof` is the 32-byte tag, sent unpadded base64url. The host compares it in constant time
  (`HMAC.isValidAuthenticationCode`).
- Binding both SPKIs means a proof computed for another host, or relayed by a machine in the middle with its own
  certificate, verifies nowhere else (AD-9; no TLS exporter needed).

Test vector (`PairingProofTests`): `otp` = bytes 0x00…0x0F, `host_spki` = 32 × 0x11, `device_spki` = 32 × 0x22,
`nonce` = 16 × 0x33; the proof is `HMAC-SHA256` of the 94-byte message under that key.

## 5. Code lifecycle and refusals

- At most one code is live. `host.pairing_issue` replaces any live code; `host.pairing_cancel` deletes it.
- A code lives 300 s from issue.
- **A code pairs one device and survives four failed attempts.** The first `PairComplete` whose proof verifies
  consumes the code (one QR pairs one device); a second device admitted under the same code gets `pair.failed`.
  A proof that does not verify is refused and counted; the fifth failed attempt consumes the code. The code is 128
  random bits, so five tries give no useful online guessing, and a stray attempt (a stale or mistyped QR) does not
  force the owner to issue a new code. Each pairing connection still carries exactly one `PairComplete`.
- Refusals, all `Error(pair.failed, fatal)` with the message naming the case (never the code), and `devices.json`
  left unchanged:

| Case | Swift (`PairingError`) | Message |
|---|---|---|
| No code (none issued, cancelled) | `noLiveCode` | `no pairing code is live` |
| Code older than 300 s when `PairComplete` arrives | `expired` | `the pairing code expired` |
| Code already consumed (a device paired, or the fifth failed attempt) | `alreadyUsed` | `the pairing code was already used` |
| Proof does not verify (wrong code, tampered, other host, other device, bad nonce) | `invalidProof` | `the pairing proof did not verify` |
| `devices.json` could not be written | `storage` | `the host could not record the device` |

- **Order on success:** consume the code, verify the proof, write `devices.json` atomically, pin the SPKI, answer.
  A failed write pins nothing.

## 6. Mac UI control (`host.*`, local socket only)

| Request | Answer | Effect |
|---|---|---|
| `host.pairing_issue{request_id}` | `host.pairing_issued{request_id, uri, expires_at (ms)}` | New code (replaces any live one) |
| `host.pairing_cancel{request_id}` | `host.ok` | Live code deleted at once |
| `host.device_list{request_id}` | `host.devices{request_id, devices: [PairedDeviceInfo]}` | — |
| `host.device_revoke{request_id, device_id}` | `host.ok` | §7; `host.ok` also when no such device is paired |

Without a running remote endpoint with pairing, these four answer `Error(internal, fatal)`.

While the pairing panel is open the Mac app sends `host.device_list` once a second. A device id that was not listed when
the panel opened, or a listed one whose `paired_at` changed (a re-pair, §3), means the code was used: the panel says who paired, with the way to remove it. Codes live only while
the panel is open (closing it sends `host.pairing_cancel`), so every pairing is seen this way.

## 7. Revocation

`host.device_revoke` (Settings → Devices → Remove):

1. unpins the SPKI, so the device's next handshake fails;
2. deletes its record from `devices.json` (atomic write);
3. closes every live connection of that device at once. A connection that completed its handshake just before the
   unpin is re-checked when the server accepts it, so it cannot slip in after the sweep.

The device learns it was removed when its reconnect fails in the handshake (EXPERIENCE.md, "Device revoked").
