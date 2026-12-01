---
title: 'A clean checkout builds both apps and passes every gate'
type: chore
ticket: '1'
created: '2026-12-01'
status: blocked
baseline_revision: '1674fb6150c74696b61ca063958f276979687789'
route: full
route_source: auto
risk: medium
review: ''
review_source: ''
lenses_ran: []
review_loop_iteration: 0
followup_review_recommended: false
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/tickets/story-a-clean-checkout-builds-both-apps-and-passes-every-gate.md'
warnings: [oversized]
deferred: []
blocked_at: "2026-12-01"
blocked_reason: "xcodebuild refuses SwiftTerm 1.99.4 build-tool plugin SwiftTermBuildInfoPlugin until trusted (Validate plug-in ... must be enabled); -skipPackagePluginValidation denied by auto mode. Owner: open Tether.xcodeproj in Xcode, build once, Trust & Enable, then re-run AC5/AC7."
---

<intent-contract>

## Intent

**Problem:** The repository has no code yet. Every later E01–E04 story needs the spine's module layout, its dependency direction and the AD-16/AD-19/AD-20 gates in place before any behaviour is added.

**Approach:** Add `project.yml` (XcodeGen), four local SwiftPM packages (five library targets plus tests), shells for the TetherMac, tetherd and TetheriOS apps, an MIT `LICENSE`, `THIRD_PARTY.md`, the licence, telemetry and boundary gate scripts with fixtures and a self-test runner, an iOS simulator test script, and `.gitignore` entries. Every acceptance criterion of the story (R1, and the telemetry part of R10) must pass from a clean clone.

## Boundaries & Constraints

**Always:**
- **Swift settings for every package and target:**
  - `swift-tools-version: 6.2`;
  - `swiftSettings: [.swiftLanguageMode(.v6), .treatAllWarnings(as: .error)]` on every target, test targets included;
  - platforms written as strings, `.macOS("27.0")` and `.iOS("27.0")`. The probe showed both forms parse.
- **Xcode settings in `project.yml`:** `SWIFT_VERSION: 6.0`, `SWIFT_STRICT_CONCURRENCY: complete`, `SWIFT_TREAT_WARNINGS_AS_ERRORS: YES`, deployment targets macOS 27.0 and iOS 27.0.
- **Signing:** ad-hoc (`CODE_SIGN_IDENTITY: "-"`, `CODE_SIGN_STYLE: Manual`, no team). Hardened runtime is off for Debug. The AC5 commands must work with no signing flags.
- **Dependency direction (spine):**
  - TetherCore imports only Foundation and CryptoKit.
  - TetherTransport depends on TetherCore and swift-certificates (`X509`).
  - TetherClient depends on TetherTransport.
  - TetherHost (macOS only) depends on TetherTransport, SwiftTerm and swift-nio (`NIOHTTP1`).
  - TetherUI depends on TetherClient, TetherCore and SwiftTerm, and never on TetherHost.
  - TetherMac and TetheriOS link TetherUI and TetherClient. tetherd links TetherHost.
  - TetherHost is never linked into TetheriOS.
- **SwiftTerm** is declared with `exact: "1.99.4"`. Only `Packages/TetherUI/Sources/TetherUI/Terminal/SwiftTermSurface.swift` and `Packages/TetherHost/Sources/TetherHost/Screen/SwiftTermScreenModel.swift` import it.
- **Bundle ids:** `fr.lauriat.tether.mac`, `fr.lauriat.tether.ios`, and `fr.lauriat.tether.daemon` for tetherd.
- **Gate scripts:** parse JSON with `python3 -I`, never grep or sed. They are bash plus inline Python and depend only on the macOS system tools.
- **Commit** each package's `Package.resolved` and the Info.plist files. Running `xcodegen generate` must leave `git status --porcelain` empty.

