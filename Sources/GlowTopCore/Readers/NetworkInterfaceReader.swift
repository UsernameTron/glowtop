import Darwin
import Foundation
import SystemConfiguration

/// SPEC.md §5.4.5. One network interface's cumulative counters.
///
/// The routing socket's `NET_RT_IFLIST2` dump carries them as `if_data64`. The packet and
/// error fields are 64 bits wide. The two byte fields are not what the type says: for any
/// caller that is not an Apple platform binary the kernel rounds them down to 1 KiB and
/// truncates them to 32 bits (`sysctl_iflist2`, XNU `bsd/net/rtsock.c`). They wrap every
/// 4 GiB, as `getifaddrs`' `if_data` does (§5.4.3): every 3.4 seconds on a saturated
/// 10 Gb/s link. `NetworkInterfaceReader.byteDelta` reads through one wrap, and
/// `InterfaceByteTotals` carries a total across them.
public struct NetworkInterface: Sendable, Codable, Equatable {
    /// The BSD name, e.g. `en0`.
    public let name: String
    public let isUp: Bool
    public let isLoopback: Bool
    /// The link's negotiated rate in bits per second; zero when the driver reports none.
    public let linkBitsPerSecond: UInt64
    public let bytesIn: UInt64
    public let bytesOut: UInt64
    public let packetsIn: UInt64
    public let packetsOut: UInt64
    public let errorsIn: UInt64
    public let errorsOut: UInt64

    public init(
        name: String, isUp: Bool, isLoopback: Bool, linkBitsPerSecond: UInt64,
        bytesIn: UInt64, bytesOut: UInt64, packetsIn: UInt64, packetsOut: UInt64,
        errorsIn: UInt64, errorsOut: UInt64
    ) {
        self.name = name
        self.isUp = isUp
        self.isLoopback = isLoopback
        self.linkBitsPerSecond = linkBitsPerSecond
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.packetsIn = packetsIn
        self.packetsOut = packetsOut
        self.errorsIn = errorsIn
        self.errorsOut = errorsOut
    }

    /// §5.4.2's rule: loopback is never counted, and neither is an interface silent since boot.
    public var isCounted: Bool {
        !isLoopback && (bytesIn != 0 || bytesOut != 0)
    }
}

/// What macOS calls an interface, e.g. `Wi-Fi` / `IEEE80211` for `en1`.
public struct NetworkInterfaceIdentity: Sendable, Codable, Equatable {
    /// The name System Settings shows: `Ethernet`, `Wi-Fi`, `Thunderbolt Bridge`.
    public let displayName: String?
    /// SystemConfiguration's interface type: `Ethernet`, `IEEE80211`, `Bridge`.
    public let kind: String?

    public init(displayName: String?, kind: String?) {
        self.displayName = displayName
        self.kind = kind
    }
}

/// One interface's throughput over one interval.
public struct NetworkInterfaceRate: Sendable, Codable, Equatable {
    public let name: String
    public let displayName: String?
    public let kind: String?
    public let linkBitsPerSecond: UInt64
    public let bytesInPerSecond: Double
    public let bytesOutPerSecond: Double

    public init(
        name: String, displayName: String?, kind: String?, linkBitsPerSecond: UInt64,
        bytesInPerSecond: Double, bytesOutPerSecond: Double
    ) {
        self.name = name
        self.displayName = displayName
        self.kind = kind
        self.linkBitsPerSecond = linkBitsPerSecond
        self.bytesInPerSecond = bytesInPerSecond
        self.bytesOutPerSecond = bytesOutPerSecond
    }

    public var totalBytesPerSecond: Double { bytesInPerSecond + bytesOutPerSecond }

    /// `Wi-Fi (en1)` when macOS names the interface, `en1` when it does not.
    public var label: String {
        guard let displayName, !displayName.isEmpty else { return name }
        return "\(displayName) (\(name))"
    }
}

