# Tether — Architecture

This file summarises the architecture spine. The full record, with rationale and IDs AD-1 to AD-20, is in [`_bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md`](_bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md). The French mirror is [`ARCHITECTURE.md`](ARCHITECTURE.md).

Status: draft (2026-12-01). It is waiting on the owner's answer about the OKR-1 amendment (see Open points).

## Overview

Tether is a local-first client/host system with no server tier.

- **`tetherd`** is a per-user LaunchAgent embedded in the macOS app. It is the single source of truth: it owns the PTY sessions, agent state, approvals, pairing and push.
- **Clients:**
  - the macOS app's UI, connected over a Unix socket;
  - the iOS/iPadOS app, connected over TCP with mutual TLS 1.3 on LAN or Tailscale.
- **One protocol:** every client speaks the same protocol, TSP.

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

## Modules

All logic lives in local SwiftPM packages, so it can be tested with `swift test`. XcodeGen (`project.yml`) generates the Xcode project, and that generated project is not committed.

| Module | Platforms | Responsibility |
|---|---|---|
| `TetherCore` | iOS, macOS | Domain models, IDs, TSP frame codec, sequence and ring-buffer math, approval state machine, crypto helpers. No I/O. |
| `TetherTransport` | iOS, macOS | Network.framework framed connection, mutual TLS with SPKI pinning, identities, Bonjour, Unix socket |
| `TetherHost` | macOS | PTYs, `SessionActor`, ring buffer and journal, headless screen (SwiftTerm), TSP server, `ApprovalBroker`, hook listener (swift-nio, Unix socket), APNs, pairing, installers, power assertion |
| `TetherClient` | iOS, macOS | `HostConnection`: connect, resume, reconnect, client-side pairing |
| `TetherUI` | iOS, macOS | `TerminalSurface` protocol with its SwiftTerm adapter; shared cockpit and approval views |
| `TetherMac` / `tetherd` / `TetheriOS` / `TetherRemote` | apps | Thin shells. `TetherRemote` ("Tether Remote") is a Mac client of remote hosts with no host of its own: pasted-link pairing, hosts as sidebar groups with their sessions as tabs (status, latest event, attention mark), live terminals in split panes over several windows (TetherUI's pure `PaneLayout` / `PaneWorkspace`, restored at launch), a notification panel with the shared approval card, local notifications, and New Session / Restart / Delete through TetherUI's shared `SessionCommand`, `NewSessionModel` and `FolderBrowserModel`. Later: `TetherNotificationService` (encrypted push) |

Dependencies point one way: apps → `TetherUI` / `TetherClient` / `TetherHost` → `TetherTransport` → `TetherCore`. Only the two terminal adapters import SwiftTerm.

## Key decisions

| Id | Decision |
|---|---|
| AD-1, AD-2 | Monorepo with XcodeGen and local SwiftPM packages. Swift 6.4 language mode with strict concurrency; warnings are errors. |
| AD-3 | A single daemon owns all state. The Mac UI is a TSP client over a Unix socket (uid check), not XPC. |
| AD-4 | **v1 PTYs do not survive a daemon restart.** Sessions survive client disconnect, sleep and network change. App updates never restart the daemon while sessions are running. A per-session holder process with fd passing comes later. |
| AD-5 | Transport: one TCP + TLS 1.3 connection per device. Bonjour `_tether._tcp`, plus stored LAN (IPv4 and stable IPv6), Tailscale and MagicDNS addresses tried in a race; the host sends its current addresses in each `Welcome` and the device refreshes the stored ones. No QUIC, mosh or SSH. |
| AD-6 | TSP v1 framing: `u32 length · u16 type · payload`. Control frames are JSON; data frames are binary (`sessionID · u64 seq · bytes`, at most 64 KiB). `Hello`/`Welcome` negotiate the version, unknown fields are ignored, and the host supports versions N and N−1. The send queue has three priority lanes: control/approvals, input, bulk. A host skips message types it does not know, so optional requests (`SessionRemove`, `SessionRestart`, used by the iPhone's Delete and Restart) are sent only when `Welcome.features` lists them; `session.create` likewise gates the iPhone's New Session (a failed launch is then a non-fatal `session.launch_failed`, and `~`-relative folders expand on the host); `folder.list` gates its folder picker (`FolderList` → `FolderListing`, sub-folder names of a host path, off the read loop, `folder.unreadable` non-fatal). Canonical spec (type codes, fields, error codes): [`docs/protocol/tsp-v1.md`](docs/protocol/tsp-v1.md). |
| AD-7 | Resume works the way Eternal Terminal does: a u64 byte offset per session, an 8 MiB ring, a fallback snapshot from a headless terminal, and per-device deduplication of keystrokes. |
| AD-8 | Terminal size belongs to the client that was active most recently. |
| AD-9 | Self-signed P-256 identities with mutual SPKI pinning. The pairing QR code carries the SPKI, the addresses and a one-time code valid 5 minutes. The HMAC proof is bound to both SPKIs. Devices are revocable from the Mac. Fallback is TLS-PSK. |
| AD-10 | Claude Code `command` hooks (`PermissionRequest` and the session events) that exit 0 silently outside a Tether session and otherwise post to `tetherd` with `curl --unix-socket` on `<data dir>/hooks.sock` (swift-nio, mode 0600 in the 0700 data dir, peer uid checked), authenticated with a bearer token and `X-Tether-Session`. No TCP port: another local process cannot bind it first. The daemon answers "no decision" immediately when the session is unknown or no device can answer. It never fails closed, and a socket that cannot be bound leaves the TSP listeners and PTYs running. Contract: [`docs/contracts/hook-api-v1.md`](docs/contracts/hook-api-v1.md). |
| AD-11 | Push goes from the Mac straight to APNs; the `.p8` key stays in the Keychain. v1 sends content-free alerts **without Approve/Deny actions**, and the decision is made in the app. Encrypted payloads, the NSE and notification actions come later. |
| AD-12 | Agent state is derived only on the host, from one normalized `AgentEvent` model. |
| AD-13 | Persistence uses JSON files and a scrollback journal in `~/Library/Application Support/Tether/`. Secrets live only in the Keychain. No database. Layout contract: [`docs/contracts/host-storage.md`](docs/contracts/host-storage.md). |
| AD-13b | Each client app has its own storage, passed in as a `ClientStorage` value. `.shared` (iPhone/iPad) is the App Group container plus the `fr.lauriat.tether.identity` / `.hosts` Keychain services. `.remote()` (Tether Remote) is `~/Library/Application Support/fr.lauriat.tether.remote/` plus `fr.lauriat.tether.remote.identity` / `.hosts`, with no App Group and no entitlements. On an unsandboxed Mac the shared defaults would be tetherd's own `Application Support/Tether` folder and Keychain service, so Remote never uses them. |
| AD-13c | Tether Remote's attention (`AttentionModel`, TetherUI) is derived from the links' current state, never from replayed `Event`s: one item per open approval card (keyed by `request_id`) and one per session in Waiting for input, or in Needs approval with no card (keyed by session and episode start, so a session that waits again is unread again). A read set clears the tab mark and the pane ring; reading is focus (selecting the session, the window becoming key on it, a key or click in its pane). A card that arrives for a Needs approval already shown continues the same item, and a Needs approval left behind by an approval answered here or elsewhere is not an item. Local notifications only while the app is not active; they name the agent, session and host, never the request. The toolbar count is pending approvals only. |
| AD-13d | Tether Remote's windows and panes are a pure, Codable model in TetherUI (`PaneLayout`: a tree of splits with a fraction clamped to 0.15–0.85 and one focused pane; `PaneWorkspace`: the windows in opening order), saved to `layout.json` in `ClientStorage.remote().directory` at every change and loaded (normalized: no duplicate session, no dangling focus) at launch; an unreadable file gives one empty window. A pane stores only `{host_id, session_id}`, resolved through the host link, and a session shows in one pane at most across the windows, since `RemoteHostLink` keeps one terminal per session id: selecting it elsewhere focuses that pane and raises its window. A pane's session is gone only when its host is live and does not list it (or the host is no longer paired); until then the pane waits ("Connecting to {host}…"). Closing a pane or a window only detaches its terminal. Quitting keeps every window; closing a window drops it, except the last (closing it quits the app), which is kept as it is; ⌘W on a window's only pane clears that pane before closing the window. Windows are `WindowGroup(for: UUID.self)` with SwiftUI restoration disabled, frames kept by `NSWindow` frame autosave per window id. `Scripts/release-remote.sh` builds, signs (Developer ID, hardened runtime), packages and notarizes the DMG. |
| AD-14 | Actors: one per session, one per connection, one approval broker (first valid answer wins), a push service, a pairing store. The UI runs on `@MainActor`. |
| AD-15 | SwiftTerm 1.99.4 pinned exactly, behind `TerminalSurface` (client side) and `ScreenModel` (host side). |
| AD-16 | MIT licence. A CI gate allows only MIT, Apache-2.0 and BSD-family dependencies. |
| AD-17 | The Mac is kept from idle sleep only while an agent is working or waiting for approval. |
| AD-18 | Settings installers merge into the existing file. They are idempotent and reversible, and they back the file up first. |
| AD-19 | No outbound destination other than paired peers and APNs. |
| AD-20 | Tests: `swift test` for each package; `xcodebuild` for the macOS app and the iOS simulator; a soak script for OKR-1; a 24 h packet capture for OKR-5. |

## Stack (checked 2026-12-01)

| Tool / library | Version |
|---|---|
| Xcode | 27.1 |
| Swift | 6.4 |
| XcodeGen | 2.46.0 |
| Targets | iOS 27, macOS 27 |
| SwiftTerm | 1.99.4 (exact pin) |
| swift-certificates | 1.21.2 |
| swift-nio | 2.105.2 (daemon only) |

## Open points

- **OKR-1 amendment.** AD-4 conflicts with the "daemon restarted ×3" step of the torture test. The proposal is to take that step out of the v1 survival measure and check instead that sessions end cleanly with their scrollback kept.
- **Spikes in E01 and E03:**
  - building a `SecIdentity` from a generated key, for mutual TLS;
  - what Claude Code does when a hook times out;
  - what Claude Code does with an empty 2xx response.
- **Placeholders:** the bundle prefix `fr.lauriat.tether` and port 7341 (TSP). The hooks no longer use a TCP port
  (AD-10); 7342 identifies the earlier hook entries that the installer replaces, and `tetherd` holds it (answering
  "no decision") only while Claude Code's settings still carry them (`hook-api-v1.md` §2, upgrade window).

- **Mac app presence.** Tether.app is `LSUIElement`: a menu bar service. `DockPresence` switches the activation policy to `.regular` while a titled, non-panel window is visible or minimized and back to `.accessory` when the last one closes. `LoginItemModel` registers `SMAppService.mainApp` once, on the first launch from an Applications folder (never from DerivedData); tetherd keeps its own launch agent.