**Never:**
- `-skipPackagePluginValidation`, `-skipMacroValidation`, `defaults write com.apple.dt.Xcode …`, or any edit to the SwiftPM or Xcode plugin trust stores. Auto mode denied these. If an xcodebuild fails at `Validate plug-in "SwiftTermBuildInfoPlugin"`, record the output in Implementation Notes and move on.
- Behaviour beyond shells. Owned by later stories:
  - the TSP codec — 1.3;
  - PTYs and the journal — 1.4;
  - the Unix socket — 1.5;
  - LaunchAgent registration, the menu bar and the `fr.lauriat.tether.daemon.plist` — 1.6;
  - terminal windows — 1.7;
  - the mTLS listener — 1.8;
  - pairing — 1.9;
  - `soak.sh` and metrics — 1.10.
- Committing any key, `.p8`, identity or secret (INV-8). Editing the story or epic files.
- Editing `COMMANDS.md`, `CHANGES.md`, `TODOS.md`, `MEMORY.md` or `PLAN.md`. Pushing.

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|----------|--------------|---------------------------|----------------|
| Licences, real tree | `Packages/*/Package.resolved`, plus the Xcode workspace `Package.resolved` when present | exit 0 | — |
| GPL package | fixture whose pin is listed as GPL-3.0 in the fixture's THIRD_PARTY file | non-zero; output names the package and its licence | — |
| Undeclared package | fixture pin with no `THIRD_PARTY.md` line | non-zero; output names the package | — |
| LICENSE text disagrees | a `.build/checkouts/<repo>` LICENSE is classified differently from the declared licence (folder matched case-insensitively against the identity) | non-zero, naming the package | The check is skipped when there is no checkout, so a fresh clone still passes |
| Telemetry, real tree | real resolved files and `project.yml` | exit 0 | — |
| Telemetry SDK | fixture with `getsentry/sentry-cocoa` (and a `firebase-ios-sdk` case) | non-zero; output names the SDK | — |

</intent-contract>

## Code Map

- `.gitignore`: already has `release/`, `*.dmg`, `*.zip`, `.build/` and `DerivedData/`. Add:
  - `Tether.xcodeproj` with no trailing slash, so `check-ignore` matches even before the project is generated;
  - `.swiftpm/`.

  Keep the existing entries.
- `spikes/mtls/`: the Q-2 reference. Read only. It is not part of the gates' real tree.
- **Probe results (2026-12-01).**
  - **Resolved pins:** `SwiftTerm` 1.99.4 brings in swift-argument-parser 1.8.2, swift-png 4.5.2 and `h` 1.0.1 (rarestype/h). swift-nio 2.105.2 brings in swift-atomics 1.3.1, swift-collections 1.7.7 and swift-system 1.9.0. swift-certificates 1.21.2 brings in swift-asn1 1.7.5 and swift-crypto 5.2.0.
  - **Licences:** all Apache-2.0 except SwiftTerm, which is MIT. SwiftTerm's LICENSE has no "MIT" heading, so detect MIT by "Permission is hereby granted, free of charge".
  - **Plugin trust:** SwiftTerm applies its build-tool plugin `SwiftTermBuildInfoPlugin` on every platform. `swift test` runs it without asking. `xcodebuild` refuses it until it is trusted (`Validate plug-in … BUILD FAILED`).
- XcodeGen 2.46 accepts `- target: tetherd` with `copy: {destination: executables}`. The probe confirmed this places the tool in `Contents/MacOS`.

## Tasks & Acceptance

**Execution:**
- [x] `LICENSE`: MIT, "Copyright (c) 2026 Vincent Lauriat".
- [x] `Packages/TetherCore/Package.swift` and Sources/Tests:
  - products and targets `TetherCore` and `TetherTransport`;
  - test targets `TetherCoreTests` and `TetherTransportTests` (Swift Testing);
  - a `TetherConstants` enum: bundle prefix, log subsystem `fr.lauriat.tether`, ports 7341 and 7342, Bonjour type `_tether._tcp`;
  - TetherTransport has one placeholder file with `import X509`.
- [x] `Packages/TetherHost/…` (macOS only):
  - `Screen/SwiftTermScreenModel.swift` (imports SwiftTerm);
  - `HostDaemon.swift` with `boot()`, which logs through `os.Logger` (category `host`) and returns;
  - a test.
