import Foundation
import Security
import Crypto
import X509
import SwiftASN1

/// A freshly generated device identity: P-256 key, self-signed cert, and its pin.
struct DeviceCredentials: @unchecked Sendable {
    let name: String
    let privateKey: P256.Signing.PrivateKey
    let certificateDER: Data
    /// SHA-256 over the DER SubjectPublicKeyInfo — the value exchanged via QR.
    let spkiFingerprint: Data

    static func generate(commonName: String) throws -> DeviceCredentials {
        let key = P256.Signing.PrivateKey()
        let subject = try DistinguishedName { CommonName(commonName) }
        let now = Date()
        let cert = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: .init(key.publicKey),
            notValidBefore: now.addingTimeInterval(-3600),
            notValidAfter: now.addingTimeInterval(3600 * 24 * 365 * 10),
            issuer: subject,
            subject: subject,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true))
                try ExtendedKeyUsage([.serverAuth, .clientAuth])
            },
            issuerPrivateKey: .init(key)
        )
        var ser = DER.Serializer()
        try ser.serialize(cert)
        let spki = key.publicKey.derRepresentation // DER SubjectPublicKeyInfo
        return DeviceCredentials(
            name: commonName,
            privateKey: key,
            certificateDER: Data(ser.serializedBytes),
            spkiFingerprint: Data(SHA256.hash(data: spki))
        )
    }
}

enum IdentityStrategy: String, CaseIterable {
    /// SecKeyCreateWithData + SecCertificateCreateWithData + SecIdentityCreate. No keychain.
    case secIdentityCreate
    /// Hand-built PKCS#12 + SecPKCS12Import(kSecImportToMemoryOnly). No keychain.
    case pkcs12InMemory
}

struct SpikeError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

extension DeviceCredentials {
    func makeIdentity(_ strategy: IdentityStrategy) throws -> SecIdentity {
        switch strategy {
        case .secIdentityCreate: return try identityViaSecIdentityCreate()
        case .pkcs12InMemory: return try identityViaPKCS12()
        }
    }

    private func identityViaSecIdentityCreate() throws -> SecIdentity {
        guard let cert = SecCertificateCreateWithData(nil, certificateDER as CFData) else {
            throw SpikeError("SecCertificateCreateWithData failed")
        }
        // x963 = 04 || X || Y || D : the format SecKeyCreateWithData expects for EC private keys.
        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits: 256,
        ]
        var err: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(privateKey.x963Representation as CFData, attrs as CFDictionary, &err) else {
            throw SpikeError("SecKeyCreateWithData: \(err!.takeRetainedValue())")
        }
        guard let identity = SecIdentityCreate(nil, cert, secKey) else {
            throw SpikeError("SecIdentityCreate returned nil")
        }
        return identity
    }

    private func identityViaPKCS12() throws -> SecIdentity {
        let password = "tether-ephemeral"
        let p12 = try PKCS12.build(certificateDER: certificateDER,
                                   pkcs8PrivateKey: privateKey.derRepresentation,
                                   password: password)
        let opts: [CFString: Any] = [
            kSecImportExportPassphrase: password,
            kSecImportToMemoryOnly: true,
        ]
        var items: CFArray?
        let st = SecPKCS12Import(p12 as CFData, opts as CFDictionary, &items)
        guard st == errSecSuccess else {
            throw SpikeError("SecPKCS12Import OSStatus \(st) (\(SecCopyErrorMessageString(st, nil) as String? ?? "?"))")
        }
        guard let arr = items as? [[CFString: Any]], let first = arr.first,
              let idAny = first[kSecImportItemIdentity] else {
            throw SpikeError("SecPKCS12Import: no identity in result")
        }
        return idAny as! SecIdentity
    }
}

/// Extract SHA-256(SPKI) of the peer leaf certificate from a SecTrust.
func peerSPKIFingerprint(_ trust: SecTrust) -> Data? {
    guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
          let leaf = chain.first,
          let pub = SecCertificateCopyKey(leaf) else { return nil }
    var err: Unmanaged<CFError>?
    guard let raw = SecKeyCopyExternalRepresentation(pub, &err) as Data?,
          let p256 = try? P256.Signing.PublicKey(x963Representation: raw) else { return nil }
    return Data(SHA256.hash(data: p256.derRepresentation))
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
