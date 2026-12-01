import Darwin
import Foundation

/// The host addresses the pairing QR carries (`pairing-v1.md` §2): LAN IPv4 addresses first, then Tailscale ones
/// (100.64.0.0/10, CGNAT range Tailscale assigns), so a phone on the same Wi-Fi tries the direct path first.
public enum HostAddresses {
    /// The up, non-loopback, non-link-local IPv4 addresses of this Mac, LAN before Tailscale, without duplicates.
    public static func current() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var found: [UInt32] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let ipv4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            found.append(UInt32(bigEndian: ipv4.s_addr))
        }
        return ordered(found)
    }

    /// Orders host-order IPv4 addresses: LAN first, then Tailscale; drops loopback, link-local and duplicates.
    static func ordered(_ addresses: [UInt32]) -> [String] {
        var seen = Set<UInt32>()
        let usable = addresses.filter { address in
            address >> 24 != 127 && address >> 16 != 0xA9FE && address != 0 && seen.insert(address).inserted
        }
        let tailscale = usable.filter(isTailscale)
        let lan = usable.filter { !isTailscale($0) }
        return (lan + tailscale).map(dotted)
    }

    /// 100.64.0.0/10.
    static func isTailscale(_ address: UInt32) -> Bool {
        address & 0xFFC0_0000 == 0x6440_0000
    }

    static func dotted(_ address: UInt32) -> String {
        "\(address >> 24).\(address >> 16 & 0xFF).\(address >> 8 & 0xFF).\(address & 0xFF)"
    }
}
