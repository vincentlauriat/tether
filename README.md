# Tether

**Your coding agents keep running on your Mac. You keep them on a leash from your iPhone, iPad or Mac.**

Tether is a pair of native Apple apps for people who run coding agents (Claude Code first) on a Mac and walk away from the desk:

- **Tether for macOS** is the host. Its daemon, `tetherd`, keeps agent and shell sessions alive in its own persistent PTYs, with no tmux, screen or Herdr. The menu bar app is also a full client: a multi-agent cockpit and native terminal windows on those sessions.
- **Tether for iOS / iPadOS** is the remote client. It runs on iPhone, iPad and the foldable iPhone Duo. It pairs with the Mac by QR code and reaches it over the LAN or Tailscale with mutual TLS 1.3. It shows a live terminal that resumes where it left off, the same cockpit, and Claude Code permission requests to approve or deny.

There is no Tether server, no account and no relay. The only third party in any path is Apple's push service, and it only ever carries a content-free alert ("A session needs your approval").

> **Status: v1 in development.** No release, no binary, no App Store build. Build it from source with Xcode (see [Build](#build)). The public repository is planned at `github.com/vincentlauriat/tether`. Version numbers in the project (`0.1.0`) are placeholders.

| | |
|---|---|
| Platforms | macOS 27 (host + client), iOS / iPadOS 27 (client: iPhone, iPad, iPhone Duo) |
| Language | Swift 6 (strict concurrency, warnings as errors), SwiftUI |
| Terminal | [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) 1.99.4, vendored and pinned |
| Network | Network.framework, TCP + mutual TLS 1.3, SPKI pinning, Bonjour, Tailscale addresses |
| Agents | Claude Code (hooks, approvals, agent state). Other agents run as plain sessions in v1 |
| Licence | MIT |

---

## Contents

- [Why Tether](#why-tether)
- [Screenshots](#screenshots)
- [Features (v1)](#features-v1)
- [Architecture](#architecture)
- [TSP v1, the Tether Session Protocol](#tsp-v1-the-tether-session-protocol)
- [Sessions, resume and terminal size](#sessions-resume-and-terminal-size)
- [Pairing](#pairing)
- [Security model](#security-model)
- [Claude Code hooks and approvals](#claude-code-hooks-and-approvals)
- [Push notifications](#push-notifications)
- [Host storage](#host-storage)
- [Build](#build)
- [Run](#run)
- [Tests and gates](#tests-and-gates)
- [Project layout](#project-layout)
- [Roadmap](#roadmap)
- [Known limits of v1](#known-limits-of-v1)
- [Design documents](#design-documents)
- [Licence](#licence)

---

## Why Tether

Agentic coding moved the bottleneck to "agent waiting for a human". An agent stops on a permission prompt and nobody sees it. A phone terminal drops the session when the Mac sleeps or the network changes. With five agents running, nobody knows which one needs attention.

The closest existing product is [Moshi](https://getmoshi.app). It is a good iPhone, iPad and Android terminal for agents over SSH, Mosh or Eternal Terminal, with its own host hook (`moshi-hook`). Tether makes different trade-offs:

| | Moshi (from its site, read 2026-12-02) | Tether v1 |
|---|---|---|
| Session persistence | Mosh/ET and tmux/Herdr reattach are in **Pro** ($14.99/month, $89.99/year, or $199 lifetime) | Built into the host daemon, free, no multiplexer |
| Host side | Your SSH server plus tmux, Herdr or Zellij | A native macOS LaunchAgent that owns the PTYs |
| Push, approvals, usage | Hook events go through Moshi's servers (end-to-end encryption can be turned on) | The Mac calls Apple's APNs directly with your own key; no other server |
| Multi-agent view | Inbox and per-agent Chat View | A cockpit of every session, ordered by attention, on Mac, iPhone and iPad |
| Source | Not stated as open source | MIT, public repo planned |
| Breadth | Android, Watch, desktop apps, SSH to any host, dictation, Chat View, diff viewer, 20+ agents | Apple only, Mac hosts only, Claude Code only. Much narrower |

Tether is not a general SSH client (Termius, Blink and others do that) and has no plan to become one.

## Screenshots

All screenshots come from the simulator and smoke runs, with a test host named "Smoke Mac" and temporary directories.

| Mac cockpit | Mac approval | iPhone sessions | iPhone approval |
|---|---|---|---|
| ![Mac cockpit](docs/assets/mac-cockpit.webp) | ![Mac approval](docs/assets/mac-approval.webp) | ![iPhone sessions](docs/assets/iphone-sessions.webp) | ![iPhone approval](docs/assets/iphone-approval.webp) |

| iPhone resume | iPad split view |
|---|---|
| ![iPhone resume](docs/assets/iphone-resume.webp) | ![iPad approval](docs/assets/ipad-approval.webp) |

More captures, one per end-to-end scenario, live in [`docs/screenshots/`](docs/screenshots/).

## Features (v1)

| Area | What works |
|---|---|
| Persistent sessions | `tetherd` launches any command (Claude Code, Codex, a shell…) in a PTY it owns. Sessions survive client disconnects, app kills, Mac sleep and network changes. |
| Mac client | Menu bar service (no Dock icon until a window opens; opens at login from /Applications, Settings → General), cockpit window, native terminal windows (⌘N), devices list with revocation, Settings for agents (hooks), notifications (push key) and pairing. |
| Tether Remote (Mac) | A separate Mac app for a Mac with no host of its own. It pairs with a remote `tetherd` from a pasted link (File → Add Host…, ⌘⇧N), lists each host as a sidebar group with a connection dot and its sessions as tabs (name, folder, status and the latest agent event, in attention order), and shows sessions in live, resumable terminal panes: split the focused pane right (⌘D) or down (⌘⇧D), move the focus with ⌘⌥ arrows, drag a divider, close a pane with ⌘W (the session keeps running), open more windows with ⌘N (each with its own panes and selection), and pick a session in an empty pane or the sidebar. A session shows in one pane at most, across windows: selecting it elsewhere focuses its pane and brings that window forward. Windows, splits, divider positions and sessions come back at the next launch (a session gone meanwhile leaves its pane on the picker). A session that needs you (pending approval, waiting for input) gets an orange mark on its tab and a ring on its pane until you focus it. The notification panel (toolbar bell, ⌘⇧I) lists what needs you across hosts, newest first, and answers approvals with the shared approval card; ⌘⇧U jumps to the latest unread. While the app is in the background, a local macOS notification (no APNs) opens the session when clicked. New Session (⌘T or a host's +, with a folder browsed on the host), Restart and Delete work as on iOS, when the host lists them. Its files and Keychain items are its own (`Application Support/fr.lauriat.tether.remote`), never tetherd's. |
| iPhone / iPad / Duo | Sessions list, live terminal with an accessory row (esc, ctrl, tab, arrows), gestures, clipboard and confirmed paste, iPad split view and second window, iPhone Duo outer and unfolded layouts (`UIHingeInteraction`). |
| Resume | Byte-exact replay from an 8 MiB per-session ring; a VT repaint snapshot when the gap is larger. "Resumed. Nothing was lost." is shown only when it is true. |
| Pairing | QR code on the Mac, scanned by the phone, or the same link pasted when the camera is off. One-time code valid 5 minutes, HMAC proof bound to both certificates, revocable from the Mac. |
| Agent state | Claude Code hooks feed a normalized event stream: running, waiting for input, needs approval, idle, done, error. |
| Approvals | Claude Code `PermissionRequest` is parked by the host and answered from any paired device. The first valid answer wins; the others see "answered elsewhere". |
| Push | Content-free APNs alerts sent by the Mac itself when an approval, an input request or an error happens and no app is connected. |
| Cockpit | Every session on the host ordered by attention (approval, input, error, running, idle, done), with an inbox of pending approvals and a history. |

## Architecture

Tether is a local-first client/host system with **no server tier**. One daemon is the single source of truth; every client, local or remote, speaks the same protocol.

```mermaid
flowchart TB
    subgraph Mac["Mac (one user)"]
        MacApp["Tether.app (menu bar UI, client)"]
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

### Processes

- **`tetherd`** is a per-user LaunchAgent embedded in the Mac app (`Contents/Library/LaunchAgents/`, registered with `SMAppService.agent`). It owns the PTYs, the agent state, approvals, pairing, push and the power assertion. It is not sandboxed: it has to spawn the user's own shells and agents. An app update never restarts it while sessions are running.
- **`Tether.app`** (target `TetherMac`) is a thin SwiftUI shell over `TetherUI`. It talks to `tetherd` over a Unix socket (mode 0600, peer uid checked), not XPC.
- **`TetheriOS`** is a thin SwiftUI shell over `TetherUI` and `TetherClient`.
- **`Tether Remote.app`** (target `TetherRemote`, bundle id `fr.lauriat.tether.remote`) is a thin SwiftUI/AppKit shell over the same client stack as iOS (`DevicePairing`, `PairedHostsModel`, `RemoteHostLink`, `TerminalSessionModel`). It embeds no `tetherd`, no LaunchAgent and no entitlements. Its storage comes from `ClientStorage.remote()`: `~/Library/Application Support/fr.lauriat.tether.remote/` and the `fr.lauriat.tether.remote.identity` / `.hosts` Keychain services. The links stay up while it runs, and a network change or a wake from sleep resumes them. Its windows and panes are a pure, Codable model in TetherUI (`PaneLayout`, `PaneWorkspace`) saved to `layout.json` in that folder at every change; SwiftUI's own window restoration is off, so windows are never opened twice.

### Packages

All logic lives in local SwiftPM packages, so it builds and tests with `swift test` without Xcode. XcodeGen generates the Xcode project from `project.yml`; the generated `Tether.xcodeproj` is not committed.

| Package | Library / target | Platforms | Responsibility |
|---|---|---|---|
| `TetherCore` | `TetherCore` | iOS, macOS | Domain models and IDs, the TSP frame codec, sequence and ring-buffer math, the approval state machine, the agent state machine, crypto helpers. **No I/O.** |
| `TetherCore` | `TetherTransport` | iOS, macOS | Network.framework framed connections, mutual TLS with SPKI pinning, P-256 identities (`swift-certificates`), Bonjour, the Unix socket |
| `TetherHost` | `TetherHost` | macOS | PTYs, one `SessionActor` per session, ring buffer and scrollback journal, headless screen (SwiftTerm), TSP server, `ApprovalBroker`, hook listener (swift-nio on a Unix socket), APNs `PushService`, pairing store, settings installers, power assertion |
| `TetherHost` | `tether-hooks`, `tether-push` | macOS | Command-line tools: install/remove the Claude Code hooks; import the APNs key |
| `TetherClient` | `TetherClient` | iOS, macOS | `HostConnection`: connect (address race), resume, reconnect, client-side pairing |
| `TetherUI` | `TetherUI` | iOS, macOS | `TerminalSurface` protocol and its SwiftTerm adapter; shared cockpit, approval, pairing and push-key views |

Dependencies point one way:

```
apps → TetherUI / TetherClient / TetherHost → TetherTransport → TetherCore
```

Only the two terminal adapters (client `TerminalSurface`, host `ScreenModel`) import SwiftTerm. `Scripts/check-boundaries.sh` enforces the direction from the Swift imports, the package manifests and `project.yml`.

### Concurrency model

Swift 6 language mode with complete strict concurrency, warnings treated as errors. One actor per session, one per connection, one approval broker (first valid answer wins), a push service and a pairing store. UI code runs on `@MainActor`.

### Third-party code

Allowed licences are MIT, Apache-2.0 and the BSD family, so the apps stay App Store compatible (no GPL: no mosh code, no Blink code). The full list, with versions, is in [`THIRD_PARTY.md`](THIRD_PARTY.md):

| Package | Version | Licence | Used by |
|---|---|---|---|
| SwiftTerm | 1.99.4, vendored in `Vendor/SwiftTerm` | MIT | TetherUI, TetherHost |
| swift-certificates | 1.21.2 | Apache-2.0 | TetherTransport |
| swift-nio | 2.105.2 | Apache-2.0 | TetherHost (hook listener only) |
| swift-asn1, swift-crypto, swift-atomics, swift-collections, swift-system | transitive | Apache-2.0 | — |

## TSP v1, the Tether Session Protocol

Canonical spec: [`docs/protocol/tsp-v1.md`](docs/protocol/tsp-v1.md).

- **Transport.** One TCP + mutual TLS 1.3 connection per remote device; the Mac UI uses the same protocol over the Unix socket. No QUIC, mosh or SSH: a network change becomes reconnect + resume.
- **Framing.** `u32 length · u16 type · payload`, `length` between 2 and 1 MiB. Control frames are JSON; data frames are binary (`session_id · u64 seq · bytes`, at most 64 KiB of bytes).
- **Versioning.** `Hello` / `Welcome` negotiate the major version; the host supports N and N−1; unknown fields are ignored (must-ignore).
- **Lanes.** Each connection drains three priority lanes in strict order: **control** (handshake, sessions, events, approvals, push registration), **input** (keystrokes, resize), **bulk** (output, replay, snapshots). Bulk is chunked to 64 KiB, so an approval request waits behind at most one bulk frame.
- **Liveness.** `Ping` every 10 s; a peer silent for 25 s is dead.

| Area | Messages |
|---|---|
| Handshake | `Hello`, `Welcome`, `Error`, `Ping`, `Pong` |
| Sessions | `SessionList`, `SessionUpdate`, `SessionCreate` (local client only in v1), `SessionCreated`, `SessionKill` (SIGHUP, then SIGKILL after 5 s) |
| Streaming | `Attach`, `Detach`, `Ack`, `Output`, `Replay`, `SnapshotBegin` / `SnapshotChunk` / `SnapshotEnd` |
| Input | `Input`, `InputAck`, `Resize` |
| Agents | `Event` (normalized agent event, `ev_seq` numbered) |
| Approvals | `ApprovalRequest`, `ApprovalAnswer` (idempotent), `ApprovalResolved` (broadcast) |
| Devices | `PushRegister`, `PairComplete`, `host.*` local administration (key import, pairing codes, revocation…) |

## Sessions, resume and terminal size

- **PTYs.** `forkpty` immediately followed by `execve`, with every argument prepared before the fork (the SwiftTerm pattern; nothing unsafe runs between fork and exec). Agents are started through the user's login shell so `PATH` matches Terminal. Each session gets `TETHER_SESSION_ID`, `TETHER_HOOK_TOKEN` and `TETHER_HOOK_SOCKET` in its environment so hooks can reach the host and be correlated. In the child, every descriptor above 2 is closed before `execve`, so a shell never inherits a daemon socket, another session's PTY or a journal file.
- **Output.** Every byte of PTY output gets a monotonic u64 offset. The host keeps an **8 MiB ring** per session in memory, a scrollback journal on disk (capped at 64 MiB per session) and a headless SwiftTerm screen fed with the same bytes.
- **Resume (Eternal Terminal style).** The client remembers the last offset it rendered. On `Attach` the host either **replays** the missing bytes from the ring, or, when the offset has fallen out of the ring, sends a **VT repaint snapshot** of the headless screen. Keystrokes carry their own sequence numbers and are deduplicated per device, so a resend after reconnect never types twice.
- **Reconnect.** The client races every stored address (Bonjour, LAN, Tailscale IP, MagicDNS) and resumes as soon as one answers. Resume durations are logged locally (`metrics.jsonl`) and summarised by `Scripts/resume-report.sh`.
- **Terminal size.** The client that was active most recently owns the size; the others render at that size. Typing or resizing makes a client the owner again.
- **Sleep.** The Mac is kept from idle sleep only while an agent is working or waiting for approval, and released 2 minutes after the last one leaves those states.

## Pairing

Spec: [`docs/protocol/pairing-v1.md`](docs/protocol/pairing-v1.md).

1. On first run the Mac creates a self-signed P-256 identity (Keychain). The Mac app shows a QR code:
   `tether://pair?v=1&host=<host_id>&spki=<sha256>&addrs=<…>&port=<p>&otp=<one-time code>&exp=<issue + 300 s>`.
2. The iPhone creates its own P-256 identity and connects over mutual TLS 1.3 to one of the addresses, pinning the host SPKI from the QR. While a code is live, the host admits an unknown client certificate on a pairing-only connection.
3. The device sends `PairComplete` with `proof = HMAC-SHA256(otp, "tether-pair-v1" ‖ host_spki ‖ device_spki ‖ nonce)`. Binding both SPKIs means a proof relayed through any other certificate verifies nowhere.
4. The host verifies the proof, consumes the code, records the device SPKI in `devices.json` and closes. A wrong proof is refused and counted; the fifth wrong one consumes the code (it is 128 random bits, so a few tries give no useful guessing). Every later connection is mutually pinned. Revoking a device on the Mac removes its SPKI and drops its connection.
5. A device that cannot scan (camera denied) uses the same URI as text: **Copy Pairing Link** in the Mac panel, then the system Paste button on the device (Universal Clipboard). The pasteboard entry is marked concealed and transient (clipboard managers skip it) and is cleared when its code expires, is re-issued, the panel closes or the app quits (unless something else was copied since). A code already used stays on the pasteboard until it expires; it is single use, so it pairs nothing more. While copied, the one-time code is readable by anything that reads the pasteboard: that is the trade for pairing without a camera. The Mac panel then shows which device paired ("Not yours? Remove it in Settings → Devices") and clears the link.
6. A host with no one at its screen pairs from a terminal: `tetherd pair` asks the running daemon for a code over its local socket and prints the QR (block characters; CoreImage on a Mac, `qrencode` on Linux) and the link. On a Mac reached over SSH: `/Applications/TetherMac.app/Contents/MacOS/tetherd pair`. `tetherd pair --cancel` withdraws the code, `tetherd devices` lists paired devices, `tetherd revoke DEVICE_ID` removes one. The local socket admits the daemon's own user only.

## Security model

| Rule | How it holds |
|---|---|
| No third-party server in any path | Clients talk to the Mac directly (LAN, or the user's own Tailscale tailnet). The only outside service is APNs. `Scripts/check-telemetry.sh` fails the build if any resolved package is a known analytics/crash SDK, or if shipped Swift code names any URL other than the two APNs hosts and loopback names (the hooks' `http://localhost/…` goes through the hook socket, never the network). |
| Encrypted, paired devices only | Mutual TLS 1.3 with SPKI pinning on both sides. An unpaired certificate is dropped during the handshake. The device id in `Hello` must match the verified SPKI. |
| Local admin stays local | The Unix socket is 0600 and checks the peer uid. Session creation and host administration are local-only in v1. |
| Approval integrity | An approval is answered at most once, by an authenticated paired device, bound to its session and request id. Stale or replayed answers are rejected. An unanswered approval **never** auto-approves. |
| Secrets in the Keychain | Private keys, the APNs `.p8` key, the hook bearer token and pairing secrets never touch the repository or a plain file. |
| Content-free push | APNs payloads carry only opaque ids and a fixed sentence. A test feeds a real `PermissionRequest` through the host and checks the payload for the tool, command, path, project and session name. |
| Hook listener | A Unix socket in the 0700 data directory (`hooks.sock`, 0600, peer uid checked at accept), never a TCP port: no other user or sandboxed app can bind it first and read prompts or answer `allow`. Bearer token checked on the request head (a wrong one gets 401 before any body is read), plus `X-Tether-Session`; at most 32 connections. Unknown sessions get "no decision" immediately. |
| Resource bounds | Terminal sizes are clamped to 1000 × 500. A peer that stops reading is disconnected once more than 1 MiB of answers to its own requests is queued while a write has been stuck for 10 s (32 MiB at most in any case); a slow reader is never cut. |

## Claude Code hooks and approvals

Spec: [`docs/contracts/hook-api-v1.md`](docs/contracts/hook-api-v1.md); events: [`docs/contracts/agent-events-v1.md`](docs/contracts/agent-events-v1.md).

- **Install.** Settings → Agents in the Mac app shows the exact diff it will apply to `~/.claude/settings.json`, then merges it. The installer is idempotent, reversible, tags its own entries and backs the file up first, so it coexists with other hooks and status lines. The same installer runs from the command line: `tetherd hooks status|install|uninstall` or `tether-hooks …` (`--dry-run`, `--json`).
- **Command hooks.** Every hook is a `command` hook. Outside a Tether session (no `TETHER_SESSION_ID`, or no socket at `TETHER_HOOK_SOCKET`) it exits 0 at once and prints nothing, so other Claude Code sessions on the Mac reach nothing. Inside one it posts its input with `curl --unix-socket "$TETHER_HOOK_SOCKET"`, reading the token from the environment (never argv). Installing over an earlier Tether replaces its loopback `http` entries; the diff shows it. Until then the menu bar panel and a launch alert say "Claude Code hooks need an update" ("Review update…" opens that diff), and `tetherd` holds the earlier port `127.0.0.1:7342` itself, answering every request with an empty 200 (no decision), so no other process can bind it and answer `allow`; it releases the port once the earlier entries are gone. It never edits Claude Code's settings on its own.
- **Events.** `SessionStart`, `UserPromptSubmit`, `PostToolUse`, `Notification`, `Stop`, `SubagentStop` and `SessionEnd` post to `/v1/claude/event` (curl gives up after 2 s, the hook after 5 s) and never print; the listener answers at once. Events become normalized `AgentEvent`s. A state machine on the host folds them into the agent state shown everywhere. A session that stays "working" without any hook event for `hook_silent_seconds` (60 s by default) is marked as silent.
- **Approvals.** `PermissionRequest` posts to `/v1/claude/permission` and prints the host's answer. The `ApprovalBroker` parks the request, sends `ApprovalRequest` to connected clients, pushes to the others, and answers Claude Code with `allow` or `deny` once a paired device decides.
- **Never blocks you.** The host answers "no decision" (an empty 2xx, so Claude Code shows its normal local prompt) when the session is not a Tether session, when no device can answer, or when the session is focused on the Mac. If `tetherd` is down, or the token is wrong, the hook prints nothing and exits 0, and the local prompt appears. The hook is never configured to fail closed.

Codex, OpenCode and other agents run fine as sessions; only Claude Code has hooks, agent state and approvals in v1.

## Push notifications

Spec: [`docs/contracts/push-payload.md`](docs/contracts/push-payload.md).

- The Mac calls `api.push.apple.com` (or the sandbox host) over HTTP/2 with an ES256 JWT minted from your `.p8` key. One token is reused for 40 minutes.
- Three kinds, one fixed sentence each: approval ("A session needs your approval", time-sensitive), waiting for input, and error. Each goes only to paired devices that have no live connection.
- Rate limits per host: the same session and kind not again within 30 s; at most 6 pushes per device per minute.
- v1 alerts have **no Approve/Deny actions**: tapping the alert opens the app on the request, and the decision is taken there.

**If you build Tether yourself**, push works only with your own Apple Developer team: your bundle id, your APNs key. Import it once in Settings → Notifications on the Mac (Team ID, Key ID, `.p8`) or with `tether-push import-key --team-id … --key-id … --p8 …`. Without a key, everything else works and the cockpit still shows pending approvals.

## Host storage

Layout contract: [`docs/contracts/host-storage.md`](docs/contracts/host-storage.md). Everything lives in `~/Library/Application Support/Tether/` (0700), JSON files and logs only, no database:

| Path | Content |
|---|---|
| `host.json` | Settings: `ring_bytes` (8 MiB), `journal_cap_bytes` (64 MiB), `tsp_port` (7341), `hook_silent_seconds` (60)… |
| `devices.json` | Paired devices: id, name, SPKI hash, push token and environment |
| `events.jsonl` | Agent event log, rotated at 16 MiB |
| `metrics.jsonl` | Local measurements such as resume timings (never uploaded) |
| `sessions/<id>/meta.json`, `scrollback.log` | Per-session metadata and scrollback journal |
| `tetherd.sock` | The local TSP socket |
| `hooks.sock` | The Claude Code hook socket (0600; the hooks reach it with `curl --unix-socket`) |

The ports and the `fr.lauriat.tether` bundle prefix are current defaults, not final values.

## Build

Requirements: Apple Silicon Mac, **Xcode 27.1** (Swift 6.4), **XcodeGen** 2.46, iOS 27.2 simulator runtime for the iOS app.

```sh
git clone https://github.com/vincentlauriat/tether.git   # planned location
cd tether
brew install xcodegen                                     # if needed
xcodegen generate                                         # writes Tether.xcodeproj from project.yml

# macOS app (embeds tetherd and its LaunchAgent plist)
xcodebuild -project Tether.xcodeproj -scheme TetherMac -configuration Debug build

# Tether Remote, the Mac client of remote hosts (no tetherd inside)
xcodebuild -project Tether.xcodeproj -scheme TetherRemote -configuration Debug build

# Tether Remote release: Developer ID signed, notarized and stapled release/TetherRemote-<version>.dmg
Scripts/release-remote.sh 0.1.0                   # SKIP_NOTARIZE=1 for a local, unnotarized dry run

# iOS app on a simulator
xcodebuild -project Tether.xcodeproj -scheme TetheriOS \
  -destination 'generic/platform=iOS Simulator' build
```

Notes:

- The first build asks you to trust the SwiftTerm build-tool plugins in Xcode.
- `project.yml` ships with ad-hoc signing (`CODE_SIGN_IDENTITY: "-"`, empty `DEVELOPMENT_TEAM`). To run on a real iPhone, or to use push, set your own team and bundle identifiers.
- On a real iPhone or iPad: register the App ID `fr.lauriat.tether.ios` (App Groups with `group.fr.lauriat.tether`, Push Notifications, Time Sensitive Notifications) and the device on the developer portal, download an iOS App Development profile, then run `Scripts/install-ios-device.sh <device-udid> <profile.mobileprovision>` (hardware UDID from `xcrun xctrace list devices`). It builds unsigned, signs with the profile, a matching keychain identity and the entitlements, and installs with `devicectl`; no Xcode account is needed.
- The app icon is a layered Icon Composer file, `Resources/AppIcon.icon` (the tether glyph in teal on the night field), shared by the Mac and iOS targets.
- The packages build on their own: `swift build --package-path Packages/TetherHost`.
- Tether Remote has its own version (`MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` on the `TetherRemote` target in `project.yml`). `Scripts/release-remote.sh <version>` regenerates the project, builds Release into `DERIVED_DATA` (default `build/DerivedData-remote`), stops if the built `CFBundleShortVersionString` differs from `<version>`, signs nested code then the app (hardened runtime, secure timestamp), builds a UDZO DMG with an `/Applications` link, submits it to `notarytool --wait` (it must answer Accepted), then staples and validates it. Credentials: the shared `AppliMacVincentGithub` notarytool profile, or an App Store Connect API key.

## Run

1. Copy Tether to /Applications and launch it. It lives in the menu bar (the Dock icon shows only while one of its windows is open), registers `tetherd` as a Login Item and, on the first launch from /Applications, opens itself at login (turn it off in Settings → General). Approve both in System Settings → General → Login Items if macOS asks.
2. ⌘N (or the `+` button) starts a session: Claude Code or any command, in a directory.
3. Settings → Agents → install the Claude Code hooks (review the diff first).
4. Menu bar → **Pair Device…** (or Settings → Devices → Pair a Device…): scan the QR code with the iPhone app. The code is valid 5 minutes.
5. Optional: Settings → Notifications → import your APNs key for push.

For development, `tetherd` runs headless with isolation flags: `--data-dir DIR`, `--keystore memory`, `--no-bonjour`, `--loopback-only`, `--tsp-port`, `--hook-socket PATH`, `--push-record FILE` (records pushes to a file instead of calling APNs). This is how every smoke and end-to-end script runs, without touching the real Application Support folder or Keychain.

## Tests and gates

| Command | What it checks |
|---|---|
| `swift test --package-path Packages/TetherCore` (and `TetherHost`, `TetherClient`, `TetherUI`) | Unit and integration tests per package: codec, rings, state machines, pairing proof, TLS, PTYs, hook listener, approval broker, push payloads |
| `xcodebuild -scheme TetherMac test` | Mac app tests |
| `Scripts/test-ios.sh` | iOS app tests on a simulator picked at run time |
| `Scripts/smoke-tetherd.sh` | Headless `tetherd`: listeners bound to loopback only, a client creates, attaches to and kills a session |
| `Scripts/e2e-ios-*.sh` | Simulator end to end: pairing, terminal, resume, size, clipboard, iPad, Duo, cockpit, push |
| `Scripts/e2e-mac-*.sh` | Mac end to end: cockpit, approvals, hooks, push |
| `Scripts/check-boundaries.sh` | Module dependency direction |
| `Scripts/check-licenses.sh` | Every resolved or vendored package is in `THIRD_PARTY.md` with an allowed licence |
| `Scripts/check-telemetry.sh` | No telemetry SDK, no outbound URL except APNs and loopback |
| `Scripts/release-remote.sh <version>` | Tether Remote's notarized DMG in `release/` (`SKIP_NOTARIZE=1`: signed only) |
| `Scripts/install-ios-device.sh` | Builds TetheriOS and installs it on a real device with a downloaded development profile |
| `Scripts/resume-report.sh` | Median and p90 resume time per address kind, from a local `metrics.jsonl` |

The end-to-end scripts create their own temporary data directory, simulator and shell, and delete them afterwards.

## Project layout

```
Tether/
├── project.yml                 XcodeGen spec (targets TetherMac, tetherd, TetheriOS, TetherRemote and their tests)
├── Apps/
│   ├── TetherMac/              macOS menu bar app (cockpit, terminal windows, settings, LaunchAgent plist)
│   ├── TetherRemote/           Tether Remote: Mac client of remote hosts (sidebar, split panes, windows, notification panel)
│   ├── tetherd/                daemon entry point (also `tetherd hooks …`)
│   ├── TetheriOS/              iPhone / iPad / Duo app
│   └── TetherMacTests/, TetheriOSTests/
├── Packages/
│   ├── TetherCore/             TetherCore + TetherTransport
│   ├── TetherHost/             TetherHost + tether-hooks + tether-push
│   ├── TetherClient/
│   └── TetherUI/
├── Vendor/SwiftTerm/           pinned SwiftTerm 1.99.4 (MIT)
├── Resources/AppIcon.icon/     layered app icon (Icon Composer), Mac and iOS
├── Scripts/                    gates, smoke and end-to-end scripts
├── docs/
│   ├── protocol/               tsp-v1.md, pairing-v1.md
│   ├── contracts/              hook-api, agent-events, push-payload, host-storage
│   ├── screenshots/            end-to-end captures
│   └── index.html, assets/     project page
├── spikes/                     throwaway experiments (mutual TLS identity)
├── ARCHITECTURE_EN.md          architecture summary (French mirror: ARCHITECTURE.md)
├── THIRD_PARTY.md              dependency and licence table
└── _bmad-output/               product brief, research, PRD, UX system, architecture spine, tickets
```

## Roadmap

v1 is four epics. Status from the project's task list; "hitl" means a check that needs a person and real hardware.

**E01, host session daemon (macOS)**
- [x] 1.1 Project skeleton, SwiftTerm vendored, `xcodebuild` green
- [x] 1.3 TSP v1 codec
- [x] 1.4 Persistent PTYs, ring and journal
- [x] 1.5 Unix-socket client
- [x] 1.6 Mac app and LaunchAgent (code done; Login Item hitl pending)
- [x] 1.7 Terminal windows on the Mac
- [x] 1.8 Mutual TLS listener and Bonjour
- [x] 1.9 Pairing (library and UI)
- [ ] 1.10 Soak test for session survival (hitl)

**E02, iOS / iPadOS client**
- [x] 2.1 Pair by QR (simulator end to end; real iPhone hitl)
- [x] 2.2 Live terminal
- [x] 2.3 Resume (real-device timings hitl)
- [x] 2.4 Gestures, clipboard, paste
- [x] 2.5 Terminal size ownership
- [x] 2.6 iPad split view
- [x] 2.7 iPhone Duo

**E03, agent hooks, approvals and push**
- [x] 3.1 Claude Code hook events
- [x] 3.2 Hook installer: Mac Settings → Agents, reviewed diff, guarded write (real install on the owner's Mac pending)
- [x] 3.3 Approval answered in the iPhone app (verified end to end in the simulator)
- [ ] 3.4 Approvals reach the iPhone through APNs (Mac key import, iOS registration and tap routing done; real-device check with the owner's team pending)
- [ ] 3.5 Two-week run reading the approval targets (hitl)

**E04, multi-agent cockpit**
- [x] 4.1 Mac cockpit
- [x] 4.2 Mac approvals
- [x] 4.3 iOS cockpit
- [ ] 4.4 Timed trials (hitl)

**Tether Remote, Mac client of remote hosts** (after v1)
- [x] 5.1 Pair by link, cmux-style sidebar, live terminal
- [x] 5.2 Attention marks, notification panel, New Session / Restart / Delete
- [x] 5.3 Split panes, several windows, layout restored at launch, `Scripts/release-remote.sh` (TetherRemote-0.1.0.dmg notarized and stapled locally, not published yet; check on a fresh Mac pending)

**Later** (not in v1): Chat View, diff viewer, dev-server preview, file browser, dictation, Apple Watch, Live Activities, remote Linux hosts and Mac-to-Mac, themes, worktree and task board, encrypted push payloads with notification actions, PTYs that survive a daemon restart.

v1 targets (proposals, not yet measured): resume within 3 s on LAN and 5 s over Tailscale (p90); approval round trip within 10 s (p90, think time excluded); zero third-party destinations in a 24 h capture.

## Known limits of v1

- **PTYs do not survive a restart of `tetherd`** (crash or manual restart). Sessions end cleanly and their scrollback stays on disk. A per-session holder process is planned later.
- A **sleeping Mac is unreachable**: nothing can wake it without a server, by design. Pushes go out when it wakes.
- Resume is byte-exact within the 8 MiB ring; older gaps are repainted from the host's screen, not replayed.
- Push requires your own Apple Developer team and APNs key; no Tether relay exists.
- Notification alerts carry no Approve/Deny buttons yet.
- Remote clients start sessions only on a host that lists `session.create` (and browse folders only with `folder.list`).
- Claude Code is the only agent with hooks and approvals.

## Design documents

- [`ARCHITECTURE_EN.md`](ARCHITECTURE_EN.md): decisions AD-1 to AD-20 in one page.
- `_bmad-output/initiative-tether-v1/`: product brief, technical research (terminal, transport, push, hooks), PRD with OKRs and invariants, UX system (`DESIGN.md`, `EXPERIENCE.md`), architecture spine, epics and stories.
- `docs/protocol/` and `docs/contracts/`: the wire and file formats, the reference for any change.

## Licence

[MIT](LICENSE) © 2026 Vincent Lauriat. Third-party licences: [`THIRD_PARTY.md`](THIRD_PARTY.md).