- [x] `Packages/TetherClient/…`: placeholder type and test.
- [x] `Packages/TetherUI/…`: `Terminal/SwiftTermSurface.swift` (imports SwiftTerm), placeholder `TerminalSurface` protocol, test.
- [x] `Apps/TetherMac/` (SwiftUI `@main` placeholder window), `Apps/TetheriOS/` (SwiftUI `@main`), `Apps/tetherd/main.swift` (calls `HostDaemon.boot()` only).
- [x] Test targets:
  - `Apps/TetherMacTests/` (hosted in TetherMac, ≥1 test);
  - `Apps/TetheriOSTests/` (≥1 test).
- [x] `project.yml`:
  - local packages;
  - targets TetherMac (embeds tetherd), tetherd, TetheriOS, and the two test bundles;
  - schemes TetherMac and TetheriOS with test actions;
  - Info.plists through `info:` properties, written to `Apps/<App>/Info.plist`. The iOS plist has `NSLocalNetworkUsageDescription`, `NSBonjourServices` = [`_tether._tcp`] and `NSCameraUsageDescription`.
- [x] `THIRD_PARTY.md`: a table with identity, version, licence, URL and used by, one row for each of the 11 pins.
- [x] Gate scripts:
  - `Scripts/check-licenses.sh [--third-party F] [resolved…]`: allowlist MIT, Apache-2.0, BSD-2-Clause, BSD-3-Clause, ISC, Zlib;
  - `Scripts/check-telemetry.sh [resolved…]`: denylist of known analytics and crash SDKs, checked against pin identity and location, and against `project.yml` packages;
  - `Scripts/check-boundaries.sh`: import and manifest rules from Always, read from the source tree.
- [x] `Scripts/fixtures/` (GPL, undeclared, telemetry resolved files and the matching third-party files) and `Scripts/tests/run-gate-tests.sh`. The runner expects exit 0 on the real tree and non-zero plus the package name on each fixture.
- [x] `Scripts/test-ios.sh`: picks an available device on the iOS 27.2 runtime from `xcrun simctl list -j` (Python), then runs `xcodebuild -scheme TetheriOS -destination id=<udid> test`. It passes through extra arguments such as `-derivedDataPath`.

**Acceptance Criteria:** the story's requirements 1–11, verbatim. Each one is proven by a command in Verification.

## Implementation Notes

- **Plugin trust blocks every xcodebuild (2026-12-01, Xcode 27.1 27A9275).** As the probe predicted, `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test`, `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build` and `Scripts/test-ios.sh` all stop with exit 65 at:
  ```
  Validate plug-in “SwiftTermBuildInfoPlugin” in package “swiftterm”
  ** BUILD FAILED **
  Testing failed:
  	Plugin “SwiftTermBuildInfoPlugin” from package “SwiftTerm” must be enabled before it can be used
  ```
  No other error precedes it. Per the plan, no trust bypass was used. AC5 and AC7 (`plutil -p` on the built apps) stay unproven until the owner trusts the plugin once in Xcode (open `Tether.xcodeproj`, build, choose "Trust & Enable"), then reruns the three commands.
- `Scripts/test-ios.sh` resolved its destination on its own (`iPhone 17 … on iOS 27.2`) before hitting the same plugin wall.
- Partial evidence for the app shells: `swiftc -typecheck -swift-version 6 -warnings-as-errors -strict-concurrency=complete` on `Apps/TetherMac/*.swift` against the TetherUI package modules passes. The source `Apps/TetheriOS/Info.plist` (committed, stable across `xcodegen generate`) holds the three iOS keys.
- `swift package dump-package` is the manifest reader of `check-boundaries.sh` (it ships with Xcode and needs no resolution); the gate takes about 12 s.
- `HostConnection.port` is `nonisolated let` so callers outside the actor can read it without `await`.
- The licence gate's "real tree" also reads the Xcode workspace `Package.resolved` (inside the ignored `Tether.xcodeproj`) once xcodebuild has resolved packages.
- `.gitignore` also gets `.build` without a trailing slash: in a fresh clone `git check-ignore Packages/TetherCore/.build` printed nothing for `.build/` because the folder did not exist yet. `.build/` is kept.
- **Fresh-clone run of the Verification block (commit 4ead77b, clone in the scratchpad, DerivedData inside the clone, both deleted afterwards):** `xcodegen generate` leaves porcelain empty; `check-ignore` prints all 3 paths; the licence and telemetry gates pass before any `.build/` exists (no-checkout path) and again after; the `swift test` loop (not piped) exits 0 with 2+2+2+1+2 passing tests; all three gates plus `run-gate-tests.sh` (15/15) pass; SwiftTerm resolves to `['1.99.4']`; both xcodebuild commands exit 65 at the plugin wall; porcelain is still empty afterwards, so Xcode's resolution does not rewrite the committed `Package.resolved` files. `xcodebuild -showBuildSettings -json` reports `fr.lauriat.tether.mac` / `Apps/TetherMac/Info.plist` and `fr.lauriat.tether.ios` / `Apps/TetheriOS/Info.plist`.

