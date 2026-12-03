---
title: "Tether v1 — Architecture Spine"
template: arch-spine
version: 1.0.0
status: draft
created: 2026-12-01
updated: 2026-12-01
sources:
  - ../initiative-tether-v1.md
  - ../inputs/product-brief.md
  - ../inputs/tech-research.md
  - ../prd-tether-v1/prd-tether-v1.md
---

# Tether v1 — Architecture Spine

Written headless by Winston (architect) on 2026-12-01. Every call is recorded with its rationale so the owner can confirm or overturn it. Decisions marked `[ADOPTED]` were settled by the owner before this run.

## Table of Contents

- [Context and inherited invariants](#context-and-inherited-invariants): OKR bounds, INV-1..INV-8, what is already settled
- [Coupling radar](#coupling-radar): cross-epic signals from the PRD's saved notes
- [Design paradigm and boundaries](#design-paradigm-and-boundaries): processes, packages, dependency direction, ownership
- [AI and probabilistic boundaries](#ai-and-probabilistic-boundaries): agents are opaque children; humans gate side effects
- [Invariants and decisions](#invariants-and-decisions): AD-1..AD-20, incl. the TSP wire protocol (AD-6)
- [Consistency conventions](#consistency-conventions): IDs, time, errors, logging, config, naming
- [Stack](#stack): verified versions
- [Structural seed and operations](#structural-seed-and-operations): repo layout, build, test, deploy, power, telemetry, ERD
- [Contract index](#contract-index): where the cross-epic contracts will live
- [Capability map](#capability-map): E01..E04 to modules and ADs
- [Answers to PRD open questions](#answers-to-prd-open-questions): OQ-1..OQ-9
- [Explicitly deferred decisions](#explicitly-deferred-decisions): what waits for `arch-epic`
- [Open questions](#open-questions): the OKR-1 amendment and other items for the owner
- [Assumptions](#assumptions)

## Context and inherited invariants

**Driving documents:** the [initiative ticket](../initiative-tether-v1.md), the [PRD](../prd-tether-v1/prd-tether-v1.md), the [product brief](../inputs/product-brief.md) and the [technical research](../inputs/tech-research.md). No parent `arch-enterprise` exists, so no ADs are inherited. The project is greenfield: there is no code yet, so no live conventions need ratifying.

**Numeric bounds every AD must clear** (from the PRD's [OKRs](../prd-tether-v1/prd-tether-v1.md#okrs)):

| OKR | Passable | Good | ADs that carry it |
|---|---|---|---|
| Session survival (OKR-1) | 95% of sessions survive the torture run | 100% | AD-4, AD-7, AD-17 (**conflict, see AD-4**) |
| Resume time (OKR-2) | ≤ 3 s LAN, ≤ 5 s Tailscale (p90) | ≤ 1 s LAN, ≤ 2 s Tailscale | AD-5, AD-7, AD-13 |
| Approval round-trip (OKR-3) | p90 ≤ 10 s, think-time excluded | p90 ≤ 4 s | AD-10, AD-11 |
| Notification reliability (OKR-4) | 95% | 99% | AD-11 |
| Zero third-party traffic (OKR-5) | 0 destinations | 0 | AD-5, AD-11, AD-19 |
| Time to spot (OKR-6) | ≤ 5 s | ≤ 2 s | AD-12 (state model); UI is in the UX spine |
| Status freshness (OKR-7) | ≤ 3 s | ≤ 1 s | AD-6 (priority lane), AD-12 |
| Counter-metrics | no "High" host energy when idle; < 2%/day iPhone battery; 0 mistaken approvals | | AD-13, AD-17, AD-11 |

**Binary invariants:** no multiplexer dependency (INV-1), no third-party server (INV-2), end-to-end encryption between paired devices only (INV-3), open source (INV-4), no paywall (INV-5), App-Store-compatible dependencies (INV-6), approval integrity (INV-7), local secrets stay local (INV-8).

**Settled by the owner before this run:**
- MIT licence, which closes the licence question under open source (INV-4).
- Swift 6.4 with strict concurrency. SwiftUI, with AppKit/UIKit where needed. Xcode 27.1 and XcodeGen.
- Local SwiftPM packages.
- SwiftTerm, pinned exactly, behind `TerminalSurface`.
- A custom resumable protocol over TCP + TLS 1.3. No mosh, no QUIC.
- Mutual TLS with pinned self-signed certificates and QR pairing.
- APNs direct, with the `.p8` key in the macOS Keychain.
- The `PermissionRequest` http hook on loopback.
- Merge-only installers.

**Shared nouns** (Host, Device, Pairing, Session, Agent, Agent event, Approval, Push token) are used exactly as the PRD's [shared nouns table](../prd-tether-v1/prd-tether-v1.md#shared-nouns-and-seams) defines them.

## Coupling radar

Swept every "Saved for this epic" note in the PRD's [epic map](../prd-tether-v1/prd-tether-v1.md#epic-map), plus the risk list.

| Signal (source) | Cross-cutting concern | Settled by |
|---|---|---|
| "Survives sleep and network change" (E01) | Resume protocol shared by host (E01) and client (E02); host power policy | AD-6, AD-7, AD-17 |
| The Mac app attaches to its own local sessions (E01, D-3) | The Mac client must not invent a second protocol | AD-3 |
| Hardware keys, gestures, OSC 52, CJK (E02) | The terminal adapter is shared by the iOS and Mac clients | AD-15 |
| Face ID gating for keys (E02) | Keychain access-control policy shared by pairing (E01/E02) and approvals (E03) | AD-9, AD-11 |
| Moshi covers 20+ agents; Tether starts with Claude Code (E03) | Per-agent adapters behind one normalized Agent event | AD-10, AD-12 |
| Worktrees, tasks and diffs are not in v1 (E04) | The cockpit state model must leave room for E14 without schema churn | AD-12, deferred D-6 |
| A sleeping Mac is unreachable (risk) | Host power assertion versus the energy counter-metric | AD-17 |
| Agent hook APIs change (risk) | Adapters isolated per agent | AD-10 |

## Design paradigm and boundaries

**Paradigm.** A local-first client/host system. There is no server tier.

The single source of truth for sessions, agent state and approvals is one long-lived per-user daemon, `tetherd`. Every UI, including the Mac app's own UI, is a client of `tetherd` speaking one protocol, TSP (the Tether Session Protocol).

Inside each process the code is layered:
- pure domain and protocol code (no I/O);
- I/O adapters (PTY, Network.framework, Keychain, APNs, HTTP);
- SwiftUI presentation.

Concurrency uses Swift actors (AD-14).

```mermaid
flowchart TB
    subgraph Mac["Mac (one user)"]
        MacApp["Tether.app (macOS UI, client)"]
        D["tetherd (LaunchAgent, SMAppService)"]
        CC["Claude Code / Codex / shell in PTYs"]
        MacApp -- "TSP over Unix socket (0600, same uid)" --> D
        D -- "forkpty + execve" --> CC
        CC -- "command hooks: curl over the hook socket (0600, same uid)" --> D
    end
    iOS["Tether iOS / iPadOS (client)"] -- "TSP over TCP + mutual TLS 1.3 (LAN / Tailscale)" --> D
    D -- "HTTP/2 + ES256 JWT (content-free alert)" --> APNs["Apple APNs"]
    APNs --> iOS
```

*Runtime topology: one daemon owns all state, and every UI is a TSP client.*

**Module boundaries and dependency direction.** Arrows point at dependencies. The only third-party packages are SwiftTerm (UI and host screen model), swift-certificates (identity minting) and swift-nio (the loopback hook listener only).

```mermaid
flowchart LR
    MacApp["App: TetherMac"] --> TetherUI
    MacApp --> TetherClient
    iOSApp["App: TetheriOS"] --> TetherUI
    iOSApp --> TetherClient
    NSE["Ext: TetherNotificationService (later)"] --> TetherCore
    Daemon["Exec: tetherd"] --> TetherHost
    TetherUI --> TetherClient
    TetherUI --> TetherCore
    TetherUI --> SwiftTerm[(SwiftTerm)]
    TetherClient --> TetherTransport
    TetherHost --> TetherTransport
    TetherHost --> SwiftTerm
    TetherHost --> NIO[(swift-nio)]
    TetherTransport --> TetherCore
    TetherTransport --> Certs[(swift-certificates)]
```

*Package dependency direction. `TetherCore` depends on nothing but Foundation and CryptoKit.*

| Package / target | Platforms | Owns | Must not |
|---|---|---|---|
| `TetherCore` (package `TetherCore`) | iOS, macOS | Domain models (shared nouns), IDs, TSP frame codec and message types, sequence and ring-buffer math, the approval state machine, pairing-URI codec, the crypto helpers (SPKI hash, HMAC, JWT signing) | Import Network, UIKit, AppKit, SwiftUI or SwiftTerm, or do any I/O |
| `TetherTransport` (package `TetherCore`, second target) | iOS, macOS | Network.framework framed connection, mutual-TLS options with SPKI pinning, identity minting and loading, Bonjour advertise and browse, Unix-socket transport | Know about sessions or UI |
| `TetherHost` | macOS | PTY spawn (forkpty→execve), `SessionActor`, ring buffer and disk journal, headless `ScreenModel`, the TSP server, `ApprovalBroker`, hook HTTP listener, `PushService` (APNs), pairing store, settings installers, power assertion | Import SwiftUI; be linked into the iOS app |
| `TetherClient` | iOS, macOS | `HostConnection` (connect, Hello, resume, reconnect with backoff), per-session client state, pairing client, client-side cache | Import SwiftUI or SwiftTerm |
| `TetherUI` | iOS, macOS | The `TerminalSurface` protocol and its SwiftTerm adapter, the cockpit list, session and approval views shared by both apps | Import TetherHost |
| `TetherMac` (app) | macOS 27 | App shell, menu bar, daemon registration (SMAppService), local terminal windows, pairing QR, APNs key import | Own any session state (the daemon does) |
| `tetherd` (exec, inside `Tether.app/Contents/MacOS/`) | macOS 27 | `main` only: boots `TetherHost` | Contain logic beyond wiring |
| `TetheriOS` (app) | iOS 27 | App shell, QR scanner, notification handling, push-token registration | — |
| `TetherNotificationService` (later) | iOS 27 | Decrypt E2E push payloads (D-2) | — |

**Core entity ownership.** The Host owns Session, Agent, Agent event, Approval, the paired-device list and Push tokens. A Device owns only its own identity and its cache of host pins. Clients never derive Agent state themselves (AD-12).

**Auth backbone.**
- Remote: mutual TLS with pinned SPKIs (AD-9).
- Local Mac UI: Unix-socket peer uid check (AD-3).
- Hooks: a Unix socket in the 0700 data dir (0600, peer uid checked), no TCP port, plus a per-install bearer token (AD-10).

**Telemetry hooks for the OKRs** are local only (INV-2). `os_signpost` intervals are recorded at:
- `hook.in` and `decision.out` (OKR-3);
- `resume.start` and `first.frame` (OKR-2);
- `state.change` and `state.shown` (OKR-7).

Both sides also append to a local `metrics.jsonl`. Soak scripts read those files. Nothing is uploaded.

## AI and probabilistic boundaries

Tether calls no model itself. The coding agents are probabilistic, but to Tether they are opaque child processes in PTYs. The boundary is therefore one-way:

- **Deterministic code decides every side effect Tether controls.**
  - Approvals are decided only by an authenticated human answer, or not at all.
  - Tether never parses agent output to infer a decision.
  - Tether never auto-approves, including on timeout (INV-7).
  - Tether never forwards a decision it has not received from a paired device.
- **Prompt-injection surface.**
  - An agent can put attacker-controlled text into `tool_input`, and that text is displayed on the phone.
  - The text is rendered as inert text: no markdown links, no URL auto-open, no deep links.
  - The approval view shows the session name and cwd, which come from the host, beside the agent-supplied text. The owner can then tell which session is asking.
- **Fallback when Tether is down or unsure:** "no decision". Claude Code then shows its normal local prompt (AD-10).
- **No eval gates or spend caps:** Tether spends nothing on models.

## Invariants and decisions

### AD-1 — Monorepo with XcodeGen and local SwiftPM packages [ADOPTED]
- **Binds:** all
- **Prevents:**
  - a hand-edited `.xcodeproj` drifting from the package graph;
  - logic stranded in app targets where `swift test` cannot reach it.
- **Rule:**
  - One repository.
  - `project.yml` (XcodeGen) generates `Tether.xcodeproj`, and the generated project is git-ignored.
  - All logic lives in the local packages under `Packages/` (see Design paradigm).
  - App targets hold only composition, entitlements, Info.plist and app-lifecycle code.
- **Why:** most logic becomes testable with `swift test` in seconds, and there are no merge conflicts on the project file.

### AD-2 — Swift 6.4 language mode, strict concurrency everywhere [ADOPTED]
- **Binds:** all
- **Prevents:** one package compiling in Swift 5 mode and leaking `@unchecked Sendable` across a boundary.
- **Rule:**
  - Every package and target uses `swift-tools-version: 6.2` or later and Swift 6 language mode with complete concurrency checking. Warnings are errors in CI.
  - `@unchecked Sendable` and `nonisolated(unsafe)` are allowed only in `TetherHost/PTY` and `TetherTransport`, each with a comment saying why.

### AD-3 — One daemon owns all state; the Mac UI is a TSP client over a Unix socket
- **Binds:** E01, E04
- **Prevents:**
  - the Mac app and the daemon both holding session state;
  - a second, Mac-only protocol diverging from the one the iOS client uses.
- **Rule:**
  - `tetherd` is the only process that spawns PTYs, holds approvals or talks to APNs.
  - The Mac UI connects to `~/Library/Application Support/Tether/tetherd.sock` (mode 0600) and speaks the same TSP (AD-6) without TLS.
  - The daemon accepts a Unix-socket peer only if `getpeereid` returns its own uid. That peer is treated as the implicit, always-paired local Device `local`.
  - Control-only operations go over the same socket as TSP control messages in a `host.*` namespace: register the APNs key, show the pairing QR, revoke a device. They are rejected on TCP connections.
- **Why:** XPC was the alternative. It would force a second message model and is harder to test with `swift test`. One protocol means the Mac client exercises the iOS code path every day.

### AD-4 — v1 PTYs do not survive a daemon restart [ADOPTED]
- **Binds:** E01, E02, E04
- **Prevents:** half-built holder-process or fd-passing machinery in v1, and clients assuming a session can come back after the host restarts.
- **Rule:**
  - What sessions survive in v1:
    - Sessions survive client disconnect, client kill, Mac sleep/wake and network change, because the daemon keeps running.
    - The daemon is a `KeepAlive` LaunchAgent.
  - What happens on a daemon restart:
    - On restart or crash, the children die with the daemon: the PTY master closes and the shell gets SIGHUP.
    - On the next start, `tetherd` lists the previous sessions as `exited(reason: hostRestarted)`, with their journaled scrollback still readable (AD-13).
  - App updates and the daemon:
    - App updates must not restart the daemon while any session is `running`.
    - The Mac app re-registers the agent (SMAppService unregister→register) only when there are zero running sessions, or after the user confirms "Restart host: N sessions will end".
    - Until then the old daemon keeps serving the new app through TSP version negotiation (AD-6).
- **Why:**
  - A per-session `tether-pty-holder` with `SCM_RIGHTS` fd passing would also cover restarts. It roughly doubles E01's riskiest code (a privilege-free helper lifecycle, fd passing, re-attach races).
  - The deferral is acceptable because the daemon has almost no reasons to restart once updates are gated.
  - The holder is later hardening (deferred D-1).
- **Conflict (flagged):**
  - OKR-1's torture run includes "host daemon restarted ×3". Under this AD each restart ends every session, so that run cannot reach 95% as written.
  - Proposed amendment for the PM/owner (open question Q-1):
    - Remove daemon restarts from the v1 survival measure.
    - Add a separate binary check: "a daemon restart ends sessions cleanly, keeps 100% of journaled scrollback, and clients show *host restarted*".
    - Move restart survival to OKR-1 Excellent, together with app-update survival.
  - OKR-1 is otherwise unaffected: sleep, network change and client kill are all covered.

### AD-5 — Transport: one TCP + TLS 1.3 connection per Device↔Host, Bonjour plus known addresses [ADOPTED in substance]
- **Binds:** E01, E02
- **Prevents:** per-session sockets, a WebSocket or SSH layer, QUIC, or any relay.
- **Rule:**
  - Listener and discovery:
    - `tetherd` listens with `NWListener` on TCP port **7341**, configurable [ASSUMPTION: free port chosen arbitrarily], on all interfaces.
    - It advertises `_tether._tcp` over Bonjour.
    - A connection that fails mutual TLS (AD-9) is dropped before any TSP byte is read.
  - One connection carries every session the Device attaches to.
  - The client stores every known host address (LAN IP, `100.x` Tailscale IP, MagicDNS name, Bonjour name). On connect it races them happy-eyeballs style: it starts the next one 250 ms after the previous, and the first TLS handshake to complete wins.
  - TLS 1.3 only. Session tickets are enabled for faster resumption.
  - Liveness: `Ping` every 10 s and a dead-peer timeout of 25 s. `NWPathMonitor` and `betterPathUpdateHandler` trigger an immediate reconnect.
  - Reconnect backoff is 0.1 s doubling to a 5 s cap with ±20% jitter while the app is in the foreground. A backgrounded iOS client does not reconnect.
- **Why:** this meets OKR-2. A resume after a network change costs one RTT, the TLS handshake and one `Hello`. That is well under 1 s on LAN and about 1–2 s over Tailscale, inside Good. QUIC is excluded by the research: the iOS 26 path-migration crash and Apple DTS advice.

### AD-6 — TSP v1 wire protocol: framing, message catalogue, versioning
- **Binds:** E01, E02, E03, E04
- **Prevents:** host and client encoding frames, versions or priorities differently.
- **Rule (framing):**
  - Every frame is `length: u32 BE | type: u16 BE | payload`. `length` counts the type and the payload and is capped at 1 MiB; a larger frame closes the connection with `Error(frameTooLarge)`.
  - Data frames (`Output`, `Input`, `Replay`, `SnapshotChunk`) use a fixed binary header `sessionID: 16 bytes (UUID) | seq: u64 BE`, followed by raw bytes, at most 64 KiB per frame.
  - Control frames carry UTF-8 JSON (Codable, `snake_case` keys).
- **Rule (versioning):**
  - The first frame from the client is `Hello{proto_min, proto_max, device_id, app_version, resume: [{session_id, out_ack, in_next}], ev_ack}`.
  - The host answers `Welcome{proto, host_id, host_version, sessions[], ev_seq}`, choosing the highest common major version. With no common major it sends `Error(incompatible)` and closes.
  - Within a major version:
    - Receivers ignore unknown message types and unknown JSON keys (must-ignore).
    - New fields are optional.
    - Message type numbers are never reused.
  - Breaking changes bump the major version, and the host supports N and N−1.
- **Rule (priority):**
  - Each connection's send queue has three lanes, drained in strict order:
    1. control and approvals (`Approval*`, `Event`, `Error`, `Pong`, `Welcome`);
    2. `Input`/`InputAck`;
    3. bulk (`Output`, `Replay`, `SnapshotChunk`).
  - Bulk is chunked to 64 KiB so a replay never delays an approval by more than one chunk. This keeps OKR-7 and OKR-3 inside Good.
- **Message catalogue (v1):**

| Type | Dir | Purpose |
|---|---|---|
| `Hello` / `Welcome` | C→H / H→C | Version negotiation, identity echo, per-session resume cursors, event cursor |
| `Error` | both | Typed error envelope (see Consistency conventions); fatal errors close the connection |
| `Ping` / `Pong` | both | Liveness, RTT sample |
| `SessionList` / `SessionUpdate` | H→C | Full list on welcome, then deltas (state, title, cwd, agent state, size owner) |
| `SessionCreate` / `SessionCreated` | C→H / H→C | Launch a command (agent kind, argv via login shell, cwd), local client only in v1 [ASSUMPTION] |
| `SessionKill` | C→H | Send SIGHUP and then SIGKILL after 5 s |
| `Attach` / `Detach` | C→H | Start or stop streaming a session from `out_seq`, with `in_next` |
| `Replay` | H→C | Missed bytes from the ring buffer, chunked, then live `Output` |
| `SnapshotBegin` / `SnapshotChunk` / `SnapshotEnd` | H→C | VT repaint stream when `out_seq` has fallen out of the ring; the client resets its terminal first |
| `Output` | H→C | Live PTY bytes at `out_seq` |
| `Ack` | C→H | Highest contiguous `out_seq` rendered (batched every 250 ms or 256 KiB) |
| `Input` / `InputAck` | C→H / H→C | Keystrokes at `in_seq`; the host drops duplicates per (device, session) |
| `Resize` | C→H | cols×rows; applied only if the sender owns the size (AD-8) |
| `Event` | H→C | Normalized Agent event or state change with host-wide `ev_seq` (resumable) |
| `ApprovalRequest` | H→C | Pending approval: `request_id`, `session_id`, `nonce`, tool, summary, `expires_at` |
| `ApprovalAnswer` | C→H | `request_id`, `nonce`, decision; idempotent |
| `ApprovalResolved` | H→C | Final state broadcast to every client (approved / denied / expired / answered elsewhere) |
| `PushRegister` | C→H | APNs token, environment (sandbox/production), bundle ID, Live Activity tokens later |
| `PairComplete` | C→H | Pairing proof, only on a pairing-mode connection (AD-9) |
| `host.*` | Mac UI→H | Local control: key import, QR issue, device list and revoke, settings (Unix socket only) |

- **Why:**
  - JSON for control frames costs nothing at these rates, needs no dependency and is readable in logs.
  - Raw binary for data frames avoids base64 overhead on the hot path.
  - CBOR was rejected because no Apple-native codec exists for it.
- **Detail deferred:** exact JSON field lists and numeric type codes belong to E01's `arch-epic`, which writes the canonical spec (see Contract index).

### AD-7 — Resume semantics: byte offsets, ring buffer, snapshot fallback, input dedupe [ADOPTED in substance]
- **Binds:** E01, E02
- **Prevents:** lost or duplicated output and keystrokes across reconnects, and divergent resume logic between the Mac and iOS clients.
- **Rule:**
  - Output and replay:
    - Each Session numbers its PTY output by a monotonic u64 byte offset `out_seq`, starting at 0.
    - The host keeps an in-memory ring of the last **8 MiB** per session (configurable, 1–64 MiB).
    - On `Attach{from_out_seq}`, the host sends `Replay` if the ring still holds `from_out_seq`. Otherwise it sends a snapshot taken from its headless `ScreenModel` at `snap_seq`, followed by `Replay` from `snap_seq`.
  - Input:
    - The client numbers input bytes by `in_seq` per (device, session) and keeps unacked input.
    - The host applies only `in_seq ≥ last_applied+1` and drops duplicates, so a keystroke is never typed twice.
  - Cockpit events use a host-wide `ev_seq`, with a ring of the last 10 000 events and the full log on disk (AD-13). A client that has fallen out of the ring gets a fresh `SessionList`.
- **Why:**
  - This is the Eternal Terminal design, borrowed as a design only (Apache-2.0).
  - 8 MiB covers minutes of busy agent output; a snapshot bounds the worst case.
  - Resume work is O(missed bytes), which keeps OKR-2 inside Good on LAN.

### AD-8 — Terminal size ownership: most recently active interactive client
- **Binds:** E01, E02, E04
- **Prevents:** two attached clients fighting over `TIOCSWINSZ`.
- **Rule:**
  - The client that last sent `Input` or `Resize` on a session becomes the size owner, and the host applies only its `Resize`.
  - Other clients render the owner's cols×rows, letter-boxed or font-scaled.
  - A `SessionUpdate` announces ownership changes.
  - Focusing a Mac terminal window counts as activity.

### AD-9 — Identity, pairing and revocation: mutual TLS with pinned self-signed P-256 identities and a QR code [ADOPTED in substance]
- **Binds:** E01, E02, E03
- **Prevents:** unauthenticated attach or approval (INV-3, INV-7), pairing secrets leaving the device (INV-8), and incompatible pairing payloads between the host and the client.
- **Rule:**
  - Identities:
    - Each Host and each Device generates a P-256 key on first run, in the Keychain, non-exportable, with the Secure Enclave where Network.framework accepts it [ASSUMPTION: SE keys work for TLS client auth; the spike decides].
    - Each wraps the key in a self-signed X.509 certificate minted with swift-certificates.
    - `host_id` and `device_id` are the lowercase base32 encoding of the first 16 bytes of the certificate's SPKI SHA-256.
  - The QR code:
    - The Mac shows `tether://pair?v=1&host=<host_id>&spki=<b64url sha256>&addrs=<comma list>&port=<p>&otp=<b64url 16 bytes>&exp=<unix s>`.
    - It expires after 5 minutes and is single use.
  - The pairing connection:
    - The phone connects over TLS and pins the host SPKI in `sec_protocol_options_set_verify_block`.
    - It presents its own certificate.
    - It sends `PairComplete{proof = HMAC-SHA256(otp, "tether-pair-v1" ‖ host_spki ‖ device_spki ‖ nonce)}`.
    - The host verifies the proof and records `device_spki`, a name and `paired_at`.
  - Every later connection needs both pins: the host checks the device SPKI against the paired list in its verify block.
  - Revocation (Mac UI) deletes the record and closes that device's live connections at once.
- **Fallback:** if a spike in E01's first week shows that a `SecIdentity` cannot be built from a generated key and certificate, switch to TLS 1.3 PSK, with the PSK derived by HKDF from the pairing secret. The QR shape is unchanged.
- **Why:**
  - Binding the proof to both SPKIs avoids depending on the TLS exporter API, which the research marks unverified.
  - Noise was rejected: there is no maintained Swift implementation, and writing one would be custom crypto.

### AD-10 — Claude Code integration: PermissionRequest hook to a local listener with immediate "no decision" [ADOPTED in substance]
- **Amended 2026-12-03 (security review, finding 1):** the listener moved from `127.0.0.1:7342` to a Unix socket, and
  the hooks from `type:"http"` to `type:"command"`. The global http hooks fired from every Claude Code session on the
  Mac, and any local process that bound 7342 first (another uid, a sandboxed app with the network-server entitlement)
  would have received prompts and tool I/O and could have answered `allow`. Now each hook exits 0 silently unless
  `TETHER_SESSION_ID` and a socket at `TETHER_HOOK_SOCKET` are set, and otherwise posts its stdin with
  `curl --unix-socket "$TETHER_HOOK_SOCKET"` to `http://localhost/v1/claude/…`. The socket is `<data dir>/hooks.sock`,
  mode 0600 in the 0700 data dir, and a peer of another uid is closed at accept. A socket that cannot be bound no
  longer fails the boot. The installer replaces the earlier http entries (migration). The bullets below are amended
  in place; the canonical shapes are in `docs/contracts/hook-api-v1.md` §2 and §5.
- **Binds:** E01, E03
- **Prevents:**
  - parking sessions Tether does not host;
  - blocking the Mac user when no phone can answer;
  - failing closed when the daemon is down.
- **Rule:**
  - The hook listener:
    - `tetherd` serves HTTP/1.1 on the Unix socket `<data dir>/hooks.sock` (0600, peer uid checked) using swift-nio `NIOHTTP1` (amended 2026-12-03; was `127.0.0.1:7342`).
    - Routes: `POST /v1/claude/permission` and `POST /v1/claude/event`.
    - Every request needs `Authorization: Bearer <hook token>`, a 256-bit per-install secret in the Keychain that is also exported into each PTY's environment as `TETHER_HOOK_TOKEN`.
    - Each PTY's environment also carries `TETHER_SESSION_ID` and, while the listener serves, `TETHER_HOOK_SOCKET`.
  - The installed hook is a `command` hook with `"timeout":600` that exits 0 with no output outside a Tether session and otherwise prints the host's answer from `curl -sf --unix-socket "$TETHER_HOOK_SOCKET" … http://localhost/v1/claude/permission` (amended 2026-12-03; was an http hook to `127.0.0.1:7342`). It has no `onFailure: "block"`, so a dead daemon means the local prompt.
  - When the daemon answers 200 with an empty body (no decision) immediately:
    - the header is missing or unknown;
    - the session is not opted in to remote approval (the default is opted in for sessions Tether launched);
    - no paired device has a live connection or a valid push token;
    - the session is in "local only" mode;
    - the Mac client has that session focused.
  - Otherwise the `ApprovalBroker` raises an Approval and parks the request. On a decision it returns `hookSpecificOutput.decision{behavior}`. At `timeout − 30 s` it returns no decision and marks the Approval `expired`.
  - Event hooks (`SessionStart`, `UserPromptSubmit`, `Notification`, `Stop`, `SubagentStop`, `SessionEnd`, `PostToolUse`) are command hooks posting to `/v1/claude/event` the same way and printing nothing (amended 2026-12-03; were http hooks). Sessions with unknown IDs are recorded as "observed, not hosted".
  - Per-agent adapters (`ClaudeAdapter` now; `CodexAdapter` through a `tether-hook` command CLI later) map their input to the normalized `AgentEvent`. Nothing above the adapter sees vendor JSON.
- **Why (swift-nio):**
  - Network.framework has no HTTP server.
  - A hand-rolled HTTP parser was rejected because Claude Code's request framing (chunked or not) is unverified.
  - NIOHTTP1 is Apache-2.0, mature, macOS-only here, and kept out of the iOS app.

### AD-11 — Push: APNs direct from the host, content-free alerts in v1, approval actions in-app only [ADOPTED in substance]
- **Binds:** E01, E02, E03
- **Prevents:**
  - readable content transiting APNs (INV-2);
  - blind one-tap approvals (the mistaken-approvals counter-metric);
  - the key leaving the Mac (INV-8).
- **Rule:**
  - The sender:
    - A `PushService` actor behind a `PushTransport` protocol. The direct-APNs implementation is the only one in v1; a self-hosted relay is a later opt-in.
    - It sends HTTP/2 over one reused `URLSession`.
    - It signs an ES256 JWT with the `.p8` key, imported once through the Mac UI into the login Keychain, and caches the JWT for 40 minutes.
  - The tokens:
    - Tokens are stored per Device as `{token, environment, bundle_id}`.
    - `BadDeviceToken` or `Unregistered` invalidates a token.
  - The v1 payload:
    - Contains only `aps.alert` with fixed strings ("A session needs your approval", "An agent finished"), `aps.thread-id = <opaque host_id>`, `interruption-level: time-sensitive` for approvals, and the opaque `request_id`.
    - No tool, command, path or session name.
  - The v1 alert has **no Approve/Deny actions**. Tapping it opens the app, which resumes TSP (AD-5), fetches the pending `ApprovalRequest` and shows the real content. The user answers there, with Face ID if the Device policy requires it.
  - Later (E03 follow-up, deferred D-2):
    - `mutable-content: 1` with an AES-GCM payload under a per-Device key agreed at pairing, decrypted by `TetherNotificationService` through a shared App Group Keychain.
    - Only then the Approve (`.authenticationRequired`) and Deny actions.
  - The push budget is bounded by the human event rate (at most a few pushes per minute). There is no spend: APNs is free.
- **Why:**
  - Content-free alerts without actions are the only way to meet INV-2 and the mistaken-approvals counter-metric in v1.
  - OKR-3 Passable (p90 ≤ 10 s, think-time excluded) is met: push latency plus app launch plus TSP resume is about 3–6 s [ASSUMPTION: estimate, measured in E03]. Good (≤ 4 s) needs the notification actions (D-2).

### AD-12 — Agent state is derived only on the host; one normalized event model
- **Binds:** E01, E03, E04
- **Prevents:** the Mac and iOS cockpits showing different states for the same session, and E14 (worktrees, tasks) forcing a schema rewrite.
- **Rule:**
  - The host's `AgentStateMachine` (in `TetherCore`) folds `AgentEvent`s and PTY liveness into `AgentState ∈ {unknown, working, waitingForInput, waitingForApproval, idle, done}`.
  - Clients render `SessionUpdate.agent_state` and never infer it from terminal bytes.
  - `AgentEvent` is `{event_id (UUIDv7), session_id, agent_kind, kind, at, attrs: [String: JSONValue]}`. New kinds are additive (must-ignore), and E14 adds kinds without changing this shape.

### AD-13 — Persistence: files plus Keychain, no database in v1
- **Binds:** E01, E02, E03
- **Prevents:** a database migration story in v1, and secrets in plain files.
- **Rule:**
  - Host root: `~/Library/Application Support/Tether/` (directories 0700). It holds:
    - `host.json` (settings, non-secret);
    - `devices.json` (paired-device SPKIs, names, push tokens; atomic write);
    - `sessions/<session_id>/meta.json`;
    - `sessions/<session_id>/scrollback.log` (append-only PTY output journal, flushed every 1 s or 64 KiB, capped at 64 MiB per session with head truncation, recording its starting `out_seq`);
    - `events.jsonl` (host event log, rotated at 16 MiB);
    - `metrics.jsonl`.
  - Exited sessions are pruned after 7 days [ASSUMPTION].
  - Secrets: identity keys, the hook token, the `.p8` key and per-Device push keys live only in the Keychain (INV-8). The client keeps its identity and host pins in the Keychain and a non-secret host and session cache in its App Group container.
- **Why:**
  - The journal is what makes "no lost output" true for scrollback even after AD-4's restart case.
  - JSON files suffice at this scale: one user and tens of sessions.

### AD-14 — Concurrency model: actors per owned resource
- **Binds:** E01, E02, E03, E04
- **Prevents:** data races on PTY fds, ring buffers and approvals, and UI code blocking on I/O.
- **Rule:**
  - Host actors:
    - `SessionRegistry` (actor) owns the session table.
    - `SessionActor` (one per session) owns the PTY fd, the ring, the journal writer and the `ScreenModel`. PTY reads come from a `DispatchSourceRead` on a per-session serial queue, which feeds an `AsyncStream` consumed by the actor.
    - `ConnectionActor` (one per peer) owns the lane queues and cursors.
    - `ApprovalBroker` (one actor) enforces first-valid-answer-wins by `request_id` and checks `nonce`, `session_id` and `pending` state (INV-7). Late or replayed answers get `Error(approvalNotPending)`.
    - `PushService` and `PairingStore` are actors.
  - Client: `HostConnection` (actor).
  - UI: `@MainActor @Observable` view models consume `AsyncStream`s.
  - Nothing blocks the main actor. The fork/exec path follows SwiftTerm's async-signal-safe pattern: argv and envp are prepared before `forkpty`, only `execve` runs in the child, and no Swift runtime code runs between the fork and the exec.

### AD-15 — Terminal: SwiftTerm 1.99.4 pinned exactly, behind `TerminalSurface` and `ScreenModel` [ADOPTED]
- **Binds:** E01, E02, E04
- **Prevents:** SwiftTerm 2.0 API churn leaking into app code, and two different terminal engines on the two clients.
- **Rule:**
  - `Package.swift` uses `.exact("1.99.4")`.
  - Only `TetherUI/Terminal/SwiftTermSurface.swift` (client) and `TetherHost/Screen/SwiftTermScreenModel.swift` (headless host) import SwiftTerm.
  - `TerminalSurface` exposes: feed bytes, reset, apply repaint, size, the input and resize callbacks, theme, and a clipboard (OSC 52) hook.
  - A future engine swap (libghostty-vt) replaces only those two files.

### AD-16 — MIT licence and a dependency licence gate [ADOPTED]
- **Binds:** all
- **Prevents:** GPL or AGPL code entering shipped binaries (INV-6).
- **Rule:**
  - The repository is MIT.
  - Allowed dependency licences: MIT, Apache-2.0, BSD-2/3, ISC, Zlib.
  - `Scripts/check-licenses.sh` reads `Package.resolved` and fails CI on any other licence.
  - Adding a dependency requires a line in `THIRD_PARTY.md`.

### AD-17 — Host power policy: hold idle-sleep off only while an agent works or waits
- **Binds:** E01, E03
- **Prevents:** agents freezing mid-task when the Mac idles to sleep, and the opposite failure of a daemon that keeps the Mac awake forever (energy counter-metric).
- **Rule:**
  - `tetherd` holds one `IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep)` while at least one session is `working` or `waitingForApproval`, and releases it 2 minutes after the last one leaves those states.
  - The display may sleep.
  - It is a user setting, on by default [ASSUMPTION].
  - Lid-closed or battery-forced sleep is not overridden.
  - Idle daemon budget: no timers faster than the 10 s `Ping` per connected client, and none when no client is connected.
- **Why:** a sleeping Mac also suspends the agent, so no approvals pile up, but the agent stops working. That defeats the owner's first job, which is to keep agents working while away. An assertion scoped to activity keeps the energy counter-metric honest.

### AD-18 — Merge-only, idempotent, reversible settings installers [ADOPTED]
- **Binds:** E03
- **Prevents:** clobbering the owner's existing OMC and superpowers hooks and statusLine.
- **Rule:**
  - The installer:
    - Backs up `~/.claude/settings.json` to `settings.json.tether-backup-<ts>`.
    - Parses it as JSON (never text substitution).
    - Appends Tether hook entries to each event's array only if no current Tether entry exists yet, after removing earlier Tether entries (a URL or command under `http://127.0.0.1:<legacy hook port>/v1/`; amended 2026-12-03).
    - Writes atomically.
  - Uninstall removes exactly Tether's entries, current or earlier.
  - The same contract applies later to `~/.codex/*` and to the statusLine chain wrapper.

### AD-19 — No outbound network destinations besides peers and APNs
- **Binds:** all
- **Prevents:** a crash reporter, analytics, update check or font CDN silently breaking INV-2 or OKR-5.
- **Rule:**
  - The only outbound connections allowed:
    - host: `api.push.apple.com` / `api.sandbox.push.apple.com`;
    - client: paired host addresses.
  - No SDK that phones home.
  - The Sparkle update feed is out of scope for v1 [ASSUMPTION]; adding it later needs an AD amendment, since it adds a destination.
  - A CI test greps resolved dependencies for known telemetry SDKs. The v1 exit check is a 24 h packet capture (OKR-5).

### AD-20 — Testing strategy and gates
- **Binds:** all
- **Prevents:** untestable logic in app targets, and "it builds on my machine" exits.
- **Rule:**
  - `swift test` per package:
    - **TetherCore:** codec round-trips and fuzzed frames, the sequence, ring and dedupe math, the approval state machine, AgentState folding, the pairing-URI codec.
    - **TetherTransport:** a loopback TLS handshake with pinned identities, plus a negative test where a wrong SPKI is rejected.
    - **TetherHost:** a PTY spawn/echo integration test, resume and replay against an in-process server, the hook listener with recorded Claude Code payloads, the installer merge on fixture settings files.
    - **TetherClient:** reconnect and resume against a fake host.
  - Apps:
    - `xcodegen generate`, then:
      - `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test`;
      - `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build`;
      - tests on a concrete simulator chosen at run time from `xcrun simctl list` (iOS 27.2 runtime).
  - Soak: `Scripts/soak.sh` drives the OKR-1 torture run (sleep via `pmset`, network flaps, client kill). It compares the client-rendered checksum against `scrollback.log`.
  - Gates:
    - The E01 exit requires the soak at OKR-1 Passable (as amended, Q-1).
    - The E03 exit requires a 24 h capture showing zero foreign destinations.

## Consistency conventions

| Concern | Convention |
|---|---|
| IDs | `session_id`, `event_id`, `request_id`: UUIDv7, lowercase canonical string in JSON, 16 raw bytes in binary headers. `host_id`, `device_id`: base32 of the SPKI hash prefix (AD-9). |
| Time | Wire: `Int64` Unix milliseconds UTC. Files: ISO 8601 with offset. Never local time in data. |
| JSON | `snake_case` keys on the wire and in files; Swift types use `CodingKeys`. Optional fields are omitted rather than set to null. Unknown keys are ignored. |
| Errors | Wire `Error{code: String (dotted, e.g. "approval.not_pending"), message, fatal: Bool, ref?}`. Swift: one `TetherError` enum per package, mapped to codes at the boundary. Hook endpoint errors return 2xx with an empty body (no decision), never 4xx/5xx, unless the bearer token is wrong (401). |
| Naming | Types are `UpperCamel` and match the PRD nouns (`Host`, `Device`, `Pairing`, `Session`, `Agent`, `AgentEvent`, `Approval`, `PushToken`). Protocols are nouns (`TerminalSurface`, `PushTransport`, `ScreenModel`). Files hold one primary type, named after it. |
| Logging | `os.Logger(subsystem: "fr.lauriat.tether" [ASSUMPTION: bundle prefix], category: <module>)`. Never log key material, the OTP, the hook token, push tokens, or PTY content above `.debug`. |
| Config | Host settings in `host.json` behind a `HostSettings` Codable with defaults; no environment-variable configuration except `TETHER_*` in PTY children. |
| Mutation | Only the owning actor mutates its state; cross-actor changes go through `async` methods. |
| Bundle IDs | `<prefix>.tether.mac`, `<prefix>.tether.ios`, `<prefix>.tether.ios.nse`; the daemon is `<prefix>.tether.daemon` (LaunchAgent label). |
| Ports | TSP 7341/tcp [ASSUMPTION], configurable in `host.json`. Hooks: no port, the Unix socket `<data dir>/hooks.sock` (amended 2026-12-03; was 7342/tcp loopback). |

## Stack

Versions below were checked live on 2026-12-01: the toolchain via `xcodebuild -version`, `swift --version` and `xcodegen --version` on the owner's Mac, and the packages via the GitHub releases API.

| Name | Version | Licence | Used by | Note |
|---|---|---|---|---|
| Xcode | 27.1 (27A9275) | — | build | stable, not beta |
| Swift | 6.4 (swiftlang-6.4.0.34.1) | — | all | Swift 6 mode, strict concurrency (AD-2) |
| XcodeGen | 2.46.0 | MIT | project generation | `project.yml` |
| Deployment targets | iOS 27.0, macOS 27.0 | — | apps | iOS 27.2 simulator runtime for tests |
| SwiftTerm | 1.99.4, exact | MIT | TetherUI, TetherHost | AD-15 |
| swift-certificates | 1.21.2 | Apache-2.0 | TetherTransport | identity minting (AD-9); pulls swift-asn1 1.7.5 and swift-crypto 5.2.0 |
| swift-nio | 2.105.2 | Apache-2.0 | TetherHost only | `NIOHTTP1` hook listener on a Unix socket (AD-10) |
| Apple frameworks | SDK | — | — | Network, CryptoKit, Security, ServiceManagement, IOKit (power), UserNotifications, SwiftUI, AppKit/UIKit, AVFoundation (QR scan), CoreImage (QR render) |

Not in v1: Citadel/swift-nio-ssh (E12), libghostty-vt (watch item), anything GPL (INV-6).

## Structural seed and operations

**Repository layout.**

```text
Tether/
├── project.yml                  # XcodeGen; generates Tether.xcodeproj (git-ignored)
├── Packages/
│   ├── TetherCore/              # targets: TetherCore, TetherTransport (+ tests)
│   ├── TetherHost/              # macOS only (+ tests)
│   ├── TetherClient/            # (+ tests)
│   └── TetherUI/                # (+ tests)
├── Apps/
│   ├── TetherMac/               # app shell, Info.plist, entitlements
│   │   └── LaunchAgents/fr.lauriat.tether.daemon.plist   # BundleProgram: Contents/MacOS/tetherd
│   ├── tetherd/                 # main.swift only
│   ├── TetheriOS/
│   └── TetherNotificationService/   # later (D-2)
├── Scripts/                     # check-licenses.sh, soak.sh, release.sh (Developer ID DMG)
├── docs/                        # protocol and contract specs (Contract index)
├── release/                     # DMG output, git-ignored
├── ARCHITECTURE_EN.md / ARCHITECTURE.md
└── LICENSE                      # MIT
```

**Deployment and environments.**
- **macOS:** Developer ID signed, Hardened Runtime, not sandboxed, notarized DMG through the standard `release.sh` pipeline.
  - `tetherd` ships inside `Tether.app` and is registered with `SMAppService.agent(plistName:)`, `KeepAlive` true and `RunAtLoad` true. The user approves it in Login Items.
  - Expect the macOS Local Network prompt.
- **iOS:** development builds (sandbox APNs) and TestFlight (production APNs). The environment travels with the push token (AD-11).
  - Info.plist needs `NSLocalNetworkUsageDescription`, `NSBonjourServices = [_tether._tcp]` and `NSCameraUsageDescription`.
  - Entitlements: push and time-sensitive notifications.
- **No servers, no infrastructure, no cloud cost.** The only metered dependency is APNs, which is free; the budget is set by human event rate.

**Operational envelope.**
- Scale: one host, at most 3 devices and about 20 concurrent sessions (sizing target).
- Memory: 8 MiB ring per session, so about 160 MiB at 20 sessions. Disk: at most 64 MiB of journal per session.
- Backups: none needed. Scrollback is disposable and Keychain items are covered by the user's own backup.
- Pre-ship gates: the AD-20 suite, the soak at OKR-1 Passable, the 24 h capture (OKR-5), and the `check-licenses.sh` licence gate.

**Core entities** (names and relationships only; columns belong to `arch-epic`):

```mermaid
erDiagram
    HOST ||--o{ SESSION : runs
    HOST ||--o{ PAIRING : trusts
    DEVICE ||--|| PAIRING : "holds (one per host)"
    DEVICE ||--o{ PUSH_TOKEN : registers
    SESSION ||--o| AGENT : hosts
    SESSION ||--|| SCROLLBACK_JOURNAL : writes
    AGENT ||--o{ AGENT_EVENT : emits
    AGENT_EVENT ||--o| APPROVAL : raises
    DEVICE ||--o{ APPROVAL : answers
```

**Approval round-trip (E03 spine view).**

```mermaid
sequenceDiagram
    participant CC as Claude Code
    participant D as tetherd
    participant A as APNs
    participant P as iPhone
    CC->>D: POST /v1/claude/permission (Bearer, X-Tether-Session)
    alt unknown session / no device / local-only / Mac focused
        D-->>CC: 200 empty (no decision, local prompt shows)
    else remote approval
        D->>A: content-free alert (request_id)
        A->>P: notification
        P->>D: TSP resume, Hello
        D->>P: ApprovalRequest (real content)
        P->>D: ApprovalAnswer(request_id, nonce, decision)
        D-->>CC: 200 {hookSpecificOutput.decision}
        D->>P: ApprovalResolved (all clients)
    end
```

## Contract index

Specs to be written by the owning epic's `arch-epic`. These paths do not exist yet.

| Contract | Status | Owning epic | Canonical path |
|---|---|---|---|
| TSP v1 wire spec (type codes, JSON fields, error codes) | to write | E01 | `docs/protocol/tsp-v1.md` |
| Pairing URI and proof | to write | E01 (with E02) | `docs/protocol/pairing-v1.md` |
| Hook HTTP API (routes, auth, no-decision rules) | to write | E03 | `docs/contracts/hook-api-v1.md` |
| AgentEvent kinds and AgentState folding | to write | E03 (consumed by E04) | `docs/contracts/agent-events-v1.md` |
| Push payloads (alert v1, encrypted v2) | to write | E03 | `docs/contracts/push-payload.md` |
| Host on-disk layout | to write | E01 | `docs/contracts/host-storage.md` |

## Capability map

| Epic | Modules | Governing ADs and conventions |
|---|---|---|
| **E01 — Host session daemon** | TetherHost (PTY, Session, TSP server, journal, pairing store, power), TetherTransport (listener, mTLS), TetherCore (codec, seqs), tetherd, TetherMac (registration, QR, local attach) | AD-1–9, AD-13–17, AD-20 |
| **E02 — iOS client, live terminal and resume** | TetherClient (HostConnection, pairing client), TetherTransport, TetherUI (TerminalSurface), TetheriOS | AD-5–9, AD-14, AD-15, AD-20 |
| **E03 — Hooks, approvals, push** | TetherHost (hook listener, adapters, ApprovalBroker, PushService, installers), TetherCore (AgentEvent, approval FSM), TetheriOS (notifications, push registration) | AD-10–12, AD-14, AD-18, AD-19 |
| **E04 — Multi-agent cockpit** | TetherUI (cockpit views), TetherClient (session/event streams), TetherMac + TetheriOS shells | AD-3, AD-6 (`SessionUpdate`, `Event`), AD-8, AD-12 |
| Later (E05–E14) | New targets per epic; E12 adds a `TetherSSH` package (Citadel); E11 extends `PushService`; E14 extends AgentEvent kinds | AD-12 must-ignore, AD-16 |

## Answers to PRD open questions

| PRD question | Answer | AD |
|---|---|---|
| Session protocol and transport (OQ-1) | Custom TSP over TCP + mutual TLS 1.3; ET-style byte offsets, host ring, headless snapshot fallback; Bonjour for LAN plus stored LAN/Tailscale/MagicDNS addresses raced happy-eyeballs style. No SSH, QUIC, mosh or WebSocket. | AD-5, AD-6, AD-7 |
| Push path (OQ-2) | Token auth (`.p8`, ES256 JWT cached 40 min) from the host, key in the macOS Keychain, content-free alerts; a sleeping Mac pushes once awake, and AD-17 keeps it awake while agents work. | AD-11, AD-17 |
| Push in the open-source build (OQ-3) | Bring your own key: self-builders set their team and bundle prefix in `project.yml` and import their `.p8` through the Mac UI. Without a key, approvals work in-app only. The `PushTransport` seam allows an opt-in self-hosted relay later. | AD-11 |
| Terminal and SSH libraries (OQ-4) | SwiftTerm 1.99.4 (MIT), exact pin; no SSH in v1 (Citadel later); licence gate in CI. | AD-15, AD-16 |
| Claude Code hook events (OQ-5) | `PermissionRequest` (command, blocking) for approvals; `SessionStart`, `UserPromptSubmit`, `Notification`, `Stop`, `SubagentStop`, `SessionEnd`, `PostToolUse` (command) for state; all over the hook socket (amended 2026-12-03). Codex through a `tether-hook` CLI later. | AD-10, AD-12 |
| Approving from a killed app (OQ-6) | Not in v1: the alert opens the app, which resumes and approves over TSP. Notification actions arrive with the NSE encrypted payload (D-2), after an E03 spike measures the background action path. | AD-11 |
| Daemon packaging (OQ-7) | `SMAppService.agent` LaunchAgent with `BundleProgram` inside `Tether.app`; updates do not restart it while sessions run. | AD-3, AD-4 |
| Pairing ceremony (OQ-8) | QR code with host SPKI, addresses, port and a 5-minute single-use OTP; HMAC proof bound to both SPKIs; revoke from the Mac UI. | AD-9 |
| Slice tightening (OQ-9) | The owner decides. Architecturally the cheapest cuts are Codex/OpenCode (an adapter seam, nothing else depends on it) and the iPad-specific layout (pure UI). The Mac local terminal window is cheap here because it reuses TSP and TerminalSurface, so the architecture recommends keeping it. | — |

## Explicitly deferred decisions

| Id | Deferred | Owner | Revisit when |
|---|---|---|---|
| **D-1 — PTY holder process** | `tether-pty-holder` per session with `SCM_RIGHTS` fd passing, so sessions survive daemon restart or upgrade | E01 follow-up (v1.1) | After the v1 exit, or when an unplanned daemon restart occurs in real use |
| **D-2 — Encrypted push and notification actions** | Per-Device push key, AES-GCM payload, NSE, Approve/Deny actions, Live Activities | E03 follow-up, then E11 | When OKR-3 Good (≤ 4 s) is targeted |
| **D-3 — TSP field lists and type codes** | Exact JSON schemas and numeric codes | E01 `arch-epic` | E01 start |
| **D-4 — Codex and OpenCode adapters** | `tether-hook` CLI, OpenCode plugin | E03 (by demand, PRD D-4) | When the owner uses them daily |
| **D-5 — Usage and rate-limit windows** | statusLine chain wrapper | later epic | After E04 |
| **D-6 — Worktree and task model** | AgentEvent kinds and storage for E14 | E14 `arch-epic` | E14 start |
| **D-7 — Remote clients creating sessions** | Whether iOS may send `SessionCreate` (v1: Mac UI only) | E02/E04 | First owner request |
| **D-8 — QUIC transport** | A second `TetherTransport` implementation | later | When Apple's QUIC path migration is stable on iOS |

## Owner resolutions (2026-12-01)

- **Q-1 resolved:** amendment accepted — daemon restarts removed from the v1 OKR-1 soak; clean-exit check with preserved scrollback replaces them; D-1 (session keeper) stays deferred.
- **Q-4 resolved:** bundle prefix `fr.lauriat.tether`, ports 7341 (TSP) and 7342 (hooks) confirmed.
- **Q-5 resolved:** keep the local Mac terminal window in v1 (recommendation accepted).
- **Q-2 resolved (spike `spikes/mtls/`, macOS 27.3 + iOS 27.1 sim):** identity via `SecKeyCreateWithData` + `SecCertificateCreateWithData` + `SecIdentityCreate` (public on iOS/macOS SDK 27), no keychain; fallback PKCS#12 + `SecPKCS12Import` with `kSecImportToMemoryOnly`. Both sides `peer_authentication_required`, SPKI SHA-256 pin in verify block. TLS 1.3 pitfall: client is `.ready` before server validated client cert → TSP `Hello`/`Welcome` must complete before a session counts as authenticated. swift-certificates pulls BoringSSL (~10 MB debug); acceptable in v1, hand-rolled DER cert is a later size optimisation.
- Q-3 verified during E03.

## Open questions

- **Q-1 — OKR-1 amendment (owner and PM):** accept AD-4's proposed rewording, with daemon restarts removed from the v1 survival measure and turned into a separate clean-exit check, or require D-1 in v1. Blocks the E01 exit criterion.
- **Q-2 — `SecIdentity` spike (E01, week 1):** confirm that a generated key and a swift-certificates certificate load into `sec_protocol_options_set_local_identity` on iOS 27 and macOS 27. Also confirm whether Secure Enclave keys work for TLS client auth. Otherwise switch to the PSK fallback (AD-9).
- **Q-3 — Hook timeout semantics (E03 spike):** confirm that an empty 2xx means "no decision" and that a timed-out http hook falls back to the local prompt.
- **Q-4 — Bundle prefix and ports (owner):** `fr.lauriat.tether`, 7341 and 7342 are placeholders.
- **Q-5 — Slice tightening (owner, PRD OQ-9):** see the answers table.

## Assumptions

- TSP port 7341 and hook port 7342 (AD-5, AD-10, conventions) are arbitrary free ports.
- The bundle and log subsystem prefix `fr.lauriat.tether` (conventions, repo layout) is a placeholder.
- Secure Enclave keys are usable as TLS identities in Network.framework (AD-9); the Q-2 spike decides.
- In v1 only the Mac UI may create sessions (AD-6 `SessionCreate`, D-7).
- The power assertion is on by default (AD-17).
- Exited sessions are pruned after 7 days (AD-13).
- No Sparkle or other update feed in v1 (AD-19).
- The approval path (push, app launch, TSP resume) takes about 3–6 s at p90 (AD-11); E03 measures it.
- Sizing targets (3 devices, 20 sessions) in the operational envelope are a guess for one owner.
