---
id: 1
type: story
title: "A clean checkout builds both apps and passes every gate"
parent: epic-host-session-daemon
covers: [R1, R10]
after: []
refined: true
hitl: false
risk: medium
---

# A clean checkout builds both apps and passes every gate

## Description

The repository skeleton exists: XcodeGen project, four local SwiftPM packages with five library targets, Mac and iOS app shells and tetherd, MIT licence and licence and telemetry gates, all green from a clean checkout.

Every later story adds code into this layout, so it fixes the module boundaries and dependency direction of the spine (AD-1, AD-15) and the build gates of AD-20 before any behaviour exists. It covers R1 in full and the telemetry-SDK check part of R10.

## Requirements

1. **Project generates from `project.yml`** (R1)
   **Given** a fresh clone with Xcode 27.1 (stable, `xcode-select -p` not a beta) and XcodeGen 2.46
   **When** `xcodegen generate` runs at the repository root
   **Then** it exits 0 and writes `Tether.xcodeproj`
   **And** `git check-ignore Tether.xcodeproj` confirms the generated project is ignored.

2. **Package layout matches the spine** (R1)
   **Given** the generated tree
   **When** the owner lists `Packages/`
   **Then** it holds `TetherCore` (library targets `TetherCore` and `TetherTransport`), `TetherHost` (macOS only), `TetherClient` and `TetherUI`, each with a test target
   **And** `Apps/` holds `TetherMac`, `tetherd` (a `main.swift` that only boots TetherHost) and `TetheriOS`
   **And** the dependency direction is the spine's: TetherCore imports only Foundation and CryptoKit; TetherUI does not depend on TetherHost; TetherHost is not linked into TetheriOS.

3. **Pinned third-party packages** (R1)
   **Given** the package manifests
   **When** `Package.resolved` is read
   **Then** SwiftTerm is the vendored v1.99.4 copy in `Vendor/SwiftTerm` (no build plugin; enforced by check-boundaries.sh; owner-approved 2026-12-01), used only by TetherUI and TetherHost
   **And** swift-certificates is used only by TetherTransport and swift-nio only by TetherHost.

4. **Strict Swift 6 everywhere** (R1)
   **Given** every package and app target
   **When** it is built
   **Then** it uses swift-tools-version 6.2 or later, Swift 6 language mode and complete concurrency checking, with warnings treated as errors.

5. **Both apps build and the Mac tests run** (R1)
   **Given** the generated project
   **When** `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test` runs
   **Then** it exits 0 and runs at least one test from a Mac test target declared in `project.yml`
   **And** `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build` exits 0
   **And** the iOS test action, run on a simulator picked at run time from `xcrun simctl list` (iOS 27.2 runtime, never a hard-coded device name), exits 0.

6. **Every package passes `swift test`** (R1)
   **Given** the four packages
   **When** `swift test --package-path Packages/<name>` runs for TetherCore, TetherHost, TetherClient and TetherUI
   **Then** each exits 0 with at least one passing placeholder test.

7. **Bundle identity and Info.plist keys** (R1)
   **Given** the built apps
   **When** their Info.plists are inspected with `plutil -p`
   **Then** the bundle ids are `fr.lauriat.tether.mac` and `fr.lauriat.tether.ios`
   **And** the iOS app declares `NSLocalNetworkUsageDescription`, `NSBonjourServices` = [`_tether._tcp`] and `NSCameraUsageDescription`.

8. **MIT licence and licence gate** (R1)
   **Given** the repository
   **When** `Scripts/check-licenses.sh` runs against the real `Package.resolved`
   **Then** it exits 0, every resolved package's licence is one of MIT, Apache-2.0, BSD-2/3, ISC or Zlib, and each has a line in `THIRD_PARTY.md`
   **And** `LICENSE` at the root is the MIT licence.

9. **The licence gate actually fails** (R1)
   **Given** a test fixture `Package.resolved` that adds a GPL-licensed package
   **When** `Scripts/check-licenses.sh` runs against that fixture
   **Then** it exits non-zero and names the offending package.

10. **No telemetry SDK can slip in** (R10)
    **Given** the resolved dependencies
    **When** `Scripts/check-telemetry.sh` runs (AD-19)
    **Then** it exits 0 on the real tree and non-zero on a fixture naming a known telemetry or crash-reporting SDK.

11. **Ignored artefacts** (R1)
    **Given** `.gitignore`
    **When** `git check-ignore` is run on `Tether.xcodeproj`, `release/x.dmg` and a `.build/` folder
    **Then** all three are ignored, using patterns without a leading slash for release artefacts.

## Boundaries

- No session, protocol, UI or daemon behaviour here; targets are shells.
- No `.p8` key, identity or secret is committed (INV-8).

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/epic-host-session-daemon.md, section Requirements (R1, R10)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-1, AD-2, AD-15, AD-16, AD-19, AD-20, Structural seed and operations, Stack, Consistency conventions)

## Notes

- Assumption: The Mac app is signed for local development only in this story; Developer ID signing and the DMG pipeline come later.
