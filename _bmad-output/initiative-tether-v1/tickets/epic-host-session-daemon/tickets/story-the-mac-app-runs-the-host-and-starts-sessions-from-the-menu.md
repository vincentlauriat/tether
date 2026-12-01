---
id: 6
type: story
title: "The Mac app runs the host and starts sessions from the menu bar"
parent: epic-host-session-daemon
covers: [R6]
after: [5]
refined: true
hitl: true
risk: medium
---

# The Mac app runs the host and starts sessions from the menu bar

## Description

Tether.app registers tetherd as a KeepAlive LaunchAgent, shows host status and sessions in its menu bar extra, starts sessions from the New Session sheet, gates daemon restarts while sessions run and holds idle sleep off only while an agent works. A person approves the Login Item.

The owner's daily entry point on the Mac (UJ-1 step 1). Person's step: approve "Tether" in System Settings → General → Login Items on first run.

## Requirements

1. **Daemon registration** (R6)
   **Given** a first launch of Tether.app
   **When** it registers `fr.lauriat.tether.daemon` with `SMAppService.agent` (BundleProgram `Contents/MacOS/tetherd`, KeepAlive, RunAtLoad) and the owner approves the Login Item
   **Then** `launchctl print gui/$(id -u)/fr.lauriat.tether.daemon` shows it running
   **And** quitting Tether.app leaves tetherd and its sessions running.

2. **Host not running is visible** (R6)
   **Given** tetherd is not running
   **When** the owner opens the menu bar extra
   **Then** the glyph is the slashed variant and the panel shows "The Tether host isn't running." with Start host, and launchd's reason when one exists.

3. **Menu bar shows the host** (R6)
   **Given** a running host with sessions
   **When** the owner clicks the menu bar extra
   **Then** the panel shows the host line (status, paired device count), up to 8 sessions with their status badge, then New Session, Open Cockpit and Quit Host, as EXPERIENCE.md#mac describes; Pair Device stays hidden until story 9 adds it.

4. **New Session** (R6)
   **Given** the New Session sheet (⌘N)
   **When** the owner picks a preset (Claude Code, Codex, OpenCode, Shell, custom command) and a working directory
   **Then** a session starts through `SessionCreate` and appears in the menu bar within 1 s.

5. **Quit Host confirms** (R6)
   **Given** live sessions
   **When** the owner chooses Quit Host
   **Then** a confirmation says how many sessions will end, and cancelling leaves them running.

6. **Updates never kill running sessions** (R6)
   **Given** a newer Tether.app while sessions run
   **When** a build with a bumped `CFBundleVersion` is launched while a session runs
   **Then** the tetherd PID shown by `launchctl print gui/$(id -u)/fr.lauriat.tether.daemon` is unchanged, the app keeps talking to the old daemon through version negotiation, and it offers "Restart host: N sessions will end"; with zero running sessions it re-registers silently.

7. **Sleep held only while an agent works** (R6)
   **Given** the power setting on (default)
   **When** at least one session is working (until E03: it produced PTY output in the last 60 s) or waiting for approval
   **Then** `pmset -g assertions` lists one Tether PreventUserIdleSystemSleep assertion, released 2 minutes after the last such session leaves those states; none exists while all sessions are idle or exited.

8. **Idle daemon is quiet** (R6)
   **Given** no client connected
   **When** tetherd idles for 10 minutes
   **Then** Activity Monitor's Energy tab shows no "High" energy impact and about 0 idle wake-ups for tetherd (`top -l 2 -stats pid,command,idlew -pid $(pgrep tetherd)`).

## Boundaries

- The cockpit window's content (agent statuses, Inbox) belongs to epic-multi-agent-cockpit; Open Cockpit may open an empty window here.
- Before E03, sessions show only session states (Starting, Shell, Done, Error from exit status).
- Lid-closed or battery-forced sleep is never overridden (AD-17).

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/epic-host-session-daemon.md, section Requirements (R6)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md, section Components (menu bar glyph, status badge)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#mac
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#empty-and-error-states
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#agent-and-session-status-vocabulary
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-3, AD-4, AD-17, Structural seed and operations)

## Notes

- Verify commands: `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test`, then the manual checks above on the owner's Mac (`launchctl print`, `pmset -g assertions`, Activity Monitor).
- Assumption: Agent "working" before E03 exists is approximated by recent PTY output; E03 replaces it with host-derived agent state (AD-12).
- Story 8 built the remote listener as library code: at boot tetherd calls TSPServer.startRemote(RemoteListenerConfiguration(identity: TLSIdentity.loadOrCreate(store: KeychainKeyStore(), account: KeychainKeyStore.hostAccount), pairedDevices: PinnedPeers, port: HostSettings.tspPort)), sets TSPServerConfiguration.hostID to the identity id, decides login vs data-protection keychain for the signed tetherd, and runs story 8's dns-sd -B and lsof checks (AC6, AC8).
- From 1.9: tetherd builds PairingStore(storage:, hostID: identity.id, hostSPKI: identity.spkiHash), calls load(), then startRemote(RemoteListenerConfiguration(identity:, pairing:, port: settings.tspPort)); local host.pairing_* and host.device_* are already answered by TSPServer.
- E03 story 1 (2026-12-01): tetherd must wire the hook bridge at boot: token = HookToken.loadOrCreate(store: KeychainKeyStore(service: HookToken.keychainService)); policy = settings.preventIdleSleep ? IdleSleepPolicy() : nil; SessionRegistry(storage:, hookToken: token, idleSleep: policy); after TSPServer.start(), AgentBridge.start(registry:server:token:) (port from host.json hook_port, 7342); policy.releaseNow() and bridge.stop() on shutdown. IdleSleepPolicy replaces the PTY-output power-assertion stand-in (AD-17).
