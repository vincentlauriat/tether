#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// The host addresses the pairing QR and `Welcome.host_addrs` carry (`pairing-v1.md` §2), in dialling order:
/// LAN IPv4, LAN IPv6 (global unicast), Tailscale IPv4 (100.64.0.0/10), Tailscale IPv6 (fd7a:115c:a1e0::/48). A phone on
/// the same Wi-Fi tries the direct path first; a phone sharing its connection with the Mac reaches it over IPv6 (the
/// Mac's IPv4 there is the 464XLAT address 192.0.0.2, which only the Mac itself can use).
public enum HostAddresses {
    /// At most this many addresses: each one adds `AddressRace.stagger` before the next (Tailscale) attempt.
    public static let maxCount = 6
    /// At most this many LAN IPv6 addresses (one per prefix is enough; extra ones only delay Tailscale).
    static let maxLANIPv6 = 2

    /// An IPv6 address of this Mac with its `in6_ifreq` flags (`IN6_IFF_*`).
    struct IPv6Address: Equatable {
        var bytes: [UInt8]
        var flags: Int32
    }

    /// The up, non-loopback addresses of this Mac, ordered, without duplicates.
    public static func current() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        #if canImport(Darwin)
        let flagsSocket = socket(AF_INET6, SOCK_DGRAM, 0)
        defer { if flagsSocket >= 0 { close(flagsSocket) } }
        #endif
        var ipv4: [UInt32] = []
        var ipv6: [IPv6Address] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(truncatingIfNeeded: entry.pointee.ifa_flags)
            guard flags & Int32(IFF_UP) != 0, flags & Int32(IFF_LOOPBACK) == 0, let address = entry.pointee.ifa_addr
            else { continue }
            switch Int32(address.pointee.sa_family) {
            case AF_INET:
                let value = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                ipv4.append(UInt32(bigEndian: value.s_addr))
            #if canImport(Darwin)
            case AF_INET6:
                let socketAddress = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                let bytes = withUnsafeBytes(of: socketAddress.sin6_addr) { Array($0) }
                guard let addressFlags = ipv6Flags(socketAddress, interface: entry.pointee.ifa_name,
                                                   socket: flagsSocket) else { continue }
                ipv6.append(IPv6Address(bytes: bytes, flags: addressFlags))
            #endif
            default:
                continue
            }
        }
        #if !canImport(Darwin)
        ipv6 = linuxIPv6(procNetIfInet6: (try? String(contentsOfFile: "/proc/net/if_inet6", encoding: .utf8)) ?? "")
        #endif
        return ordered(ipv4: ipv4, ipv6: ipv6)
    }

    /// Linux `IFA_F_TEMPORARY | IFA_F_DADFAILED | IFA_F_DEPRECATED | IFA_F_TENTATIVE` (linux/if_addr.h): the same
    /// unusable addresses as `excludedIPv6Flags` on Darwin.
    static let linuxExcludedIPv6Flags = 0x01 | 0x08 | 0x20 | 0x40

    /// The IPv6 addresses listed in `/proc/net/if_inet6` (`address ifindex prefixlen scope flags name`, the address
    /// as 32 hex digits), loopback skipped. Linux flags that make an address unusable map to Darwin's `TEMPORARY`
    /// bit, so `ordered` filters both platforms alike.
    static func linuxIPv6(procNetIfInet6 text: String) -> [IPv6Address] {
        text.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 6, fields[5] != "lo", fields[0].count == 32,
                  let linuxFlags = Int(fields[4], radix: 16) else { return nil }
            var bytes: [UInt8] = []
            var index = fields[0].startIndex
            while index < fields[0].endIndex {
                let next = fields[0].index(index, offsetBy: 2)
                guard let byte = UInt8(fields[0][index ..< next], radix: 16) else { return nil }
                bytes.append(byte)
                index = next
            }
            return IPv6Address(bytes: bytes, flags: linuxFlags & linuxExcludedIPv6Flags != 0 ? 0x0080 : 0)
        }
    }

    /// Orders host-order IPv4 addresses: LAN first, then Tailscale.
    static func ordered(_ addresses: [UInt32]) -> [String] {
        ordered(ipv4: addresses, ipv6: [])
    }

    /// LAN IPv4, LAN IPv6, Tailscale IPv4, Tailscale IPv6; drops loopback, link-local, the 192.0.0.0/24 block
    /// (464XLAT), unusable IPv6 (temporary, deprecated, CLAT46, tentative…) and duplicates; at most `maxCount`, two of
    /// them kept for Tailscale.
    static func ordered(ipv4: [UInt32], ipv6: [IPv6Address]) -> [String] {
        var seen4 = Set<UInt32>()
        let usable4 = ipv4.filter { address in
            address >> 24 != 127 && address >> 16 != 0xA9FE && address >> 8 != 0xC0_0000 && address != 0
                && seen4.insert(address).inserted
        }
        var seen6 = Set<[UInt8]>()
        let usable6 = ipv6.filter { address in
            address.bytes.count == 16 && address.flags & excludedIPv6Flags == 0
                && (isGlobalUnicast(address.bytes) || isTailscale(address.bytes)) && seen6.insert(address.bytes).inserted
        }
        let lan4 = usable4.filter { !isTailscale($0) }.map(dotted)
        let tailscale4 = usable4.filter(isTailscale).map(dotted)
        let lan6 = usable6.filter { !isTailscale($0.bytes) }.prefix(maxLANIPv6).map { colon($0.bytes) }
        let tailscale6 = usable6.filter { isTailscale($0.bytes) }.map { colon($0.bytes) }
        // Tailscale is the only path off the LAN: the cap never drops it.
        let tailscale = Array((tailscale4 + tailscale6).prefix(2))
        // One slot is kept for LAN IPv6 too: on a hotspot it is the direct path, and VM bridges or VPNs can carry
        // enough IPv4 addresses to push it out.
        let room = maxCount - tailscale.count
        let lan4Kept = Array(lan4.prefix(lan6.isEmpty ? room : room - 1))
        return lan4Kept + Array(lan6.prefix(room - lan4Kept.count)) + tailscale
    }

    /// 100.64.0.0/10.
    static func isTailscale(_ address: UInt32) -> Bool {
        address & 0xFFC0_0000 == 0x6440_0000
    }

    /// fd7a:115c:a1e0::/48, Tailscale's IPv6 range.
    static func isTailscale(_ bytes: [UInt8]) -> Bool {
        bytes.count == 16 && bytes[0 ..< 6].elementsEqual([0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0])
    }

    /// 2000::/3.
    static func isGlobalUnicast(_ bytes: [UInt8]) -> Bool {
        bytes.count == 16 && bytes[0] & 0xE0 == 0x20
    }

    /// `IN6_IFF_ANYCAST | TENTATIVE | DUPLICATED | DETACHED | DEPRECATED | TEMPORARY | CLAT46` (netinet6/in6_var.h):
    /// addresses a peer cannot rely on (temporary ones rotate within a day; CLAT46 is the translator's).
    static let excludedIPv6Flags: Int32 = 0x0001 | 0x0002 | 0x0004 | 0x0008 | 0x0010 | 0x0080 | 0x1000

    #if canImport(Darwin)
    /// `SIOCGIFAFLAG_IN6` (`_IOWR('i', 73, struct in6_ifreq)`), not imported into Swift as a macro.
    private static let getAddressFlagsRequest: UInt =
        0xC000_0000 | (UInt(MemoryLayout<in6_ifreq>.size & 0x1FFF) << 16) | (UInt(UInt8(ascii: "i")) << 8) | 73

    /// The `IN6_IFF_*` flags of `address` on `interface`, or `nil` when they cannot be read (the address is skipped).
    private static func ipv6Flags(_ address: sockaddr_in6, interface: UnsafePointer<CChar>, socket: Int32) -> Int32? {
        guard socket >= 0 else { return nil }
        var request = in6_ifreq()
        let name = Array(UnsafeBufferPointer(start: interface, count: Int(strnlen(interface, Int(IFNAMSIZ) - 1))))
        withUnsafeMutableBytes(of: &request.ifr_name) { buffer in
            name.withUnsafeBytes { buffer.copyMemory(from: $0) }
        }
        request.ifr_ifru.ifru_addr = address
        guard ioctl(socket, getAddressFlagsRequest, &request) == 0 else { return nil }
        return request.ifr_ifru.ifru_flags6
    }
    #endif

    static func dotted(_ address: UInt32) -> String {
        "\(address >> 24).\(address >> 16 & 0xFF).\(address >> 8 & 0xFF).\(address & 0xFF)"
    }

    /// RFC 5952 text form, no brackets, no zone.
    static func colon(_ bytes: [UInt8]) -> String {
        var address = in6_addr()
        withUnsafeMutableBytes(of: &address) { $0.copyBytes(from: bytes.prefix(16)) }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &address, &buffer, socklen_t(buffer.count)) != nil else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
