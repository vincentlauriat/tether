import Foundation
import Crypto
import CommonCrypto

/// Minimal PKCS#12 (RFC 7292) writer, OpenSSL-3-style:
/// cert in certBag, key in pkcs8ShroudedKeyBag (PBES2 / PBKDF2-HMAC-SHA256 / AES-256-CBC),
/// HMAC-SHA256 MAC with the PKCS#12 KDF. Only used for the fallback identity path.
enum PKCS12 {
    // MARK: tiny DER encoder
    static func len(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var bytes: [UInt8] = []; var v = n
        while v > 0 { bytes.insert(UInt8(v & 0xff), at: 0); v >>= 8 }
        return [0x80 | UInt8(bytes.count)] + bytes
    }
    static func tlv(_ tag: UInt8, _ c: [UInt8]) -> [UInt8] { [tag] + len(c.count) + c }
    static func seq(_ parts: [UInt8]...) -> [UInt8] { tlv(0x30, parts.flatMap { $0 }) }
    static func set(_ parts: [UInt8]...) -> [UInt8] { tlv(0x31, parts.flatMap { $0 }) }
    static func octets(_ b: [UInt8]) -> [UInt8] { tlv(0x04, b) }
    static func explicit0(_ b: [UInt8]) -> [UInt8] { tlv(0xA0, b) }
    static let null: [UInt8] = [0x05, 0x00]
    static func int(_ v: Int) -> [UInt8] {
        var bytes: [UInt8] = []; var x = v
        repeat { bytes.insert(UInt8(x & 0xff), at: 0); x >>= 8 } while x > 0
        if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
        return tlv(0x02, bytes)
    }
    static func oid(_ s: String) -> [UInt8] {
        let c = s.split(separator: ".").map { Int($0)! }
        var out: [UInt8] = [UInt8(c[0] * 40 + c[1])]
        for v in c.dropFirst(2) {
            var chunk: [UInt8] = [UInt8(v & 0x7f)]; var x = v >> 7
            while x > 0 { chunk.insert(UInt8(x & 0x7f) | 0x80, at: 0); x >>= 7 }
            out += chunk
        }
        return tlv(0x06, out)
    }

    static func random(_ n: Int) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return b
    }

    // MARK: OIDs
    static let oidData = "1.2.840.113549.1.7.1"
    static let oidCertBag = "1.2.840.113549.1.12.10.1.3"
    static let oidShroudedKeyBag = "1.2.840.113549.1.12.10.1.2"
    static let oidX509Cert = "1.2.840.113549.1.9.22.1"
    static let oidLocalKeyID = "1.2.840.113549.1.9.21"
    static let oidPBES2 = "1.2.840.113549.1.5.13"
    static let oidPBKDF2 = "1.2.840.113549.1.5.12"
    static let oidHmacSHA256 = "1.2.840.113549.2.9"
    static let oidAES256CBC = "2.16.840.1.101.3.4.1.42"
    static let oidSHA256 = "2.16.840.1.101.3.4.2.1"

    static func build(certificateDER: Data, pkcs8PrivateKey: Data, password: String) throws -> Data {
        let iterations = 2048
        let localKeyID = Array(SHA256.hash(data: certificateDER).prefix(20))
        let attrs = set(seq(oid(oidLocalKeyID), set(octets(localKeyID))))

        // certBag
        let certBag = seq(oid(oidX509Cert), explicit0(octets(Array(certificateDER))))
        let certSafeBag = seq(oid(oidCertBag), explicit0(certBag), attrs)
        let certSafeContents = seq(certSafeBag)

        // pkcs8ShroudedKeyBag with PBES2
        let salt = random(16), iv = random(16)
        let pwUTF8 = Array(password.utf8)
        var key = [UInt8](repeating: 0, count: 32)
        let kdf = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, pwUTF8.count,
                                       salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                       UInt32(iterations), &key, key.count)
        guard kdf == kCCSuccess else { throw SpikeError("PBKDF2 failed") }
        let plain = Array(pkcs8PrivateKey)
        var out = [UInt8](repeating: 0, count: plain.count + 16); var outLen = 0
        let cc = CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                         key, key.count, iv, plain, plain.count, &out, out.count, &outLen)
        guard cc == kCCSuccess else { throw SpikeError("AES failed") }
        let algId = seq(oid(oidPBES2), seq(
            seq(oid(oidPBKDF2), seq(octets(salt), int(iterations), seq(oid(oidHmacSHA256), null))),
            seq(oid(oidAES256CBC), octets(iv))
        ))
        let epki = seq(algId, octets(Array(out[0..<outLen])))
        let keySafeBag = seq(oid(oidShroudedKeyBag), explicit0(epki), attrs)
        let keySafeContents = seq(keySafeBag)

        // AuthenticatedSafe: two plain 'data' ContentInfos
        let authSafe = seq(
            seq(oid(oidData), explicit0(octets(certSafeContents))),
            seq(oid(oidData), explicit0(octets(keySafeContents)))
        )

        // MAC: PKCS#12 KDF (ID=3) → HMAC-SHA256 over authSafe bytes
        let macSalt = random(16)
        let macKey = pkcs12KDF(password: password, salt: macSalt, id: 3, iterations: iterations, length: 32)
        let mac = Array(HMAC<SHA256>.authenticationCode(for: authSafe, using: SymmetricKey(data: macKey)))
        let macData = seq(seq(seq(oid(oidSHA256), null), octets(mac)), octets(macSalt), int(iterations))

        let pfx = seq(int(3), seq(oid(oidData), explicit0(octets(authSafe))), macData)
        return Data(pfx)
    }

    /// RFC 7292 Appendix B.2 with SHA-256 (u=32, v=64).
    static func pkcs12KDF(password: String, salt: [UInt8], id: UInt8, iterations: Int, length: Int) -> [UInt8] {
        let u = 32, v = 64
        var pw: [UInt8] = []
        for cu in password.utf16 { pw += [UInt8(cu >> 8), UInt8(cu & 0xff)] }
        pw += [0, 0]
        func fill(_ b: [UInt8]) -> [UInt8] {
            guard !b.isEmpty else { return [] }
            let n = v * ((b.count + v - 1) / v)
            return (0..<n).map { b[$0 % b.count] }
        }
        let D = [UInt8](repeating: id, count: v)
        var I = fill(salt) + fill(pw)
        var result: [UInt8] = []
        while result.count < length {
            var A = Array(SHA256.hash(data: D + I))
            for _ in 1..<iterations { A = Array(SHA256.hash(data: A)) }
            result += A
            if result.count >= length { break }
            let B = (0..<v).map { A[$0 % u] }
            for j in stride(from: 0, to: I.count, by: v) {
                var carry = 1
                for k in stride(from: v - 1, through: 0, by: -1) {
                    let s = Int(I[j + k]) + Int(B[k]) + carry
                    I[j + k] = UInt8(s & 0xff); carry = s >> 8
                }
            }
        }
        return Array(result.prefix(length))
    }
}
