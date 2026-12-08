---
title: 'Tether Remote tracer: pair by pasted link, cmux sidebar, live resumable terminal'
type: feature
ticket: '1'
created: '2026-12-08'
status: done
baseline_revision: 'b7ab917a618c2954a6c4064233ae8cde6b699eef'
route: full
route_source: auto
risk: high
review: ''
review_source: ''
lenses_ran: []
review_loop_iteration: 0
followup_review_recommended: false
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md'
  - '{project-root}/docs/protocol/pairing-v1.md'
warnings: [oversized]
deferred: []
---

<intent-contract>

## Intent

**Problem:** A Mac with no host of its own cannot drive azuredev or minim6: only the iPhone/iPad app is a TSP client. Story 5.1 is the tracer of epic-remote-mac-client: a new macOS app, `TetherRemote` ("Tether Remote", `fr.lauriat.tether.remote`), that pairs by pasted `tether://` link, lists each host's sessions in a cmux-style vertical sidebar and shows a live, resumable terminal in the main area.

**Approach:** A thin AppKit/SwiftUI shell over the client stack iOS already uses (TetherClient `DevicePairing`, `PairedHostStore`, `HostConnection`; TetherUI `DevicePairingModel`, `PairedHostsModel`, `RemoteHostConnector`, `RemoteHostLink`, `TerminalSessionModel`, `SwiftTermSurface`). Platform-neutral pieces the iOS shell holds move into TetherUI/TetherClient; Remote gets its own storage location and Keychain services so it never shares state with TetherMac/tetherd.

## Boundaries & Constraints

**Always:**
- Remote's files live under `~/Library/Application Support/fr.lauriat.tether.remote/` (hosts.json, session cache, metrics); its Keychain services are `fr.lauriat.tether.remote.identity` and `fr.lauriat.tether.remote.hosts`. No App Group entitlement, no entitlements file.
- iOS keeps byte-identical storage: App Group dir, `fr.lauriat.tether.identity` / `.hosts` services, `UserDefaults(suiteName: appGroup)`.
- Pairing failure text is `PairingFailure.sentence` unchanged; success text `DevicePairingModel.pairedText`.
- Links stay up while the app runs (macOS has no background). Launch: reload, seed cache, `enterForeground()`, `NetworkPathWatcher` → `networkChanged()`, `discovery.start(paired:)`. Wake from sleep → `networkChanged()`.
- Moves keep public API shape so iOS call sites compile unchanged; iOS app and TetheriOSTests stay green.
- Commits: conventional, English, no `Co-Authored-By` trailer.

**Never:**
- Touch tetherd, TetherHost, TetherMac sources or behaviour, or `HostStorage`.
- Port the iOS scenePhase inactive/background close logic, Face ID lock, push, QR camera.
- Attention marks, notification panel, approvals UI (story 5.2); New/Restart/Delete (5.2); split panes, layout restore, multiple windows, DMG/notarization (5.3).
- Move `CockpitSessionRow` (both apps define one).

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|----------|--------------|---------------------------|----------------|
| First launch | no Remote store | identity key created under Remote services; empty window "No hosts yet" + Add Host | Keychain refusal → one-sentence startup error view |
| Pair OK | valid live link pasted in Add Host (⌘⇧N) | "Paired with {host}", Continue → host group in sidebar, dialled | — |
| Pair fails | expired / used / malformed link | `PairingFailure.sentence`, Try again; nothing stored (DevicePairing already guarantees) | — |
| Select tab | click session in sidebar | previous terminal `close()`d, new one via `link.terminal(for:surface:)` `open()`ed, keys go to it | — |
| Network change | Wi-Fi off/on | capsule Reconnecting → resumes (TSP resume, no dup/loss) | offline after backoff → capsule with Retry → `hosts.retry` |
| Relaunch | host stored | dialled at launch, no pairing prompt; last sessions shown greyed from cache until Welcome | — |

</intent-contract>

## Code Map