## Plan Change Log

## Review Triage Log

## Design Notes

- **Licence gate.** Licences come from `THIRD_PARTY.md`, the declared source. A LICENSE-text cross-check adds to it whenever checkouts exist. That keeps the gate deterministic on a fresh clone and still catches a wrong declaration.
- **Package placeholders.** Placeholder types are minimal and named after the spine nouns, so that later stories replace them rather than work around them. Placeholder tests assert real constants, not `true`.

## Verification

**Commands:**
- `xcode-select -p && xcodegen generate && git status --porcelain && git check-ignore Tether.xcodeproj release/x.dmg Packages/TetherCore/.build` -- expected: exit 0, an empty porcelain, and all 3 paths printed.
- `for p in TetherCore TetherHost TetherClient TetherUI; do swift test --package-path Packages/$p || exit 1; done` -- expected: exit 0, with at least one passing test per package.
- `Scripts/check-licenses.sh && Scripts/check-telemetry.sh && Scripts/check-boundaries.sh && Scripts/tests/run-gate-tests.sh` -- expected: exit 0.
- `python3 -I -c "import json;print([p['state']['version'] for p in json.load(open('Packages/TetherUI/Package.resolved'))['pins'] if p['identity']=='swiftterm'])"` -- expected: `['1.99.4']`.
- `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test` -- expected: exit 0 with ≥1 TetherMacTests test (may be blocked on plugin trust; record the result).
- `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build` and `Scripts/test-ios.sh` -- expected: exit 0 (same caveat).
- `plutil -p` on the built TetherMac.app and TetheriOS.app Info.plist -- expected: the bundle ids and iOS keys of requirement 7 (same caveat).

## Auto Run Result

Status: blocked
Blocking condition: `xcodebuild` stops before compiling with `Validate plug-in "SwiftTermBuildInfoPlugin" in package "swiftterm"` / `Plugin "SwiftTermBuildInfoPlugin" from package "SwiftTerm" must be enabled before it can be used` (exit 65). This happens for both the TetherMac build-test and the TetheriOS simulator build. Auto mode denied `-skipPackagePluginValidation`, and no defaults or trust-store change was made.

**Owner action, once per machine:**
1. Open `Tether.xcodeproj` in Xcode, build once, and choose Trust & Enable for SwiftTermBuildInfoPlugin.
2. Re-run:
   - `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test`
   - `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build`
   - `Scripts/test-ios.sh`
   - `plutil -p` on the two built Info.plists

Story finding: on any new machine, the "fresh clone" premise of AC5 needs this one-time plugin trust.

**Verified (main session, 2026-12-01):**
- `xcodegen generate` leaves the porcelain empty.
- `check-ignore` prints all 3 paths.
- `swift test` exits 0 in TetherCore, TetherHost, TetherClient and TetherUI.
- `check-licenses`, `check-telemetry` and `check-boundaries` all pass (35 pins, 5 resolved files).
- `run-gate-tests` passes 15/15.
- SwiftTerm resolves to 1.99.4.

**Not done:**
- AC5 and AC7 are unproven.
- The step-04 quick review did not run, because the run halted on the blocker first.
