# Tether — Technical research (v1 input)

Date: 2026-12-01. Scope: the technology choices behind the v1 vertical slice described in `product-brief.md`. That slice is a macOS host daemon with persistent PTYs, an iOS client rendering a live terminal over LAN or Tailscale, a Claude Code hook, a push/approval round-trip, and both targets building with `xcodebuild`.
Licensing constraint: shipped binaries should stay App-Store-compatible, so MIT, Apache-2.0 and BSD are acceptable and GPL/AGPL are not. In practice this constraint binds the **iOS app** and the **Mac client UI**. The Mac host daemon spawns arbitrary shells and must run unsandboxed, so it ships as Developer ID only (see §4).

Markers: **[verified]** means checked against a primary source (docs, repo, or GitHub API) during this research. **[unverified]** means plausible but still to be confirmed during implementation.

---

## 0. Recommendations (TL;DR)

| # | Area | Recommendation | Why |
|---|------|----------------|-----|
| 1 | Terminal view (iOS + macOS) | **SwiftTerm** (MIT), pinned to an **exact** version (currently v1.99.4, the 2.0 transition line; APIs are breaking). Use it with its Metal renderer and its iOS accessory bar. Keep **libghostty-vt 1.0** (MIT) as a watch item or a future engine swap. | It is the only mature Swift-native view with UIKit, AppKit and SwiftUI support. Other assets: xterm conformance (esctest), Sixel, Kitty and iTerm2 images, a Metal backend, and a headless mode. It ships in Secure ShellFish, La Terminal and CodeEdit. libghostty-vt has no renderer and iOS embedding is community-only. |
| 2 | SSH | **Not needed for v1.** The iOS client talks to the Mac daemon over Tether's own protocol. For the later "remote Linux hosts" epic, use **Citadel** (MIT; built on Apple **swift-nio-ssh** 0.15.2, Apache-2.0). Pin versions, because RSA comes through a NIOSSH fork. | swift-nio-ssh is a low-level library offering Ed25519, ECDSA, x25519, AES-GCM, PTY, exec and direct-tcpip. Citadel adds a client API, `jump(to:)`, SFTP and OpenSSH key parsing. NMSSH (MIT, last push March 2024) and SwiftSH are stale. |
| 3 | Roaming / persistence | **No mosh** (GPL-3). Use a **custom resumable protocol** over **TCP + TLS 1.3** (Network.framework), modelled on **Eternal Terminal** (Apache-2.0): byte-offset sequence numbers in both directions, a host ring buffer, and a screen-snapshot fallback rendered by a host-side headless terminal. **No QUIC in v1.** | Mosh is GPL-3 with only an "iOS waiver" that does not remove the source obligation. QUIC path migration crashed in libquic on iOS 26, and Apple DTS advises holding off on QUIC with the new APIs. A network change becomes reconnect + resume, which is simple and robust. |
| 4 | Host daemon | A **non-sandboxed, Developer ID** helper registered with **`SMAppService.agent(plistName:)`**. The plist lives in `Contents/Library/LaunchAgents/` and uses `BundleProgram`. Spawn PTYs with **`forkpty` followed immediately by `execve`**, preparing all arguments before the fork, the way SwiftTerm `Pty.swift` does. Use **Bonjour** (`_tether._tcp`) for LAN, plus manual or MagicDNS hosts for Tailscale. | A LaunchAgent survives app quit, starts at login and stays per-user. The host has to spawn user shells, so a sandbox is impossible. Bonjour does not cross Tailscale. |
| 5 | Pairing / auth / E2E | **TLS 1.3 with self-signed identities on both sides and mutual pinning.** The Mac shows a QR code holding host ID, addresses, port, the **SPKI SHA-256** of its cert, and a one-time pairing secret. The phone pins the SPKI in `sec_protocol_options_set_verify_block` and enrols its own client cert. Private keys go in the Keychain (Secure Enclave where possible). | No maintained Swift Noise library exists: OuterCorner/Noise wraps noise-c with OpenSSL, and swift-libp2p-noise is "untested". TLS comes with Network.framework. **Prototype first:** minting a cert (apple/swift-certificates) and turning it into a `SecIdentity` is a known friction point. TLS-PSK is an alternative, but TLS 1.3 PSK problems have been reported. |
| 6 | Push (zero third-party server) | The **Mac host calls APNs directly** over HTTP/2 using `URLSession`, with the owner's **.p8 key** (ES256 JWT, refreshed every 20–60 min) stored in the Keychain. Use alert pushes with `UNNotificationCategory` actions (Approve/Deny; Approve with `.authenticationRequired`), Live Activities through **push-to-start** (iOS 17.2+) and **update** tokens, and `interruption-level: time-sensitive` for approvals. | It works, with one hard limit: **only the key owner's team and bundle ID can push** (see §5 caveats). That fits "personal first". An App Store build for strangers would need a relay or a per-user build. |
| 7 | Approvals from Claude Code | Use a **`PermissionRequest` hook of `type: "http"`** pointed at the daemon's **loopback** port, with an explicit `timeout` (the default is already 600 s). The daemon holds the request open until the phone answers, then returns `{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"\|"deny",...}}}`. **Do not** set `onFailure: "block"`: if the daemon is down, the connection error is non-blocking and the normal local prompt appears (fail-safe). | The hook can wait synchronously for a remote decision. Use `Notification`, `Stop`, `SubagentStop`, `SessionStart` and `SessionEnd` hooks for events and pushes. Codex has nearly identical `PreToolUse` and `PermissionRequest` hooks. OpenCode uses JS/TS plugins. |
| 8 | Usage / rate limits | A **statusLine wrapper**. It receives Claude Code's statusLine JSON, forwards `rate_limits.five_hour/seven_day.{used_percentage,resets_at}` to the daemon over loopback, then **chains** to the user's existing statusLine command and prints its output. Fall back to parsing `~/.claude/projects/**/*.jsonl` (ccusage-style, MIT) for token and cost history. | This is an official, documented field. It is present only for Pro, Max and Ultra subscribers, and only after the first API response. |
| 9 | Installer hygiene | The hook and statusLine installers must **merge** into `~/.claude/settings.json` (and `~/.codex/config.toml` or `hooks.json`), never overwrite it. Make install idempotent, tag Tether entries so they can be removed, and back the file up first. | This machine already runs OMC and superpowers hooks and probably an OMC HUD statusLine. |