- `Packages/TetherClient/Sources/TetherClient/Pairing/PairedHostStore.swift` -- `defaultDirectory()` falls back to `Application Support/Tether` = tetherd's `HostStorage.defaultRoot` on an unsandboxed Mac: Remote must not use it.
- `Packages/TetherClient/Sources/TetherClient/Identity/SecretStore.swift` -- `KeychainSecretStore.identityService`/`hostPinService` = `fr.lauriat.tether.identity` (same service tetherd's `KeychainKeyStore()` uses, account `host`) / `.hosts`.
- `Packages/TetherClient/Sources/TetherClient/Resume/ClientMetrics.swift` (`defaultURL` = ~/Documents), `HostSessionCache.swift` (`defaultURL(directory:)`) -- Remote passes its own dir.
- `Packages/TetherUI/Sources/TetherUI/Pairing/DevicePairingModels.swift` -- `DevicePairingModel(service:camera:)`, `PairedHostsModel` (reload/connectAll/enterForeground/networkChanged/retry/link), `RemoteHostConnector(identity:pins:appVersion:discovery:)`. Reuse as is.
- `Packages/TetherUI/Sources/TetherUI/Host/RemoteHostLink.swift` -- `sessions`, `isLive`, `header(_:now:)`, `emptyTitle`, `terminal(for:surface:cached:)`, `seed`, `cacheSnapshot`.
- `Packages/TetherUI/Sources/TetherUI/Terminal/SwiftTermSurface.swift`, `TerminalSurface.swift` -- macOS branch exists (`view`, `hostView`); `TerminalSessionModel` gives `title`, `capsuleText`, `link`, `footerText`, `open/close/focused`, `outputText()`.
- `Apps/TetherMac/TerminalWindowController.swift` -- reference only for the AppKit canvas (4 pt inset, theme background, first responder on `surface.view`, OSC 52 → NSPasteboard). Do not edit.
- `Apps/TetheriOS/AppModel.swift` -- `live()` wiring and `saveSessionCache`/cache seeding to move into shared helpers.
- `Apps/TetheriOS/SessionsView.swift` -- `SessionRoute` (custom `==`/hash on hostID+sessionID) and `ConnectionCapsule` move to TetherUI.
- `project.yml` -- add target `TetherRemote` modelled on TetherMac minus tetherd/LaunchAgents/LSUIElement.

## Tasks & Acceptance

**Execution:**
- [x] `Packages/TetherClient/Sources/TetherClient/Pairing/ClientStorage.swift` -- new `public struct ClientStorage` (directory, identityService, hostPinService; `hostsDirectory`, `sessionCacheURL`, `metricsURL`); `.shared` = today's iOS values exactly; `.remote(applicationSupport:)` = Remote's -- one source of truth per app.
- [x] `Packages/TetherClient/Tests/TetherClientTests/ClientStorageTests.swift` -- red first: remote dir ≠ `applicationSupport/Tether` and ≠ shared; remote services ≠ `fr.lauriat.tether.identity`/`.hosts`; shared equals legacy values -- guards the collision.
- [x] `Packages/TetherUI/Sources/TetherUI/Host/SessionRoute.swift` -- move `SessionRoute` (public, same semantics) -- both shells select by it.
- [x] `Packages/TetherUI/Sources/TetherUI/Host/ConnectionCapsule.swift` -- move view, public init with same labels/defaults.
- [x] `Packages/TetherUI/Sources/TetherUI/Host/HostSidebar.swift` -- `HostSidebar.groups(rows:links:)` → `[Group]` (hostID, name, `Dot` connected/connecting/offline/revoked, `tabs: [Tab]` with route, title `rowTitle`/`displayTitle`, folder `cwd`), plus `PairedHostsModel` extension `seedSessions(from:)` / `saveSessionCache(to:)` moved from iOS AppModel.
- [x] `Packages/TetherUI/Tests/TetherUITests/HostSidebarTests.swift` -- dot mapping (connected but link not live → connecting), host order, tabs carry name+folder, cache round trip.
- [x] `Apps/TetheriOS/AppModel.swift`, `SessionsView.swift` -- use `ClientStorage.shared`, shared cache helpers; delete moved types.
- [x] `Apps/TetherRemote/` -- `TetherRemoteApp.swift` (single `Window`, ⌘⇧N Add Host command, terminate saves cache), `RemoteAppModel.swift` (identity/store from `ClientStorage.remote()`, deviceName `Host.current().localizedName`, lifecycle above), `RemoteWindow.swift` (`NavigationSplitView`: sidebar groups with dot + tabs; detail terminal or empty states "No hosts yet"/"Select a session"), `AddHostView.swift` (sheet: paste field + Paste, Pair, progress, result/failed + Try again), `RemoteTerminalPane.swift` (`@Observable` pane state keyed by route; NSViewRepresentable canvas; capsule overlay with Retry; exited footer with Copy output), `Info.plist`.
- [x] `project.yml` -- target `TetherRemote` (macOS app, `PRODUCT_NAME: "Tether Remote"`, `PRODUCT_MODULE_NAME: TetherRemote`, bundle id, display name, `NSLocalNetworkUsageDescription`, `NSBonjourServices: [_tether._tcp]`, AppIcon, deps TetherUI+TetherClient, `scheme: {}`); run `xcodegen generate`.
- [x] `README.md`, `ARCHITECTURE_EN.md`, `ARCHITECTURE.md` -- Tether Remote feature/layout row and the storage-separation decision (EN/FR mirrored).

**Acceptance Criteria:**
- Given a clean checkout, when `xcodegen generate` and `xcodebuild -scheme TetherRemote` run, then `Tether Remote.app` builds with bundle id `fr.lauriat.tether.remote`, LSMinimumSystemVersion 27, no tetherd in Contents/MacOS, no Contents/Library/LaunchAgents, and no entitlements.
- Given the app with no store, when it launches, then the window shows "No hosts yet" with Add Host, and ⌘⇧N opens Add Host.
- Given a paired host, when the window opens, then the sidebar shows the host as a group header with a connection dot and its sessions as tabs (name, folder); selecting one shows its live terminal which takes typing and follows pane size.
- Given the iOS app, when built for the simulator and TetheriOSTests run, then both pass unchanged in behaviour.

## Implementation Notes

- `ClientStorage` (TetherClient): `.shared` is rebuilt from the legacy constants; `.remote(applicationSupport:)` = `<AS>/fr.lauriat.tether.remote/`, services `fr.lauriat.tether.remote.identity` / `.hosts`, metrics in that directory. Tests assert the legacy values as literals (no tautology).
- `SessionRoute`, `ConnectionCapsule` moved to TetherUI as public types with the same semantics and init labels; iOS call sites unchanged.
- `HostSidebar` (TetherUI, `@MainActor`): `dot(_:isLive:)`, `groups(rows:links:)`; tab title = session name when set (`displayTitle`), else `rowTitle`. `PairedHostsModel.seedSessions(from:)` / `saveSessionCache(to:) throws` replace the iOS AppModel code (iOS keeps its own error log line).
- Remote: wake observed on `NSWorkspace.shared.notificationCenter`; discovery starts before `enterForeground()` and is retargeted after a pairing; no background close; `NoCamera` stub, sheet driven through `scanned(_:)`/`phase`/`reset()`; terminal pane closes the old model before opening the new one, `.id(route)` on the pane, first responder taken on the next run-loop turn.
- Debug signature carries only Xcode's injected `get-task-allow` (same as TetherMac Debug); no entitlements file, no App Group.
- Verified live: a pairing with the local MBA13M5 host made in the app was stored in Remote's own dir and Keychain service, the sidebar showed the host (green dot) and its 3 sessions after a relaunch without re-pairing; `Application Support/Tether` gained only the host-side device record. Terminal typing/resize, Wi-Fi resume and azuredev remain owner checks.

## Plan Change Log

## Review Triage Log

## Design Notes

Decision (autonomy): Remote storage is a value passed in, not a new default inside `PairedHostStore` — iOS keeps `defaultDirectory()` untouched. Example:

```swift
let storage = ClientStorage.remote()          // …/Application Support/fr.lauriat.tether.remote
let store = PairedHostStore(secrets: KeychainSecretStore(service: storage.hostPinService),
                            directory: storage.directory)
```

Terminal pane: one `RemotePaneState` holds `surface` + `TerminalSessionModel` for the selected route; on selection change it `close()`s the old model and builds the new one via `link.terminal(for:surface:)`; the NSViewRepresentable only hosts `surface.hostView` in a container (4 pt inset, theme background) and calls `window.makeFirstResponder(surface.view)` from `viewDidMoveToWindow`. Theme follows `colorScheme`. Option-as-Meta from `TerminalOptionAsMetaPreference`.

Sidebar copy reuses `RemoteHostLink.header` for the not-connected line and `emptyTitle` for an empty host; no "+" (story 5.2).

## Verification

**Commands:**
- `swift test --package-path Packages/TetherClient` -- expected: all pass, ClientStorageTests included.
- `swift test --package-path Packages/TetherUI` -- expected: all pass, HostSidebarTests included.
- `xcodegen generate && xcodebuild -project Tether.xcodeproj -scheme TetherRemote -configuration Debug build` -- expected: BUILD SUCCEEDED.
- `xcodebuild -project Tether.xcodeproj -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build` -- expected: BUILD SUCCEEDED.
- `xcodebuild -project Tether.xcodeproj -scheme TetheriOS -destination 'platform=iOS Simulator,name=<available iPhone>' test` -- expected: TEST SUCCEEDED.
- `xcodebuild -project Tether.xcodeproj -scheme TetherMac -configuration Debug build` -- expected: BUILD SUCCEEDED (shared packages moved).
- Inspect built bundle: `ls "Tether Remote.app/Contents"`, `plutil -p Info.plist`, `codesign -d --entitlements - "Tether Remote.app"` -- expected: no tetherd/LaunchAgents/entitlements.

**Manual checks (owner, hitl):**
- Pair azuredev from `tetherd pair` link; sessions appear; open one, type, resize; Wi-Fi off/on resumes; relaunch reconnects without pairing.
