#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import Testing
@testable import TetherCore

@Suite struct PairingURITests {
    static let invitation = PairingInvitation(
        hostID: "abcdefghijklmnopqrstuvwx23", hostSPKI: Data(repeating: 0xAB, count: 32),
        addresses: ["192.168.1.20", "100.101.102.103"], port: 7341, otp: Data(0..<16), expiresAt: 1_764_547_500)

    @Test func roundTripsWithTheContractFieldOrder() throws {
        let uri = Self.invitation.uri
        #expect(uri.hasPrefix("tether://pair?v=1&host=abcdefghijklmnopqrstuvwx23&spki="))
        #expect(uri.contains("&addrs=192.168.1.20,100.101.102.103&port=7341&otp=AAECAwQFBgcICQoLDA0ODw&exp=1764547500"))
        #expect(try PairingInvitation(uri: uri) == Self.invitation)
    }

    @Test func escapesAddressesAndIgnoresUnknownParameters() throws {
        var invitation = Self.invitation
        invitation.addresses = ["fe80::1%en0", "mac.local"]
        let uri = invitation.uri
        #expect(uri.contains("addrs=fe80%3A%3A1%25en0,mac.local"))
        #expect(try PairingInvitation(uri: uri + "&future=1") == invitation)
    }

    @Test func refusesMalformedURIs() {
        let good = Self.invitation.uri
        func refused(_ uri: String) -> PairingURIError? {
            do {
                _ = try PairingInvitation(uri: uri)
                return nil
            } catch {
                return error
            }
        }
        #expect(refused("https://pair?v=1") == .notPairingURI)
        #expect(refused("tether://other?v=1") == .notPairingURI)
        #expect(refused(good.replacingOccurrences(of: "v=1", with: "v=2")) == .unsupportedVersion("2"))
        #expect(refused(good.replacingOccurrences(of: "&port=7341", with: "")) == .missing("port"))
        #expect(refused(good.replacingOccurrences(of: "port=7341", with: "port=0")) == .invalid("port"))
        #expect(refused(good.replacingOccurrences(of: "exp=1764547500", with: "exp=soon")) == .invalid("exp"))
        #expect(refused(good.replacingOccurrences(of: "otp=AAECAwQFBgcICQoLDA0ODw", with: "otp=AAEC")) == .invalid("otp"))
        #expect(refused(good.replacingOccurrences(of: "192.168.1.20,100.101.102.103", with: "")) == .invalid("addrs"))
        #expect(refused(good.replacingOccurrences(of: "abcdefghijklmnopqrstuvwx23", with: "ABC")) == .invalid("host"))
    }

    @Test func carriesTheOptionalHostNameLastAndCleansIt() throws {
        var invitation = Self.invitation
        invitation.hostName = "Vincent’s Mac & co"
        let uri = invitation.uri
        #expect(uri.hasSuffix("&exp=1764547500&name=Vincent%E2%80%99s%20Mac%20%26%20co"))
        #expect(try PairingInvitation(uri: uri).hostName == "Vincent’s Mac & co")
        // Without `name` (an older host) the code still pairs; a blank or control-only name reads as none.
        #expect(try PairingInvitation(uri: Self.invitation.uri).hostName == nil)
        #expect(try PairingInvitation(uri: Self.invitation.uri + "&name=%20%0A").hostName == nil)
        let long = String(repeating: "M", count: 80)
        #expect(try PairingInvitation(uri: Self.invitation.uri + "&name=\(long)").hostName?.count == 64)
        #expect(PairingInvitation.cleanName("  Studio\u{7}Mac \n") == "StudioMac")
    }

    @Test func descriptionNeverPrintsTheCode() {
        let otp = Base64URL.encode(Self.invitation.otp)
        #expect(!"\(Self.invitation)".contains(otp))
        #expect(!String(reflecting: Self.invitation).contains(otp))
    }
}

@Suite struct PairingProofTests {
    let otp = Data(0..<16)
    let host = Data(repeating: 0x11, count: 32)
    let device = Data(repeating: 0x22, count: 32)
    let nonce = Data(repeating: 0x33, count: 16)

    @Test func matchesAnIndependentHMACOfTheContractMessage() throws {
        let proof = try PairingProof.compute(otp: otp, hostSPKI: host, deviceSPKI: device, nonce: nonce)
        var message = Data("tether-pair-v1".utf8)
        message += host
        message += device
        message += nonce
        let expected = Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: otp)))
        #expect(proof == expected)
        #expect(proof.count == 32)
        #expect(PairingProof.isValid(proof, otp: otp, hostSPKI: host, deviceSPKI: device, nonce: nonce))
    }

    @Test func aProofBoundToAnyOtherInputIsRefused() throws {
        let proof = try PairingProof.compute(otp: otp, hostSPKI: host, deviceSPKI: device, nonce: nonce)
        let otherHost = Data(repeating: 0x44, count: 32)
        #expect(!PairingProof.isValid(proof, otp: otp, hostSPKI: otherHost, deviceSPKI: device, nonce: nonce))
        #expect(!PairingProof.isValid(proof, otp: otp, hostSPKI: host, deviceSPKI: otherHost, nonce: nonce))
        #expect(!PairingProof.isValid(proof, otp: Data(1..<17), hostSPKI: host, deviceSPKI: device, nonce: nonce))
        #expect(!PairingProof.isValid(proof, otp: otp, hostSPKI: host, deviceSPKI: device,
                                      nonce: Data(repeating: 0, count: 16)))
        var tampered = proof
        tampered[0] ^= 1
        #expect(!PairingProof.isValid(tampered, otp: otp, hostSPKI: host, deviceSPKI: device, nonce: nonce))
        #expect(!PairingProof.isValid(proof, otp: otp, hostSPKI: host, deviceSPKI: device, nonce: Data(count: 8)))
    }

    @Test func refusesWrongInputLengths() {
        #expect(throws: PairingProof.InputError.otpLength) {
            try PairingProof.compute(otp: Data(count: 8), hostSPKI: host, deviceSPKI: device, nonce: nonce)
        }
        #expect(throws: PairingProof.InputError.spkiLength) {
            try PairingProof.compute(otp: otp, hostSPKI: Data(count: 31), deviceSPKI: device, nonce: nonce)
        }
        #expect(throws: PairingProof.InputError.nonceLength) {
            try PairingProof.compute(otp: otp, hostSPKI: host, deviceSPKI: device, nonce: Data(count: 17))
        }
        #expect(PairingProof.randomBytes().count == 16)
        #expect(PairingProof.randomBytes() != PairingProof.randomBytes())
    }
}

@Suite struct HostServiceTXTTests {
    @Test func theRecordNamesTheHostAndOnlyPairedHostsMatch() {
        let record = HostServiceTXT.record(hostID: "abcdefghijklmnopqrstuvwx23")
        #expect(record == ["id": "abcdefghijklmnopqrstuvwx23"])
        #expect(HostServiceTXT.pairedHostID(in: record, paired: ["abcdefghijklmnopqrstuvwx23"]) == "abcdefghijklmnopqrstuvwx23")
        #expect(HostServiceTXT.pairedHostID(in: record, paired: ["other"]) == nil, "an unpaired host is never dialled")
        #expect(HostServiceTXT.pairedHostID(in: [:], paired: ["abcdefghijklmnopqrstuvwx23"]) == nil, "no id, no dial")
    }
}
