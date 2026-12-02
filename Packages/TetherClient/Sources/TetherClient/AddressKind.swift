import Foundation
import Network

/// The kind of address a connection reached, for the OKR-2 resume report (LAN and Tailscale have separate targets).
public enum AddressKind: String, Sendable, Codable, Equatable {
    case lan
    case tailscale
    case loopback

    /// Tailscale: the CGNAT range 100.64.0.0/10, the ULA prefix fd7a:115c:a1e0::/48 and MagicDNS names (`*.ts.net`).
    public init(endpoint: NWEndpoint) {
        switch endpoint {
        case .hostPort(let host, _):
            self.init(host: host)
        default:
            // A Bonjour service is on the local network.
            self = .lan
        }
    }

    public init(host: NWEndpoint.Host) {
        switch host {
        case .ipv4(let address):
            let bytes = [UInt8](address.rawValue)
            if address.isLoopback {
                self = .loopback
            } else if bytes.count == 4, bytes[0] == 100, bytes[1] & 0xC0 == 64 {
                self = .tailscale
            } else {
                self = .lan
            }
        case .ipv6(let address):
            let bytes = [UInt8](address.rawValue)
            if address.isLoopback {
                self = .loopback
            } else if bytes.count == 16, Array(bytes[0..<6]) == [0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0] {
                self = .tailscale
            } else {
                self = .lan
            }
        case .name(let name, _):
            let lower = name.lowercased()
            if lower.hasSuffix(".ts.net") || lower.hasSuffix(".ts.net.") {
                self = .tailscale
            } else if lower == "localhost" {
                self = .loopback
            } else {
                self = .lan
            }
        @unknown default:
            self = .lan
        }
    }
}
