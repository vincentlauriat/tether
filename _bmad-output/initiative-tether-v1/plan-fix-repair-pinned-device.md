---
title: 'Re-pair a device the host already pins'
type: bugfix
ticket: ''
created: '2026-12-08'
status: built
baseline_revision: '4c0db519b729ec48a11c7802d5047dcccbb75471'
route: oneshot
route_source: auto
risk: medium
review: quick
review_source: pinned
lenses_ran: [quick]
review_loop_iteration: 0
context:
  - '{project-root}/docs/protocol/pairing-v1.md'
---

<frozen-after-approval reason="human-owned intent — do not modify unless human renegotiates">

## Intent

**Problem:** When the iPhone has forgotten a host that still pins the iPhone's certificate, scanning a fresh QR fails: the TLS handshake admits the device as a *paired* (normal) connection, whose first frame must be `Hello`, so its `PairComplete` gets `Error(auth.unauthorized, "Hello must be the first frame")` and iOS shows a generic error (seen on a real device 2026-12-07).

**Approach:** On a paired connection, a `PairComplete` sent as the first frame (before `Hello`) is a re-pair: the host handles it exactly like a pairing connection (same live code, same proof, same refusals, `PairAccepted` then close), updating the device name and keeping its push registration. `PairComplete` after `Hello` stays `auth.unauthorized`. Success signal: an iPhone that forgot a host pairs again from a new QR, and `tetherd devices` shows one entry with the new name.

</frozen-after-approval>

## Implementation Notes

Oneshot: about 40 lines across the connection actor, the pairing store, the contract and one test.

- `ConnectionKind.remote` gains the device pin so the connection actor can check the proof for the pinned SPKI.
- `PairingStore.complete` keeps the previous record's push registration when the SPKI is already paired.

- Test proven against the bug: with the new branch disabled it fails with exactly the device's error ("Hello must be the first frame").
- Mac TetherHost 256/256, Linux (azuredev) 207/207.

## Review Triage Log

Quick review, 8 findings:
- medium, patched: `tsp-v1.md` §1 and message table still said `PairComplete` is refused on any non-pairing connection.
- low, patched: `pairing-v1.md` §1 step 4 and the §3 "any other first frame" line did not mention the re-pair path.
- medium, patched: `pairing-v1.md` §6 detected a pairing only by a new device id; a re-pair keeps the id (the code already keys on id + `paired_at`, now the contract says so).
- false: "the host may send Ping before PairAccepted" — `pingLoop` enqueues pings only when `helloDone`, never true on a re-pair.
- low, patched: test now also checks `host.device_list` (what `tetherd devices` shows).
- low, patched: `CHANGES.md` entry.
- false: "Verification not recorded" — both suites ran (above).
- low, rejected: ARCHITECTURE docs — a protocol detail, covered by the protocol contracts.

## Verification

**Commands:**
- `cd Packages/TetherHost && swift test --filter "Pairing|RemoteTSP"` -- expected: all pass, including the new re-pair test
- `cd Packages/TetherHost && swift test` -- expected: full Mac suite green
- Linux: rsync to `vincent@azuredev:tether/`, `swift test` in `Packages/TetherHost` -- expected: all pass
