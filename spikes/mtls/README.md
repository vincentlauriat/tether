# Spike: mutual TLS 1.3 with pinned self-signed certs (Network.framework)

Status: **works** on macOS 27.3 / Xcode 27.1 / Swift 6.4 (Swift 6 language mode).
The same code also **compiles** for iOS (`xcodebuild -scheme SpikeMTLS -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO` → BUILD SUCCEEDED). It was also **run in the iOS 27.1 Simulator** (`xcodebuild … -destination 'generic/platform=iOS Simulator'`, then `xcrun simctl spawn <booted-udid> …/Debug-iphonesimulator/SpikeMTLS`): 6/6 scenarios behave as expected, with the same TLS 1.3 `0x1302` (`run-output-ios-sim.txt`). It has not been run on a physical device.

```
swift run SpikeMTLS        # full log in run-output.txt, exit code 0 = every scenario behaved as expected
```

It runs 6 scenarios: 2 identity strategies × {good pins, client has a wrong host pin, host has a wrong client pin}.
Both "good pins" runs negotiate TLS 1.3 (`0x1302` = TLS_AES_256_GCM_SHA384) and exchange length-prefixed frames both ways.
All 4 wrong-pin runs are rejected (`-9808 bad certificate format` on the side that rejects, `-9825` on the peer).
The login keychain was checked afterwards: it contains no `tether` items.

## Recipe

### 1. Key + self-signed cert (pure Swift)
- `P256.Signing.PrivateKey()` (swift-crypto, which is CryptoKit on Apple platforms).
- `X509.Certificate(...)` from **apple/swift-certificates** (Apache-2), signed with `.init(key)`: v3, issuer = subject = CN, `BasicConstraints.notCertificateAuthority`, `KeyUsage(digitalSignature)`, `ExtendedKeyUsage([.serverAuth, .clientAuth])`, ECDSA-SHA256. To serialize it: `DER.Serializer().serialize(cert)` (this needs the `SwiftASN1` product).
- Pin = `SHA256(key.publicKey.derRepresentation)`. `derRepresentation` **is** the DER SubjectPublicKeyInfo.

### 2. SecIdentity without any keychain (recommended for both iOS and macOS)
```swift
let cert = SecCertificateCreateWithData(nil, certDER as CFData)!
let key  = SecKeyCreateWithData(p256.x963Representation as CFData,        // 04||X||Y||D
            [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
             kSecAttrKeyClass: kSecAttrKeyClassPrivate,
             kSecAttrKeySizeInBits: 256] as CFDictionary, &err)!
let identity = SecIdentityCreate(nil, cert, key)!                      // in-memory only
```
`SecIdentityCreate` is declared in the **public** headers of both the macOS and the iOS 27.1 SDKs, with `API_AVAILABLE(macos(10.12), ios(11.2), …)`. It returns nil if the key does not match the cert. For years it was SPI, so older blog posts say "not available on iOS". With this SDK that is no longer true.

**Fallback (also keychain-free, also tested):** build a PKCS#12 in Swift (`PKCS12.swift`, about 150 lines: certBag + PBES2/PBKDF2-SHA256/AES-256-CBC shrouded key bag + HMAC-SHA256 MAC), then call
`SecPKCS12Import(p12, [kSecImportExportPassphrase: pw, kSecImportToMemoryOnly: true])`.
`kSecImportToMemoryOnly` needs macOS 15 / iOS 18. Without it, macOS imports into the login keychain.

**Not recommended (not exercised in this spike, from known platform behaviour):** adding the key and cert with `SecItemAdd`, then reading `kSecClassIdentity` back with `SecItemCopyMatching`. It works on iOS, but on macOS it either pollutes the file-based login keychain or needs the data-protection keychain (`kSecUseDataProtectionKeychain`), which requires a signed app with a keychain-access-group entitlement (`-34018` otherwise). That makes a CLI or spike awkward. The approach is only useful if the private key must persist in the keychain or the Secure Enclave. For persistence, store the raw key in the keychain (as a generic password or a SecKey) and rebuild the identity at launch with `SecIdentityCreate`.

### 3. TLS options (identical on host and client)
```swift
let tls = NWProtocolTLS.Options(); let sec = tls.securityProtocolOptions
sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv13)
sec_protocol_options_set_local_identity(sec, sec_identity_create(identity)!)
sec_protocol_options_set_peer_authentication_required(sec, true)   // makes the server request + require a client cert
sec_protocol_options_set_verify_block(sec, { _, secTrust, complete in
    let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
    let leaf  = (SecTrustCopyCertificateChain(trust) as! [SecCertificate])[0]
    let raw   = SecKeyCopyExternalRepresentation(SecCertificateCopyKey(leaf)!, nil)! as Data
    let spki  = try! P256.Signing.PublicKey(x963Representation: raw).derRepresentation
    complete(SHA256.hash(data: spki) == expectedPin)    // do NOT call SecTrustEvaluate: the cert is self-signed
}, queue)
NWParameters(tls: tls, tcp: NWProtocolTCP.Options())  // → NWListener(using:on:) / NWConnection(host:port:using:)
```

## Pitfalls observed
1. **In TLS 1.3, client `.ready` does not mean that the server accepted the client.** The client finishes the handshake before the server runs its verify block. When the host rejects the client pin, the client still reaches `.ready` and only fails on the first read (`-9825`). The protocol must therefore treat the session as authenticated only after a first application-level frame has round-tripped (for example a hello/ack).
2. A rejection from the verify block appears as `-9808 errSSLBadCert` locally, and as `-9825 errSSLPeerBadCert` (an alert) on the peer. Watch `.waiting(error)` on `NWConnection` as well as `.failed`, because TLS errors can land in either state.
3. `SecKeyCreateWithData` expects **x963** (`04||X||Y||D`, 97 bytes) for EC private keys, not PKCS#8 or SEC1 DER. The PKCS#12 path expects **PKCS#8** (`P256.Signing.PrivateKey.derRepresentation`).
4. Pin the SPKI, not the whole certificate. That way a cert can be re-issued (new validity period) with the same key without re-pairing.
5. Put the verify block on a known queue. Its completion must always be called, otherwise the handshake hangs.
6. Swift 6 strict concurrency: `NWConnection` and `NWListener` callbacks compile cleanly. One-shot continuations need a lock-guarded wrapper (`OneShot` in `main.swift`) because the state handlers fire more than once.
7. **swift-certificates links BoringSSL into the binary, even on Apple platforms.** The debug binary contains 3,937 `CCryptoBoringSSL_` symbols and is about 10 MB. It most likely comes in through `_CryptoExtras`, which swift-certificates uses for RSA (cause not isolated). That matters for app size and for symbol or version clashes if Tether later adds NIO-SSL or gRPC. Alternative: hand-roll the ~370-byte self-signed cert DER (TBSCertificate + ECDSA signature from CryptoKit, using the same tiny DER helper as `PKCS12.swift`) and drop the dependency entirely. Only cert *generation* needs a library; the pin check above uses Security + CryptoKit alone.
8. The log interleaves output from one scenario's teardown (late host `-9825`/`-9808` lines) under the header of the next scenario. This is cosmetic.

## Files
- `Sources/SpikeMTLS/Identity.swift`: key/cert generation, both identity strategies, SPKI pin extraction
- `Sources/SpikeMTLS/PKCS12.swift`: minimal PKCS#12 writer (fallback path only)
- `Sources/SpikeMTLS/main.swift`: NWListener/NWConnection, TLS options, framing, scenarios
- `run-output.txt`: captured output of the last macOS run
- `run-output-ios-sim.txt`: captured output of the iOS Simulator run