/// SPEC.md §5.4.5 -- **public**: `sysctl(3)` over the routing socket and SystemConfiguration.
public enum NetworkInterfaceReader {
    /// `NET_RT_IFLIST2` (`<sys/socket.h>`) and `RTM_IFINFO2` (`<net/route.h>`), written out:
    /// the values are part of the kernel's stable routing-socket interface.
    static let netRTIfList2: Int32 = 6
    static let rtmIfInfo2: UInt8 = 0x12

    /// The byte counters' real width for a caller that is not an Apple platform binary.
    static let byteCounterModulus: UInt64 = 1 << 32
    /// How far above its link's stated rate a wrapped delta may read and still be believed.
    static let wrapHeadroom = 1.25

    /// Every interface the kernel lists, or `nil` when the `sysctl` fails.
    public static func readInterfaces() -> [NetworkInterface]? {
        guard let table = readTable() else { return nil }
        return parse(table.buffer, length: table.length)
    }

    /// The raw `NET_RT_IFLIST2` table and the length the kernel filled.
    static func readTable() -> (buffer: [UInt8], length: Int)? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, netRTIfList2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return nil }
        // The table can grow between the two calls; a little slack avoids one ENOMEM retry.
        length += 4096
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0, length > 0 else { return nil }
        return (buffer, length)
    }

    /// Walks the variable-length routing messages. Only `RTM_IFINFO2` records are read; every
    /// other record is skipped by its own stated length. A zero length ends the walk rather
    /// than looping forever on a malformed buffer.
    ///
    /// The name is read from the message itself when `embeddedNames` is set, and asked of
    /// `nameForIndex` (the kernel, by default) when the message does not carry a plain one.
    static func parse(
        _ buffer: [UInt8], length: Int, embeddedNames: Bool = true,
        nameForIndex: ((UInt32) -> String?)? = nil
    ) -> [NetworkInterface] {
        let limit = min(length, buffer.count)
        let lookup: (UInt32) -> String? = nameForIndex ?? { (index: UInt32) -> String? in
            interfaceName(index: index)
        }
        var interfaces: [NetworkInterface] = []
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= limit {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let messageLength = Int(header.ifm_msglen)
                guard messageLength > 0 else { break }
                defer { offset += messageLength }

                guard header.ifm_type == rtmIfInfo2,
                      offset + MemoryLayout<if_msghdr2>.size <= limit
                else { continue }
                let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)

                var found: String?
                if embeddedNames {
                    found = embeddedName(raw, at: offset + MemoryLayout<if_msghdr2>.size,
                                         end: min(offset + messageLength, limit))
                }
                if found == nil { found = lookup(UInt32(message.ifm_index)) }
                guard let name = found else { continue }

                let data = message.ifm_data
                interfaces.append(NetworkInterface(
                    name: name,
                    isUp: message.ifm_flags & IFF_UP != 0,
                    isLoopback: message.ifm_flags & IFF_LOOPBACK != 0,
                    linkBitsPerSecond: data.ifi_baudrate,
                    bytesIn: data.ifi_ibytes, bytesOut: data.ifi_obytes,
                    packetsIn: data.ifi_ipackets, packetsOut: data.ifi_opackets,
                    errorsIn: data.ifi_ierrors, errorsOut: data.ifi_oerrors
                ))
            }
        }
        return interfaces
    }

    /// The name in the `sockaddr_dl` that follows an `RTM_IFINFO2` header: the kernel puts
    /// the interface's link address there, and the name is its first `sdl_nlen` bytes.
    /// Reading it here saves `if_indextoname`, which walks `getifaddrs` once for every call,
    /// so once for every interface on every read. `nil` for anything that is not a plain
    /// printable name; the caller then asks the kernel.
    static func embeddedName(_ raw: UnsafeRawBufferPointer, at start: Int, end: Int) -> String? {
        // sockaddr_dl: sdl_len, sdl_family, sdl_index (two bytes), sdl_type, sdl_nlen,
        // sdl_alen, sdl_slen, then sdl_data from byte 8.
        let dataStart = start + 8
        guard start >= 0, dataStart <= end, end <= raw.count else { return nil }
        guard raw[start + 1] == UInt8(AF_LINK) else { return nil }
        let nameLength = Int(raw[start + 5])
        guard nameLength > 0, nameLength <= Int(IF_NAMESIZE), dataStart + nameLength <= end else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(nameLength)
        for position in dataStart..<(dataStart + nameLength) {
            let byte: UInt8 = raw[position]
            guard byte > 0x20, byte < 0x7F else { return nil }
            bytes.append(byte)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// `if_indextoname(3)`: the kernel's own index-to-name map, so the name is the one
    /// `getifaddrs` and `netstat` print. `nil` for an index that went away mid-read.
    static func interfaceName(index: UInt32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
        let name: String? = buffer.withUnsafeMutableBufferPointer { pointer in
            guard let base = pointer.baseAddress, if_indextoname(index, base) != nil else { return nil }
            return String(cString: base)
        }
        guard let name, !name.isEmpty else { return nil }
        return name
    }

    /// Pure: the bytes one counter moved between two readings `seconds` apart, or `nil` when
    /// it went backwards in a way one wrap does not explain (§5.0.4).
    ///
    /// A counter that fell is read as one 32-bit wrap only when all of this holds: the
    /// earlier reading was below 2^32, the link states a rate, that rate could not have
    /// wrapped the counter twice in the interval, and the wrapped figure is something the
    /// link could have carried. Anything else is a reset, and a reset has no rate.
    static func byteDelta(
        previous: UInt64, current: UInt64, linkBitsPerSecond: UInt64, seconds: Double
    ) -> UInt64? {
        if current >= previous { return current - previous }
        guard previous < byteCounterModulus, linkBitsPerSecond > 0, seconds > 0 else { return nil }
        let wrapped = byteCounterModulus - previous + current
        let ceiling = Double(linkBitsPerSecond) / 8 * seconds * wrapHeadroom
        guard ceiling < Double(byteCounterModulus), Double(wrapped) <= ceiling else { return nil }
        return wrapped
    }

    /// Pure: per-interface rates from two readings, counted interfaces only (§5.4.2). An
    /// interface present in only one reading, or whose counter went backwards in a way
    /// `byteDelta` does not read as a wrap, is left out for this interval. Busiest first.
    public static func rates(
        previous: [NetworkInterface], current: [NetworkInterface], seconds: Double,
        identities: [String: NetworkInterfaceIdentity] = [:]
    ) -> [NetworkInterfaceRate] {
        guard seconds > 0 else { return [] }
        var before: [String: NetworkInterface] = [:]
        for interface in previous { before[interface.name] = interface }

        var result: [NetworkInterfaceRate] = []
        for interface in current where interface.isCounted {
            guard let earlier = before[interface.name] else { continue }
            let movedIn = byteDelta(previous: earlier.bytesIn, current: interface.bytesIn,
                                    linkBitsPerSecond: interface.linkBitsPerSecond, seconds: seconds)
            let movedOut = byteDelta(previous: earlier.bytesOut, current: interface.bytesOut,
                                     linkBitsPerSecond: interface.linkBitsPerSecond, seconds: seconds)
            guard let movedIn, let movedOut else { continue }
            let identity = identities[interface.name]
            result.append(NetworkInterfaceRate(
                name: interface.name, displayName: identity?.displayName, kind: identity?.kind,
                linkBitsPerSecond: interface.linkBitsPerSecond,
                bytesInPerSecond: Double(movedIn) / seconds,
                bytesOutPerSecond: Double(movedOut) / seconds
            ))
        }
        return result.sorted {
            if $0.totalBytesPerSecond != $1.totalBytesPerSecond {
                return $0.totalBytesPerSecond > $1.totalBytesPerSecond
            }
            return $0.name < $1.name
        }
    }

    /// BSD name -> what macOS calls it. One SystemConfiguration query; it talks to `configd`
    /// over Mach and opens no socket (§2.5). Callers cache the result: names change only
    /// when hardware is attached or removed.
    public static func readIdentities() -> [String: NetworkInterfaceIdentity] {
        let all = SCNetworkInterfaceCopyAll()
        var identities: [String: NetworkInterfaceIdentity] = [:]
        for index in 0..<CFArrayGetCount(all) {
            guard let raw = CFArrayGetValueAtIndex(all, index) else { continue }
            let interface = Unmanaged<SCNetworkInterface>.fromOpaque(raw).takeUnretainedValue()
            guard let name = SCNetworkInterfaceGetBSDName(interface) as String? else { continue }
            identities[name] = NetworkInterfaceIdentity(
                displayName: SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?,
                kind: SCNetworkInterfaceGetInterfaceType(interface) as String?
            )
        }
        return identities
    }
}

extension NetworkInterface {
    /// The same interface with other byte counters: how a carried total replaces a raw one.
    func replacingBytes(received: UInt64, sent: UInt64) -> NetworkInterface {
        NetworkInterface(
            name: name, isUp: isUp, isLoopback: isLoopback, linkBitsPerSecond: linkBitsPerSecond,
            bytesIn: received, bytesOut: sent, packetsIn: packetsIn, packetsOut: packetsOut,
            errorsIn: errorsIn, errorsOut: errorsOut
        )
    }
}

/// SPEC.md §5.4.5. Per-interface byte totals carried across the wraps the kernel's truncated
/// counters make, so a sum over interfaces keeps rising through one and the busiest
/// interface stays the busiest.
///
/// A counter that fell in a way `byteDelta` does not read as a wrap restarts that
/// interface's total at the new reading. The sum then falls, and the provider spends one
/// warming sample on it, as it does for any counter that went backwards (§5.0.4). The
/// totals count from the first reading, so they say nothing about traffic before launch.
struct InterfaceByteTotals: Sendable {
    private struct Entry: Sendable {
        var rawIn: UInt64
        var rawOut: UInt64
        var totalIn: UInt64
        var totalOut: UInt64
    }

    private var entries: [String: Entry] = [:]
    private var readAt: ContinuousClock.Instant?

    init() {}

    /// The same interfaces with `bytesIn` and `bytesOut` replaced by the carried totals.
    mutating func extend(_ interfaces: [NetworkInterface], at now: ContinuousClock.Instant) -> [NetworkInterface] {
        var seconds: Double = 0
        if let readAt {
            let elapsed = readAt.duration(to: now).components
            seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) * 1e-18
        }
        readAt = now

        var next: [String: Entry] = [:]
        var result: [NetworkInterface] = []
        result.reserveCapacity(interfaces.count)
        for interface in interfaces {
            var entry = Entry(rawIn: interface.bytesIn, rawOut: interface.bytesOut,
                              totalIn: interface.bytesIn, totalOut: interface.bytesOut)
            if let earlier = entries[interface.name] {
                let movedIn = NetworkInterfaceReader.byteDelta(
                    previous: earlier.rawIn, current: interface.bytesIn,
                    linkBitsPerSecond: interface.linkBitsPerSecond, seconds: seconds)
                let movedOut = NetworkInterfaceReader.byteDelta(
                    previous: earlier.rawOut, current: interface.bytesOut,
                    linkBitsPerSecond: interface.linkBitsPerSecond, seconds: seconds)
                if let movedIn, let movedOut {
                    entry.totalIn = earlier.totalIn &+ movedIn
                    entry.totalOut = earlier.totalOut &+ movedOut
                }
            }
            next[interface.name] = entry
            result.append(interface.replacingBytes(received: entry.totalIn, sent: entry.totalOut))
        }
        entries = next
        return result
    }
}
