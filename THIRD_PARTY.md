# Third-party packages

Every Swift package resolved by any `Package.resolved` in this repository, and every package vendored
under `Vendor/`, must have one row here (AD-16). `Scripts/check-licenses.sh` reads this table: the **Identity** column is the SwiftPM identity and the
**Licence** column is an SPDX identifier. Allowed licences: MIT, Apache-2.0, BSD-2-Clause, BSD-3-Clause, ISC, Zlib.

| Identity | Version | Licence | URL | Used by |
|---|---|---|---|---|
| swiftterm | 1.99.4 (vendored at `Vendor/SwiftTerm`, commit b30669619244) | MIT | https://github.com/migueldeicaza/SwiftTerm | TetherUI, TetherHost (direct, local path; see `Vendor/SwiftTerm/VENDORED.md`) |
| swift-certificates | 1.21.2 | Apache-2.0 | https://github.com/apple/swift-certificates | TetherTransport (direct) |
| swift-nio | 2.105.2 | Apache-2.0 | https://github.com/apple/swift-nio | TetherHost (direct) |
| swift-asn1 | 1.7.5 | Apache-2.0 | https://github.com/apple/swift-asn1 | swift-certificates (transitive) |
| swift-crypto | 5.2.0 | Apache-2.0 | https://github.com/apple/swift-crypto | swift-certificates (transitive) |
| swift-atomics | 1.3.1 | Apache-2.0 | https://github.com/apple/swift-atomics | swift-nio (transitive) |
| swift-collections | 1.7.7 | Apache-2.0 | https://github.com/apple/swift-collections | swift-nio (transitive) |
| swift-system | 1.9.0 | Apache-2.0 | https://github.com/apple/swift-system | swift-nio (transitive) |
