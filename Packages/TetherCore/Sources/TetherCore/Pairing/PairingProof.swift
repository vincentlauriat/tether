#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// The pairing proof of AD-9 (`docs/protocol/pairing-v1.md` §4):
///
/// `proof = HMAC-SHA256(key: otp, message: "tether-pair-v1" ‖ host_spki ‖ device_spki ‖ nonce)`
///
/// with `host_spki` and `device_spki` the 32-byte SHA-256 pins, `nonce` 16 random bytes chosen by the device, and
/// the label its 14 ASCII bytes. Every part has a fixed length, so the concatenation is unambiguous. Binding both
/// pins means a proof made for one host, or relayed by a machine in the middle with its own certificate, does not
/// verify anywhere else.
public enum PairingProof {
    public static let label = Data("tether-pair-v1".utf8)
    public static let nonceLength = 16

    /// Why a proof could not be computed: an input has the wrong length.
    public enum InputError: Error, Sendable, Equatable {
        case otpLength
        case spkiLength
        case nonceLength
    }

    /// The HMAC input.
    public static func message(hostSPKI: Data, deviceSPKI: Data, nonce: Data) throws(InputError) -> Data {
        guard hostSPKI.count == PairingInvitation.spkiLength, deviceSPKI.count == PairingInvitation.spkiLength else {
            throw .spkiLength
        }
        guard nonce.count == nonceLength else { throw .nonceLength }
        return label + hostSPKI + deviceSPKI + nonce
    }

    /// The 32-byte proof the device sends in `PairComplete`.
    public static func compute(otp: Data, hostSPKI: Data, deviceSPKI: Data, nonce: Data) throws(InputError) -> Data {
        guard otp.count == PairingInvitation.otpLength else { throw .otpLength }
        let input = try message(hostSPKI: hostSPKI, deviceSPKI: deviceSPKI, nonce: nonce)
        return Data(HMAC<SHA256>.authenticationCode(for: input, using: SymmetricKey(data: otp)))
    }

    /// Whether `proof` is the proof for these inputs, compared in constant time. False for any malformed input.
    public static func isValid(_ proof: Data, otp: Data, hostSPKI: Data, deviceSPKI: Data, nonce: Data) -> Bool {
        guard otp.count == PairingInvitation.otpLength,
              let input = try? message(hostSPKI: hostSPKI, deviceSPKI: deviceSPKI, nonce: nonce) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: input, using: SymmetricKey(data: otp))
    }

    /// 16 fresh random bytes from the system CSPRNG (CryptoKit key generation), for a nonce or a one-time code.
    public static func randomBytes() -> Data {
        SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    }
}
