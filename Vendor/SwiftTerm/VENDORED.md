# Vendored SwiftTerm

| | |
|---|---|
| Upstream | https://github.com/migueldeicaza/SwiftTerm |
| Version | 1.99.4 (tag `v1.99.4`) |
| Commit | `b30669619244453a66b14a6b10ec859e3016d6fd` (2026-11-24) |
| Licence | MIT (`LICENSE`, unchanged) |
| Vendored on | 2026-12-01 |
| Approved by | Vincent Lauriat (repository owner), 2026-12-01 |

## Why it is vendored

SwiftTerm 1.99.4 declares a build-tool plugin, `SwiftTermBuildInfoPlugin`, backed by the executable
target `SwiftTermBuildInfoGenerator`. Xcode refuses to run a package plugin until someone trusts it
in the IDE, so `xcodebuild` failed on every fresh clone before compiling anything:

```
Validate plug-in "SwiftTermBuildInfoPlugin" in package "swiftterm" ... must be enabled before it can be used
```

Bypassing that check (`-skipPackagePluginValidation`, Xcode defaults, plugin fingerprint files) was
ruled out. Instead, this copy runs the generator once and commits its output, so the package has no
plugin left to trust.

## What differs from upstream

- **Kept, unchanged:** `LICENSE`, `swifterm-terminfo` (the generator's input), and `Sources/SwiftTerm/`
  (including `Documentation.docc`; `Mac/README.md` and `Apple/Metal/Shaders.metal` stay excluded as upstream).
- **Added:** `Sources/SwiftTerm/Generated/SwiftTermBuildInfo.swift` and
  `Sources/SwiftTerm/Generated/SwiftTermTerminfo.swift`, the plugin's two outputs, each with a
  header comment saying where it came from. They were produced by building
  `Sources/SwiftTermBuildInfoGenerator` from the upstream checkout and running it with the same
  three arguments the plugin passes (package directory, build-info output, terminfo output) on a
  clean, detached checkout of the tag: `tag = "v1.99.4"`, `branch = nil`,
  `hasUncommittedChanges = false`.
- **`Package.swift`:** rewritten to a single `SwiftTerm` library target. The plugin, the generator
  target and the target's `plugins:` entry are gone. Not vendored: tests, samples (`TerminalApp`),
  `Termcast`, `SwiftTermFuzz`, `CaptureOutput`, the WASM/web targets, `Tools`, `Benchmarks`, `Web`,
  `Docs`. The package traits and the target's Swift settings are kept as upstream.
- **Dependencies dropped:** `swift-png` (linked by upstream only on Linux, Windows, WASI and Android
  under the `PortableGraphics` trait; Apple builds use ImageIO/Compression), `swift-argument-parser`
  (only `Termcast`) and `swift-docc-plugin` (documentation builds only). Apple builds compile the same
  sources with the same settings as upstream.

`Scripts/check-boundaries.sh` fails if the vendored manifest regains a plugin, if the generated build
info stops naming `v1.99.4`, or if a package declares SwiftTerm from anywhere but `Vendor/SwiftTerm`.
`Scripts/check-licenses.sh` classifies `Vendor/SwiftTerm/LICENSE` against the `swiftterm` row of
`THIRD_PARTY.md`.

## How to update

1. Clone upstream and check out the new tag on a clean, detached HEAD:
   `git clone https://github.com/migueldeicaza/SwiftTerm && git -C SwiftTerm checkout vX.Y.Z`.
2. Read the new `Package.swift` and `Plugins/` for changes to targets, settings, dependencies and the
   plugin's arguments; carry relevant changes into this `Package.swift`, still without any plugin.
3. Replace `LICENSE`, `swifterm-terminfo` and `Sources/SwiftTerm/` with the upstream copies (keep `Generated/`).
4. Regenerate the two files, from outside the checkout:
   `swiftc -O -o /tmp/stgen SwiftTerm/Sources/SwiftTermBuildInfoGenerator/*.swift` then
   `/tmp/stgen "$PWD/SwiftTerm" out/SwiftTermBuildInfo.swift out/SwiftTermTerminfo.swift`,
   and copy them into `Sources/SwiftTerm/Generated/` under the same header comment.
5. Update this file, the version check in `Scripts/check-boundaries.sh` and the `swiftterm` row of
   `THIRD_PARTY.md`; re-check the licence.
6. Run `xcodegen generate`, both app builds, `swift test` for every package, and every `Scripts/check-*.sh`
   plus `Scripts/tests/run-gate-tests.sh`.