---

## 1. Terminal emulator view (iOS + macOS)

### SwiftTerm (recommended)
- **License:** MIT [verified, GitHub API `license.spdx_id = MIT`]. Repo: https://github.com/migueldeicaza/SwiftTerm
- **Version:** the latest release is **v1.99.4** (24 Nov 2026), part of the 1.99.x series that previews **2.0**. In the maintainer's words, "2.0 is a major performance upgrade, but it came at the expense of changing some APIs". 1.x lives on the `v1.x` branch [verified, https://github.com/migueldeicaza/SwiftTerm/releases]. → **Pin an exact version** and expect API churn until 2.0 ships.
- **Features** [verified, README]: xterm/VT100 emulation tested with the esctest conformance suite; ANSI, 256-colour and TrueColor; mouse reporting; Sixel, Kitty graphics and iTerm2 inline images; Kitty clipboard. Optional **GPU rendering via Metal on macOS, iOS and visionOS** (`MetalTerminalRenderer`; Metal fixes landed in 1.99.1–1.99.4). It also has **headless** use, WebAssembly and Embedded Swift targets.
- **iOS specifics** [verified, repo tree `Sources/SwiftTerm/iOS/`]: `iOSTerminalView.swift`, `iOSAccessoryView.swift` (keyboard accessory bar with Esc, Ctrl, Tab, `~ | / -`, a touch/mouse-mode toggle and a keyboard dismiss button, verified in source), `iOSKeyboardView.swift`, `iOSTextInput.swift` (UITextInput/IME; Korean composition fixed in 1.99.4), `iOSCaretView.swift`, and `SwiftUITerminalView.swift` (SwiftUI wrapper). Pointer mouse reporting and Ctrl-in-Meta chords arrived in 1.99.1.
- **OSC 52:** the README does not mention it [unverified]. Check the OSC handler, and add it through the delegate if missing (Moshi lists it as a feature).
- **Used by:** Secure ShellFish, La Terminal, CodeEdit [verified, README].
- **Swift 6:** Swift Package Index builds report 0 Swift 6 data-race errors on Swift 6.3 [https://swiftpackageindex.com/builds/885C7793-8DCF-4CBF-93B8-A5B5ADEDD08B].
- **Host-side bonus:** the same package gives the daemon a **headless terminal** per PTY. It can render a screen snapshot for resume (§3), extract the title and cwd, and feed a future "Chat View".

### libghostty / Ghostty
- Ghostty is MIT [verified, GitHub API]. **libghostty-vt 1.0** shipped on 6 Nov 2026 as a stable, zero-dependency **C ABI for VT parsing + terminal state**. It has **no renderer and no PTY management**, and community Swift bindings exist [https://mitchellh.com/writing/libghostty-is-coming, https://runtimewire.com/article/libghostty-1-0-mitchell-hashimoto-stable-c-abi, https://www.oflight.co.jp/en/columns/libghostty-1-0-embeddable-terminal-library-2026].
- The full GPU-rendering libghostty (GhosttyKit) on iOS exists only through **community** packages, for example Lakr233/libghostty-spm (macOS 13+, iOS 16+, prebuilt XCFramework) [https://swiftpackageregistry.com/Lakr233/libghostty-spm]. The Ghostty roadmap still marks the cross-platform embeddable libghostty as not complete [https://github.com/ghostty-org/ghostty]. gterm notes that iOS needs a pass-through IO backend because iOS cannot fork a shell [https://madeye.github.io/gterm/].
- **Verdict:** not for v1. It could replace SwiftTerm's parser later (for performance or fidelity) behind a `TerminalEngine` protocol.

### Others
Blink Shell uses hterm/xterm.js inside a WebView, and its codebase is GPL-3, so it is excluded. xterm.js in WKWebView (MIT) is a fallback but not native. **Recommendation: SwiftTerm, wrapped behind a thin `TerminalSurface` protocol.**

## 2. SSH client libraries (later epic: remote Linux hosts)

v1 does **not** need SSH: the client speaks Tether's protocol to the Mac daemon.

| Library | License | Status | Notes |
|---|---|---|---|
| **apple/swift-nio-ssh** | Apache-2.0 | **0.15.2** (23 Nov 2026) [verified, GitHub API] | A low-level set of "building blocks" (`NIOSSHHandler`), not a finished client. Algorithms: x25519 KEX, Ed25519 and ECDSA P-256/384/521 keys, AES-GCM. **No RSA, no ChaCha20.** Features: session channels with shell/exec, **PTY requests**, env, window-change, signals, exit status, direct-tcpip and remote forwarding, password and public-key auth. Agent forwarding and jump hosts are not built in [https://github.com/apple/swift-nio-ssh]. |
| **orlandos-nl/Citadel** | MIT [verified] | Tags 0.12.x, last push June 2026 | High-level client and server over NIOSSH: `withPTY` / `withTTY`, exec, **SFTP** client and server, direct-tcpip, **`jump(to:)` jump hosts (chainable)**, and OpenSSH key parsing (Ed25519 via `Curve25519.Signing`, RSA via `Insecure.RSA`). RSA support **depends on a NIOSSH fork**, so pin versions. No ssh-agent [https://github.com/orlandos-nl/Citadel]. |
| NMSSH (Obj-C, libssh2) | MIT [verified] | Last push **March 2024** | Stale. It also drags in libssh2 (BSD-3) + OpenSSL builds. |
| SwiftSH / Shout (libssh2) | MIT | Unmaintained (>2 years) | [https://github.com/Frugghi/SwiftSH] |

**Recommendation:** use Citadel when the remote-host epic starts, and fall back to raw swift-nio-ssh where Citadel's API is too coarse (for example window-change on PTY). Many servers still accept Ed25519 keys, which covers the modern default. For RSA-only legacy hosts, accept the NIOSSH fork or defer support. Store keys in the Keychain behind Face ID (Secure Enclave P-256 keys work as ECDSA SSH keys).

## 3. Mosh / roaming and the resumable session protocol

### Mosh
- Mosh is **GPL-3** with an OpenSSL exception and a `COPYING.iOS` **non-enforcement pledge** for App Store conflicts. The pledge does not remove the obligation to provide source for the whole app [https://sources.debian.org/src/mosh/1.2.4a-1/COPYING.iOS, https://mailman.mit.edu/pipermail/mosh-devel/2015-November/001173.html]. Blink's iOS mosh library is GPL-3 [https://github.com/blinksh/mosh]. **Excluded.**
- **Eternal Terminal** (ET) is **Apache-2.0** [verified, GitHub API]. Its design: a `BackedReader` counts bytes received, and a `BackedWriter` keeps a buffer of sent bytes. On reconnect each side reports its count and the peer resends the difference [https://mistertea.github.io/EternalTerminal/howitworks]. Its Rust port et.rs is Apache-2 and wire-compatible with protocol v6; another port, etr, is GPL-3. **We borrow the design, not the code.**

### QUIC
- Network.framework models a QUIC connection as an `NWConnectionGroup`, with each stream exposed as an `NWConnection` [https://developer.apple.com/forums/thread/780379, https://developer.apple.com/documentation/network/nwprotocolquic].
- Reported **libquic crash during path migration on iOS 26** (Wi-Fi ↔ cellular) [https://developer.apple.com/forums/thread/829484]. Apple DTS advises **holding off on QUIC with the iOS 26 NetworkConnection/NetworkListener APIs** [https://developer.apple.com/forums/thread/791774].
- **Verdict:** use TCP + TLS 1.3 for v1 and design the protocol to be transport-agnostic. A QUIC transport can be added later.

### WebSocket over Tailscale
This is possible (`URLSessionWebSocketTask` / `NWProtocolWebSocket`), but WebSocket adds nothing over framed TLS-TCP for a native client. Tailscale is simply the IP path: Tether listens on all interfaces, or only on the `100.x` and LAN interfaces.

### Recommended design: the Tether Session Protocol (TSP v0)

**Host (Mac daemon), per session:**
- Holds the PTY master fd, the child pid, a `SessionID` (UUIDv7) and metadata: agent kind, cwd, worktree, title, and the hook state (idle, running, awaiting approval).
- **Output log:** a ring buffer of PTY output bytes (for example 4–16 MiB per session, configurable), indexed by a **monotonic 64-bit byte offset** `outSeq`. A spill-to-disk journal (`~/Library/Application Support/Tether/sessions/<id>/`) is optional, so sessions and scrollback survive a daemon restart where possible. Note that the **PTY itself cannot survive a daemon crash** unless a separate tiny per-session holder process owns the fd (the tmux/abduco model). For v1, see the risks section: prefer one small `tether-pty-holder` child per session that keeps the master fd, so the main daemon can restart and re-attach through fd-passing over a Unix socket (`SCM_RIGHTS`).
- **Headless terminal** (SwiftTerm headless) fed with the same bytes. It produces a **screen snapshot** (cells + attributes + cursor + modes, or simply a VT re-paint stream) at offset `snapSeq`.

**Framing:** length-prefixed binary frames over TLS (`type:u8 | len:u32 | payload`). A versioned `Hello` comes first. Control messages use CBOR or JSON, and data frames use raw bytes.

**Messages (minimum):**
- `Hello{protoVer, deviceID, lastSeen: [SessionID: outAck]}` → `Welcome{hostID, sessions[]}`.
- `Attach{sessionID, fromOutSeq, inSeqNext}` → the host replies with one of:
  - `Replay{fromOutSeq, bytes}` when `fromOutSeq ≥ ringStart`, by delta, followed by live streaming;
  - `Snapshot{atOutSeq, vtRepaint}` followed by live streaming when the offset has fallen out of the ring. The client resets its terminal and applies the repaint.
- `Output{outSeq, bytes}` (host→client) and `Ack{outSeq}` (client→host, periodic or batched; drives flow control and lets the host pace slow clients).
- `Input{inSeq, bytes}` (client→host). The host keeps `lastAppliedInSeq` per (device, session) and **drops duplicates** on resend after reconnect, so keystrokes are never typed twice. The client keeps unacked input until `InputAck{inSeq}` arrives.
- `Resize{cols, rows}`. **Size ownership policy:** the most recently active interactive client owns the size (tmux "latest" policy). Other clients render letter-boxed or with a scaled font. The Mac's own client takes over when focused.
- `Event{...}` for hook and agent state (approval requested or resolved, turn complete, usage update), each with its own `evSeq` so the cockpit is resumable too.
- `Approve{requestID, decision, updatedInput?}` (client→host), idempotent by `requestID`.
- `Ping` / `Pong` keep-alive every ~10–15 s, so a dead path is detected quickly. Use `NWPathMonitor` and `betterPathUpdateHandler` to trigger a reconnect immediately on network change.

**Multiplexing:** one TLS connection carries all sessions, which risks head-of-line blocking. Send `Replay` and `Snapshot` in bounded chunks (for example 64 KiB), and give `Input`, `Approve` and `Event` frames priority in the send queue.

**Reconnect:** on path change or socket error, reconnect with exponential backoff (plus jitter, capped at around 5 s while foreground), send `Hello` with the last `outAck` per session, and resume. A hop like Wi-Fi → cellular → Tailscale then costs about one RTT plus the TLS resumption handshake (TLS 1.3 session tickets).

**Backgrounded iOS:** iOS suspends sockets shortly after backgrounding. There is no general background mode for this (VoIP/PushKit is not permitted for this use). **APNs is the only way to reach a backgrounded phone** (§5). On foreground, the client resumes from `outAck`.

## 4. macOS host daemon

### PTY hosting in Swift
- **SwiftTerm** `Pty.swift` uses **`forkpty`** and then **`execve` right away**, prepares all C strings before the fork, and calls only async-signal-safe functions between fork and exec. It sets close-on-exec on the master afterwards, since forkpty cannot do it atomically [verified, `Sources/SwiftTerm/Pty.swift` lines ~98–141; `LocalProcess.swift` documents "This implementation uses forkpty"]. Forking a multithreaded Swift process is **only safe in that pattern** (no allocation, no locks, no Swift runtime calls in the child).
- `posix_spawn` + `openpty` cannot make the slave the **controlling terminal** on macOS. BSD semantics require `TIOCSCTTY` in the child, which `posix_spawn` file actions cannot express [unverified for macOS 27; `POSIX_SPAWN_SETSID` exists]. → **Reuse the SwiftTerm `Pty`/`LocalProcess` approach** (or vendor its logic), and spawn agents via the user's login shell (`$SHELL -l -c 'claude …'`) so PATH, nvm and similar match the user's Terminal.
- Set `TERM=xterm-256color`, `COLORTERM=truecolor`, and `TETHER_SESSION_ID=<uuid>` so the hooks can correlate events to sessions. Hook input gives only `session_id` and `cwd`. An **http hook sends only the POST body plus the headers it declares**, so the env var has to be forwarded explicitly as a header (`"X-Tether-Session": "$TETHER_SESSION_ID"`, listed in `allowedEnvVars`). See §6. Use `TIOCSWINSZ` for resizes.
- **Daemon crash resilience:** use a small **per-session holder process** that owns the master fd, so the main daemon can restart or upgrade without killing the agents (fd-passing via `SCM_RIGHTS`). This is the core of differentiator #1 ("no tmux").

### Lifecycle: LaunchAgent via SMAppService
- `SMAppService.agent(plistName:)` (macOS 13+) registers a per-user LaunchAgent whose plist ships in `Tether.app/Contents/Library/LaunchAgents/`. The plist uses **`BundleProgram`** (a path relative to the bundle, for example `Contents/MacOS/tetherd`), not `Program`. Re-register after updates (unregister → register). The user approves it in System Settings ▸ Login Items [https://developer.apple.com/documentation/servicemanagement/smappservice, https://developer.apple.com/documentation/servicemanagement/updating-helper-executables-from-earlier-versions-of-macos, https://developer.apple.com/forums/thread/779379].
- Use `SMAppService.mainApp` for "open the Mac UI at login" if wanted. Use the agent, not a login item, for the daemon: it must run without UI and be relaunched by launchd (`KeepAlive`).
- Keep the Mac UI and daemon talking over a Unix domain socket in `~/Library/Application Support/Tether/` (mode 0600) or XPC (`MachServices` in the plist).

### Sandbox
- The daemon must exec arbitrary user binaries (claude, codex, opencode, git) in the user's home and repos. **The App Sandbox is incompatible with this**, so ship the app as **Developer ID + Hardened Runtime + notarised**, not Mac App Store. The Mac *client* UI could be sandboxed in a separate MAS build later, but the host cannot.
- The Hardened Runtime needs no special entitlements for forkpty. Network server use is fine outside the sandbox. Expect the macOS **Local Network** privacy prompt on the Mac as well when accepting LAN connections [unverified on macOS 27].

### Discovery
- Advertise with `NWListener` + `NWListener.Service(type: "_tether._tcp")` and browse on iOS with `NWBrowser`. iOS needs **`NSLocalNetworkUsageDescription`** and **`NSBonjourServices = ["_tether._tcp"]`** in Info.plist, or browsing fails silently.
- **Bonjour does not traverse Tailscale.** Store paired hosts with all known addresses (LAN IP, `100.x` Tailscale IP, MagicDNS name) in the pairing payload, and try them in parallel (happy-eyeballs style).

### Pairing and auth
- **Noise:** no maintained CryptoKit-based Swift implementation was found. OuterCorner/Noise is an Obj-C wrapper over noise-c + OpenSSL; swift-libp2p-noise uses swift-crypto and says its handshake is untested [https://www.github.com/OuterCorner/Noise, https://github.com/swift-libp2p/swift-libp2p-noise]. Writing Noise XX on CryptoKit (`Curve25519.KeyAgreement`, `ChaChaPoly`, HKDF) is feasible, but it is custom crypto, so avoid it in v1.
- **Recommended: mutual TLS 1.3 with pinned self-signed identities** (Network.framework `NWProtocolTLS.Options`):
  1. On first run the Mac generates a P-256 identity (Keychain, non-exportable) and a self-signed cert, for example with **apple/swift-certificates** (Apache-2.0).
  2. The Mac shows a **QR code**: `tether://pair?host=<hostID>&addrs=…&port=…&spki=<sha256>&otp=<128-bit one-time secret>&exp=<ts>`.
  3. The phone generates its own P-256 identity and connects, pinning the host SPKI in `sec_protocol_options_set_verify_block` (compare the leaf SPKI hash, then complete with true/false) [https://developer.apple.com/forums/thread/104018, https://developer.apple.com/forums/thread/711114].
  4. Inside that pinned channel the phone proves the OTP (HMAC over the channel binding / exported keying material [unverified API availability]) and registers its client-cert SPKI and its APNs tokens. Every later connection is mutually pinned, with the client cert required by the host's verify block.
- **Prototype risk:** building a `SecIdentity` from a CryptoKit/Keychain key + DER cert for `sec_protocol_options_set_local_identity` is a known friction point. Spike it first. **Alternative:** TLS-PSK (`sec_protocol_options_add_pre_shared_key`) with the PSK derived from the pairing secret. Some developers report TLS 1.3 PSK failing to connect, and failure detection is weak [https://developer.apple.com/forums/thread/688508, https://developer.apple.com/forums/thread/744260].

## 5. Push without a third-party server (APNs direct from the Mac)

### Feasibility
- APNs token auth: a JWT with `alg: ES256`, `kid` = key ID, `iss` = team ID, `iat`. **Refresh no more than once every 20 minutes and no less than once every 60 minutes**, because tokens older than one hour are rejected and refreshing too often yields `TooManyProviderTokenUpdates` [https://developer.apple.com/documentation/usernotifications/establishing-a-token-based-connection-to-apns, https://developer.apple.com/forums/thread/854496]. Sign with CryptoKit `P256.Signing.PrivateKey(pemRepresentation:)` from the .p8 (a PKCS#8 PEM).
- Transport: HTTP/2 `POST https://api.push.apple.com/3/device/<token>` (production) or `api.sandbox.push.apple.com` (development). **`URLSession` negotiates HTTP/2 over TLS automatically**, so no third-party library is needed. Reuse one `URLSession` so the connection stays warm.
- Headers: `authorization: bearer <jwt>`, `apns-topic: <bundleID>`, `apns-push-type: alert`, `apns-priority: 10`, plus optional `apns-collapse-id` and `apns-expiration`.

### Hard caveats (must be stated in the PRD)
1. **Only the key owner can push.** The `.p8` key belongs to a team, and `apns-topic` must be a bundle ID under that team. "Zero third-party server" push therefore works for **Vincent's own builds**, and for any open-source user who **rebuilds with their own team ID, bundle ID and key**. A single App Store binary distributed to strangers cannot do this without shipping the key, which is unacceptable. That case needs a relay (which is why Moshi uses its own servers). Document this as the scope limit of differentiator #2, and design a pluggable `PushTransport` (direct APNs now, opt-in self-hosted relay later).
2. **Environment matters.** Xcode/debug builds get **sandbox** device tokens. TestFlight and App Store builds get **production** tokens. Tokens are not interchangeable (`BadDeviceToken`). The iOS app must send `{token, environment, bundleID}` to the host at pairing time.
3. **Key storage:** the .p8 lives in the Mac's Keychain, imported once through the Mac UI. Never put it in the repo. The open-source README must explain how to create a key.

### Notification features
- **Actionable approvals:** `UNNotificationCategory` with `UNNotificationAction`s "Approve" (`.authenticationRequired`, so it needs unlock or Face ID) and "Deny" (`.destructive`). Push payload: `aps.category`, `aps.alert`, `aps.thread-id` (group per session), plus custom keys `{hostID, sessionID, requestID, tool, summary}`. The action launches the app in the background briefly. The app reconnects to the host (LAN or Tailscale) and sends `Approve{requestID}`. If the host is unreachable, show a failure notification. A **Notification Service Extension** can decrypt E2E payloads: the host encrypts the custom payload with a key shared at pairing, so APNs only sees ciphertext. That satisfies "E2E by design". The payload must carry **`"mutable-content": 1`** in `aps`, or the extension never runs. The decryption key must sit in a **shared Keychain access group / App Group** so the extension can read it.
- **Time-sensitive:** `aps.interruption-level: "time-sensitive"`. This needs the **Time Sensitive Notifications capability/entitlement** (`com.apple.developer.usernotifications.time-sensitive`) [unverified exact key; Apple UserNotifications docs]. It breaks through Focus if the user allows it, so use it for approvals only.
- **Live Activities** [verified, https://developer.apple.com/documentation/activitykit/starting-and-updating-live-activities-with-activitykit-push-notifications]:
  - Headers: `apns-push-type: liveactivity`, `apns-topic: <bundleID>.push-type.liveactivity`, `apns-priority: 5 or 10`.
  - **Push-to-start** (iOS 17.2+): obtain the token via `Activity<Attrs>.pushToStartTokenUpdates` without starting an activity. Payload: `event: "start"` + `attributes-type` + `attributes` + `content-state` + **a required `alert`**. On iOS 18+, `input-push-token: 1` makes the started activity issue an update token.
  - **Update/end:** use the per-activity token from `pushTokenUpdates`, with `event: "update" | "end"`, `content-state` (default JSON encoding only), `timestamp`, `stale-date`, `dismissal-date`, `relevance-score`.
  - **Budget:** priority-10 pushes count against an hourly budget; priority 5 does not. `NSSupportsLiveActivitiesFrequentUpdates = YES` raises the budget. Use 5 for progress and 10 for "needs approval".
  - Developers report nil or one-shot push-to-start tokens in some cases [https://developer.apple.com/forums/thread/835188], so the host must handle token rotation.
- **Alternative / complement:** while the app is in the foreground, the live TSP connection delivers events directly. Local notifications while backgrounded are **not** viable because the socket dies shortly after backgrounding. BGTaskScheduler is opportunistic and not real-time.

## 6. Agent hooks

### Claude Code (https://code.claude.com/docs/en/hooks) [verified]
- **Events (current list):** `SessionStart`, `Setup`, `UserPromptSubmit`, `UserPromptExpansion`, `PreSkillShellCommand`, `PreToolUse`, `PermissionRequest`, `PermissionDenied`, `PostToolUse`, `PostToolUseFailure`, `PostToolBatch`, `Notification`, `MessageDisplay`, `SubagentStart`, `SubagentStop`, `TaskCreated`, `TaskCompleted`, `Stop`, `StopFailure`, `TeammateIdle`, `InstructionsLoaded`, `ConfigChange`, `CwdChanged`, `DirectoryAdded`, `FileChanged`, `WorktreeCreate`, `WorktreeRemove`, `PreCompact`, `PostCompact`, `PreModelSwitch`, `PostModelSwitch`, `Elicitation`, `ElicitationResult`, `SessionEnd`.
- **Common input** (stdin JSON for command hooks, POST body for http hooks): `session_id`, `prompt_id`, `transcript_path`, `cwd`, `scratchpad_dir`, `permission_mode`, `effort`, `hook_event_name` (plus `agent_id` and `agent_type` in subagents).
  - `PreToolUse` adds `tool_name`, `tool_input`, `tool_use_id`.
  - `PermissionRequest` adds `tool_name`, `tool_input` and optional `permission_suggestions`, but no `tool_use_id`.
  - `Notification` adds `message`, `title?`, `notification_type`. Values include `permission_prompt` (after ~6 s waiting), `idle_prompt` (~60 s idle), `auth_success`, `elicitation_*`, `agent_needs_input`, `agent_completed`, `quota_auto_resume_*`. Notification hooks can't block.
  - `Stop` adds `stop_hook_active`, `last_assistant_message`, `background_tasks`, `session_crons`. `SubagentStop` adds `agent_id`, `agent_type`, `agent_transcript_path`, `last_assistant_message`. `SessionEnd` adds `reason`.
- **Decisions:**
  - `PreToolUse` → `hookSpecificOutput.permissionDecision`: `"allow"` skips the prompt, `"deny"` blocks, `"ask"` shows the prompt, `"defer"` ends the turn for later resume (`-p` mode only). Optional fields: `permissionDecisionReason`, `updatedInput` (replaces the whole input), `additionalContext`. Precedence: deny > defer > ask > allow. Exit code 2 also blocks.
  - `PermissionRequest` → `hookSpecificOutput.decision = {behavior: "allow"|"deny", updatedInput?, updatedPermissions?, message?, interrupt?}`. **Exit 2 is not a decision here.** This hook runs **before** the local prompt is shown.
  - `Stop` / `SubagentStop` → `{"decision":"block","reason":…}` to keep going (8-continuation cap).
- **Hook types:** `command` (with `args` exec form, `async`, `asyncRewake`, `onFailure: "continue"|"block"`), **`http`** (`url`, `headers` with `allowedEnvVars`, `timeout`; a 2xx JSON body uses the same schema; **non-2xx, connection failures and plain-text bodies are non-blocking errors**), plus `mcp_tool`, `prompt` and `agent`.
- **Timeouts:** the **default is 600 s** for command, http and mcp_tool hooks. It is 30 s on `UserPromptSubmit` and `Pre/PostModelSwitch`, 10 s on `MessageDisplay`, and SessionEnd hooks share a 1.5 s budget (up to 60 s). The docs state no explicit maximum. An interrupt kills a running command hook after 10 s.

**Can a hook wait synchronously for the phone? Yes.** Design:
- `PermissionRequest` → `{"type":"http","url":"http://127.0.0.1:<port>/v1/claude/permission","timeout":<N>,"headers":{"Authorization":"Bearer $TETHER_HOOK_TOKEN","X-Tether-Session":"$TETHER_SESSION_ID"},"allowedEnvVars":["TETHER_HOOK_TOKEN","TETHER_SESSION_ID"]}`. The daemon parks the request, pushes the approval to the phone, and answers once the phone decides.
- **Scope guard:** a hook in `~/.claude/settings.json` fires for **every** Claude session on the machine. That includes sessions Tether did not spawn, `-p` automation runs and subagents. When `X-Tether-Session` is empty or unknown, or the session is not opted in to remote approval, the daemon must return **no decision immediately**. Otherwise unrelated sessions get parked waiting on the phone. Event hooks can still record such sessions as "observed, not hosted" in the cockpit.
- **Fail-safe:** if the daemon is down, the connection error is non-blocking, so Claude Code falls back to its normal local prompt. **Do not** set `onFailure: "block"`.
- **Trade-off:** because `PermissionRequest` runs before the local prompt, a person at the Mac waits while the phone is pending. The daemon should **return a no-decision response immediately** (2xx with an empty body) when no paired phone is reachable, when the Mac user is active (recent HID input, or the Tether Mac client focused on that session), or when a policy says "local only". It should also answer "no decision" shortly before its own timeout.
- **[unverified] behaviour when the hook timeout elapses:** probably treated as a non-blocking error, so the local prompt shows. Verify with a spike before relying on it.
- Use async `command` or `http` hooks on `Notification`, `Stop`, `SubagentStop`, `SessionStart`, `SessionEnd`, `PostToolUse` and `UserPromptSubmit` to feed the cockpit and the pushes (turn complete, needs input, errors).
- Loopback-only listener plus a per-install bearer token (the hook env var is set by Tether in the spawned session's environment, or in `settings.json` `env`).

### Codex CLI (https://learn.chatgpt.com/docs/hooks.md) [verified]
- Hooks live in `~/.codex/hooks.json` or `[hooks]` in `~/.codex/config.toml`; project-level hooks load only when trusted. Users must review and trust hooks via `/hooks`.
- Events: `SessionStart`, `SessionEnd`, `SubagentStart`, `PreToolUse`, `PermissionRequest`, `PostToolUse`, `PreModelRequest`, `PostModelRequest`, `PreCompact`, `PostCompact`, `UserPromptSubmit`, `SubagentStop`, `Stop`, `Interrupt`. Common input: `session_id`, `transcript_path`, `cwd`, `hook_event_name`, `model`.
- `PermissionRequest` → `decision: {behavior: "allow"}` or `{behavior: "deny", message}`. `updatedInput`, `updatedPermissions` and `interrupt` are reserved. `PreToolUse` supports allow/deny but **not `ask`**. The default timeout is 600 s.
- Legacy **`notify = ["prog", …]`** (user-level config only) receives one JSON argv with `type: "agent-turn-complete"`, `thread-id`, `turn-id`, `cwd`, `input-messages`, `last-assistant-message` [https://learn.chatgpt.com/docs/config-file/config-advanced].
- Codex hooks are `command` type, so Tether ships a tiny `tether-hook` CLI (Swift) that POSTs stdin to the daemon and prints the reply.

### OpenCode
- Plugins are JS/TS modules in `.opencode/plugins/` (or npm packages). A `tool.execute.before` hook can modify or block tool calls. The generic `event` hook receives `session.idle`, `permission.asked` / `permission.replied` and so on. A `permission.ask` hook reportedly returns `{status: "ask"|"deny"|"allow"}` [https://opencode.ai/docs/plugins/, https://mintlify.com/anomalyco/opencode/plugins; **[unverified]** against the current `@opencode-ai/plugin` types; the official page fetched did not list them]. OpenCode also has a server mode (`opencode serve`) with an HTTP API **[unverified]** for permission replies. Defer to a later epic and ship a small `tether-opencode` plugin that POSTs to the daemon.

## 7. Agent usage / rate-limit windows
- **Official route: the statusLine JSON** [verified, https://code.claude.com/docs/en/statusline]. `rate_limits.five_hour.used_percentage` / `.resets_at` and `rate_limits.seven_day.*` (0–100, Unix epoch seconds), plus `spend_limit.*` behind a gateway. The object is **only present for claude.ai Pro, Max and Ultra subscribers, and only after the first API response**. Each window may be absent, and a window is dropped after its `resets_at` passes. The payload also carries `session_id`, `session_name`, `model`, `cwd/workspace`, `cost`, `context_window.{used_percentage, context_window_size,…}` and `prompt_cache`. The script reruns on new assistant messages, `/compact`, mode changes and `refreshInterval`, debounced at 300 ms.
  - Tether's approach: `statusLine.command = "tether-statusline --chain '<original command>'"`. It POSTs the JSON to the daemon (fire-and-forget, under 50 ms), then runs the original command with the same stdin and prints its output. The user's HUD (for example OMC) keeps working.
  - **Staleness:** data only flows while a Claude session is running, and only after its first API response. The daemon caches each window with its `resets_at` and a "captured at" timestamp, shows "as of <time>" on the phone, and expires a window once `resets_at` passes.
  - The PyPI "ccusage" 0.1.10 reads limits from an **undocumented Anthropic API**. This is an unofficial route that Tether avoids.
- **ccusage** (ryoppippi, MIT) reads `~/.claude/projects/**/*.jsonl` and groups usage into 5-hour "blocks". It is good for history and cost estimates, but it is an approximation, not the authoritative limit [https://www.mintlify.com/ryoppippi/ccusage/features/blocks-reports]. Note that the PyPI package named "ccusage" is unrelated.
- Codex: `PostModelRequest` hooks expose `token_usage`. OpenCode: through its plugin or server API [unverified].
- Moshi's "usage windows" goes through moshi-hook plus their server. Tether does the equivalent locally, through the statusLine wrapper and hooks feeding the daemon, which relays to the phone over TSP or push.

---

## 8. Risks and open verification items
1. **APNs topic/key ownership** limits zero-server push to self-built apps (§5). This is a product-level scope statement.
2. **SecIdentity from a generated key + self-signed cert** for mutual TLS in Network.framework: spike in week 1. Fallback: TLS-PSK.
3. **PermissionRequest hook timeout semantics** (what happens when `timeout` elapses) and the "empty 2xx = no decision" behaviour: spike against Claude Code.
4. **PTY survival across daemon restarts:** the per-session holder + `SCM_RIGHTS` design adds complexity. v1 may accept "daemon crash kills sessions", with the holder as v1.1. Decide in architecture.
5. **SwiftTerm 2.0 API churn:** pin an exact version and isolate it behind a `TerminalSurface` protocol.
6. **OSC 52** support in SwiftTerm: verify.
7. **Local Network privacy prompts** (iOS mandatory; macOS host likely) and Bonjour + Tailscale address handling.
8. **Time-sensitive entitlement** key name and provisioning-profile capability: verify in the developer portal.
9. **OpenCode plugin API** and `opencode serve` permission endpoints: verify before that epic.
10. **Settings merge** for `~/.claude/settings.json` and `~/.codex/*`: write an idempotent installer that backs up and merges, so it coexists with OMC and superpowers.

## 9. Sources
- SwiftTerm: https://github.com/migueldeicaza/SwiftTerm · https://github.com/migueldeicaza/SwiftTerm/releases · https://swiftpackageindex.com/builds/885C7793-8DCF-4CBF-93B8-A5B5ADEDD08B
- Ghostty/libghostty: https://github.com/ghostty-org/ghostty · https://mitchellh.com/writing/libghostty-is-coming · https://runtimewire.com/article/libghostty-1-0-mitchell-hashimoto-stable-c-abi · https://www.oflight.co.jp/en/columns/libghostty-1-0-embeddable-terminal-library-2026 · https://swiftpackageregistry.com/Lakr233/libghostty-spm · https://madeye.github.io/gterm/ · https://github.com/Uzaaft/awesome-libghostty
- SSH: https://github.com/apple/swift-nio-ssh · https://github.com/orlandos-nl/Citadel · https://github.com/NMSSH/NMSSH · https://github.com/Frugghi/SwiftSH
- Mosh / ET: https://sources.debian.org/src/mosh/1.2.4a-1/COPYING.iOS · https://mailman.mit.edu/pipermail/mosh-devel/2015-November/001173.html · https://github.com/blinksh/mosh · https://mistertea.github.io/EternalTerminal/howitworks · https://github.com/MisterTea/EternalTerminal · https://github.com/minpeter/et.rs
- QUIC / Network.framework: https://developer.apple.com/documentation/network/nwprotocolquic · https://developer.apple.com/forums/thread/780379 · https://developer.apple.com/forums/thread/829484 · https://developer.apple.com/forums/thread/791774
- TLS pinning / PSK: https://developer.apple.com/forums/thread/104018 · https://developer.apple.com/forums/thread/711114 · https://developer.apple.com/forums/thread/688508 · https://developer.apple.com/forums/thread/744260 · https://opensource.apple.com/source/Security/Security-59754.41.1/protocol/SecProtocolOptions.h.auto.html
- Noise: https://www.github.com/OuterCorner/Noise · https://github.com/swift-libp2p/swift-libp2p-noise · https://noiseprotocol.org/noise.html
- SMAppService: https://developer.apple.com/documentation/servicemanagement/smappservice · https://developer.apple.com/documentation/servicemanagement/updating-helper-executables-from-earlier-versions-of-macos · https://developer.apple.com/forums/thread/779379 · https://developer.apple.com/forums/thread/750528
- APNs / Live Activities: https://developer.apple.com/documentation/usernotifications/establishing-a-token-based-connection-to-apns · https://developer.apple.com/forums/thread/854496 · https://developer.apple.com/documentation/activitykit/starting-and-updating-live-activities-with-activitykit-push-notifications · https://developer.apple.com/documentation/activitykit/activity/pushtostarttoken · https://developer.apple.com/forums/thread/835188
- Claude Code: https://code.claude.com/docs/en/hooks · https://code.claude.com/docs/en/statusline · https://github.com/anthropics/claude-code/issues/45133
- Codex: https://learn.chatgpt.com/docs/hooks.md · https://learn.chatgpt.com/docs/config-file/config-advanced
- OpenCode: https://opencode.ai/docs/plugins/ · https://mintlify.com/anomalyco/opencode/plugins
- Usage tools: https://www.mintlify.com/ryoppippi/ccusage/features/blocks-reports · https://pypi.org/project/ccusage/0.1.10/
